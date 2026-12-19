# midi_diag: follow MIDI from a USB-MIDI device to a Ruby listener.
#
# Run from IRB:  midi_diag
#
# Play notes on the device while it runs. Each step prints where MIDI
# got to:
#   1. the devices: slot, transport bit, status
#   2. whether their bits are route sources (what MIDI.on needs)
#   3. bytes arriving in the device's receive ring, with nothing reading it
#   4. events reaching a MIDI.on listener
# Ctrl-C stops.

require "midi"
require "usb_midi_host"

def hex(n)
  sprintf("0x%04X", n)
end

puts "1. Devices"
devices = USB_MIDI_HOST.devices
i = 0
while i < USB_MIDI_HOST::MAX_DEVICES
  d = USB_MIDI_HOST.instance(i)
  info = d.device_info
  name = info ? info[:product].to_s : "-"
  line = "  slot #{i}: bit #{hex(d.transport_id)} status #{d.status} #{name}"
  if info
    line += sprintf(" (IN ep 0x%02X, OUT ep 0x%02X)", info[:midi_in_ep].to_i, info[:midi_out_ep].to_i)
  end
  puts line
  i += 1
end
if devices.empty?
  puts "  no device connected"
else
  dev = devices.first
  puts "2. Route sources #{hex(MIDI._route_sources)}, device bit #{hex(dev.transport_id)}: " +
       ((MIDI._route_sources & dev.transport_id) != 0 ? "a source" : "NOT a source")

  # IN transfers completed, bytes they brought, bytes read out, last status
  # (TinyUSB xfer_result_t: 0 success, 1 failed, 2 stalled, 3 timeout)
  stats = lambda do
    st = dev._stats(dev.slot)
    st ? "IN transfers #{st[0]}, #{st[1]} bytes in, #{st[2]} read, last status #{st[3]}" : "no stats"
  end
  puts "  #{stats.call}"

  puts "3. Receive ring for 4 s, nothing reading it (play notes now)"
  MIDI.off(dev)
  MIDI.unroute(dev)
  start = dev.bytes_available
  peak = start
  t = 0
  while t < 20
    sleep_ms 200
    b = dev.bytes_available
    peak = b if b > peak
    t += 1
  end
  puts "  bytes waiting: #{start} at the start, #{peak} at most, #{dev.bytes_available} now"
  puts "  #{stats.call}"
  n = 0
  while dev.bytes_available > 0 && n < 64   # empty it
    dev.read_available
    n += 1
  end

  puts "4. MIDI.on listener for 5 s (play notes now)"
  count = 0
  last = nil
  MIDI.on(dev) { |m| count += 1; last = m; nil }
  t = 0
  while t < 50
    MIDI.sleep_ms 100
    t += 1
  end
  MIDI.off(dev)
  puts "  #{count} events" + (last ? ", last #{last.type} ch#{last.channel + 1} #{last.data1} #{last.data2}" : "")
  puts "  ring now #{dev.bytes_available} bytes, filter overflows #{MIDI._filter_overflows}"
  puts "  #{stats.call}"
end

calls, wait, run = USB::Host.pump_stats
puts "usb: #{calls} runs since the last check, max wait #{wait} us, max run #{run} us"

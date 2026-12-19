# midi_monitor: print what USB-MIDI devices send.
#
# Run from IRB:  midi_monitor
#
# Plug MIDI devices into the USB host port (through a hub to keep the
# keyboard). Each device has a slot of its own (USB_MIDI_HOST.devices);
# the monitor starts listening to a device when it appears. It only
# listens: nothing is sent back. To check MIDI OUT, use
# app/midi_send_demo.rb.
#
# Routes live in C, outside the VM, and outlive a script stopped with
# Ctrl-C. The monitor removes the routes from each device it listens to,
# so one left by an earlier script (a device routed back to itself loops
# forever with a device that echoes its input) does not stay.
#
# `midi_monitor stats` also prints, once a second, how the USB host stack
# was served (see app/usb_stats.rb).
#
# Channel messages are printed (MIDI.on hears clock and SysEx only when
# asked for them by name). Ctrl-C stops.

require "midi"
require "usb_midi_host"

# `run app/midi_monitor.rb` leaves the script's own path in ARGV
stats = ARGV.include?("stats")

def describe(m)
  case m.type
  when :note_on, :note_off
    "#{m.type} ch#{m.channel + 1} note=#{m.data1} vel=#{m.data2}"
  when :control_change
    "cc ch#{m.channel + 1} #{m.data1}=#{m.data2}"
  when :program_change
    "program ch#{m.channel + 1} #{m.data1}"
  when :pitch_bend
    "pitch_bend ch#{m.channel + 1} #{(m.data2 << 7 | m.data1) - 8192}"
  else
    "#{m.type} ch#{m.channel + 1} #{m.data1} #{m.data2}"
  end
end

listening = {}
USB::Host.pump_stats if stats
last_stats = Machine.board_millis
puts "Waiting for USB-MIDI devices (Ctrl-C to stop)..."
begin
  loop do
    USB_MIDI_HOST.devices.each do |dev|
      next if listening[dev.slot]
      info = dev.device_info || {}
      name = info[:product].to_s
      name = "slot #{dev.slot}" if name.empty?
      puts sprintf("[%s] connected (VID %04X PID %04X)", name,
                   info[:vendor_id].to_i, info[:product_id].to_i)
      MIDI.unroute(dev)
      MIDI.on(dev) { |m| puts "[#{name}] #{describe(m)}" }
      listening[dev.slot] = dev
    end
    listening.keys.each do |slot|
      dev = listening[slot]
      next if dev.connected?
      puts "[slot #{slot}] disconnected"
      MIDI.off(dev)
      listening.delete(slot)
    end
    if stats && Machine.board_millis - last_stats >= 1000
      last_stats = Machine.board_millis
      calls, wait, run = USB::Host.pump_stats
      puts "usb: #{calls} runs/s  max wait #{wait / 1000}.#{wait % 1000 / 100} ms  max run #{run / 1000}.#{run % 1000 / 100} ms"
    end
    MIDI.sleep_ms 20
  end
ensure
  listening.each_value { |dev| MIDI.off(dev) }
end

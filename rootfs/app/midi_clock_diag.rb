# midi_clock_diag: follow MIDI clock from a USB-MIDI device to the computer.
#
# Run from IRB:  midi_clock_diag [raw] [product name] [seconds]
#
#   midi_clock_diag           # the first device, 5 s
#   midi_clock_diag J-6 10
#   midi_clock_diag raw J-6   # the packets as they come, no route
#
# `raw` reads the device's receive ring itself (no route, no listener) about
# every millisecond and counts the packets by cable number and message, and
# the reads that brought two or more F8 at once: at 125 BPM the F8 come
# 20 ms apart, so a read should hold one at most.
#
# Routes the device to the computer on the board's USB connector (as
# `midi_keys thru` does), then counts for a few seconds, with the device
# playing (its sequencer running, clock sent out):
#   - MIDI IN transfers from the device and the clock messages among them
#     (F8, and Start / Continue / Stop), with the tempo they make
#   - packets sent on to the computer: taken by TinyUSB, not taken, dropped
#
# At 120 BPM a device sends 48 F8 a second; the same number should go on.

require "midi"
require "usb_midi_host"
require "usb_midi_device"

args = ARGV.reject { |a| a.end_with?(".rb") }
raw = args.include?("raw")
args.delete("raw")
name = args[0]
name = nil if name && name.to_i.to_s == name   # a number: the seconds
seconds = (args.find { |a| a.to_i.to_s == a } || "5").to_i

src = name ? USB_MIDI_HOST.find(name) : USB_MIDI_HOST.devices.first
pc = USB_MIDI_DEVICE.instance

if src.nil?
  puts "No USB-MIDI device#{name ? " named #{name}" : ""} on the host port"
elsif raw
  MIDI.off(src)
  MIDI.unroute(src)
  n = 0
  while src.bytes_available > 0 && n < 64   # what waited before
    src.read_available
    n += 1
  end
  by_cable = Hash.new(0)   # "cable 0 F8" => count
  reads = 0
  multi_f8 = 0
  max_f8 = 0
  f8 = 0
  deadline = Machine.uptime_us / 1000 + seconds * 1000
  while Machine.uptime_us / 1000 < deadline
    data = src.read_available
    if data
      reads += 1
      in_read = 0
      i = 0
      while i + 3 < data.size
        b0 = data.getbyte(i)
        b1 = data.getbyte(i + 1)
        cable = b0 >> 4
        cin = b0 & 0x0F
        what = cin == 0xF ? sprintf("%02X", b1) : sprintf("CIN %X", cin)
        by_cable["cable #{cable} #{what}"] += 1
        if cin == 0xF && b1 == 0xF8
          f8 += 1
          in_read += 1
        end
        i += 4
      end
      multi_f8 += 1 if in_read >= 2
      max_f8 = in_read if in_read > max_f8
    else
      sleep_ms 1
    end
  end
  puts "Raw packets from #{(src.device_info || {})[:product]} in #{seconds} s:"
  by_cable.keys.sort.each { |k| puts "  #{k}: #{by_cable[k]}" }
  puts "  F8 #{f8} (#{f8 / seconds}/s) in #{reads} reads; reads with 2 or more F8: #{multi_f8} (most #{max_f8})"
else
  info = src.device_info || {}
  puts "From #{info[:product]} (slot #{src.slot}) to the computer " +
       "(#{pc.connected? ? "connected" : "NOT connected"})"

  MIDI.unroute(src, pc)
  MIDI.route(src, pc)      # everything, clock included

  counts = Hash.new(0)
  MIDI.on(src, [:clock, :start, :continue, :stop]) { |m| counts[m.type] += 1; nil }
  MIDI.on(src) { |m| counts[:channel] += 1; nil }

  in_before = src._stats(src.slot)
  pc_before = pc._stats
  t = 0
  while t < seconds * 10
    MIDI.sleep_ms 100
    t += 1
  end
  in_after = src._stats(src.slot)
  pc_after = pc._stats
  bpm = MIDI.external_bpm(src)
  MIDI.off(src)

  puts "In #{seconds} s:"
  puts "  from the device: #{in_after[0] - in_before[0]} IN transfers, " +
       "#{in_after[1] - in_before[1]} bytes"
  puts "    clock F8 #{counts[:clock]} (#{counts[:clock] / seconds}/s), " +
       "start #{counts[:start]}, continue #{counts[:continue]}, stop #{counts[:stop]}, " +
       "channel messages #{counts[:channel]}"
  puts "    tempo measured: #{bpm > 0 ? bpm.round : "none"}"
  puts "  to the computer (#{pc_after[0] ? "configured" : "NOT configured"}): " +
       "taken #{pc_after[2] - pc_before[2]}, not taken #{pc_after[3] - pc_before[3]}, " +
       "dropped #{pc_after[4] - pc_before[4]}, waiting #{pc_after[5]}"
  puts "The route to the computer stays (MIDI.unroute to take it away)."
end

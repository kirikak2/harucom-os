# midi_send_demo: send notes, a CC sweep and a clocked pattern to a
# USB-MIDI device.
#
# Run from IRB:  midi_send_demo [product name] [channel]
#
#   midi_send_demo            # the first device, channel 1
#   midi_send_demo J-6 10     # the device named "J-6", channel 10
#
# 1. a C major scale with trigger (note offs come from C, on time)
# 2. a chord held with note_on / note_off
# 3. CC 1 (modulation) swept up and down
# 4. two bars at 120 BPM with MIDI clock (Start, F8, Stop) to the device

require "midi"
require "usb_midi_host"

# `run app/midi_send_demo.rb` leaves the script's own path in ARGV
args = ARGV.reject { |a| a.end_with?(".rb") }
name = args[0]
channel = (args[1] || "1").to_i - 1

usb = nil
20.times do
  usb = name ? USB_MIDI_HOST.find(name) : USB_MIDI_HOST.devices.first
  break if usb
  puts "Waiting for a USB-MIDI device..."
  sleep_ms 500
end

if usb.nil?
  puts "No USB-MIDI device#{name ? " named #{name}" : ""}"
else
  info = usb.device_info
  puts "Device: #{info[:manufacturer]} #{info[:product]} (slot #{usb.slot})"
  dev = MIDI::Device.new(usb)

  puts "1. Scale (trigger)"
  [60, 62, 64, 65, 67, 69, 71, 72].each do |note|
    dev.trigger(note, 100, duration: 180, channel: channel)
    MIDI.sleep_ms 200
  end
  MIDI.sleep_ms 300

  puts "2. Chord (note_on / note_off)"
  chord = [60, 64, 67]
  chord.each { |n| dev.note_on(n, 90, channel: channel) }
  MIDI.sleep_ms 1000
  chord.each { |n| dev.note_off(n, channel: channel) }
  MIDI.sleep_ms 300

  puts "3. CC 1 sweep while a note holds"
  dev.note_on(48, 90, channel: channel)
  v = 0
  while v <= 127
    dev.modulation(v, channel: channel)
    MIDI.sleep_ms 15
    v += 4
  end
  while v > 0
    v -= 4
    dev.modulation(v < 0 ? 0 : v, channel: channel)
    MIDI.sleep_ms 15
  end
  dev.note_off(48, channel: channel)
  MIDI.sleep_ms 300

  puts "4. Two bars at 120 BPM with MIDI clock"
  step = 0
  MIDI.bpm_loop(120, output: dev, subdivisions: 4) do
    # Every 16th note: a short note on each beat, a lighter one between
    velocity = step % 4 == 0 ? 110 : 60
    dev.trigger(step % 4 == 0 ? 60 : 67, velocity, duration: 60, channel: channel)
    step += 1
    break if step >= 32
  end
  MIDI::Clock.stop
  dev.all_notes_off(channel: channel)
  puts "Done"
end

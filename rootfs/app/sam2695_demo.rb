# sam2695_demo: play a SAM2695 General-MIDI synth (e.g. M5Stack Unit Synth)
# on the Grove port.
#
# Wiring: Grove J5. GPIO20 (UART1 TX) goes to the synth's RX. The synth
# does not talk back, so GPIO21 is left unused. These are the I2C0 pins,
# and DMX uses the same UART, so neither can run at the same time.
#
# Run from IRB:  sam2695_demo [thru]
#
#   sam2695_demo        # scale, instruments, drums
#   sam2695_demo thru   # then forward every USB-MIDI device to the synth
#                       # until a key is pressed
#
# 1. a C major scale on piano (trigger: note offs come from C, on time)
# 2. a chord on a few GM instruments (program change)
# 3. a drum pattern on channel 10

require "midi"
require "sam2695"

args = ARGV.reject { |a| a.end_with?(".rb") }
thru = args.include?("thru")

TX_PIN = 20

sam = SAM2695.new(TX_PIN)
dev = MIDI::Device.new(sam)
puts "SAM2695 on GPIO#{TX_PIN} (UART1 TX), transport 0x#{sam.transport_id.to_s(16)}"

# Start from a known state: piano on channel 1, full volume
dev.program_change(0, channel: 0)
dev.control_change(7, 100, channel: 0)

puts "1. Scale"
[60, 62, 64, 65, 67, 69, 71, 72].each do |note|
  dev.trigger(note, 100, duration: 220, channel: 0)
  MIDI.sleep_ms 250
end
MIDI.sleep_ms 300

puts "2. Instruments"
[
  [0,  "Acoustic Grand Piano"],
  [24, "Nylon-String Guitar"],
  [40, "Violin"],
  [56, "Trumpet"],
  [73, "Flute"],
  [19, "Church Organ"],
].each do |program, name|
  puts "   #{program}: #{name}"
  dev.program_change(program, channel: 0)
  [60, 64, 67].each { |n| dev.note_on(n, 100, channel: 0) }
  MIDI.sleep_ms 800
  [60, 64, 67].each { |n| dev.note_off(n, channel: 0) }
  MIDI.sleep_ms 200
end
dev.program_change(0, channel: 0)

puts "3. Drums (channel 10)"
KICK = 36
SNARE = 38
HAT = 42
DRUMS = 9
2.times do
  16.times do |step|
    dev.trigger(HAT, 70, duration: 50, channel: DRUMS) if step.even?
    dev.trigger(KICK, 110, duration: 50, channel: DRUMS) if step % 8 == 0 || step == 10
    dev.trigger(SNARE, 100, duration: 50, channel: DRUMS) if step % 8 == 4
    MIDI.sleep_ms 125
  end
end
MIDI.sleep_ms 300

if thru
  require "usb_midi_host"
  routes = []
  USB_MIDI_HOST.devices.each do |usb|
    route = MIDI.route(usb, sam)
    if route
      routes << usb
      puts "Thru: #{usb.device_info[:product]} -> SAM2695"
    end
  end
  if routes.empty?
    puts "No USB-MIDI device to forward"
  else
    puts "Play the device. Press a key to stop."
    keyboard = $keyboard
    until keyboard.read_char
      MIDI.sleep_ms 50
    end
    routes.each { |usb| MIDI.unroute(usb, sam) }
  end
end

# Silence everything that might still be sounding
16.times do |ch|
  dev.control_change(123, 0, channel: ch)
end
puts "Done"

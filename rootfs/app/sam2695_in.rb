# sam2695_in: route what arrives on the SAM2695 unit's MIDI IN to the
# USB-MIDI devices and to the PC.
#
# Wiring: Grove J5. GPIO20 (UART1 TX) to the unit's RX, GPIO21 (UART1 RX)
# from the unit's TX. A keyboard (or any MIDI sender) goes into the unit's
# TRS MIDI IN. Whether that input reaches the Grove TX line depends on the
# unit: if nothing is printed here, it does not.
#
# Run from IRB:  sam2695_in [nohost] [nopc]
#
#   sam2695_in          # SAM2695 IN -> every USB-MIDI device and the PC
#   sam2695_in nohost   # only to the PC (USB-MIDI device side)
#   sam2695_in nopc     # only to the USB-MIDI devices
#
# Every message is also printed. Routes run in C (in the USB interrupt),
# so forwarding does not wait for the printing. Esc or Ctrl-C stops.

require "midi"
require "sam2695"
require "usb_midi_host"
require "usb_midi_device"

args = ARGV.reject { |a| a.end_with?(".rb") }
to_host = !args.include?("nohost")
to_pc = !args.include?("nopc")

TX_PIN = 20
RX_PIN = 21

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

sam = SAM2695.new(TX_PIN, RX_PIN)
info = sam.device_info
puts "SAM2695: UART#{info[:uart_num]} TX GPIO#{info[:tx_pin]} RX GPIO#{info[:rx_pin]}"
# Routes from an earlier script outlive it: start clean
MIDI.unroute(sam)

pc = to_pc ? USB_MIDI_DEVICE.instance : nil
if pc
  if MIDI.route(sam, pc)
    puts "Route: SAM2695 IN -> PC (USB-MIDI device)"
  else
    puts "Could not route to the PC"
  end
end

routed = {}   # slot => name
count = 0
MIDI.on(sam) do |m|
  count += 1
  puts "[IN] #{describe(m)}"
end

keyboard = $keyboard
puts "Play into the unit's MIDI IN. Esc or Ctrl-C stops."
loop do
  # USB-MIDI devices may come and go: route to each new one
  if to_host
    USB_MIDI_HOST.devices.each do |usb|
      next if routed[usb.slot]
      name = (usb.device_info || {})[:product].to_s
      name = "slot #{usb.slot}" if name.empty?
      if MIDI.route(sam, usb)
        routed[usb.slot] = name
        puts "Route: SAM2695 IN -> #{name}"
      end
    end
  end
  k = keyboard.read_char
  break if k && (k == Keyboard::ESCAPE || k == Keyboard::CTRL_C)
  MIDI.sleep_ms 50
end

MIDI.unroute(sam)
puts "#{count} message(s) received"

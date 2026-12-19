# sam2695_out: route what the USB-MIDI devices send to the SAM2695 unit
# (its synth, and its MIDI OUT if the unit passes its input through).
#
# Wiring: Grove J5. GPIO20 (UART1 TX) to the unit's RX. GPIO21 is not
# needed here. USB-MIDI devices go into the USB host port (through a
# self-powered hub for a bus-powered device such as the J-6).
#
# Run from IRB:  sam2695_out [pc] [quiet]
#
#   sam2695_out         # every USB-MIDI device -> SAM2695
#   sam2695_out pc      # the PC (USB-MIDI device side) -> SAM2695 too
#   sam2695_out quiet   # forward without printing the messages
#
# Clock, Start/Stop and SysEx are forwarded as well; only channel
# messages are printed. Routes run in C (in the USB interrupt), so
# forwarding does not wait for the printing. Esc or Ctrl-C stops.

require "midi"
require "sam2695"
require "usb_midi_host"
require "usb_midi_device"

args = ARGV.reject { |a| a.end_with?(".rb") }
from_pc = args.include?("pc")
quiet = args.include?("quiet")

TX_PIN = 20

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

sam = SAM2695.new(TX_PIN)
info = sam.device_info
puts "SAM2695: UART#{info[:uart_num]} TX GPIO#{info[:tx_pin]}"
out = MIDI::Device.new(sam)

sources = {}   # key => [transport, name]
count = 0

add_source = lambda do |key, src, name|
  # Routes from an earlier script outlive it: start clean
  MIDI.unroute(src)
  if MIDI.route(src, sam)
    sources[key] = [src, name]
    puts "Route: #{name} -> SAM2695"
    unless quiet
      MIDI.on(src) do |m|
        count += 1
        puts "[#{name}] #{describe(m)}"
      end
    end
  else
    puts "Could not route #{name}"
  end
end

add_source.call(:pc, USB_MIDI_DEVICE.instance, "PC") if from_pc

keyboard = $keyboard
puts "Waiting for USB-MIDI devices. Esc or Ctrl-C stops."
loop do
  # USB-MIDI devices may come and go: route each new one
  USB_MIDI_HOST.devices.each do |usb|
    next if sources[usb.slot]
    name = (usb.device_info || {})[:product].to_s
    name = "slot #{usb.slot}" if name.empty?
    add_source.call(usb.slot, usb, name)
  end
  k = keyboard.read_char
  break if k && (k == Keyboard::ESCAPE || k == Keyboard::CTRL_C)
  MIDI.sleep_ms 50
end

sources.each_value { |src, _| MIDI.unroute(src) }
# Removing a route already sends All Notes Off where notes went through;
# make sure nothing hangs on the synth anyway
16.times { |ch| out.control_change(123, 0, channel: ch) }
puts "#{count} message(s) printed" unless quiet

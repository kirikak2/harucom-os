# usb_stats: how the USB host stack is served, once a second.
#
# Run from IRB:  usb_stats [seconds]
#
# The host stack (tuh_task) runs in an interrupt handler each time TinyUSB
# queues an event, such as a finished transfer. Prints how many times it
# ran in the last second, the longest wait from an event to its handling
# and the longest run. Ctrl-C stops.

args = ARGV.reject { |a| a.end_with?(".rb") }
seconds = (args[0] || "0").to_i

USB::Host.pump_stats   # start counting from now
n = 0
loop do
  sleep_ms 1000
  calls, wait, run = USB::Host.pump_stats
  puts "usb: #{calls} runs/s  max wait #{wait / 1000}.#{wait % 1000 / 100} ms  max run #{run / 1000}.#{run % 1000 / 100} ms"
  n += 1
  break if seconds > 0 && n >= seconds
end

# i2c_probe: check an I2C device and its bus, step by step.
#
# Run from IRB:  i2c_probe [grove] [address] [repeat count]
#
#   i2c_probe            # 0x3C (SSD1306) on I2C1, GPIO26 / GPIO27
#   i2c_probe grove      # on the Grove port: I2C0, GPIO20 / GPIO21
#   i2c_probe 0x3D
#   i2c_probe 0x3C 50    # 50 rounds of transfers, then a count of failures
#
# 1. Reads SDA and SCL as plain inputs, with and without the internal
#    pull-ups, to tell whether the module pulls the bus up itself and
#    whether a line is held low.
# 2. Frees a stuck bus: a device left in the middle of a byte by a failed
#    transfer holds SDA low until it sees enough clocks. Nine SCL pulses
#    and a STOP release it without a power cycle.
# 3. Tries transfers of growing length, freeing the bus again after each
#    failure, so one failure does not make the rest fail too.

require "i2c"
require "gpio"

# `run app/i2c_probe.rb` leaves the script's own path in ARGV
args = ARGV.reject { |a| a.end_with?(".rb") }
if args.include?("grove")
  SDA_PIN = 20
  SCL_PIN = 21
  UNIT = :RP2040_I2C0
  args.delete("grove")
else
  SDA_PIN = 26
  SCL_PIN = 27
  UNIT = :RP2040_I2C1
end
arg = args[0].to_s
arg = arg[2, arg.size - 2] if arg.start_with?("0x") || arg.start_with?("0X")
address = arg.empty? ? 0x3C : arg.to_i(16)
rounds = (args[1] || "1").to_i
rounds = 1 if rounds < 1

def release(pin)
  GPIO.new(pin, GPIO::IN | GPIO::PULL_UP)
end

def drive_low(pin)
  g = GPIO.new(pin, GPIO::OUT)
  g.write(0)
end

def level(pin)
  GPIO.read_at(pin)
end

def free_bus
  release(SDA_PIN)
  release(SCL_PIN)
  sleep_ms 1
  pulses = 0
  while level(SDA_PIN) == 0 && pulses < 9
    drive_low(SCL_PIN)
    sleep_ms 1
    release(SCL_PIN)
    sleep_ms 1
    pulses += 1
  end
  # STOP: SDA low to high while SCL is high
  drive_low(SDA_PIN)
  sleep_ms 1
  release(SCL_PIN)
  sleep_ms 1
  release(SDA_PIN)
  sleep_ms 1
  [pulses, level(SDA_PIN), level(SCL_PIN)]
end

$quiet = false

def attempt(label, address, freq)
  i2c = I2C.new(unit: UNIT, sda_pin: SDA_PIN, scl_pin: SCL_PIN, frequency: freq)
  yield(i2c, address)
  puts "  OK    #{label}" unless $quiet
  true
rescue => e
  pulses, sda, scl = free_bus
  unless $quiet
    puts "  FAIL  #{label} (#{e.message})"
    puts "        bus freed: #{pulses} SCL pulses, then SDA=#{sda} SCL=#{scl}"
  end
  false
end

TESTS = [
  ["read 1 byte", 100_000, 1],
  ["write 1 byte [0x00]", 100_000, 2],
  ["write 2 bytes [0x00, 0xAE] (display off)", 100_000, 3],
  ["write 2 bytes [0x00, 0xAF] (display on)", 100_000, 4],
  ["write 3 bytes [0x00, 0xAE, 0xAF]", 100_000, 5],
  ["write 2 bytes at 50 kHz", 50_000, 3],
  ["write 2 bytes at 400 kHz", 400_000, 3],
  # Display data (0x40 + bytes into GDDRAM): long transfers
  ["write 17 bytes", 100_000, 17],
  ["write 33 bytes", 100_000, 33],
  ["write 65 bytes", 100_000, 65],
  ["write 129 bytes (one page)", 100_000, 129],
  ["write 17 bytes at 400 kHz", 400_000, 17],
  ["write 129 bytes at 400 kHz", 400_000, 129],
]

def run_test(kind, i, a)
  case kind
  when 1 then i.read(a, 1)
  when 2 then i.write(a, 0x00)
  when 3 then i.write(a, 0x00, 0xAE)
  when 4 then i.write(a, 0x00, 0xAF)
  when 5 then i.write(a, 0x00, 0xAE, 0xAF)
  else i.write(a, 0x40, "\x00" * (kind - 1))
  end
end

puts sprintf("I2C probe: address 0x%02X, SDA=GPIO%d SCL=GPIO%d", address, SDA_PIN, SCL_PIN)

puts "1. Line levels"
GPIO.new(SDA_PIN, GPIO::IN)
GPIO.new(SCL_PIN, GPIO::IN)
sleep_ms 1
puts "  no internal pull-up:   SDA=#{level(SDA_PIN)} SCL=#{level(SCL_PIN)}  (1 = the module pulls up)"
release(SDA_PIN)
release(SCL_PIN)
sleep_ms 1
puts "  with internal pull-up: SDA=#{level(SDA_PIN)} SCL=#{level(SCL_PIN)}  (0 = held low)"

puts "2. Free the bus"
pulses, sda, scl = free_bus
puts "  #{pulses} SCL pulses, then SDA=#{sda} SCL=#{scl}"

if rounds == 1
  puts "3. Transfers"
  TESTS.each do |t|
    attempt(t[0], address, t[1]) { |i, a| run_test(t[2], i, a) }
  end
else
  puts "3. Transfers, #{rounds} rounds"
  $quiet = true
  failures = TESTS.map { 0 }
  r = 0
  while r < rounds
    TESTS.each_with_index do |t, k|
      ok = attempt(t[0], address, t[1]) { |i, a| run_test(t[2], i, a) }
      failures[k] += 1 unless ok
    end
    r += 1
  end
  TESTS.each_with_index do |t, k|
    puts sprintf("  %3d / %d failed  %s", failures[k], rounds, t[0])
  end
end
puts "Done"

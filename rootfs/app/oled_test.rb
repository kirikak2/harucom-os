# oled_test: check that an SSD1306 panel lights up, without the driver.
#
# Run from IRB:  oled_test [frequency in kHz] [contrast 1-255]
#
#   oled_test          # 100 kHz, contrast 0xCF (the driver's)
#   oled_test 50
#   oled_test 100 1    # dimmest: the panel draws the least current
#
# Frees the bus, sends the panel's power-up commands one by one (each
# retried after freeing the bus again), then turns every pixel on with
# 0xA5, which shows regardless of what is in display RAM. Then it
# inverts, and goes back to normal (0xA4) after a few seconds.
#
# Wiring: I2C1 on GPIO26 (SDA) and GPIO27 (SCL), address 0x3C.

require "i2c"
require "gpio"

SDA_PIN = 26
SCL_PIN = 27
ADDRESS = 0x3C
RETRIES = 5

# `run app/oled_test.rb` leaves the script's own path in ARGV
args = ARGV.reject { |a| a.end_with?(".rb") }
khz = (args[0] || "100").to_i
khz = 100 if khz <= 0
$frequency = khz * 1000
contrast = (args[1] || "207").to_i
contrast = 207 if contrast < 1 || contrast > 255

def new_i2c
  I2C.new(unit: :RP2040_I2C1, sda_pin: SDA_PIN, scl_pin: SCL_PIN, frequency: $frequency)
end

# Clock SCL until the module lets SDA go, send a STOP, then give the pins
# back to the I2C unit
def free_bus
  release = lambda { |pin| GPIO.new(pin, GPIO::IN | GPIO::PULL_UP) }
  low = lambda { |pin| GPIO.new(pin, GPIO::OUT).write(0) }
  release.call(SDA_PIN)
  release.call(SCL_PIN)
  sleep_ms 1
  pulses = 0
  while GPIO.read_at(SDA_PIN) == 0 && pulses < 9
    low.call(SCL_PIN)
    sleep_ms 1
    release.call(SCL_PIN)
    sleep_ms 1
    pulses += 1
  end
  low.call(SDA_PIN)
  sleep_ms 1
  release.call(SCL_PIN)
  sleep_ms 1
  release.call(SDA_PIN)
  sleep_ms 1
  new_i2c
end

$i2c = free_bus
$failures = 0

# One command (with its arguments) in its own transfer
def command(label, bytes)
  tries = 0
  while true
    begin
      $i2c.write(ADDRESS, 0x00, bytes)
      note = tries > 0 ? " (after #{tries} retries)" : ""
      puts "  OK    #{label}#{note}"
      return true
    rescue IOError
      tries += 1
      $failures += 1
      $i2c = free_bus
      if tries > RETRIES
        puts "  FAIL  #{label}"
        return false
      end
    end
  end
end

puts "OLED test at #{khz} kHz, contrast #{contrast}, address 0x3C, SDA=GPIO#{SDA_PIN} SCL=GPIO#{SCL_PIN}"
puts "1. Power up"
command("display off (AE)", [0xAE])
command("clock divide (D5 80)", [0xD5, 0x80])
command("multiplex 64 (A8 3F)", [0xA8, 0x3F])
command("display offset 0 (D3 00)", [0xD3, 0x00])
command("start line 0 (40)", [0x40])
command("charge pump on (8D 14)", [0x8D, 0x14])
command("COM pins (DA 12)", [0xDA, 0x12])
command(sprintf("contrast (81 %02X)", contrast), [0x81, contrast])
command("pre-charge (D9 F1)", [0xD9, 0xF1])
command("VCOMH (DB 40)", [0xDB, 0x40])
command("display on (AF)", [0xAF])

puts "2. All pixels on (A5): the whole panel should light now"
command("entire display on (A5)", [0xA5])
sleep 3
puts "3. Back to RAM content (A4), inverted (A7): mostly lit, random dots"
command("resume RAM (A4)", [0xA4])
command("inverse (A7)", [0xA7])
sleep 3
command("normal (A6)", [0xA6])
puts "Done, #{$failures} failed transfers"

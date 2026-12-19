# ssd1306_demo: SSD1306 OLED (128x64) on I2C1.
#
# Run from IRB:  ssd1306_demo
#
# Wiring: I2C1 on GPIO26 (SDA) and GPIO27 (SCL). Most SSD1306 modules
# answer at address 0x3C. Check with I2C#scan:
#
#   require "i2c"
#   I2C.new(unit: :RP2040_I2C1, sda_pin: 26, scl_pin: 27).scan
#
# The driver (picoruby-ssd1306) draws with the module's pins along the
# top edge. Set ROTATE_180 for a module mounted the other way up.
#
# A transfer that fails on a noisy bus is sent again. Not a single write,
# though: the panel advances its column pointer with every data byte it
# takes, so a page resent after a partial write would land shifted. A
# failed update is redone whole, from setting the address range on.
#
# The panel's charge pump draws current as soon as the display is on,
# and on a module without decoupling close by that disturbs the bus: the
# more pixels lit and the higher the contrast, the more transfers fail. A
# 10 uF and a 0.1 uF capacitor across VCC and GND at the module, and a
# short ground wire, fix that. Until then the demo runs at 100 kHz with a
# low contrast (CONTRAST) and retries more.
#
# Before the first transfer and after every failure the bus is freed
# by hand (clocks on SCL, then a STOP). After a failed transfer the module
# would take nothing more, even with SDA released, until it saw a STOP:
# without this, one failure made every later transfer fail as well.

require "ssd1306"
require "gpio"

WIDTH = 128
HEIGHT = 64
ADDRESS = 0x3C
ROTATE_180 = false
CONTRAST = 0x20      # 1..255; the driver sets 0xCF
FREQUENCY = 100_000
I2C_RETRIES = 5
SDA_PIN = 26
SCL_PIN = 27

def new_i2c
  I2C.new(unit: :RP2040_I2C1, sda_pin: SDA_PIN, scl_pin: SCL_PIN, frequency: FREQUENCY)
end

# Take the pins as GPIO, clock SCL until the module lets SDA go (at most
# nine times), send a STOP, then give the pins back to the I2C unit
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
  new_i2c   # The I2C object the display holds keeps working: same unit
end

$i2c_retries = 0

# Run the block again when the bus fails it, up to I2C_RETRIES times
def with_retry
  tries = 0
  while true
    begin
      return yield
    rescue IOError => e
      tries += 1
      raise e if tries > I2C_RETRIES
      $i2c_retries += 1
      free_bus
    end
  end
end

# Send the changed pages. A failed frame is dropped rather than retried
# in place (its pages are no longer marked as changed), and the next frame
# sends the whole screen instead.
$need_full_update = false

def show_changes(display)
  if $need_full_update
    display.update_display
    $need_full_update = false
  else
    display.update_display_optimized
  end
rescue IOError
  $i2c_retries += 1
  $need_full_update = true
  free_bus
end

i2c = free_bus
# The initialization sequence can be sent again as a whole
display = with_retry { SSD1306.new(i2c: i2c, address: ADDRESS, w: WIDTH, h: HEIGHT) }
with_retry { i2c.write(ADDRESS, 0x00, [0x81, CONTRAST]) }
if ROTATE_180
  # Segment remap off (column 0 -> SEG0), COM scan from COM0
  with_retry { i2c.write(ADDRESS, 0x00, [0xA0, 0xC0]) }
end

puts "Lines and rectangles"
with_retry { display.clear }
display.draw_line(0, 0, WIDTH - 1, HEIGHT - 1, 1)
display.draw_line(WIDTH - 1, 0, 0, HEIGHT - 1, 1)
display.draw_rect(10, 10, 30, 20, 1, false)
display.draw_rect(88, 34, 30, 20, 1, true)
with_retry { display.update_display }
sleep 2

puts "Text"
with_retry { display.clear }
display.draw_text(:terminus_8x16, 0, 0, "Harucom OS")
display.draw_text(:shinonome_go12, 0, 20, "はるこむ OS")
display.draw_text(:terminus_6x12, 0, 40, "SSD1306 on I2C1")
with_retry { display.update_display }
sleep 2

puts "Bouncing box (Ctrl-C to stop)"
with_retry { display.clear }
box_w = 12
box_h = 8
x = 10
y = 10
dx = 3
dy = 2
frames = 0
loop do
  x += dx
  y += dy
  if x <= 0 || x >= WIDTH - box_w
    dx = -dx
    x = x <= 0 ? 0 : WIDTH - box_w
  end
  if y <= 0 || y >= HEIGHT - box_h
    dy = -dy
    y = y <= 0 ? 0 : HEIGHT - box_h
  end
  display.draw_rect(x, y, box_w, box_h, 1, true)
  show_changes(display)
  display.erase(x, y, box_w, box_h)
  frames += 1
  if frames % 500 == 0
    puts "#{frames} frames, #{$i2c_retries} I2C retries"
  end
  sleep_ms 20
end

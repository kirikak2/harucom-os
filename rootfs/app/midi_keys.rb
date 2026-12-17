# midi_keys: show the keys held on USB-MIDI devices on a piano keyboard,
# send them MIDI clock, and play them from the board's buttons.
#
# Run from IRB:  midi_keys [hires] [noclock] [thru] [lowest note] [highest note]
#
#   midi_keys            # 88 keys (A0-C8), 320x240 scaled to the screen
#   midi_keys 48 84      # C3-C6
#   midi_keys hires      # 640x480
#   midi_keys noclock    # send no MIDI clock
#   midi_keys thru       # forward the devices to a computer on the board's
#                        # USB connector (USB-MIDI device)
#   midi_keys noclock thru   # a J-6 as clock master, its clock to the computer
#
# With `thru`, everything a device on the host port sends (notes, CC,
# MIDI clock, Start / Stop, SysEx) goes on to the computer, forwarded in C
# (MIDI.route). Leave the board's own clock out (`noclock`) when the device
# is the master, or it would follow the board instead.
#
# The second line names the devices, each with "in N/M": MIDI IN transfers
# completed since it connected / channel messages it sent here. A device
# whose N stays 0 delivers nothing (a Roland J-6 plugged in before the
# board started does that until it is plugged in again).
#
# Plug MIDI devices into the USB host port (through a self-powered hub for
# a bus-powered device). Every connected device is heard, and devices
# plugged in while it runs are picked up.
#
#   key colour     MIDI channel of the note
#   pale colour    note released but held by the sustain pedal (CC 64)
#   bars           velocity of the notes held
#
# All Notes Off / All Sound Off (CC 123 / 120) clear a channel.
#
# MIDI clock (24 per quarter note) goes to every device connected, from
# the start, stopped or playing, so a device set to follow it (a J-6 with
# its sync on USB / auto) takes the tempo. The clock runs in C from the
# host stack's interrupt, not in Ruby.
#
# The board's buttons (Board::Pad):
#   left pad   up / down     tempo +1 / -1 BPM (hold to repeat)
#              right         play (MIDI Start)
#              left          stop (MIDI Stop)
#   right pad  left, down, up, right
#                            note on while held, note off on release:
#                            BUTTON_NOTES on BUTTON_CHANNEL, to every device
#
# ESC or Ctrl-C quits: the clock stops (MIDI Stop) and the notes the
# buttons hold are released.
#
# Drawing is kept cheap in two ways. At 320x240 both the buffer drawn into
# and the one on screen are in SRAM; at 640x480 the drawing buffer is in
# PSRAM and every frame is copied from there. And only what changed is
# drawn again: the buffer keeps the previous frame, so a frame redraws the
# keys whose state changed, their bars and the text lines that changed.

require "midi"
require "usb_midi_host"
require "board/pad"
require "usb_midi_device"

G = DVI::Graphics

# `run app/midi_keys.rb` leaves the script's own path in ARGV
args = ARGV.reject { |a| a.end_with?(".rb") }
hires = args.include?("hires")
args.delete("hires")
SEND_CLOCK = !args.include?("noclock")
args.delete("noclock")
THRU = args.include?("thru")
args.delete("thru")

DVI.set_mode(DVI::GRAPHICS_MODE)
PREVIOUS_SIZE = [G.width, G.height]
if hires
  G.set_resolution(640, 480)
else
  G.set_resolution(320, 240)
end
W = G.width
H = G.height
SMALL = W < 640

low = (args[0] || "21").to_i
high = (args[1] || "108").to_i
low = 0 if low < 0
high = 127 if high > 127
low, high = high, low if low > high
# Start and end on white keys so the keyboard has square ends
BLACK_PITCH = [false, true, false, true, false, false, true, false, true, false, true, false]
low -= 1 while low > 0 && BLACK_PITCH[low % 12]
high += 1 while high < 127 && BLACK_PITCH[high % 12]
LOW = low
HIGH = high

NOTE_NAMES = %w[C C# D D# E F F# G G# A A# B]

def note_name(n)
  "#{NOTE_NAMES[n % 12]}#{n / 12 - 1}"
end

def black?(n)
  BLACK_PITCH[n % 12]
end

# RGB332: RRRGGGBB
BLACK = 0x00
WHITE = 0xFF
GRAY = 0x92
DARK = 0x49
KEY_BLACK = 0x24
TEXT = 0xFF
DIM_TEXT = 0xB6
CHANNEL_COLORS = [
  0xE0, 0xF0, 0xFC, 0x9C, 0x1C, 0x1E, 0x1F, 0x17,
  0x03, 0x63, 0xE3, 0xEE, 0xB0, 0x5D, 0xF9, 0x8E,
]
# Paler versions for notes held by the pedal
PALE_COLORS = CHANNEL_COLORS.map do |c|
  r = (c >> 5) & 7
  g = (c >> 2) & 7
  b = c & 3
  ((r + 7) / 2 << 5) | ((g + 7) / 2 << 2) | ((b + 3) / 2)
end

# --- Layout ---

FONT = SMALL ? G::FONT_8X8 : G::FONT_MPLUS_12
LINE = SMALL ? 10 : 16
whites = 0
n = LOW
while n <= HIGH
  whites += 1 unless black?(n)
  n += 1
end
WHITE_W = (W - 8) / whites
KB_W = WHITE_W * whites
KB_X = (W - KB_W) / 2
WHITE_H = SMALL ? 70 : 150
BLACK_W = WHITE_W * 3 / 5 < 3 ? 3 : WHITE_W * 3 / 5
BLACK_H = WHITE_H * 62 / 100
KB_Y = H - WHITE_H - LINE * 2 - 4
BAR_TOP = LINE * 2 + 6
BAR_BOTTOM = KB_Y - 4   # the bars stand on this line
STATUS_Y = H - LINE

# x and width of each key
KEY_X = Array.new(128, -1)
KEY_W = Array.new(128, 0)
wx = KB_X
n = LOW
while n <= HIGH
  if black?(n)
    KEY_X[n] = wx - BLACK_W / 2
    KEY_W[n] = BLACK_W
  else
    KEY_X[n] = wx
    KEY_W[n] = WHITE_W
    wx += WHITE_W
  end
  n += 1
end

# Each key's bar column: a black key's own width, a white key's width less
# what its black neighbours cover. The columns do not overlap, so one bar
# can be cleared and drawn again without touching the others.
BAR_X = Array.new(128, -1)
BAR_W = Array.new(128, 0)
n = LOW
while n <= HIGH
  if black?(n)
    BAR_X[n] = KEY_X[n]
    BAR_W[n] = BLACK_W
  else
    left = KEY_X[n]
    right = KEY_X[n] + WHITE_W
    left = KEY_X[n - 1] + BLACK_W if n - 1 >= LOW && black?(n - 1)
    right = KEY_X[n + 1] if n + 1 <= HIGH && black?(n + 1)
    BAR_X[n] = left
    BAR_W[n] = right - left
  end
  n += 1
end

# --- Buttons and transport ---

BUTTON_CHANNEL = 0                    # MIDI channel 1
BUTTON_VELOCITY = 100
# Right pad buttons, low note to high, and their notes
NOTE_BUTTONS = [Board::Pad::LEFT, Board::Pad::DOWN, Board::Pad::UP, Board::Pad::RIGHT]
BUTTON_NOTES = [60, 64, 67, 72]       # C4 E4 G4 C5
TEMPO_REPEAT_DELAY_MS = 400
TEMPO_REPEAT_MS = 60
COUNT_MASK = 0x3FFFFFFF               # MIDI::Clock._count wraps here

# --- State ---

$held = {}        # note => [channel, velocity], key down
$sustained = {}   # note => [channel, velocity], released under the pedal
$pedal = Array.new(16, false)
$last_event = ""
$clock_start = 0  # MIDI::Clock._count at the last Start
$beat = 0         # 1..4 while playing, 0 when stopped
$changed = {}     # notes to draw again
$text_changed = true

def touch(note)
  $changed[note] = true if note >= LOW && note <= HIGH
end

def note_on(ch, note, vel)
  $sustained.delete(note)
  $held[note] = [ch, vel]
  touch(note)
  $last_event = "#{note_name(note)} on ch#{ch + 1} v#{vel}"
  $text_changed = true
end

def note_off(ch, note)
  entry = $held.delete(note)
  $sustained[note] = entry if entry && $pedal[ch]
  touch(note)
  $last_event = "#{note_name(note)} off ch#{ch + 1}"
  $text_changed = true
end

# Drop the notes of channel `ch` from a note table
def drop_channel(table, ch)
  table.keys.each do |k|
    if table[k][0] == ch
      table.delete(k)
      touch(k)
    end
  end
end

def control_change(ch, cc, value)
  case cc
  when 64
    on = value >= 64
    $pedal[ch] = on
    drop_channel($sustained, ch) unless on
    $last_event = "pedal #{on ? "on" : "off"} ch#{ch + 1}"
    $text_changed = true
  when 120, 123
    drop_channel($held, ch)
    drop_channel($sustained, ch)
    $last_event = "all off ch#{ch + 1}"
    $text_changed = true
  end
end

$received = Hash.new(0)   # slot => channel messages heard

def handle(m)
  case m.type
  when :note_on
    if m.data2 == 0
      note_off(m.channel, m.data1)
    else
      note_on(m.channel, m.data1, m.data2)
    end
  when :note_off
    note_off(m.channel, m.data1)
  when :control_change
    control_change(m.channel, m.data1, m.data2)
  end
  nil
end

# --- Drawing ---

# Colour and velocity of a key: [colour, velocity], or nil when up
def key_state(note)
  if (h = $held[note])
    [CHANNEL_COLORS[h[0]], h[1]]
  elsif (s = $sustained[note])
    [PALE_COLORS[s[0]], s[1]]
  end
end

def draw_black_key(n)
  return unless n >= LOW && n <= HIGH && black?(n)
  st = key_state(n)
  G.fill_rect(KEY_X[n], KB_Y, BLACK_W, BLACK_H, st ? st[0] : KEY_BLACK)
  G.draw_rect(KEY_X[n], KB_Y, BLACK_W, BLACK_H, BLACK)
end

# A white key covers the edges of its black neighbours: draw them again
def draw_key(n)
  if black?(n)
    draw_black_key(n)
  else
    st = key_state(n)
    G.fill_rect(KEY_X[n], KB_Y, WHITE_W, WHITE_H, st ? st[0] : WHITE)
    G.draw_rect(KEY_X[n], KB_Y, WHITE_W, WHITE_H, GRAY)
    draw_black_key(n - 1)
    draw_black_key(n + 1)
  end
end

def draw_bar(n)
  G.fill_rect(BAR_X[n], BAR_TOP, BAR_W[n], BAR_BOTTOM - BAR_TOP, BLACK)
  st = key_state(n)
  return unless st
  h = (BAR_BOTTOM - BAR_TOP) * st[1] / 127
  h = 1 if h < 1
  G.fill_rect(BAR_X[n], BAR_BOTTOM - h, BAR_W[n], h, st[0])
end

def draw_text_line(y, left, right = nil)
  G.fill_rect(0, y, W, LINE, BLACK)
  G.draw_text(2, y + 1, left, TEXT, FONT)
  if right && !right.empty?
    G.draw_text(W - G.text_width(right, FONT) - 2, y + 1, right, DIM_TEXT, FONT)
  end
end

def transport_text
  bpm = MIDI::Clock.bpm.round
  if MIDI::Clock.running?
    "#{bpm} BPM  > #{"*" * $beat}#{"." * (4 - $beat)}"
  else
    "#{bpm} BPM  stop"
  end
end

def draw_texts(devices)
  draw_text_line(0, "MIDI keys #{note_name(LOW)}-#{note_name(HIGH)}", $last_event)
  draw_text_line(LINE, devices.empty? ? "(no USB-MIDI device)" : devices.join(", "))
  held = $held.keys.sort.map { |k| note_name(k) }.join(" ")
  held = "-" if held.empty?
  held += " pedal" if $pedal.include?(true)
  held = held[0, W / 8 - 22] + ".." if held.size > W / 8 - 20
  draw_text_line(STATUS_Y, held, transport_text)
end

# Everything, once at the start
def draw_all(devices)
  G.fill_rect(0, 0, W, H, BLACK)
  G.draw_line(KB_X, BAR_BOTTOM, KB_X + KB_W - 1, BAR_BOTTOM, DARK)
  n = LOW
  while n <= HIGH
    draw_key(n) unless black?(n)   # each white key draws its black neighbours
    draw_bar(n)
    n += 1
  end
  n = LOW
  while n <= HIGH
    if n % 12 == 0
      G.draw_text(KEY_X[n] + 1, KB_Y + WHITE_H + 2, note_name(n), DIM_TEXT, FONT)
    end
    n += 1
  end
  draw_texts(devices)
end

# What changed since the last frame. True if anything was drawn.
def draw_changes(devices)
  return false if $changed.empty? && !$text_changed
  $changed.each_key do |n|
    draw_key(n)
    draw_bar(n)
  end
  $changed.clear
  if $text_changed
    $text_changed = false
    draw_texts(devices)
  end
  true
end

# --- Devices ---

$pc = THRU ? USB_MIDI_DEVICE.instance : nil
listening = {}   # slot => device
$outputs = {}    # slot => MIDI::Device, for the buttons' notes
names = []

def button_note(index, on)
  note = BUTTON_NOTES[index]
  $outputs.each_value do |out|
    if on
      out.note_on(note, BUTTON_VELOCITY, channel: BUTTON_CHANNEL)
    else
      out.note_off(note, channel: BUTTON_CHANNEL)
    end
  end
  # Shown like a note from a device
  if on
    note_on(BUTTON_CHANNEL, note, BUTTON_VELOCITY)
  else
    note_off(BUTTON_CHANNEL, note)
  end
end

def set_tempo(bpm)
  MIDI::Clock.bpm = bpm
  $text_changed = true
end

def play
  MIDI::Clock.start
  $clock_start = MIDI::Clock._count
  $beat = 1
  $last_event = "start"
  $text_changed = true
end

def stop
  MIDI::Clock.stop
  $beat = 0
  $last_event = "stop"
  $text_changed = true
end

left_pad = Board::Pad.new(Board::PAD0_PIN)
right_pad = Board::Pad.new(Board::PAD1_PIN)
left_was = 0
right_was = 0
tempo_held_since = nil
tempo_repeated_at = 0

def device_name(dev)
  info = dev.device_info || {}
  name = info[:product].to_s
  name.empty? ? "slot #{dev.slot}" : name
end

begin
  draw_all(names)
  G.commit
  last_scan = nil
  loop do
    now = Machine.board_millis
    if last_scan.nil? || now - last_scan >= 300
      last_scan = now
      USB_MIDI_HOST.devices.each do |dev|
        next if listening[dev.slot]
        MIDI.off(dev)                     # listeners left by a stopped script
        slot = dev.slot
        MIDI.on(dev) { |m| $received[slot] += 1; handle(m) }
        MIDI.route(MIDI::Clock, dev, channel: :clock) if SEND_CLOCK
        MIDI.route(dev, $pc) if $pc   # everything, clock included
        listening[dev.slot] = dev
        $outputs[dev.slot] = MIDI::Device.new(dev)
        $text_changed = true
      end
      listening.keys.each do |slot|
        dev = listening[slot]
        next if dev.connected?
        MIDI.off(dev)
        MIDI.unroute(MIDI::Clock, dev)
        MIDI.unroute(dev, $pc) if $pc
        listening.delete(slot)
        $outputs.delete(slot)
        $text_changed = true
      end
      shown = listening.values.map do |d|
        st = d._stats(d.slot)
        "#{device_name(d)} in #{st ? st[0] : "?"}/#{$received[d.slot]}"
      end
      shown << ($pc.connected? ? "> PC" : "> PC (not connected)") if $pc
      if shown != names
        names = shown
        $text_changed = true
      end
    end

    while (key = $keyboard.read_char)
      return if key == Keyboard::CTRL_C || key == Keyboard::ESCAPE
    end

    # Buttons: act on presses (and releases for the notes)
    left = left_pad.read.state
    right = right_pad.read.state
    pressed = left & ~left_was
    play if (pressed & (1 << Board::Pad::RIGHT)) != 0
    stop if (pressed & (1 << Board::Pad::LEFT)) != 0
    tempo_step = 0
    tempo_step += 1 if left_pad.up?
    tempo_step -= 1 if left_pad.down?
    if tempo_step == 0
      tempo_held_since = nil
    elsif tempo_held_since.nil?
      set_tempo(MIDI::Clock.bpm.round + tempo_step)
      tempo_held_since = now
      tempo_repeated_at = now
    elsif now - tempo_held_since >= TEMPO_REPEAT_DELAY_MS &&
          now - tempo_repeated_at >= TEMPO_REPEAT_MS
      set_tempo(MIDI::Clock.bpm.round + tempo_step)
      tempo_repeated_at = now
    end
    left_was = left
    NOTE_BUTTONS.each_with_index do |b, i|
      bit = 1 << b
      if (right & bit) != 0 && (right_was & bit) == 0
        button_note(i, true)
      elsif (right & bit) == 0 && (right_was & bit) != 0
        button_note(i, false)
      end
    end
    right_was = right

    # The beat shown while playing
    if MIDI::Clock.running?
      beat = ((MIDI::Clock._count - $clock_start) & COUNT_MASK) / 24 % 4 + 1
      if beat != $beat
        $beat = beat
        $text_changed = true
      end
    end

    if draw_changes(names)
      G.commit
    else
      MIDI.sleep_ms 5   # listeners run here
    end
    MIDI.run_filters    # and here, after drawing a frame
  end
ensure
  # Release what the buttons hold, stop the clock and take its routes away
  NOTE_BUTTONS.each_with_index { |b, i| button_note(i, false) if (right_was & (1 << b)) != 0 }
  MIDI::Clock.stop if MIDI::Clock.running?
  MIDI.unroute(MIDI::Clock)
  listening.each_value do |dev|
    MIDI.off(dev)
    MIDI.unroute(dev, $pc) if $pc
  end
  G.set_resolution(PREVIOUS_SIZE[0], PREVIOUS_SIZE[1])
  DVI.set_mode(DVI::TEXT_MODE)
end

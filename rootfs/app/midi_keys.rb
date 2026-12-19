# midi_keys: show the keys held on MIDI devices on a piano keyboard, route
# the devices to one another from the board's buttons, and send them MIDI
# clock.
#
# Run from IRB:  midi_keys [hires] [noclock] [thru] [nosam] [lowest note] [highest note]
#
#   midi_keys            # 88 keys (A0-C8), 320x240 scaled to the screen
#   midi_keys 48 84      # C3-C6
#   midi_keys hires      # 640x480
#   midi_keys noclock    # no MIDI clock to the USB-MIDI devices at first
#   midi_keys thru       # every USB-MIDI device to the computer at first
#   midi_keys nosam      # leave the Grove port alone (no SAM2695)
#
# The devices: the USB-MIDI devices on the host port (through a
# self-powered hub for a bus-powered device), a computer on the board's
# USB connector (the board is a USB-MIDI device to it, "PC"), and a
# SAM2695 unit on the Grove port (UART1, GPIO20 TX / GPIO21 RX). Notes from
# all of them are shown; devices plugged in while it runs are picked up.
#
# Routes, above the keyboard: a row for each source (the board's clock,
# then the devices), a column for each destination. A filled box is a
# route: what the source sends (notes, CC, clock, SysEx) goes on to the
# destination, forwarded in C (MIDI.route). The Clock row sends only the
# clock (24 per quarter note, Start / Stop).
#
#   left pad (or the arrow keys)         move
#   right pad right (or Enter, Space)    route on / off
#
# Below the routes is the tempo: move down onto it and left / right
# change the BPM of the board's clock (hold to repeat).
#
# Routes live in C and stay when midi_keys quits (the clock's go), and
# the table shows the routes there, including ones an earlier script left.
# Leave the board's clock out of a device that is itself the master.
#
# The second line names the USB-MIDI devices, each with "in N/M": MIDI IN
# transfers completed since it connected / channel messages it sent here.
# A device whose N stays 0 delivers nothing (a Roland J-6 can do that
# until it is restarted).
#
#   key colour     MIDI channel of the note; the strong part rises from the
#                  bottom of the key with the velocity
#   pale key       note released but held by the sustain pedal (CC 64)
#
# All Notes Off / All Sound Off (CC 123 / 120) clear a channel.
#
# The board's buttons (Board::Pad):
#   left pad   up, down, left, right   move in the routes (hold to repeat);
#                                      on the tempo, left / right: BPM -1 / +1
#   right pad  right                   route on / off
#              up                      play (MIDI Start)
#              down                    stop (MIDI Stop)
#
# ESC or Ctrl-C quits: the clock stops (MIDI Stop).
#
# Drawing is kept cheap in two ways. At 320x240 both the buffer drawn into
# and the one on screen are in SRAM; at 640x480 the drawing buffer is in
# PSRAM and every frame is copied from there. And only what changed is
# drawn again: the buffer keeps the previous frame, so a frame redraws the
# keys whose state changed, the text lines and the routes when they did.

require "midi"
require "usb_midi_host"
require "board/pad"
require "usb_midi_device"
require "sam2695"

G = DVI::Graphics

# `run app/midi_keys.rb` leaves the script's own path in ARGV
args = ARGV.reject { |a| a.end_with?(".rb") }
hires = args.include?("hires")
args.delete("hires")
SEND_CLOCK = !args.include?("noclock")
args.delete("noclock")
THRU = args.include?("thru")
args.delete("thru")
USE_SAM = !args.include?("nosam")
args.delete("nosam")
SAM_TX_PIN = 20   # Grove J5: UART1
SAM_RX_PIN = 21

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
STATUS_Y = H - LINE

# The routes, between the two text lines at the top and the keyboard
PANEL_TOP = LINE * 2 + 4
PANEL_BOTTOM = KB_Y - 4
ROW_H = LINE + 2
LABEL_W = SMALL ? 64 : 110
GRID_TOP = PANEL_TOP + ROW_H * 2   # under the title and the column names
GRID_ROWS = (PANEL_BOTTOM - GRID_TOP) / ROW_H
BOX = ROW_H - 4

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

# --- Buttons and transport ---

# Left pad: a direction and the cursor move it makes
MOVES = [
  [Board::Pad::UP, -1, 0], [Board::Pad::DOWN, 1, 0],
  [Board::Pad::LEFT, 0, -1], [Board::Pad::RIGHT, 0, 1],
]
REPEAT_DELAY_MS = 400
REPEAT_MS = 120
BPM_REPEAT_MS = 50
MIN_BPM = 20
MAX_BPM = 300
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

# A key's state: [channel, velocity, held], or nil when up. A note
# released under the pedal is not held.
def key_state(note)
  if (h = $held[note])
    [h[0], h[1], true]
  elsif (s = $sustained[note])
    [s[0], s[1], false]
  end
end

# Fill a key: its own colour when up; pale in the channel's colour when
# down, with the strong colour rising from the bottom by the velocity (a
# note held by the pedal stays pale). Everything stays inside the key.
def fill_key(n, x, y, w, h, up_colour)
  st = key_state(n)
  unless st
    G.fill_rect(x, y, w, h, up_colour)
    return
  end
  G.fill_rect(x, y, w, h, PALE_COLORS[st[0]])
  return unless st[2]
  vh = h * st[1] / 127
  vh = 2 if vh < 2
  G.fill_rect(x, y + h - vh, w, vh, CHANNEL_COLORS[st[0]])
end

def draw_black_key(n)
  return unless n >= LOW && n <= HIGH && black?(n)
  fill_key(n, KEY_X[n], KB_Y, BLACK_W, BLACK_H, KEY_BLACK)
  G.draw_rect(KEY_X[n], KB_Y, BLACK_W, BLACK_H, BLACK)
end

# A white key covers the edges of its black neighbours: draw them again
def draw_key(n)
  if black?(n)
    draw_black_key(n)
  else
    fill_key(n, KEY_X[n], KB_Y, WHITE_W, WHITE_H, WHITE)
    G.draw_rect(KEY_X[n], KB_Y, WHITE_W, WHITE_H, GRAY)
    draw_black_key(n - 1)
    draw_black_key(n + 1)
  end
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
  n = LOW
  while n <= HIGH
    draw_key(n) unless black?(n)   # each white key draws its black neighbours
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
  draw_routes
end

# What changed since the last frame. True if anything was drawn.
def draw_changes(devices)
  return false if $changed.empty? && !$text_changed && !$routes_changed
  $changed.each_key { |n| draw_key(n) }
  $changed.clear
  if $text_changed
    $text_changed = false
    draw_texts(devices)
  end
  if $routes_changed
    $routes_changed = false
    draw_routes
  end
  true
end

# --- Routes ---

# An end of a route: a source (row), a destination (column) or both
class Endpoint
  attr_reader :key, :name, :short, :obj

  def initialize(key, name, obj, short = nil)
    @key = key
    @name = name
    @obj = obj
    @short = short || name   # for the narrow columns
  end

  def bit
    MIDI.route_bit(@obj)
  end

  def connected?
    @obj.equal?(MIDI::Clock) || @obj.connected?
  end
end

$sources = []      # Endpoints, rows
$dests = []        # Endpoints, columns
$cur_row = 0
$cur_col = 0
$row_off = 0       # first row shown
$routes_changed = true
$route_state = nil # what the table last showed, to see a change

# `s` cut to fit `width` pixels
def fit(s, width)
  s = s[0, s.size - 1] while s.size > 1 && G.text_width(s, FONT) > width
  s
end

def routed?(src, dst)
  (MIDI._route_targets_of(src.bit) & dst.bit) != 0
end

# What the table shows, to tell when to draw it again
def route_state
  state = []
  $sources.each do |src|
    state << src.key << src.connected? << MIDI._route_targets_of(src.bit)
  end
  $dests.each { |d| state << d.key << d.connected? }
  state << $cur_row << $cur_col << MIDI::Clock.bpm.round
  state
end

def col_w
  w = (W - LABEL_W - 4) / ($dests.empty? ? 1 : $dests.size)
  max = SMALL ? 48 : 96
  w > max ? max : w
end

def draw_routes
  G.fill_rect(0, PANEL_TOP, W, PANEL_BOTTOM - PANEL_TOP, BLACK)
  G.draw_text(2, PANEL_TOP + 1, "Routes", TEXT, FONT)
  help = SMALL ? "L: move  R>: on/off" : "left pad: move   right pad right: on / off"
  G.draw_text(W - G.text_width(help, FONT) - 2, PANEL_TOP + 1, help, DIM_TEXT, FONT)
  cw = col_w
  y = PANEL_TOP + ROW_H
  G.draw_text(2, y + 1, "from > to", DIM_TEXT, FONT)
  $dests.each_with_index do |d, c|
    x = LABEL_W + c * cw
    G.draw_text(x + 1, y + 1, fit(d.short, cw - 3), d.connected? ? TEXT : DIM_TEXT, FONT)
  end
  GRID_ROWS.times do |i|
    r = $row_off + i
    y = GRID_TOP + i * ROW_H
    if r == $sources.size
      draw_tempo_row(y)
      break
    end
    src = $sources[r]
    break unless src
    G.fill_rect(0, y, LABEL_W - 2, ROW_H, DARK) if r == $cur_row
    G.draw_text(2, y + 1, fit(src.name, LABEL_W - 6), src.connected? ? TEXT : DIM_TEXT, FONT)
    targets = MIDI._route_targets_of(src.bit)
    $dests.each_with_index do |d, c|
      x = LABEL_W + c * cw
      bx = x + (cw - BOX) / 2
      by = y + (ROW_H - BOX) / 2
      if r == $cur_row && c == $cur_col
        G.fill_rect(x + 1, y, cw - 2, ROW_H, DARK)
      end
      if d.bit == src.bit
        G.draw_line(bx + 2, by + BOX / 2, bx + BOX - 3, by + BOX / 2, GRAY)
      elsif (targets & d.bit) != 0
        G.fill_rect(bx, by, BOX, BOX, src.key == :clock ? 0xFC : 0x1C)
      else
        G.draw_rect(bx, by, BOX, BOX, GRAY)
      end
    end
  end
  if row_count > GRID_ROWS
    more = "#{$row_off + 1}-#{$row_off + GRID_ROWS}/#{row_count}"
    G.draw_text(W - G.text_width(more, FONT) - 2, PANEL_TOP + ROW_H + 1, more, DIM_TEXT, FONT)
  end
end

# The tempo row, under the sources: selected, it is highlighted and
# left / right change the BPM
def draw_tempo_row(y)
  selected = tempo_row?
  G.fill_rect(0, y, W, ROW_H, selected ? DARK : BLACK)
  G.draw_text(2, y + 1, "Tempo", selected ? TEXT : DIM_TEXT, FONT)
  bpm = "#{MIDI::Clock.bpm.round} BPM"
  text = selected ? "< #{bpm} >" : bpm
  G.draw_text(LABEL_W + 2, y + 1, text, selected ? 0xFC : TEXT, FONT)
end

# The rows: the sources, then the tempo
def row_count
  $sources.size + 1
end

def tempo_row?
  $cur_row == $sources.size
end

def change_bpm(step)
  bpm = MIDI::Clock.bpm.round + step
  bpm = MIN_BPM if bpm < MIN_BPM
  bpm = MAX_BPM if bpm > MAX_BPM
  MIDI::Clock.bpm = bpm
  $text_changed = true    # the status line shows it too
  $routes_changed = true
end

def move_cursor(dr, dc)
  if tempo_row? && dr == 0
    change_bpm(dc)
    return
  end
  $cur_row += dr
  $cur_col += dc
  clamp_cursor
  $routes_changed = true
end

def clamp_cursor
  $cur_row = row_count - 1 if $cur_row >= row_count
  $cur_row = 0 if $cur_row < 0
  $cur_col = $dests.size - 1 if $cur_col >= $dests.size
  $cur_col = 0 if $cur_col < 0
  $row_off = $cur_row if $cur_row < $row_off
  $row_off = $cur_row - GRID_ROWS + 1 if $cur_row >= $row_off + GRID_ROWS
end

def toggle_route
  src = $sources[$cur_row]
  dst = $dests[$cur_col]
  return unless src && dst && src.bit != dst.bit
  if routed?(src, dst)
    MIDI.unroute(src.obj, dst.obj)
    $last_event = "#{src.name} > #{dst.name} off"
  elsif MIDI.route(src.obj, dst.obj, channel: src.key == :clock ? :clock : nil)
    $last_event = "#{src.name} > #{dst.name} on"
  else
    $last_event = "route table full"
  end
  $text_changed = true
  $routes_changed = true
end

# --- Devices ---

$pc = USB_MIDI_DEVICE.instance
$sam = nil
if USE_SAM
  sam = SAM2695.new(SAM_TX_PIN, SAM_RX_PIN)
  $sam = sam if sam.connected? && sam.transport_id != 0
end
listening = {}   # slot => device
names = []

# Listen to the PC and the SAM2695 too: their notes are shown
MIDI.off($pc)
MIDI.on($pc) { |m| handle(m) }
if $sam
  MIDI.off($sam)
  MIDI.on($sam) { |m| handle(m) }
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
move_held = nil      # [direction, since, last repeat] while one is held

def device_name(dev)
  info = dev.device_info || {}
  name = info[:product].to_s
  name.empty? ? "slot #{dev.slot}" : name
end

# The rows and columns, from what is there now
def update_endpoints(listening)
  clock = Endpoint.new(:clock, "Clock", MIDI::Clock)
  devices = []
  devices << Endpoint.new(:sam, "SAM2695", $sam, "SAM") if $sam
  devices << Endpoint.new(:pc, "PC", $pc)
  listening.keys.sort.each do |slot|
    dev = listening[slot]
    devices << Endpoint.new(slot, device_name(dev), dev)
  end
  $sources = [clock] + devices
  $dests = devices
  clamp_cursor
  state = route_state
  if state != $route_state
    $route_state = state
    $routes_changed = true
  end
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
        if SEND_CLOCK && (MIDI._route_targets_of(MIDI::Clock.transport_id) & dev.transport_id) == 0
          MIDI.route(MIDI::Clock, dev, channel: :clock)
        end
        MIDI.route(dev, $pc) if THRU   # everything, clock included
        listening[dev.slot] = dev
        $text_changed = true
      end
      listening.keys.each do |slot|
        dev = listening[slot]
        next if dev.connected?
        # Its routes go with it: the slot may come back as another device
        MIDI.off(dev)
        MIDI.unroute(dev)
        $sources.each { |src| MIDI.unroute(src.obj, dev) unless src.bit == dev.transport_id }
        listening.delete(slot)
        $text_changed = true
      end
      shown = listening.values.map do |d|
        st = d._stats(d.slot)
        "#{device_name(d)} in #{st ? st[0] : "?"}/#{$received[d.slot]}"
      end
      update_endpoints(listening)
      if shown != names
        names = shown
        $text_changed = true
      end
    end

    while (key = $keyboard.read_char)
      return if key == Keyboard::CTRL_C || key == Keyboard::ESCAPE
      if key == Keyboard::UP
        move_cursor(-1, 0)
      elsif key == Keyboard::DOWN
        move_cursor(1, 0)
      elsif key == Keyboard::LEFT
        move_cursor(0, -1)
      elsif key == Keyboard::RIGHT
        move_cursor(0, 1)
      elsif key == Keyboard::ENTER || key.char == " "
        toggle_route
      end
    end

    # Buttons: act on presses (and releases for the notes)
    # Buttons. Left pad: move, repeating while held (one direction at a
    # time: the first one pressed). Right pad: act on presses.
    left = left_pad.read.state
    right = right_pad.read.state
    if move_held && (left & (1 << move_held[0][0])) == 0
      move_held = nil
    end
    if move_held.nil?
      m = MOVES.find { |mv| (left & ~left_was & (1 << mv[0])) != 0 }
      if m
        move_cursor(m[1], m[2])
        move_held = [m, now, now]
      end
    elsif now - move_held[1] >= REPEAT_DELAY_MS &&
          now - move_held[2] >= (tempo_row? && move_held[0][1] == 0 ? BPM_REPEAT_MS : REPEAT_MS)
      move_cursor(move_held[0][1], move_held[0][2])
      move_held[2] = now
    end
    left_was = left
    pressed = right & ~right_was
    toggle_route if (pressed & (1 << Board::Pad::RIGHT)) != 0
    play if (pressed & (1 << Board::Pad::UP)) != 0
    stop if (pressed & (1 << Board::Pad::DOWN)) != 0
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
  # Stop the clock and take its routes away
  MIDI::Clock.stop if MIDI::Clock.running?
  MIDI.unroute(MIDI::Clock)
  # Routes between the devices stay; the listeners go
  listening.each_value { |dev| MIDI.off(dev) }
  MIDI.off($pc)
  MIDI.off($sam) if $sam
  G.set_resolution(PREVIOUS_SIZE[0], PREVIOUS_SIZE[1])
  DVI.set_mode(DVI::TEXT_MODE)
end

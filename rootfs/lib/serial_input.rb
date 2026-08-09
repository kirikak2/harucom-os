# SerialInput: USB CDC serial console input
#
# Translates bytes arriving on the CDC serial port into Keyboard::Key
# objects and pushes them into the keyboard queue, so the IRB session on
# the DVI console can be driven from a terminal as well. Typed characters
# are echoed back to the serial port; everything the console prints is
# already mirrored to it by the I/O HAL.
#
# A bare STX (0x02, Ctrl-B) starts a PicoModem session for file transfer.

require "picomodem"

class SerialInput
  # Bytes read from the CDC ring buffer per poll
  READ_CHUNK = 64

  # A lone Escape is indistinguishable from the start of an escape
  # sequence until either the next byte arrives or this many milliseconds
  # pass without one.
  ESCAPE_TIMEOUT_MS = 30

  # Final byte of a CSI sequence -> key name
  CSI_KEYS = {
    "A" => :up,
    "B" => :down,
    "C" => :right,
    "D" => :left,
    "H" => :home,
    "F" => :end,
  }

  # Parameter of a CSI "~" sequence -> key name
  CSI_TILDE_KEYS = {
    1 => :home,
    2 => :insert,
    3 => :delete,
    4 => :end,
    5 => :pageup,
    6 => :pagedown,
    7 => :home,
    8 => :end,
  }

  def initialize(keyboard:)
    @keyboard = keyboard
    @state = :normal
    @csi = ""
    @escape_ms = 0
    @utf8 = ""
    @utf8_remaining = 0
    @char_keys = {}
  end

  # Read and dispatch whatever the host has sent. Returns true if any byte
  # was processed.
  def poll
    data = USB::Device.read_nonblock(READ_CHUNK)
    unless data
      flush_pending_escape
      return false
    end

    i = 0
    while i < data.bytesize
      handle_byte(data.getbyte(i))
      i += 1
    end
    true
  end

  # Send text to the serial console. Used for the local echo of typed
  # characters, and by LineEditor for prompts, which are drawn into text
  # VRAM and so never reach the console mirror.
  def write(str)
    USB::Device.write(str)
  end

  private

  def handle_byte(byte)
    case @state
    when :escape
      return handle_escape(byte)
    when :csi
      return handle_csi(byte)
    when :utf8
      return handle_utf8(byte)
    end

    case byte
    when 0x02 # Ctrl-B (STX): the host wants a PicoModem session
      run_picomodem
    when 0x1B
      @state = :escape
      @escape_ms = Machine.board_millis
    when 0x0D, 0x0A
      emit(Keyboard::ENTER)
      echo("\r\n")
    when 0x09
      emit(Keyboard::TAB)
      echo("\t")
    when 0x08, 0x7F
      emit(Keyboard::BSPACE)
      echo("\b \b")
    when 0x00..0x1F
      # Remaining control codes are Ctrl-letter combinations
      emit(Keyboard.key((0x60 + byte).chr.to_sym, ctrl: true))
    when 0x20..0x7E
      char = byte.chr
      emit(printable_key(char))
      echo(char)
    else
      start_utf8(byte)
    end
  end

  # Escape sequence introducer: "[" (CSI) and "O" (SS3, sent by some
  # terminals for cursor keys) both carry a key; anything else means the
  # Escape stood on its own.
  def handle_escape(byte)
    if byte == 0x5B || byte == 0x4F
      @state = :csi
      @csi = ""
    else
      @state = :normal
      emit(Keyboard::ESCAPE)
      handle_byte(byte)
    end
  end

  def handle_csi(byte)
    if byte >= 0x30 && byte <= 0x3F
      @csi += byte.chr
      return
    end

    @state = :normal
    final = byte.chr
    name = if final == "~"
      CSI_TILDE_KEYS[@csi.to_i]
    else
      CSI_KEYS[final]
    end
    emit(Keyboard.key(name)) if name
  end

  def flush_pending_escape
    return unless @state == :escape
    return if Machine.board_millis - @escape_ms < ESCAPE_TIMEOUT_MS
    @state = :normal
    emit(Keyboard::ESCAPE)
  end

  # Multi-byte UTF-8 (e.g. text pasted into the terminal) is reassembled
  # before it becomes a key, because Editor::Buffer takes whole characters.
  def start_utf8(byte)
    length = if byte >= 0xF0
      4
    elsif byte >= 0xE0
      3
    elsif byte >= 0xC0
      2
    else
      0 # stray continuation byte, drop it
    end
    return if length == 0

    @utf8 = byte.chr
    @utf8_remaining = length - 1
    @state = :utf8
  end

  def handle_utf8(byte)
    @utf8 += byte.chr
    @utf8_remaining -= 1
    return if @utf8_remaining > 0

    @state = :normal
    char = @utf8
    @utf8 = ""
    emit(printable_key(char))
    echo(char)
  end

  def emit(key)
    @keyboard.push_key(key) if key
  end

  def echo(str)
    write(str)
  end

  # Keys for printable characters are cached so repeated typing does not
  # allocate. Letters carry the layout-independent lowercase name and the
  # shift flag, matching what the USB keyboard produces.
  def printable_key(char)
    key = @char_keys[char]
    return key if key
    @char_keys[char] = build_printable_key(char)
  end

  def build_printable_key(char)
    byte = char.getbyte(0)
    if byte >= 0x41 && byte <= 0x5A
      Keyboard::Key.new((byte + 0x20).chr.to_sym, char, shift: true)
    else
      Keyboard::Key.new(char.to_sym, char)
    end
  end

  # Hand the serial port over to PicoModem until the transfer ends. The ACK
  # tells the host to start capturing binary; the protocol frames that
  # follow carry their own STX. Console output is unmirrored for the
  # duration so text printed by the session on the DVI console (or by an
  # app running there) cannot corrupt a frame.
  def run_picomodem
    reset_state
    USB::Device.console_mirror = false
    begin
      USB::Device.write("\x06")
      PicoModem.session(USB::Device, USB::Device)
    ensure
      USB::Device.console_mirror = true
      reset_state
    end
  end

  def reset_state
    @state = :normal
    @csi = ""
    @utf8 = ""
    @utf8_remaining = 0
  end
end

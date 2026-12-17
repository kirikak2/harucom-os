# Serial Console

USB CDC-ACM serial console on the Harucom Board's native USB connector.
The board appears to a host computer as a serial port that carries the
same IRB session as the DVI console, and that speaks the [R2P2][r2p2]
PicoModem protocol (RBTP) for file transfer.

[r2p2]: https://github.com/picoruby/R2P2

The native USB PHY (RHPORT 0) runs [TinyUSB][tinyusb]'s device stack while
USB keyboard input keeps using [Pico-PIO-USB][pio-usb] on RHPORT 1, so the
host and device roles coexist (see [usb-host-keyboard.md](usb-host-keyboard.md)).

[tinyusb]: https://docs.tinyusb.org/
[pio-usb]: https://github.com/sekigon-gonnoc/Pico-PIO-USB

## Ruby API

Module: `USB::Device` (provided by the picoruby-usb-device mrbgem)

- [USB::Device.task](#usbdevicetask)
- [USB::Device.connected?](#usbdeviceconnected---bool)
- [USB::Device.read_nonblock](#usbdeviceread_nonblockmaxlen---string--nil)
- [USB::Device.write](#usbdevicewritestring---integer)
- [USB::Device.console_mirror=](#usbdeviceconsole_mirror-bool)

`USB::Device` is the transport: it processes the device stack, hands over
received bytes, and sends bytes back. It responds to `read_nonblock` and
`write`, so it can be passed to `PicoModem.session` in place of an IO.

```ruby
Task.new(name: "serial") do
  loop do
    USB::Device.task
    if data = USB::Device.read_nonblock(64)
      USB::Device.write(data) # echo
    end
    Task.pass
  end
end
```

### USB::Device.task

Have the device stack run now (TinyUSB's `tud_task()` runs in the USB host
stack's interrupt handler, see below) and report the MIDI interface's host
connecting or going away. Called from the `serial` background task in
[system.rb](../rootfs/system.rb).

### USB::Device.connected? -> bool

True once a host has enumerated the device. Output is discarded while it
is false.

### USB::Device.read_nonblock(maxlen) -> String | nil

Return up to `maxlen` received bytes, or `nil` when nothing has arrived.
Also processes the device stack, so a caller that loops on reads without
returning to the polling task keeps receiving.

### USB::Device.write(string) -> Integer

Send bytes to the host. Returns the number accepted, which is less than
the string length when the host is not reading.

### USB::Device.console_mirror = bool

Enable or disable copying of console output to the serial port. The mirror
is on by default; [SerialInput](../rootfs/lib/serial_input.rb) turns it off
around a PicoModem session so console text cannot land inside a frame.

### SerialInput

Class: `SerialInput` ([rootfs/lib/serial_input.rb](../rootfs/lib/serial_input.rb))

`SerialInput#poll` reads what the host sent and turns it into
`Keyboard::Key` objects, which it pushes into the keyboard queue with
`Keyboard#push_key`. From there input is indistinguishable from the USB
keyboard, so the IRB session, the line editor and applications all accept
it. Typed characters are echoed back to the serial port with
`SerialInput#write`, which `LineEditor` also uses for prompts.

## C API

Defined in [usb_device.h](../mrbgems/picoruby-usb-device/include/usb_device.h).

### usb_device_init

```c
void usb_device_init(void);
```

Initialize the ring buffer and the TinyUSB device stack on RHPORT 0.
Called from `harucom_main()` in [main.c](../src/main.c) after
`usb_host_init()`.

### usb_device_task

```c
void usb_device_task(void);
```

The task-context half of the device stack: raises the USB host stack's
interrupt handler, which runs `tud_task()` and drains the CDC receive FIFO
into the ring buffer (`usb_device_irq_task()`, every millisecond and on
USB host events). The device is served whatever the VM is doing, which
keeps MIDI forwarded to the computer on time
([usb-midi-host.md](usb-midi-host.md#the-host-stack-interrupt)). Reading
and writing from task context take `usb_host_lock()` around TinyUSB and
the ring buffer.

### usb_device_read

```c
int usb_device_read(uint8_t *buf, int maxlen);
```

Copy up to `maxlen` received bytes into `buf` and return the count.
Processes the device stack first.

### usb_device_write

```c
int usb_device_write(const void *buf, int len);
```

Send `len` bytes, pumping the stack for up to 5 ms while the transmit FIFO
is full. Returns the number of bytes accepted.

### usb_device_console_write

```c
int usb_device_console_write(const void *buf, int len);
```

Mirror of the console output stream, called from `mrb_hal_write()` in
[hal_machine.c](../src/hal_machine.c). Sends newlines as CRLF, sends
nothing while the mirror is off, and sends only what fits once a write has
timed out, so an unread port cannot slow the console down.

### usb_device_set_console_mirror

```c
void usb_device_set_console_mirror(bool enabled);
```

Turn the console mirror on or off.

## USB Identity

| Field | Value |
|-------|-------|
| Vendor ID | `0x16C0` |
| Product ID | `0x4009` (CDC and MIDI bits, the R2P2 layout) |
| Manufacturer | `Harucom` |
| Product | `Harucom OS` |
| Serial | Board unique ID |
| Class | Misc / Common / IAD (CDC-ACM, 1 interface pair; USB-MIDI, Audio Control + MIDIStreaming) |

The vendor ID is the one R2P2 uses, so the PicoRuby web terminal lists the
board among the ports it offers. The MIDI interface ("Harucom MIDI") is
picoruby-usb_midi_device's ([usb-midi-host.md](usb-midi-host.md)).

Descriptors are in
[usb_descriptors.c](../mrbgems/picoruby-usb-device/ports/rp2350/usb_descriptors.c);
class configuration is in [tusb_config.h](../src/tusb_config.h).

## Architecture

This section covers how bytes travel between the host computer and the
Ruby session in each direction, and how a file transfer takes over the
port.

### Output

Console output reaches the serial port through the I/O HAL. `Console#write`
forwards everything it draws on the DVI text screen to `STDOUT`, which
lands in `mrb_hal_write()`; that function writes to the debug UART and then
calls `usb_device_console_write()`. A terminal therefore sees results,
`puts` output from scripts and error messages. Newlines become CRLF on the
way out, because the text screen has no carriage return and the debug UART
gets its own CR from pico stdio.

What that path does not carry is the line editor's screen drawing, which
goes straight to text VRAM. The prompt matters there, so `LineEditor` takes
an optional `serial:` writer and echoes the prompt to it when input starts,
when a continuation line opens and after Ctrl-C. The rest of the editor's
rendering (highlighting, the cursor, IME preedit) stays on the DVI screen;
on the serial side a line is simply the characters `SerialInput` echoed
back.

The transmit path never blocks indefinitely. `usb_device_write()` pumps the
stack for up to `USB_DEVICE_TX_TIMEOUT_MS` while the FIFO is full, then
marks the port stalled; the console mirror keeps sending only what fits
until a write succeeds again.

### Input

`tud_cdc_rx_cb()` moves bytes out of the CDC FIFO into a 1 KB ring buffer
as soon as the stack reports them, so a burst that arrives while Ruby is
busy is not lost when the next packet needs the FIFO. The FIFO itself is
small (256 bytes) because SRAM is scarce; the ring buffer is what holds a
PicoModem chunk.

`SerialInput#poll` drains the ring buffer and runs a small state machine
over the bytes:

| Input | Result |
|-------|--------|
| `0x02` (Ctrl-B) | Start a PicoModem session |
| `0x0D`, `0x0A` | `Keyboard::ENTER` |
| `0x08`, `0x7F` | `Keyboard::BSPACE` |
| `0x09` | `Keyboard::TAB` |
| Other `0x01`-`0x1F` | Ctrl-letter key (`Ctrl-C` interrupts, like the keyboard's) |
| `ESC [` / `ESC O` sequences | Cursor, Home/End, Page Up/Down, Delete, Insert |
| Lone `ESC` | `Keyboard::ESCAPE` after a 30 ms gap |
| `0x20`-`0x7E` | Printable key, cached per character |
| `0xC0`-`0xF4` lead byte | Reassembled into one UTF-8 character |

Letters carry the layout-independent lowercase name and a shift flag, and
special keys come from `Keyboard.key`, which returns the cached instance
that `Keyboard::ENTER` and friends compare against.

### File transfer

A bare STX (`0x02`) is the host asking for a PicoModem session, the same
trigger R2P2's shell uses. `SerialInput` replies with ACK (`0x06`), turns
the console mirror off and calls `PicoModem.session(USB::Device,
USB::Device)`, which owns the port until the transfer ends. Frames that
follow carry their own STX.

File I/O goes through the PicoRuby VFS, so paths address the LittleFS
filesystem described in [filesystem.md](filesystem.md). Reads stream in
480 byte chunks with an incremental CRC32; writes are acknowledged chunk by
chunk and the partial file is unlinked on error.

The session runs inside the `serial` task, so the IRB session on the DVI
console keeps running; it simply receives no serial input during the
transfer. Because the session never returns to the task loop while it waits
for frames, the device stack is pumped from `usb_device_read()` instead.

## Limitations

MIDI pauses during a PicoModem upload. Saving the file programs flash,
and LittleFS disables core 0's interrupts for each erase and program,
tens of milliseconds per 4 KB sector; the interrupt that serves USB and
MIDI (the host port, the clock, routing, this port's MIDI interface)
waits it out. A download only reads flash, which disables no interrupts.

The serial console is line oriented: it carries what goes through
`$stdout`, plus the prompt. Full-screen applications (`edit`, the P5 demos,
the slides) show nothing on it, because they render into text VRAM through
`Console#put_string_at`, `DVI::Text` and `RubySyntax.draw_line`, none of
which pass through `Console#write`. The line editor's own rendering
(highlighting, cursor, IME preedit and candidates) is invisible there for
the same reason.

Input is not limited in the same way: keys pushed into the queue reach
whatever is reading it, so a terminal can drive an application it cannot
see. Edit files over this port with PicoModem instead: download, edit on
the host, upload.

Mirroring the screen would mean scraping the text VRAM and emitting ANSI
updates for the cells that changed. `dvi_text_commit()` is the place for
it: between the buffer swap and the copy back, the new and the previous
frame are both live, so the diff needs no shadow copy of the 106x37 grid.
It would also need a reverse table to turn full-width cells back into
UTF-8, and a transmit budget large enough for a full redraw.

## References

- [R2P2][r2p2]: PicoRuby shell whose PicoModem protocol and web terminal this implements
- [TinyUSB][tinyusb]: USB device stack (CDC-ACM class driver)
- [Pico-PIO-USB][pio-usb]: USB host on RHPORT 1, unaffected by the device role

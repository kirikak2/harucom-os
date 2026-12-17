# USB-MIDI Host

USB-MIDI devices (synthesizers, controllers) plugged into the Harucom
Board's USB host port, alongside the USB keyboard through a hub. The MIDI
layer is [picoruby-midi][picoruby-midi] (routing, filters, clock, note
scheduler), the transport is [picoruby-usb_midi_host][usb-midi-host], and
both register in the transport table of
[picoruby-midi_transport][midi-transport]. The three gems are git
submodules under `mrbgems/`; this board uses their `ports/rp2350`.

[picoruby-midi]: https://github.com/kirikak2/picoruby-midi
[usb-midi-host]: https://github.com/kirikak2/picoruby-usb_midi_host
[midi-transport]: https://github.com/kirikak2/picoruby-midi_transport

## Ruby API

Classes: `USB_MIDI_HOST`, `MIDI`, `MIDI::Device`

Each device takes a slot of its own (up to `USB_MIDI_HOST::MAX_DEVICES`,
4) and is a transport of its own. A device that comes back gets its slot
back, so its routes keep working across a replug.

```ruby
require "midi"
require "usb_midi_host"

USB_MIDI_HOST.devices               # the devices plugged in now
synth = USB_MIDI_HOST.find("J-6")   # by product name
first = USB_MIDI_HOST.instance      # slot 0, the first device

dev = MIDI::Device.new(synth)
dev.trigger(60, 100, duration: 200) # note off 200 ms later, from C

MIDI.on(first, :note_on) { |m| puts "note #{m.data1}" }
MIDI.route(first, synth)            # forwarded in C, no Ruby in the path
loop { MIDI.sleep_ms 20 }           # listeners run here
```

The full API is in the gems' READMEs. [app/midi_monitor.rb](../rootfs/app/midi_monitor.rb)
prints what every connected device sends, and
[app/midi_send_demo.rb](../rootfs/app/midi_send_demo.rb) sends notes, a CC
sweep and clocked notes to one, and
[app/midi_keys.rb](../rootfs/app/midi_keys.rb) draws a keyboard on the DVI
display with the keys held lit in their channel's colour, velocity bars
and the sustain pedal, sends MIDI clock to every device, and takes the
board's buttons: tempo up / down, play / stop, and four notes.

Routes are kept in C, outside the VM: one made by a script stopped with
Ctrl-C stays until `MIDI.unroute` / `MIDI.unroute_all`. A route from a
device back to itself loops forever with a device that echoes its input.

## C API

Defined in [midi_rp2350.h](../mrbgems/picoruby-midi/ports/rp2350/midi_rp2350.h)
and [usb_midi_host.h](../mrbgems/picoruby-usb_midi_host/include/usb_midi_host.h).

### MIDI_task

```c
void MIDI_task(void);
```

The input pass of the MIDI layer: forwards what the input sources have
received along the routes and to the filters. `usb_host_task()`
([usb_host.c](../mrbgems/picoruby-usb-host/ports/rp2350/usb_host.c)) calls
it every time the `usb_host` Ruby task runs.

### MIDI_tick

```c
void MIDI_tick(void);
```

Sends the clock ticks and scheduled note offs that are due. The host stack
interrupt calls it every millisecond; once it has run, `MIDI_task()` leaves
the clock and the scheduler to it.

### USB_MIDI_HOST_start_driver

```c
int USB_MIDI_HOST_start_driver(void);
```

Sets up the device slots, so slot 0 has its transport bit before Ruby
starts. Called from `main.c` after `usb_host_init()`. The host stack
itself stays with picoruby-usb-host.

### MIDI_set_allocator / USB_MIDI_HOST_set_allocator

```c
void MIDI_set_allocator(void *(*realloc_fn)(void *, size_t), void (*free_fn)(void *));
void USB_MIDI_HOST_set_allocator(void *(*realloc_fn)(void *, size_t), void (*free_fn)(void *));
```

Where the ports take their buffers from (see [Memory](#memory)).
`main.c` passes `psram_heap_realloc` and `psram_heap_free`.

## Hardware Configuration

MIDI devices share the USB host port (PIO-USB, see
[usb-host-keyboard.md](usb-host-keyboard.md)) with the keyboard through a
hub. Use a **self-powered hub** for a bus-powered MIDI device (Roland J-6,
for example): through a bus-powered hub, the hub, the keyboard and the
device all draw from the board's port at once when it switches VBUS on,
and the board does not come up (no picture) while the device is plugged
in. Plugging the device in after boot can still work, which makes the
cause easy to mistake for firmware.

## Architecture

### Class driver

TinyUSB 0.18 has no MIDI host class, so picoruby-usb_midi_host provides
one through `usbh_app_driver_get_cb()`. It takes Audio class interfaces
with a MIDIStreaming subclass, opens their bulk (or interrupt) endpoints,
reads the LANGID table and the manufacturer and product strings, and keeps
one IN transfer outstanding per device. The HID driver keeps the keyboard;
a hub (`CFG_TUH_HUB`) lets both share the port. A device whose MIDI IN
and OUT sit on two MIDIStreaming interfaces keeps a single slot.

`CFG_TUH_ENUMERATION_BUFSIZE` is 512 bytes: a device whose configuration
descriptor is longer (large audio interfaces) is not enumerated.

### Two contexts

The USB transfers and the MIDI layer run in different contexts:

- **Transfers** (the class driver, under `tuh_task()`) run in the host
  stack's interrupt handler ([usb-host-keyboard.md](usb-host-keyboard.md#host-stack-interrupt)):
  a finished IN transfer is stored in the slot's receive ring and the
  next one queued at once, so a device is never held up by the VM. The
  driver allocates nothing there (`USB_MIDI_HOST_start_driver()` sets up
  every slot and registers its transport beforehand) and only marks
  connects and disconnects; `USB_MIDI_HOST_service()` reports them to the
  transport registry from task context.
- **The MIDI clock and the note scheduler** (`MIDI_tick()`) run in the
  same handler, raised every millisecond by the VM tick
  (`usb_host_tick()` in [hal_task.c](../src/hal_task.c)). They keep
  absolute due times and send what is due, so the clock (F8) and
  scheduled note offs keep time whatever the VM is doing; a frame waiting
  for VBlank (up to 16.7 ms) no longer moves them.
- **Routing and the filters** (`MIDI_task()`'s input pass) run in task
  context, each time the `usb_host` Ruby task runs.

Sending from task context, reading a receive ring, and starting,
stopping or retiming the clock (and triggering a note) take
`USB_MIDI_HOST_port_lock()` / `MIDI_port_lock()` (both mask the handler)
for the few microseconds they touch what the handler also does.

`MIDI.sleep_ms` cannot block in C (the VM's tasks, the USB stack among
them, would stop), so it sleeps in the VM in short steps and runs the
filters between them.

### Memory

The buffers come from the C heap in PSRAM ([psram.md](psram.md#memory-layout)):
`main.c` hands it to both ports with `MIDI_set_allocator()` and
`USB_MIDI_HOST_set_allocator()` before the slots are set up. Without
that they would come from newlib's heap in SRAM, which has only a few
kilobytes.

| Item | When | Size |
|------|------|------|
| Slot table | at boot | about 1 KB (4 slots) |
| RX ring, TX queue | per slot, at boot | 1 KB + 256 B |
| Filter queue | first `MIDI.on` / filter | 512 B |
| SysEx for filters | while a message is gathered | up to 8 KB each |

What stays in SRAM: the USB transfer buffers (`.bss`, 512 B, the host
controller reads them), the route and filter tables, and a few small
structures of picoruby-midi's `src/`.

## References

- [picoruby-midi][picoruby-midi]: MIDI routing, filters, clock and scheduler
- [picoruby-usb_midi_host][usb-midi-host]: USB-MIDI host transport
- [USB MIDI Devices 1.0](https://www.usb.org/sites/default/files/midi10.pdf): USB-MIDI class specification

#ifndef USB_HOST_DEFINED_H_
#define USB_HOST_DEFINED_H_

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Initialize USB host (PIO-USB on RHPORT 1) */
void usb_host_init(void);

/* Raise the host stack interrupt; call every millisecond (the VM tick) so
 * picoruby-midi's clock and note scheduler run on time */
void usb_host_tick(void);

/* Keep the host stack interrupt out, around code in task context that
 * touches what it runs (TinyUSB, host and device, and the MIDI layer).
 * Nests; does nothing inside the handler. */
void usb_host_lock(void);
void usb_host_unlock(void);

/* Task-context half of the host stack: tuh_task() itself runs in an
 * interrupt handler (see ports/rp2350/usb_host.c); this prints what the
 * handler left, reports MIDI device connects and runs picoruby-midi's
 * MIDI_task() */
void usb_host_task(void);

/* Keyboard state */
/* How the host stack was served since the last call: how many times
 * tuh_task() ran, the longest wait from an event (a finished transfer, an
 * attach) to its handling, and the longest run, in microseconds. Reset on
 * every call. */
void usb_host_pump_stats(uint32_t *calls, uint32_t *max_wait_us, uint32_t *max_run_us);

bool usb_host_keyboard_connected(void);
uint8_t usb_host_keyboard_modifier(void);
const uint8_t *usb_host_keyboard_keycodes(void);

#ifdef __cplusplus
}
#endif

#endif /* USB_HOST_DEFINED_H_ */

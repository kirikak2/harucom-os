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
 * the interrupt hooks run on time */
void usb_host_tick(void);

/* Keep the host stack interrupt out, around code in task context that
 * touches what it runs (TinyUSB and the interrupt hooks).
 * Nests; does nothing inside the handler. */
void usb_host_lock(void);
void usb_host_unlock(void);

/* Run `fn` in the host stack's interrupt handler, after tuh_task(), every
 * millisecond and on every host stack event; hooks run in the order they
 * were added. It must neither allocate nor print. False when full (4). */
typedef void (*usb_host_hook_t)(void);
bool usb_host_add_irq_hook(usb_host_hook_t fn);

/* Run `fn` from usb_host_task(), in task context, in the order added.
 * False when full (4). */
bool usb_host_add_task_hook(usb_host_hook_t fn);

/* Task-context half of the host stack: tuh_task() itself runs in an
 * interrupt handler (see ports/rp2350/usb_host.c); this prints what the
 * handler left and runs the task hooks */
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

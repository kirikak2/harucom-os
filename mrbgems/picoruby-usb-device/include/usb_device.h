#ifndef USB_DEVICE_DEFINED_H_
#define USB_DEVICE_DEFINED_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Initialize the USB device stack (CDC-ACM on the native USB PHY, RHPORT 0) */
void usb_device_init(void);

/* Task-context half of the device stack: have the interrupt handler run
 * tud_task() now, then run the task hooks */
void usb_device_task(void);

/* Run `fn` from usb_device_task(), in task context, in the order added
 * (e.g. a USB-MIDI class reporting its host coming and going). False when
 * full (4). */
typedef void (*usb_device_hook_t)(void);
bool usb_device_add_task_hook(usb_device_hook_t fn);

/* The device stack itself (tud_task, then the CDC receive FIFO into the
 * receive ring). For the USB host stack's interrupt handler: the firmware
 * adds it with usb_host_add_irq_hook(). Not for task context. */
void usb_device_irq_task(void);

/* True once the host has enumerated the device */
bool usb_device_connected(void);

/* Copy up to maxlen received bytes into buf. Returns the number copied.
 * Also processes the device stack, so a caller polling for input keeps
 * the connection alive on its own. */
int usb_device_read(uint8_t *buf, int maxlen);

/* Send len bytes to the host. Returns the number accepted, which is less
 * than len when the host is not reading. */
int usb_device_write(const void *buf, int len);

/* Mirror of the console output stream (see mrb_hal_write). Newlines are
 * sent as CRLF, and writes through this entry point are dropped while
 * mirroring is off, which is how a binary PicoModem session keeps console
 * text out of its frames. Returns the number of console bytes handled. */
int usb_device_console_write(const void *buf, int len);
void usb_device_set_console_mirror(bool enabled);

#ifdef __cplusplus
}
#endif

#endif /* USB_DEVICE_DEFINED_H_ */

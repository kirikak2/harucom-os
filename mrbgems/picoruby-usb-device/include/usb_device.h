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
 * tud_task() now, and report the MIDI interface's host connecting or
 * going away (picoruby-usb_midi_device) */
void usb_device_task(void);

/* The device stack itself (tud_task, then the CDC receive FIFO into the
 * receive ring). Called from the USB host stack's interrupt handler, every
 * millisecond and on USB host events; not from task context. */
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

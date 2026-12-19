/*
 * What ties the MIDI gems to the USB stacks.
 *
 * Every piece of MIDI work runs in the USB host stack's interrupt handler
 * (picoruby-usb-host, ports/rp2350/usb_host.c) or in task context. None of
 * the gems knows that, so the firmware puts them together here:
 *
 * - the handler runs, after tuh_task(): picoruby-midi's MIDI_tick() (the
 *   clock, scheduled note offs, routing), then the device stack
 *   (picoruby-usb-device), which sends on what MIDI_tick() just forwarded
 *   to the computer;
 * - task context reports USB-MIDI connects and disconnects, which the
 *   class drivers may not do from the handler, and runs MIDI_task();
 * - the gems' port locks are all usb_host_lock(), which masks the handler:
 *   what they share with one another is touched there.
 */

#include "usb_host.h"
#include "usb_device.h"
#include "midi_rp2350.h"
#include "usb_midi_host_rp2350.h"
#include "usb_midi_device_rp2040.h"
#include "uart_midi_rp2350.h"
#include "midi_glue.h"

void
midi_glue_init(void)
{
  /* In this order: the MIDI layer, then the device stack */
  usb_host_add_irq_hook(MIDI_tick);
  usb_host_add_irq_hook(usb_device_irq_task);

  usb_host_add_task_hook(USB_MIDI_HOST_service);
  usb_host_add_task_hook(MIDI_task);
  usb_device_add_task_hook(USB_MIDI_DEVICE_service);
}

/* picoruby-usb_midi_host (usb_midi_host_rp2350.h) */
void USB_MIDI_HOST_port_lock(void)   { usb_host_lock(); }
void USB_MIDI_HOST_port_unlock(void) { usb_host_unlock(); }

/* picoruby-midi (midi_rp2350.h) */
void MIDI_port_lock(void)   { usb_host_lock(); }
void MIDI_port_unlock(void) { usb_host_unlock(); }

/* picoruby-uart_midi (uart_midi_rp2350.h): a message from Ruby must not be
 * split by one MIDI_tick() sends to the same UART */
void UART_MIDI_port_lock(void)   { usb_host_lock(); }
void UART_MIDI_port_unlock(void) { usb_host_unlock(); }

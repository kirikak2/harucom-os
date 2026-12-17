/*
 * USB Host implementation for RP2350 using PIO-USB
 *
 * PIO-USB provides a software USB host controller on RHPORT 1.
 * The native USB PHY (RHPORT 0) runs the device stack (picoruby-usb-device).
 * Both stacks run on Core 0.
 *
 * tuh_task() runs in a low-priority interrupt handler (a spare user IRQ),
 * not in the Ruby task that calls USB::Host.task. TinyUSB raises it every
 * time it queues an event (tuh_event_hook_cb), so a finished transfer is
 * handled, and the next one queued, at once whatever the VM is doing: a
 * device streaming MIDI is never left waiting while Ruby draws, prints or
 * collects garbage. The VM's 1 ms tick raises it too (usb_host_tick), and
 * the handler then also runs picoruby-midi's MIDI_tick() (the MIDI clock,
 * scheduled note offs, routing) and the device stack (tud_task, through
 * picoruby-usb-device): MIDI forwarded from a device to the computer
 * leaves within a millisecond, whatever Ruby is doing. What runs in the handler: TinyUSB and the class
 * drivers' callbacks (the HID keyboard below, picoruby-usb_midi_host's
 * class driver). They allocate nothing and print nothing; anything for
 * task context is marked and handled by usb_host_task().
 *
 * Code in task context that touches what the handler does takes
 * usb_host_lock() below, which masks the handler. Flash writes
 * disable interrupts, so the handler (which runs from flash and touches
 * PSRAM) never runs during one.
 */

#include <stdio.h>
#include <string.h>

#include "hardware/gpio.h"
#include "pico/time.h"
#include "hardware/irq.h"
#include "pio_usb.h"
#include "tusb.h"

#include "pico/platform.h"
#include "hardware/sync.h"
#include "hardware/watchdog.h"

#include "usb_host.h"
#include "usb_midi_host_rp2350.h"   /* the locks it defines */
#include "midi_rp2350.h"

/* picoruby-midi's RP2350 port sends the MIDI clock and scheduled note
 * offs, and reads MIDI input, from the loop that pumps the host stack.
 * Weak so the firmware links without the gem. */
extern void MIDI_task(void) __attribute__((weak));

/* picoruby-usb_midi_host: reports connects and disconnects its class driver
 * marked (it may not do so from the interrupt handler) */
extern void USB_MIDI_HOST_service(void) __attribute__((weak));

/* picoruby-midi's RP2350 port: the clock and the note scheduler, run from
 * the interrupt handler every millisecond (usb_host_tick) so their timing
 * does not depend on the VM */
extern void MIDI_tick(void) __attribute__((weak));

/* picoruby-usb-device: the device stack (tud_task), run in the same
 * handler so what the MIDI layer forwards to the computer leaves at once */
extern void usb_device_irq_task(void) __attribute__((weak));

/* HID keycodes and modifier bits for Ctrl-Alt-Delete reboot */
#define HID_KEY_DELETE_FORWARD 0x4C
#define HID_MOD_CTRL_MASK      0x11 /* Left Ctrl (0x01) | Right Ctrl (0x10) */
#define HID_MOD_ALT_MASK       0x44 /* Left Alt (0x04) | Right Alt (0x40) */

/* Board pin definitions (from harucom_board.h) */
#ifndef HARUCOM_USBH_DP_PIN
#define HARUCOM_USBH_DP_PIN 8
#endif
#ifndef HARUCOM_USBH_VBUS_EN_PIN
#define HARUCOM_USBH_VBUS_EN_PIN 10
#endif

/* Keyboard state */
static volatile bool keyboard_connected_flag = false;
static uint8_t keyboard_dev_addr = 0;
static uint8_t keyboard_instance = 0;
static uint8_t keyboard_modifier_state = 0;
static uint8_t keyboard_keycodes_state[6] = {0};

/* Log lines the HID callbacks leave for usb_host_task() to print: they run
 * in the interrupt handler, where printf could wait on the stdio lock held
 * by the code it interrupted */
#define KB_LOG_CONNECTED    0x01
#define KB_LOG_DISCONNECTED 0x02
#define KB_LOG_REPORT_FAIL  0x04
static volatile uint8_t keyboard_log;

/* The interrupt that runs tuh_task(), -1 until usb_host_init() */
static int service_irq = -1;
static uint32_t lock_depth;

/* usb_host_pump_stats() */
static volatile uint32_t pump_calls;
static volatile uint32_t pump_max_wait_us;
static volatile uint32_t pump_max_run_us;
static volatile uint32_t pump_pending_since;   /* time_us_32() + 1, 0: none */

static void
usb_service_handler(void)
{
  uint32_t start = time_us_32();
  uint32_t since = pump_pending_since;
  pump_pending_since = 0;
  if (since != 0) {
    uint32_t wait = start - (since - 1);
    if (wait > pump_max_wait_us) pump_max_wait_us = wait;
  }
  /* In this order: what came in from the host port, the MIDI layer
   * (clock, note offs, routing), then the device stack, which sends on
   * what the MIDI layer just forwarded to the computer */
  tuh_task();
  if (MIDI_tick) MIDI_tick();
  if (usb_device_irq_task) usb_device_irq_task();
  uint32_t run = time_us_32() - start;
  if (run > pump_max_run_us) pump_max_run_us = run;
  pump_calls++;
}

/* TinyUSB queued an event (from the PIO-USB interrupt, or from task
 * context): have the handler run */
void
tuh_event_hook_cb(uint8_t rhport, uint32_t eventid, bool in_isr)
{
  (void)rhport;
  (void)eventid;
  (void)in_isr;
  if (service_irq < 0) return;
  if (pump_pending_since == 0) pump_pending_since = time_us_32() + 1;
  irq_set_pending((uint)service_irq);
}

/* picoruby-usb_midi_host's lock (usb_midi_host_rp2350.h): masks the
 * handler. Nothing to do inside the handler itself. */
void
usb_host_lock(void)
{
  if (service_irq < 0 || __get_current_exception() != 0) return;
  if (lock_depth++ == 0) irq_set_enabled((uint)service_irq, false);
}

void
usb_host_unlock(void)
{
  if (service_irq < 0 || __get_current_exception() != 0) return;
  if (lock_depth > 0 && --lock_depth == 0) irq_set_enabled((uint)service_irq, true);
}

/* The gems' locks are the same one: everything they share runs in this
 * handler. picoruby-usb_midi_host (usb_midi_host_rp2350.h) */
void
USB_MIDI_HOST_port_lock(void)
{
  usb_host_lock();
}

void
USB_MIDI_HOST_port_unlock(void)
{
  usb_host_unlock();
}

/* picoruby-midi (midi_rp2350.h) */
void
MIDI_port_lock(void)
{
  usb_host_lock();
}

void
MIDI_port_unlock(void)
{
  usb_host_unlock();
}

void
usb_host_tick(void)
{
  if (service_irq >= 0) irq_set_pending((uint)service_irq);
}

void
usb_host_init(void)
{
  /* Enable VBUS power for USB host port */
  gpio_init(HARUCOM_USBH_VBUS_EN_PIN);
  gpio_set_dir(HARUCOM_USBH_VBUS_EN_PIN, GPIO_OUT);
  gpio_put(HARUCOM_USBH_VBUS_EN_PIN, 1);

  /* Configure PIO-USB.
   * DVI uses DMA channels 0 (cmd) and 1 (data), so PIO-USB must use
   * channel 2 or higher to avoid conflict. */
  pio_usb_configuration_t pio_cfg = PIO_USB_DEFAULT_CONFIG;
  pio_cfg.pin_dp = HARUCOM_USBH_DP_PIN;
  pio_cfg.tx_ch = 2;
  tuh_configure(BOARD_TUH_RHPORT, TUH_CFGID_RPI_PIO_USB_CONFIGURATION, &pio_cfg);

  /* Initialize TinyUSB host */
  tusb_init(BOARD_TUH_RHPORT, NULL);

  /* PIO-USB SOF timer uses TIMER_IRQ_2 via alarm_pool_create(2, 1).
   * Raise its priority so USB transactions are not preempted by other
   * Core 0 IRQs (UART, etc.), which would break USB timing. */
  irq_set_priority(TIMER0_IRQ_2, PICO_HIGHEST_IRQ_PRIORITY);

  /* tuh_task() from here on runs in this handler, below every other
   * interrupt (the PIO-USB SOF timer, the VM tick) */
  service_irq = user_irq_claim_unused(true);
  irq_set_exclusive_handler((uint)service_irq, usb_service_handler);
  irq_set_priority((uint)service_irq, PICO_LOWEST_IRQ_PRIORITY);
  irq_set_enabled((uint)service_irq, true);
  irq_set_pending((uint)service_irq);

  printf("USB Host initialized (PIO-USB on GPIO %d)\n", HARUCOM_USBH_DP_PIN);
}

/* Task context: what the interrupt handler left to do here */
void
usb_host_task(void)
{
  if (service_irq < 0) {
    tuh_task();
  } else {
    irq_set_pending((uint)service_irq);   /* in case an event went unseen */
  }

  uint8_t log = keyboard_log;
  if (log != 0) {
    keyboard_log = 0;
    if (log & KB_LOG_CONNECTED) printf("USB keyboard connected\n");
    if (log & KB_LOG_REPORT_FAIL) printf("USB keyboard: failed to request report\n");
    if (log & KB_LOG_DISCONNECTED) printf("USB keyboard disconnected\n");
  }

  if (USB_MIDI_HOST_service) USB_MIDI_HOST_service();
  if (MIDI_task) MIDI_task();
}

void
usb_host_pump_stats(uint32_t *calls, uint32_t *max_wait_us, uint32_t *max_run_us)
{
  uint32_t ints = save_and_disable_interrupts();
  *calls = pump_calls;
  *max_wait_us = pump_max_wait_us;
  *max_run_us = pump_max_run_us;
  pump_calls = 0;
  pump_max_wait_us = 0;
  pump_max_run_us = 0;
  restore_interrupts(ints);
}

bool
usb_host_keyboard_connected(void)
{
  return keyboard_connected_flag;
}

uint8_t
usb_host_keyboard_modifier(void)
{
  return keyboard_modifier_state;
}

const uint8_t *
usb_host_keyboard_keycodes(void)
{
  return keyboard_keycodes_state;
}

/*--------------------------------------------------------------------
 * TinyUSB Host HID callbacks
 *--------------------------------------------------------------------*/

void
tuh_hid_mount_cb(uint8_t dev_addr, uint8_t instance, uint8_t const *desc_report, uint16_t desc_len)
{
  (void)desc_report;
  (void)desc_len;

  uint8_t const itf_protocol = tuh_hid_interface_protocol(dev_addr, instance);

  if (itf_protocol == HID_ITF_PROTOCOL_KEYBOARD) {
    keyboard_log |= KB_LOG_CONNECTED;
    keyboard_dev_addr = dev_addr;
    keyboard_instance = instance;
    keyboard_connected_flag = true;

    if (!tuh_hid_receive_report(dev_addr, instance)) {
      keyboard_log |= KB_LOG_REPORT_FAIL;
    }
  }
}

void
tuh_hid_umount_cb(uint8_t dev_addr, uint8_t instance)
{
  if (dev_addr == keyboard_dev_addr && instance == keyboard_instance) {
    keyboard_log |= KB_LOG_DISCONNECTED;
    keyboard_connected_flag = false;
    keyboard_dev_addr = 0;
    keyboard_instance = 0;
    keyboard_modifier_state = 0;
    memset(keyboard_keycodes_state, 0, sizeof(keyboard_keycodes_state));
  }
}

void
tuh_hid_report_received_cb(uint8_t dev_addr, uint8_t instance, uint8_t const *report, uint16_t len)
{
  (void)len;

  uint8_t const itf_protocol = tuh_hid_interface_protocol(dev_addr, instance);

  if (itf_protocol == HID_ITF_PROTOCOL_KEYBOARD) {
    hid_keyboard_report_t const *kbd_report = (hid_keyboard_report_t const *)report;

    keyboard_modifier_state = kbd_report->modifier;
    memcpy(keyboard_keycodes_state, kbd_report->keycode, sizeof(keyboard_keycodes_state));

    /* Ctrl-Alt-Delete: immediate system reboot */
    if ((kbd_report->modifier & HID_MOD_CTRL_MASK) && (kbd_report->modifier & HID_MOD_ALT_MASK)) {
      for (int i = 0; i < 6; i++) {
        if (kbd_report->keycode[i] == HID_KEY_DELETE_FORWARD) {
          watchdog_reboot(0, 0, 0);
        }
      }
    }
  }

  /* Request next report */
  tuh_hid_receive_report(dev_addr, instance);
}

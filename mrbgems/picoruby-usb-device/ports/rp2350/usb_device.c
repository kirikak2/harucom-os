/*
 * USB device implementation for RP2350 (CDC-ACM serial console)
 *
 * The native USB PHY (RHPORT 0) runs the device stack; USB host input
 * comes from PIO-USB on RHPORT 1 (see picoruby-usb-host).  Both stacks
 * are pumped from Core 0.
 *
 * Received bytes are moved out of the CDC FIFO into a ring buffer as soon
 * as tud_task() reports them, so a PicoModem chunk that arrives while Ruby
 * is busy is not lost when the next packet needs the FIFO.
 */

#include <string.h>

#include "pico/stdlib.h"
#include "pico/time.h"
#include "tusb.h"

#include "ringbuffer.h"
#include "usb_device.h"
#include "usb_host.h"   /* usb_host_lock(), usb_host_tick() */

/* Power of two, and larger than CFG_TUD_CDC_RX_BUFSIZE so tud_cdc_rx_cb()
 * can drain a full FIFO in one go. */
#define USB_DEVICE_RX_BUFFER_SIZE 1024

/* How long usb_device_write() keeps pumping the stack while the transmit
 * FIFO is full before it decides the host is not reading. */
#define USB_DEVICE_TX_TIMEOUT_MS 5

static uint8_t rx_buf_mem[sizeof(RingBuffer) + USB_DEVICE_RX_BUFFER_SIZE]
    __attribute__((aligned(4)));
static RingBuffer *rx_rb = (RingBuffer *)rx_buf_mem;

static bool initialized = false;

/* Set when a write gave up on a full transmit FIFO. While set, the console
 * mirror drops whatever does not fit instead of waiting again, so the
 * console stays responsive when a host holds the port open without ever
 * reading from it. */
static bool tx_stalled = false;

/*
 * tud_task() runs in the USB host stack's interrupt handler
 * (usb_device_irq_task, which the firmware adds there with
 * usb_host_add_irq_hook; every millisecond and on USB events), so the
 * device is served whatever the VM is doing: MIDI forwarded to the
 * computer leaves at once, clock included. Task context reaches TinyUSB
 * and the receive ring only under usb_host_lock(), which masks that
 * handler; to have the stack run now it raises the handler
 * (usb_host_tick) rather than calling tud_task() itself.
 */

/* Whether console output is copied to the serial port */
static bool console_mirror = true;

/* Last byte the console mirror sent, so a "\r\n" split across two writes
 * is not given a second carriage return. */
static uint8_t console_last_byte = 0;

static void
drain_cdc_rx(void)
{
  while (tud_cdc_available() && RingBuffer_free_size(rx_rb) > 1) {
    int32_t ch = tud_cdc_read_char();
    if (ch < 0) break;
    RingBuffer_push(rx_rb, (uint8_t)ch);
  }
}

/* Task context: have the handler run the stack now */
static void
pump(void)
{
  usb_host_tick();
}

/* The USB host stack's interrupt handler */
void
usb_device_irq_task(void)
{
  if (!initialized) return;
  tud_task();
  drain_cdc_rx();
}

void
usb_device_init(void)
{
  usb_host_lock();
  RingBuffer_init(rx_rb, USB_DEVICE_RX_BUFFER_SIZE);
  tud_init(BOARD_TUD_RHPORT);
  initialized = true;
  usb_host_unlock();
}

/* What else runs in task context (usb_device_add_task_hook) */
#define USB_DEVICE_MAX_HOOKS 4
static usb_device_hook_t task_hooks[USB_DEVICE_MAX_HOOKS];
static uint32_t task_hook_count;

bool
usb_device_add_task_hook(usb_device_hook_t fn)
{
  if (fn == NULL || task_hook_count >= USB_DEVICE_MAX_HOOKS) return false;
  task_hooks[task_hook_count++] = fn;
  return true;
}

void
usb_device_task(void)
{
  if (!initialized) return;
  pump();
  for (uint32_t i = 0; i < task_hook_count; i++) task_hooks[i]();
}

bool
usb_device_connected(void)
{
  return initialized && tud_mounted();
}

int
usb_device_read(uint8_t *buf, int maxlen)
{
  if (!initialized || maxlen <= 0) return 0;
  /* Received bytes only move out of the hardware while the stack runs:
   * have it run now, for a caller that loops on reads (a PicoModem
   * session) */
  pump();
  usb_host_lock();
  int count = 0;
  while (count < maxlen && RingBuffer_pop(rx_rb, &buf[count])) {
    count++;
  }
  /* Bytes the callback could not push now have somewhere to go. */
  drain_cdc_rx();
  usb_host_unlock();
  return count;
}

int
usb_device_write(const void *buf, int len)
{
  if (!initialized || len <= 0 || !tud_mounted()) return 0;

  const uint8_t *src = (const uint8_t *)buf;
  usb_host_lock();
  int written = (int)tud_cdc_write(src, (uint32_t)len);
  tud_cdc_write_flush();
  usb_host_unlock();

  if (written < len) {
    /* The FIFO frees as the handler sends: let it run, then write more */
    absolute_time_t deadline = make_timeout_time_ms(USB_DEVICE_TX_TIMEOUT_MS);
    while (written < len) {
      pump();
      busy_wait_us(100);
      usb_host_lock();
      written += (int)tud_cdc_write(src + written, (uint32_t)(len - written));
      tud_cdc_write_flush();
      usb_host_unlock();
      if (time_reached(deadline)) {
        tx_stalled = true;
        break;
      }
    }
  }

  if (written == len) tx_stalled = false;
  return written;
}

/* Send one run of console bytes verbatim.
 *
 * A host that stopped reading must not slow the console down: once a write
 * has timed out, send only what fits until it drains again. */
static void
console_write_chunk(const void *buf, int len)
{
  if (len <= 0) return;

  if (tx_stalled) {
    if (!initialized || !tud_mounted()) return;
    usb_host_lock();
    int written = (int)tud_cdc_write(buf, (uint32_t)len);
    tud_cdc_write_flush();
    usb_host_unlock();
    if (written == len) tx_stalled = false;
    return;
  }

  usb_device_write(buf, len);
}

int
usb_device_console_write(const void *buf, int len)
{
  if (!console_mirror || len <= 0) return 0;

  /* The console draws with bare newlines (the DVI text screen has no
   * carriage return), and the debug UART gets its CR from pico stdio, so
   * the terminal on this port needs one added here. */
  const uint8_t *src = (const uint8_t *)buf;
  int start = 0;
  for (int i = 0; i < len; i++) {
    if (src[i] != '\n') continue;
    uint8_t prev = (i > 0) ? src[i - 1] : console_last_byte;
    if (prev == '\r') continue;
    console_write_chunk(src + start, i - start);
    console_write_chunk("\r\n", 2);
    start = i + 1;
  }
  console_write_chunk(src + start, len - start);
  console_last_byte = src[len - 1];

  return len;
}

void
usb_device_set_console_mirror(bool enabled)
{
  console_mirror = enabled;
  /* A binary session starting after an unread console burst deserves a
   * full transmit attempt rather than the drop-what-does-not-fit path. */
  if (!enabled) tx_stalled = false;
}

/*--------------------------------------------------------------------
 * TinyUSB device CDC callbacks
 *--------------------------------------------------------------------*/

void
tud_cdc_rx_cb(uint8_t itf)
{
  (void)itf;
  drain_cdc_rx();
}

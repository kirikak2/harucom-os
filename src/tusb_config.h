#ifndef _TUSB_CONFIG_H_
#define _TUSB_CONFIG_H_

#ifdef __cplusplus
extern "C" {
#endif

/*--------------------------------------------------------------------
 * COMMON CONFIGURATION
 *--------------------------------------------------------------------*/

#define CFG_TUSB_MCU OPT_MCU_RP2040
#define CFG_TUSB_OS  OPT_OS_PICO

#ifndef CFG_TUSB_DEBUG
#define CFG_TUSB_DEBUG 0
#endif

/*--------------------------------------------------------------------
 * DEVICE CONFIGURATION (RHPORT 0, native USB PHY)
 *
 * The native USB connector runs a single CDC-ACM interface: the serial
 * console (see doc/serial-console.md).
 *--------------------------------------------------------------------*/

#ifndef BOARD_TUD_RHPORT
#define BOARD_TUD_RHPORT 0
#endif

#define CFG_TUSB_RHPORT0_MODE  OPT_MODE_DEVICE
#define CFG_TUD_ENABLED        1
#define CFG_TUD_ENDPOINT0_SIZE 64

/*--------------------------------------------------------------------
 * DEVICE CLASS DRIVERS
 *
 * SRAM is the scarce resource on this board (text VRAM and the DVI line
 * buffers take most of it), so the receive FIFO stays small: tud_cdc_rx_cb
 * moves bytes straight into the larger ring buffer in picoruby-usb-device,
 * which is what actually holds a PicoModem chunk. The transmit FIFO is
 * kept larger because console output arrives in bursts.
 *--------------------------------------------------------------------*/

#define CFG_TUD_CDC            1
#define CFG_TUD_CDC_RX_BUFSIZE 256
#define CFG_TUD_CDC_TX_BUFSIZE 512
#define CFG_TUD_CDC_EP_BUFSIZE 128

/* USB-MIDI device (picoruby-usb_midi_device). Small FIFOs: the gem moves
 * packets into its own rings from tud_task() */
#define CFG_TUD_MIDI            1
#define CFG_TUD_MIDI_RX_BUFSIZE 64
#define CFG_TUD_MIDI_TX_BUFSIZE 64

/*--------------------------------------------------------------------
 * HOST CONFIGURATION (RHPORT 1, PIO-USB)
 *--------------------------------------------------------------------*/

#ifndef BOARD_TUH_RHPORT
#define BOARD_TUH_RHPORT 1
#endif

#define CFG_TUSB_RHPORT1_MODE       OPT_MODE_HOST
#define CFG_TUH_RPI_PIO_USB         1
#define CFG_TUH_ENABLED             1

#define CFG_TUH_MAX_SPEED           OPT_MODE_FULL_SPEED
/* Holds the whole configuration descriptor while a device enumerates.
 * USB-MIDI devices that also have audio interfaces carry long ones; a
 * device whose descriptor does not fit is not enumerated. */
#define CFG_TUH_ENUMERATION_BUFSIZE 512
#define CFG_TUH_HUB                 1
#define CFG_TUH_DEVICE_MAX          4
#define CFG_TUH_ENDPOINT_MAX        8

/*--------------------------------------------------------------------
 * HOST CLASS DRIVERS
 *--------------------------------------------------------------------*/

#define CFG_TUH_HID               4
#define CFG_TUH_HID_EPIN_BUFSIZE  64
#define CFG_TUH_HID_EPOUT_BUFSIZE 64

#ifdef __cplusplus
}
#endif

#endif /* _TUSB_CONFIG_H_ */

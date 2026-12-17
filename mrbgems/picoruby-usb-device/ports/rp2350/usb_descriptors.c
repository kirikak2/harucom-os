/*
 * USB descriptors for the Harucom Board CDC-ACM serial console.
 *
 * The vendor ID matches R2P2 so the PicoRuby web terminal, which offers
 * ports by vendor, lists the board.
 *
 * Based on the TinyUSB cdc_msc example descriptors.
 * Copyright (c) 2019 Ha Thach (tinyusb.org), MIT License.
 */

#include <string.h>

#include "pico/unique_id.h"
#include "tusb.h"

#define USB_VID 0x16C0
#define USB_PID 0x4009 /* 0x4000 | CDC bit | MIDI bit, following the R2P2 layout */
#define USB_BCD 0x0200

/*--------------------------------------------------------------------
 * Device descriptor
 *--------------------------------------------------------------------*/

static const tusb_desc_device_t desc_device = {
    .bLength = sizeof(tusb_desc_device_t),
    .bDescriptorType = TUSB_DESC_DEVICE,
    .bcdUSB = USB_BCD,

    /* Interface Association Descriptor for CDC: the class triplet must be
     * the common class with the IAD protocol. */
    .bDeviceClass = TUSB_CLASS_MISC,
    .bDeviceSubClass = MISC_SUBCLASS_COMMON,
    .bDeviceProtocol = MISC_PROTOCOL_IAD,

    .bMaxPacketSize0 = CFG_TUD_ENDPOINT0_SIZE,

    .idVendor = USB_VID,
    .idProduct = USB_PID,
    .bcdDevice = 0x0100,

    .iManufacturer = 0x01,
    .iProduct = 0x02,
    .iSerialNumber = 0x03,

    .bNumConfigurations = 0x01,
};

uint8_t const *
tud_descriptor_device_cb(void)
{
  return (uint8_t const *)&desc_device;
}

/*--------------------------------------------------------------------
 * Configuration descriptor
 *--------------------------------------------------------------------*/

enum {
  ITF_NUM_CDC = 0,
  ITF_NUM_CDC_DATA,
  ITF_NUM_MIDI,          /* Audio Control */
  ITF_NUM_MIDI_STREAMING,
  ITF_NUM_TOTAL,
};

#define EPNUM_CDC_NOTIF  0x81
#define EPNUM_CDC_OUT    0x02
#define EPNUM_CDC_IN     0x82
#define EPNUM_MIDI_OUT   0x03
#define EPNUM_MIDI_IN    0x83

#define CONFIG_TOTAL_LEN (TUD_CONFIG_DESC_LEN + TUD_CDC_DESC_LEN + TUD_MIDI_DESC_LEN)

static uint8_t const desc_configuration[] = {
    /* Config number, interface count, string index, total length,
     * attributes, power in mA */
    TUD_CONFIG_DESCRIPTOR(1, ITF_NUM_TOTAL, 0, CONFIG_TOTAL_LEN, 0x00, 100),

    /* Interface number, string index, EP notification address and size,
     * EP data address (out, in) and size */
    TUD_CDC_DESCRIPTOR(ITF_NUM_CDC, 4, EPNUM_CDC_NOTIF, 8, EPNUM_CDC_OUT, EPNUM_CDC_IN, 64),

    /* USB-MIDI (picoruby-usb_midi_device): interface number, string index,
     * EP out and in addresses, EP size */
    TUD_MIDI_DESCRIPTOR(ITF_NUM_MIDI, 5, EPNUM_MIDI_OUT, EPNUM_MIDI_IN, 64),
};

uint8_t const *
tud_descriptor_configuration_cb(uint8_t index)
{
  (void)index; /* for multiple configurations */
  return desc_configuration;
}

/*--------------------------------------------------------------------
 * String descriptors
 *--------------------------------------------------------------------*/

enum {
  STRID_LANGID = 0,
  STRID_MANUFACTURER,
  STRID_PRODUCT,
  STRID_SERIAL,
  STRID_CDC_INTERFACE,
  STRID_MIDI_INTERFACE,
};

static char const *string_desc_arr[] = {
    (const char[]){0x09, 0x04}, /* 0: English (0x0409) */
    "Harucom",                  /* 1: Manufacturer */
    "Harucom OS",               /* 2: Product */
    NULL,                       /* 3: Serial, filled from the board ID */
    "Harucom Serial Console",   /* 4: CDC interface */
    "Harucom MIDI",             /* 5: MIDI interface */
};

static uint16_t _desc_str[32 + 1];

uint16_t const *
tud_descriptor_string_cb(uint8_t index, uint16_t langid)
{
  (void)langid;

  char serial[PICO_UNIQUE_BOARD_ID_SIZE_BYTES * 2 + 1];
  const char *str;
  size_t chr_count;

  switch (index) {
  case STRID_LANGID:
    memcpy(&_desc_str[1], string_desc_arr[0], 2);
    chr_count = 1;
    break;

  case STRID_SERIAL:
    pico_get_unique_board_id_string(serial, sizeof(serial));
    str = serial;
    chr_count = strlen(str);
    for (size_t i = 0; i < chr_count; i++) {
      _desc_str[1 + i] = (uint16_t)str[i];
    }
    break;

  default:
    if (index >= sizeof(string_desc_arr) / sizeof(string_desc_arr[0])) {
      return NULL;
    }
    str = string_desc_arr[index];
    chr_count = strlen(str);
    size_t const max_count = sizeof(_desc_str) / sizeof(_desc_str[0]) - 1;
    if (chr_count > max_count) chr_count = max_count;
    for (size_t i = 0; i < chr_count; i++) {
      _desc_str[1 + i] = (uint16_t)str[i];
    }
    break;
  }

  /* First byte is the length (including the header), second is the type */
  _desc_str[0] = (uint16_t)((TUSB_DESC_STRING << 8) | (2 * chr_count + 2));

  return _desc_str;
}

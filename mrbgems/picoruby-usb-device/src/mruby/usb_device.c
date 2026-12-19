#include <mruby.h>
#include <mruby/presym.h>
#include <mruby/string.h>

#include "usb_device.h"

/* Largest read_nonblock request served in one call. One PicoModem frame
 * (chunk payload plus framing) fits, so a transfer never needs more. */
#define USB_DEVICE_READ_MAX 512

/*
 * USB::Device.task
 */
static mrb_value
mrb_usb_device_task(mrb_state *mrb, mrb_value klass)
{
  usb_device_task();
  return mrb_nil_value();
}

/*
 * USB::Device.connected? -> true if the host has enumerated the device
 */
static mrb_value
mrb_usb_device_connected(mrb_state *mrb, mrb_value klass)
{
  return mrb_bool_value(usb_device_connected());
}

/*
 * USB::Device.read_nonblock(maxlen) -> String | nil
 *
 * Returns nil when nothing has been received, so it can stand in for an
 * IO in PicoModem sessions.
 */
static mrb_value
mrb_usb_device_read_nonblock(mrb_state *mrb, mrb_value klass)
{
  mrb_int maxlen;
  mrb_get_args(mrb, "i", &maxlen);
  if (maxlen <= 0) {
    return mrb_nil_value();
  }
  if (maxlen > USB_DEVICE_READ_MAX) {
    maxlen = USB_DEVICE_READ_MAX;
  }

  mrb_value str = mrb_str_new_capa(mrb, (mrb_int)maxlen);
  int len = usb_device_read((uint8_t *)RSTRING_PTR(str), (int)maxlen);
  if (len == 0) {
    return mrb_nil_value();
  }
  mrb_str_resize(mrb, str, (mrb_int)len);
  return str;
}

/*
 * USB::Device.write(string) -> Integer
 *
 * Returns the number of bytes accepted, which is less than the string
 * length when the host is not reading.
 */
static mrb_value
mrb_usb_device_write(mrb_state *mrb, mrb_value klass)
{
  mrb_value str;
  mrb_get_args(mrb, "S", &str);
  int written = usb_device_write(RSTRING_PTR(str), (int)RSTRING_LEN(str));
  return mrb_fixnum_value(written);
}

/*
 * USB::Device.console_mirror = bool
 *
 * Console output is copied to the serial port by default. Turn the mirror
 * off around a binary transfer so console text cannot land in the middle
 * of a frame.
 */
static mrb_value
mrb_usb_device_set_console_mirror(mrb_state *mrb, mrb_value klass)
{
  mrb_bool enabled;
  mrb_get_args(mrb, "b", &enabled);
  usb_device_set_console_mirror(enabled);
  return mrb_bool_value(enabled);
}

void
mrb_picoruby_usb_device_gem_init(mrb_state *mrb)
{
  struct RClass *module_USB = mrb_define_module_id(mrb, MRB_SYM(USB));

  struct RClass *module_Device = mrb_define_module_under_id(mrb, module_USB, MRB_SYM(Device));

  mrb_define_module_function_id(mrb, module_Device, MRB_SYM(task), mrb_usb_device_task,
                                MRB_ARGS_NONE());
  mrb_define_module_function_id(mrb, module_Device, MRB_SYM_Q(connected),
                                mrb_usb_device_connected, MRB_ARGS_NONE());
  mrb_define_module_function_id(mrb, module_Device, MRB_SYM(read_nonblock),
                                mrb_usb_device_read_nonblock, MRB_ARGS_REQ(1));
  mrb_define_module_function_id(mrb, module_Device, MRB_SYM(write), mrb_usb_device_write,
                                MRB_ARGS_REQ(1));
  mrb_define_module_function_id(mrb, module_Device, MRB_SYM_E(console_mirror),
                                mrb_usb_device_set_console_mirror, MRB_ARGS_REQ(1));
}

void
mrb_picoruby_usb_device_gem_final(mrb_state *mrb)
{
}

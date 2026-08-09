#include "usb_device.h"

#if defined(PICORB_VM_MRUBY)

#include "mruby/usb_device.c"

#else

#error "picoruby-usb-device only supports mruby VM"

#endif

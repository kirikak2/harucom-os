#ifndef MIDI_GLUE_H_
#define MIDI_GLUE_H_

/* Have the USB stacks run the MIDI gems (see midi_glue.c). Call before
 * usb_host_init(), so the handler runs them from its first event. */
void midi_glue_init(void);

#endif /* MIDI_GLUE_H_ */

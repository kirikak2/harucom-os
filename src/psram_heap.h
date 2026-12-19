#ifndef PSRAM_HEAP_H
#define PSRAM_HEAP_H

#include <stddef.h>

/*
 * A C heap in PSRAM, for buffers that do not fit the few kilobytes of
 * SRAM newlib's malloc has (the space between .bss and the core 0 stack).
 *
 * Only for memory that Core 0 touches in task context: PSRAM shares the
 * QMI bus with flash and is unreachable while flash is programmed, and
 * Core 1 (DVI) must not read it at all. Not for DMA or USB transfer
 * buffers. Not thread safe, like the rest of Core 0's task context.
 */

/* Hand the heap its pool (8-byte aligned). Call once, after psram_init. */
void psram_heap_init(void *pool, size_t size);

void *psram_heap_malloc(size_t size);
void *psram_heap_calloc(size_t count, size_t size);
void *psram_heap_realloc(void *ptr, size_t size);
void psram_heap_free(void *ptr);

#endif /* PSRAM_HEAP_H */

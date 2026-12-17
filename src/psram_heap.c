/*
 * C heap in PSRAM (see psram_heap.h), a second estalloc pool next to the
 * mruby heap.
 */

#include <stdio.h>
#include <string.h>

#include "estalloc.h"
#include "psram_heap.h"

/* est_realloc is wrapped (alloc_diagnostics.c) to report mruby heap
 * failures; this pool reports its own. */
extern void *__real_est_realloc(ESTALLOC *est, void *ptr, unsigned int size);

static ESTALLOC *heap = NULL;

void
psram_heap_init(void *pool, size_t size)
{
  heap = est_init(pool, (unsigned int)size);
}

void *
psram_heap_realloc(void *ptr, size_t size)
{
  if (heap == NULL) return NULL;
  if (size == 0) {
    est_free(heap, ptr);
    return NULL;
  }
  void *result = __real_est_realloc(heap, ptr, (unsigned int)size);
  if (result == NULL) {
    printf("psram heap alloc failed: %u bytes\n", (unsigned)size);
  }
  return result;
}

void *
psram_heap_malloc(size_t size)
{
  return psram_heap_realloc(NULL, size);
}

void *
psram_heap_calloc(size_t count, size_t size)
{
  if (size != 0 && count > (size_t)-1 / size) return NULL;
  void *p = psram_heap_malloc(count * size);
  if (p) memset(p, 0, count * size);
  return p;
}

void
psram_heap_free(void *ptr)
{
  if (heap == NULL || ptr == NULL) return;
  est_free(heap, ptr);
}

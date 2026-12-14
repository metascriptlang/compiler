#ifndef MS_ALLOCATOR_INTERNALS_H
#define MS_ALLOCATOR_INTERNALS_H

#include "allocatorLayout.h"

static inline msHeapChunk* msHeapPage(void* p) {
    return (msHeapChunk*)((uintptr_t)p & ~((uintptr_t)MS_HEAP_PAGE_SIZE - 1));
}

#endif

#include "runtime/allocator.h"

#if MS_HEAP_ENABLED && !MS_HEAP_USE_MALLOC && !MS_HEAP_THREADS && !defined(__wasm__) && !defined(MS_HEAP_PROBE_PAGES)

#include <stdint.h>

_Static_assert((MS_HEAP_PAGE_SIZE & (MS_HEAP_PAGE_SIZE - 1)) == 0,
	"heap page size must be a power of two");

#ifndef MS_ARENA_SIZE
#define MS_ARENA_SIZE (256 * 1024)
#endif

_Static_assert(MS_ARENA_SIZE / MS_HEAP_PAGE_SIZE >= MS_HEAP_MIN_PAGES + 1,
	"MS_ARENA_SIZE must hold MS_HEAP_MIN_PAGES and allocator metadata");

_Alignas(MS_HEAP_PAGE_SIZE) static unsigned char msHeapPageStorage[MS_ARENA_SIZE];
static size_t msHeapPagePosition;

void* msHeapTryAllocPages(size_t bytes) {
	if (bytes == 0 || bytes > SIZE_MAX - (MS_HEAP_PAGE_SIZE - 1)) return NULL;
	bytes = (bytes + MS_HEAP_PAGE_SIZE - 1) & ~(size_t)(MS_HEAP_PAGE_SIZE - 1);
	if (bytes > sizeof(msHeapPageStorage) - msHeapPagePosition) return NULL;
	void* p = msHeapPageStorage + msHeapPagePosition;
	msHeapPagePosition += bytes;
	return p;
}

void msHeapDeallocPages(void* p, size_t bytes) {
	if (bytes > SIZE_MAX - (MS_HEAP_PAGE_SIZE - 1)) __builtin_trap();
	bytes = (bytes + MS_HEAP_PAGE_SIZE - 1) & ~(size_t)(MS_HEAP_PAGE_SIZE - 1);
	uintptr_t base = (uintptr_t)msHeapPageStorage;
	uintptr_t start = (uintptr_t)p;
	if (start >= base && start - base <= msHeapPagePosition &&
		bytes == msHeapPagePosition - (start - base)) {
		msHeapPagePosition = start - base;
	}
}

void msHeapResetPages(void) {
	msHeapPagePosition = 0;
}

#endif

#ifndef MS_ALLOCATOR_INTERNALS_H
#define MS_ALLOCATOR_INTERNALS_H

#include "allocatorLayout.h"

static inline msHeapChunk* msHeapPage(void* p) {
    return (msHeapChunk*)((uintptr_t)p & ~((uintptr_t)MS_HEAP_PAGE_SIZE - 1));
}


static inline msHeapHandle* msHeapOwnerOf(msHeapRegion* a) {
    return (msHeapHandle*)((unsigned char*)a - offsetof(msHeapHandle, region));
}

static inline uintptr_t msHeapHomeMark(msHeapSmall* chunk) {
    return (uintptr_t)chunk ^ (uintptr_t)0x9e3779b97f4a7c15u;
}

#define MS_HEAP_EMPTIED_END ((msHeapSmall*)1)

MS_HEAP_API int msHeapShelveEmptied(msHeapRegion* a, int keepHeads, size_t most);
#if !MS_HEAP_THREADS
MS_HEAP_API extern msHeapHandle msHeapOnly;
#endif

/* The region index asks for its slab pages here: under MS_HEAP_USE_MALLOC no page source is linked and the slab is never asked for. */
static inline void* msHeapSlabPages(size_t bytes) {
#if MS_HEAP_USE_MALLOC
    (void)bytes;
    return NULL;
#else
    return msHeapTryAllocPages(bytes);
#endif
}

/* The region's trunk set, free-chunk index and metadata slab: std/core/system/heap/regionIndex.cms. */
MS_HEAP_API size_t msHeapRound(size_t size, size_t alignment);
MS_HEAP_API int msHeapContains(msHeapRegion* a, uintptr_t address);
MS_HEAP_API void msHeapInclude(msHeapRegion* a, uintptr_t address);
MS_HEAP_API void msHeapExclude(msHeapRegion* a, uintptr_t address);
MS_HEAP_API size_t msHeapSearchMapping(size_t size, unsigned* fl, unsigned* sl);
MS_HEAP_API void msHeapInsertBig(msHeapRegion* a, msHeapBig* chunk);
MS_HEAP_API void msHeapRemoveBigHead(msHeapRegion* a, msHeapBig* chunk, unsigned fl, unsigned sl);
MS_HEAP_API void msHeapRemoveBig(msHeapRegion* a, msHeapBig* chunk);
MS_HEAP_API msHeapBig* msHeapFindBig(msHeapRegion* a, unsigned fl, unsigned sl, unsigned* foundFl, unsigned* foundSl);
MS_HEAP_API void msHeapSetNextPrevSize(msHeapBig* chunk, uintptr_t address);
MS_HEAP_API void msHeapUpdateNext(msHeapRegion* a, msHeapBig* chunk);
MS_HEAP_API msHeapBig* msHeapSplit(msHeapRegion* a, msHeapBig* chunk, size_t size);

#endif

#ifndef MS_ALLOCATOR_INTERNALS_H
#define MS_ALLOCATOR_INTERNALS_H

#include "allocatorLayout.h"

static inline msHeapChunk* msHeapPage(void* p) {
    return (msHeapChunk*)((uintptr_t)p & ~((uintptr_t)MS_HEAP_PAGE_SIZE - 1));
}


#if MS_HEAP_THREADS
/* A thread's region is thread-local storage by value, std/core/system/heap/regionIndex.cms; its handle, which chunks name as their owner and which carries the inbox, is the region's regionHandle, null until the thread first takes or frees. */
MS_HEAP_API extern _Thread_local msHeapRegion msHeapThreadRegion;
static inline msHeapHandle* msHeapCurrentHandle(void) { return msHeapThreadRegion.regionHandle; }
static inline msHeapHandle* msHeapOwnerOf(msHeapRegion* a) { return a->regionHandle; }
#else
static inline msHeapHandle* msHeapOwnerOf(msHeapRegion* a) {
    return (msHeapHandle*)((unsigned char*)a - offsetof(msHeapHandle, region));
}
#endif

static inline uintptr_t msHeapHomeMark(msHeapSmall* chunk) {
    return (uintptr_t)chunk ^ (uintptr_t)0x9e3779b97f4a7c15u;
}

static inline size_t msHeapCellOffsetOf(msHeapSmall* chunk, void* cell) {
    return (uintptr_t)cell - (uintptr_t)chunk->data;
}
static inline uint32_t msHeapHandedOut(msHeapSmall* chunk) { return __atomic_load_n(&chunk->acc, __ATOMIC_RELAXED); }
static inline void msHeapSetAcc(msHeapSmall* chunk, uint16_t acc) { __atomic_store_n(&chunk->acc, acc, __ATOMIC_RELAXED); }
static inline msHeapHandle* msHeapOwnerRead(msHeapChunk* base) { return __atomic_load_n(&base->owner, __ATOMIC_RELAXED); }

static inline int msHeapNotCellSize(size_t size) {
    _Static_assert(MS_HEAP_ALIGN == 16, "the rotate by 4 below divides by MS_HEAP_ALIGN");
    size_t rest = size - MS_HEAP_ALIGN;
    return (rest >> 4 | rest << (sizeof(size_t) * 8 - 4)) > MS_HEAP_SMALL_ROOM / MS_HEAP_ALIGN - 1;
}

/* A free of a block whose chunk another thread owns claims the block before it sends the address: a small cell's second
 * word goes to its chunk's sent mark, a big chunk's state word from in use to sent. Each answers 0 for a block already
 * freed or sent, which the freeing thread refuses. */
static inline int msHeapClaimCell(msHeapSmall* chunk, msHeapCell* cell) {
    uintptr_t home = msHeapHomeMark(chunk), seen = msHeapMarkOf(cell);
    return !(seen == home || seen == ~home ||
             !__atomic_compare_exchange_n(&cell->mark, &seen, ~home, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED));
}
static inline int msHeapClaimBig(msHeapBig* chunk) {
    size_t inUse = MS_HEAP_BIG_IN_USE;
    return __atomic_compare_exchange_n(&chunk->zeroed, &inUse, MS_HEAP_BIG_SENT, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED);
}

#define MS_HEAP_EMPTIED_END ((msHeapSmall*)1)

MS_HEAP_API int msHeapShelveEmptied(msHeapRegion* a, int keepHeads, size_t most);
#if !MS_HEAP_THREADS
#if MS_HEAP_USE_MALLOC
static inline msHeapRegion* msHeapOnlyRegion(void) { __builtin_trap(); }
#else
MS_HEAP_API extern msHeapHandle msHeapOnly;
static inline msHeapRegion* msHeapOnlyRegion(void) { return MS_HEAP_REGION(&msHeapOnly); }
#endif
#endif

/* The small-chunk lists' unlink and the shelving of one chunk, called by the idle return kept in allocator.c: std/core/system/heap/regionIndex.cms. */
MS_HEAP_API void msHeapRemoveSmall(msHeapRegion* a, msHeapSmall* chunk);
MS_HEAP_API void msHeapShelveSmall(msHeapRegion* a, msHeapSmall* chunk);
MS_HEAP_API void msHeapCheckFree(msHeapSmall* chunk, msHeapCell* cell);
#define msHeapTakeTracked msHeapRegionTakeTracked
MS_HEAP_API void* msHeapTakeTracked(size_t size, int* zeroed);
#if MS_HEAP_THREADS
/* A thread's region comes from, and goes back to, the pool of retired handles that allocator.c keeps under its lock. */
MS_HEAP_API void msHeapReleaseRegion(void);
extern void msThreadAttach(void);
#if MS_HEAP_USE_MALLOC
static inline msHeapHandle* msHeapPoolPop(void) { __builtin_trap(); }
static inline void msHeapPoolPush(msHeapHandle* handle) { (void)handle; __builtin_trap(); }
#else
MS_HEAP_API msHeapHandle* msHeapPoolPop(void);
MS_HEAP_API void msHeapPoolPush(msHeapHandle* handle);
#endif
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


/* The big-chunk path asks the page layer and the kept idle code through these, so a build with no page layer or idle code linked (MS_HEAP_USE_MALLOC) has no undefined call. */
#if MS_HEAP_USE_MALLOC
static inline void* msHeapTryPages(size_t bytes) { (void)bytes; return NULL; }
static inline void* msHeapAllocPages(size_t bytes) { (void)bytes; msHeapOutOfMemory(); }
static inline void msHeapReleasePages(void* p, size_t bytes) { (void)p; (void)bytes; }
static inline int msHeapRearmPages(void* p, size_t bytes) { (void)p; (void)bytes; return 0; }
#else
static inline void* msHeapTryPages(size_t bytes) { return msHeapTryAllocPages(bytes); }
static inline void* msHeapAllocPages(size_t bytes) {
    void* p = msHeapTryAllocPages(bytes);
    if (!p) msHeapOutOfMemory();
    return p;
}
static inline void msHeapReleasePages(void* p, size_t bytes) { msHeapDeallocPages(p, bytes); }
#if MS_HEAP_THREADS
static inline int msHeapRearmPages(void* p, size_t bytes) { return msHeapReusePages(p, bytes); }
#endif
#endif

static inline void* msHeapBigData(msHeapBig* chunk) { return chunk->data; }

/* The big-chunk path and the clock, with the region index in one module so the C compiler inlines them as it did here: std/core/system/heap/regionIndex.cms. */
MS_HEAP_API msHeapBig* msHeapGetBig(msHeapRegion* a, size_t size);
MS_HEAP_API msHeapBig* msHeapGetBigShelving(msHeapRegion* a, size_t size, size_t turnMost, size_t releaseMost);
MS_HEAP_API void msHeapReleaseBigSince(msHeapRegion* a, msHeapBig* chunk, int64_t since);
MS_HEAP_API void msHeapReleaseBig(msHeapRegion* a, msHeapBig* chunk);
MS_HEAP_API void msHeapDeallocBig(msHeapRegion* a, msHeapBig* chunk);

#if MS_HEAP_THREADS
#if !defined(_WIN32)
#include <time.h>
#if defined(CLOCK_MONOTONIC_COARSE)
#define MS_HEAP_CLOCK CLOCK_MONOTONIC_COARSE
#elif defined(CLOCK_MONOTONIC_RAW_APPROX)
#define MS_HEAP_CLOCK CLOCK_MONOTONIC_RAW_APPROX
#else
#define MS_HEAP_CLOCK CLOCK_MONOTONIC
#endif
#endif
#ifndef MS_HEAP_CLOCK_EVERY
#define MS_HEAP_CLOCK_EVERY 64
#endif

static inline int64_t* msHeapUnusedSince(msHeapBig* chunk) { return (int64_t*)chunk->data; }
MS_HEAP_API int64_t msHeapReadClock(msHeapRegion* a);
MS_HEAP_API int64_t msHeapUnusedNow(void);
MS_HEAP_API int msHeapReturnable(msHeapRegion* a, msHeapBig* chunk);
MS_HEAP_API int msHeapFreeDiscarded(msHeapRegion* a, uintptr_t address);
MS_HEAP_API void msHeapInsertUnused(msHeapRegion* a, msHeapBig* chunk, int64_t since);
MS_HEAP_API void msHeapRearmDiscarded(msHeapRegion* a, msHeapBig* chunk, size_t bytes);
static inline void msHeapRearm(msHeapRegion* a, msHeapBig* chunk, size_t bytes) {
    if (__builtin_expect(chunk->zeroed & MS_HEAP_DISCARDED, 0)) msHeapRearmDiscarded(a, chunk, bytes);
}

/* Kept in allocator.c, called by the big-chunk path. */
MS_HEAP_API int msHeapReleaseEmpty(msHeapRegion* a, size_t most);
MS_HEAP_API void msHeapReturnOldAt(msHeapRegion* a, int64_t now, size_t most);
MS_HEAP_API void msHeapReleaseHuge(void* p, size_t bytes);
#if MS_HEAP_USE_MALLOC
static inline void msHeapOldReturn(msHeapRegion* a, int64_t now, size_t most) { (void)a; (void)now; (void)most; }
static inline void msHeapHugeRelease(void* p, size_t bytes) { (void)p; (void)bytes; }
#else
static inline void msHeapOldReturn(msHeapRegion* a, int64_t now, size_t most) { msHeapReturnOldAt(a, now, most); }
static inline void msHeapHugeRelease(void* p, size_t bytes) { msHeapReleaseHuge(p, bytes); }
#endif
#else
#define msHeapUnusedNow() 0
#define msHeapInsertUnused(a, chunk, since) msHeapInsertBig(a, chunk)
#define msHeapRearm(a, chunk, bytes) ((void)0)
MS_HEAP_API int msHeapReleaseEmpty(msHeapRegion* a, size_t most);
#endif
#if MS_HEAP_THREADS && !MS_HEAP_USE_MALLOC
/* Read by the allocator guards: the pool of retired handles, one turn of the return, one turn of the empty-chunk ageing. */
MS_HEAP_API extern msHeapHandle* msHeapRetired;
MS_HEAP_API void msHeapReturn(msHeapRegion* a, int64_t now);
MS_HEAP_API int msHeapAgeEmpties(msHeapRegion* a, int64_t now, size_t most);
#endif
#if MS_HEAP_USE_MALLOC
static inline int msHeapEmptyRelease(msHeapRegion* a, size_t most) { (void)a; (void)most; return 0; }
#else
static inline int msHeapEmptyRelease(msHeapRegion* a, size_t most) { return msHeapReleaseEmpty(a, most); }
#endif
/* A small chunk's relist and its note in the emptied list, called by the receive side and the gained-room step: std/core/system/heap/regionIndex.cms. */
MS_HEAP_API void msHeapRelistSmall(msHeapRegion* a, msHeapSmall* chunk);
MS_HEAP_API void msHeapNoteEmptied(msHeapRegion* a, msHeapSmall* chunk);

static inline uintptr_t msHeapSentMark(msHeapSmall* chunk) { return ~msHeapHomeMark(chunk); }

static inline void* msHeapSmallData(msHeapSmall* chunk) { return chunk->data; }

static inline __attribute__((always_inline)) void msHeapGainedRoom(msHeapRegion* a, msHeapSmall* chunk, size_t size, uint32_t before) {
    /* rtx 2026-11-22: from 128 B a bump take costs 6.4 ns against 11.1 off the list, below it the list wins (32 B 2.06 against 2.84). */
    if (__builtin_expect(chunk->free == MS_HEAP_SMALL_ROOM, 0) && size >= MS_HEAP_BUMP_AGAIN_CELL) {
        chunk->freeList = NULL;
        __atomic_store_n(&chunk->acc, 0, __ATOMIC_RELAXED);
        chunk->bumpZeroed = 0;
    }
    if (before < size) msHeapRelistSmall(a, chunk);
    else if (chunk->free == MS_HEAP_SMALL_ROOM && chunk != a->small[size / MS_HEAP_ALIGN]) msHeapNoteEmptied(a, chunk);
}


#if MS_HEAP_THREADS
/* The receive side, the batches and the remote send's slow path, with the region index in one module: std/core/system/heap/regionIndex.cms. */
MS_HEAP_API int msHeapReceive(msHeapRegion* a, size_t most);
MS_HEAP_API void msHeapPostBatches(msHeapHandle* here);
MS_HEAP_API void msHeapDropBatches(msHeapHandle* here, size_t keep);
MS_HEAP_API void msHeapSendFreeSlow(msHeapHandle* here, msHeapHandle* owner, void* p, size_t bytes);

static inline size_t msHeapOpenSlot(msHeapHandle* owner) {
    return (size_t)(((uint64_t)(uintptr_t)owner / MS_HEAP_PAGE_SIZE * 0x9e3779b97f4a7c15u) >> 61);
}

static inline void** msHeapBatchBlocks(msHeapBatch* batch) { return batch->blocks; }

static inline msHeapBatch** msHeapReturnedOf(msHeapHandle* here) { return &here->returned; }

static inline __attribute__((always_inline)) void msHeapSendFree(msHeapHandle* here, msHeapHandle* owner, void* p, size_t bytes) {
    msHeapBatch* batch = here->open[msHeapOpenSlot(owner)];
    if (__builtin_expect(batch && batch->owner == owner && batch->count + 1 < MS_HEAP_BATCH_BLOCKS &&
                         here->heldBytes + bytes < MS_HEAP_REMOTE_BATCH_BYTES, 1)) {
        batch->blocks[batch->count++] = p;
        batch->bytes += bytes;
        here->heldBytes += bytes;
        return;
    }
    msHeapSendFreeSlow(here, owner, p, bytes);
}
#endif

#endif

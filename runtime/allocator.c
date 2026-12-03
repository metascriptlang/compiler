#include "allocator.h"
#include "runtime/core/errorf.h"

#if MS_HEAP_ENABLED

#include <stdint.h>

static inline __attribute__((always_inline)) size_t msHeapProduct(size_t count, size_t size) {
    if ((count | size) <= SIZE_MAX >> (sizeof(size_t) * 4)) return count * size;
    if (size && count > SIZE_MAX / size) msHeapOutOfMemory();
    return count * size;
}

#if MS_HEAP_USE_MALLOC && MS_HEAP_THREADS

#include <stdlib.h>
#include <stdio.h>

typedef struct { uint64_t tag; uint64_t size; } msHeapPairing;
#define MS_HEAP_PAIRING_TAG 0x6d734865617054aaull

static void* msHeapTag(msHeapPairing* block, size_t size) {
    if (!block) msHeapOutOfMemory();
    block->tag = MS_HEAP_PAIRING_TAG;
    block->size = size;
    return block + 1;
}

static msHeapPairing* msHeapUntag(void* p) {
    msHeapPairing* block = (msHeapPairing*)p - 1;
    if (block->tag != MS_HEAP_PAIRING_TAG) {
        msErrorf("Error: msHeapFree of %p, which the managed allocator did not allocate\n", p);
        abort();
    }
    block->tag = 0;
    return block;
}

extern void msThreadAttach(void);
static _Thread_local int msHeapAttached;

static void* msHeapTagHere(msHeapPairing* block, size_t size) {
    if (!msHeapAttached) {
        msHeapAttached = 1;
        msThreadAttach();
    }
    return msHeapTag(block, size);
}

void* msHeapAlloc(size_t size) {
    if (size > SIZE_MAX - sizeof(msHeapPairing)) msHeapOutOfMemory();
    return msHeapTagHere(malloc(sizeof(msHeapPairing) + size), size);
}

void* msHeapCalloc(size_t count, size_t size) {
    size_t bytes = msHeapProduct(count, size);
    if (bytes > SIZE_MAX - sizeof(msHeapPairing)) msHeapOutOfMemory();
    return msHeapTagHere(calloc(sizeof(msHeapPairing) + bytes, 1), bytes);
}

void* msHeapAlloc0(size_t size) { return msHeapCalloc(1, size); }

void* msHeapRealloc(void* p, size_t oldSize, size_t newSize) {
    (void)oldSize;
    if (!newSize) {
        if (p) free(msHeapUntag(p));
        return NULL;
    }
    if (newSize > SIZE_MAX - sizeof(msHeapPairing)) msHeapOutOfMemory();
    msHeapPairing* block = p ? msHeapUntag(p) : NULL;
    return msHeapTagHere(realloc(block, sizeof(msHeapPairing) + newSize), newSize);
}

void* msHeapRealloc0(void* p, size_t oldSize, size_t newSize) {
    unsigned char* result = msHeapRealloc(p, oldSize, newSize);
    if (newSize > oldSize) __builtin_memset(result + oldSize, 0, newSize - oldSize);
    return result;
}

void msHeapFree(void* p) { if (p) free(msHeapUntag(p)); }
void msHeapReset(void) {}
void msHeapThreadRelease(void) { msHeapAttached = 0; }
void msHeapThreadFlush(void) {}
#if MS_HEAP_THREADS
void msHeapReturnIdle(void) {}
void msHeapReturnUnused(void) {}
int msHeapIdleWaitMs(int waitMs) { return waitMs; }
#endif

#elif MS_HEAP_USE_MALLOC

#include <stdlib.h>

void* msHeapAlloc(size_t size) {
    void* p = malloc(size);
    if (!p && size) msHeapOutOfMemory();
    return p;
}

void* msHeapCalloc(size_t count, size_t size) {
    size_t bytes = msHeapProduct(count, size);
    void* p = calloc(bytes, 1);
    if (!p && bytes) msHeapOutOfMemory();
    return p;
}

void* msHeapRealloc(void* p, size_t oldSize, size_t newSize) {
    (void)oldSize;
    void* result = realloc(p, newSize);
    if (!result && newSize) msHeapOutOfMemory();
    return result;
}

void* msHeapRealloc0(void* p, size_t oldSize, size_t newSize) {
    unsigned char* result = msHeapRealloc(p, oldSize, newSize);
    if (newSize > oldSize) __builtin_memset(result + oldSize, 0, newSize - oldSize);
    return result;
}

void msHeapFree(void* p) { free(p); }
void msHeapReset(void) {}
void msHeapThreadRelease(void) {}
void msHeapThreadFlush(void) {}
#if MS_HEAP_THREADS
void msHeapReturnIdle(void) {}
void msHeapReturnUnused(void) {}
int msHeapIdleWaitMs(int waitMs) { return waitMs; }
#endif

#else

#if MS_HEAP_THREADS
#include <string.h>
#define msHeapZero(p, size) memset((p), 0, (size))
#define msHeapCopy(dest, source, size) memcpy((dest), (source), (size))
#else
static void msHeapZero(void* p, size_t size) {
    unsigned char* out = p;
    for (size_t i = 0; i < size; ++i) out[i] = 0;
}

static void msHeapCopy(void* dest, const void* source, size_t size) {
    unsigned char* out = dest;
    const unsigned char* in = source;
    for (size_t i = 0; i < size; ++i) out[i] = in[i];
}
#endif

enum {
    MS_HEAP_ALIGN = 16,
    MS_HEAP_FL_OFFSET = 6,
    MS_HEAP_FL_COUNT = 24,
    MS_HEAP_SL_COUNT = 32,
    MS_HEAP_TRUNK_SHIFT = 9,
    MS_HEAP_TRUNK_BITS = 512,
    MS_HEAP_WORD_BITS = sizeof(uintptr_t) * 8,
    MS_HEAP_SMALL_CLASSES = MS_HEAP_PAGE_SIZE / MS_HEAP_ALIGN,
    MS_HEAP_REMOTE_BATCH_BYTES = 16384,
    MS_HEAP_BATCH_CELL = 512,
    MS_HEAP_RECEIVE_BLOCKS = 512,
    MS_HEAP_OPEN_BATCHES = 8,
    MS_HEAP_DISCARD_MIN_BYTES = 65536,
    MS_HEAP_RETURN_AFTER_MS = 10000,
    MS_HEAP_RETURN_STEP_MS = 1000,
    MS_HEAP_TURN_CELLS = 16384,
    MS_HEAP_TAKE_POPS = 64,
    MS_HEAP_BUMP_AGAIN_CELL = 128,
    MS_HEAP_TURN_PAGES = 4096
};

#define MS_HEAP_MAX_BIG (((size_t)1 << 30) - ((size_t)1 << 24))
#define MS_HEAP_SPREAD_STEP 64u
#define MS_HEAP_SPREAD_SLOTS 64u
#define MS_HEAP_SPREAD_STRIDE 27u

_Static_assert(MS_HEAP_MIN_PAGES > 0, "MS_HEAP_MIN_PAGES must be positive");
_Static_assert(MS_HEAP_MIN_PAGES <= MS_HEAP_MAX_BIG / MS_HEAP_PAGE_SIZE,
               "MS_HEAP_MIN_PAGES exceeds the chunk matrix");

typedef struct msHeapRegion msHeapRegion;
typedef struct msHeapHandle msHeapHandle;
typedef struct msHeapBig msHeapBig;
typedef struct msHeapSmall msHeapSmall;
typedef struct msHeapCell msHeapCell;
typedef struct msHeapTrunk msHeapTrunk;
typedef struct msHeapSlab msHeapSlab;
typedef struct msHeapBatch msHeapBatch;

typedef struct {
    size_t prevSize;
    size_t size;
    msHeapHandle* owner;
} msHeapChunk;

/* A big chunk's state: MS_HEAP_ZEROED when every byte past its header reads zero;
 * MS_HEAP_DISCARDED when a free chunk's pages past its first went back to the OS and must be
 * reused before they are touched. A discarded chunk is never zeroed, and joins only discarded
 * chunks: joined to a dirty one, either the dirty pages stay resident or the discarded ones are
 * accounted again (macOS charges every reused page, touched or not). */
enum { MS_HEAP_ZEROED = 1, MS_HEAP_DISCARDED = 2 };

struct msHeapBig {
    msHeapChunk base;
    msHeapBig* next;
    msHeapBig* prev;
    size_t zeroed;
    _Alignas(16) unsigned char data[];
};

struct msHeapCell {
    msHeapCell* next;
    uintptr_t mark;
};

_Static_assert(sizeof(msHeapCell) <= MS_HEAP_ALIGN, "a free cell's link and mark must fit the smallest cell");

struct msHeapSmall {
    msHeapChunk base;
    msHeapSmall* next;
    msHeapSmall* prev;
    msHeapCell* freeList;
    msHeapSmall* emptiedNext;
    uint32_t free;
    uint16_t acc;
    uint16_t bumpZeroed;
    _Alignas(16) unsigned char data[];
};

_Static_assert(sizeof(msHeapSmall) == (sizeof(void*) == 8 ? 64 : 48), "a small chunk header costs a cell in classes that divide the page evenly");
_Static_assert(MS_HEAP_PAGE_SIZE <= UINT16_MAX, "a small chunk's acc count is 16 bits");

#define MS_HEAP_SMALL_ROOM (MS_HEAP_PAGE_SIZE - sizeof(msHeapSmall))

_Static_assert(MS_HEAP_SMALL_ROOM % MS_HEAP_ALIGN == 0, "a size at most MS_HEAP_SMALL_ROOM rounds to a cell size without leaving the small classes");

/* A big chunk handed out holds MS_HEAP_BIG_IN_USE in `zeroed`, which a free chunk uses for its zero
 * and discard flags and a release clears; a thread freeing a chunk it does not own swaps it to
 * MS_HEAP_BIG_SENT before it sends the address, so of two frees only one gets through, whichever
 * threads made them. The owner writes the word only atomically while the chunk is handed out. */
enum { MS_HEAP_BIG_IN_USE = 4, MS_HEAP_BIG_SENT = 8 };

/* Another thread reads a chunk header's size and owner when it frees or resizes a block of the
 * chunk; the owner writes them atomically so that a free racing the owner's reuse of the header is
 * refused rather than read torn. */
static inline size_t msHeapSizeOf(msHeapChunk* base) { return __atomic_load_n(&base->size, __ATOMIC_RELAXED); }
static inline void msHeapSetSize(msHeapChunk* base, size_t size) { __atomic_store_n(&base->size, size, __ATOMIC_RELAXED); }
static inline void msHeapSetOwner(msHeapChunk* base, msHeapHandle* owner) { __atomic_store_n(&base->owner, owner, __ATOMIC_RELAXED); }

static inline size_t msHeapBigState(msHeapBig* chunk) { return __atomic_load_n(&chunk->zeroed, __ATOMIC_RELAXED); }
static inline void msHeapSetBigState(msHeapBig* chunk, size_t state) { __atomic_store_n(&chunk->zeroed, state, __ATOMIC_RELAXED); }
static inline uintptr_t msHeapMarkOf(msHeapCell* cell) { return __atomic_load_n(&cell->mark, __ATOMIC_RELAXED); }
static inline void msHeapSetMark(msHeapCell* cell, uintptr_t mark) { __atomic_store_n(&cell->mark, mark, __ATOMIC_RELAXED); }

struct msHeapTrunk {
    msHeapTrunk* next;
    uintptr_t key;
    uintptr_t bits[MS_HEAP_TRUNK_BITS / MS_HEAP_WORD_BITS];
};

struct msHeapSlab {
    size_t remaining;
    size_t acc;
    msHeapSlab* next;
};

struct msHeapRegion {
    msHeapSmall* small[MS_HEAP_SMALL_CLASSES];
    msHeapSmall* empties;
    msHeapSmall* agedEmpties;
    msHeapSmall* emptied;
    uint32_t flBitmap;
    uint32_t slBitmap[MS_HEAP_FL_COUNT];
    msHeapBig* matrix[MS_HEAP_FL_COUNT][MS_HEAP_SL_COUNT];
    msHeapSlab* metadata;
    msHeapTrunk* starts[256];
    size_t occupied;
    size_t nextChunkSize;
    size_t lastSize;
    int blockChunkGrowth;
    uint32_t spreadSeq;
#if MS_HEAP_THREADS
    int64_t returnDue;
    int64_t agedSince;
    int64_t clockMs;
    int64_t stampMs;
    uint32_t clockLeft;
    msHeapBatch* received;
    size_t receivedAt;
#endif
};

/* Blocks a thread frees in memory it does not own, gathered for their owner. The freeing thread
 * writes only the batch, never the blocks, so the owner alone decides whether each is in use. */
struct msHeapBatch {
    msHeapBatch* next;
    msHeapBatch** home;
    msHeapHandle* owner;
    size_t count;
    size_t bytes;
    void* blocks[];
};

/* A batch is one small cell of its sender's region, as Scudo's batches are blocks of a size class
 * of their own (SC1): a thread freeing for many owners in turn posts many part-filled batches, and a
 * page each would cost the process a page per few addresses. */
#define MS_HEAP_BATCH_BLOCKS ((MS_HEAP_BATCH_CELL - sizeof(msHeapBatch)) / sizeof(void*))
_Static_assert(MS_HEAP_OPEN_BATCHES == 8, "msHeapSendFree hashes an owner into 3 bits");

struct msHeapHandle {
    msHeapBatch* inbox;
    msHeapBatch* returned;
    msHeapBatch* idle;
    msHeapBatch* open[MS_HEAP_OPEN_BATCHES];
    size_t heldBytes;
    msHeapHandle* nextRetired;
    msHeapRegion region;
};

#define MS_HEAP_REGION(handle) (&(handle)->region)

_Static_assert(offsetof(msHeapBig, data) + (MS_HEAP_SPREAD_SLOTS - 1) * MS_HEAP_SPREAD_STEP < MS_HEAP_PAGE_SIZE,
               "a spread big payload must start in its chunk's first page, where msHeapPage finds the header");

static msHeapHandle* msHeapOwnerOf(msHeapRegion* a) {
    return (msHeapHandle*)((unsigned char*)a - offsetof(msHeapHandle, region));
}

static size_t msHeapRound(size_t size, size_t alignment) {
    if (size > SIZE_MAX - (alignment - 1)) msHeapOutOfMemory();
    return (size + alignment - 1) & ~(alignment - 1);
}

static void* msHeapAllocPages(size_t bytes) {
    void* p = msHeapTryAllocPages(bytes);
    if (!p) msHeapOutOfMemory();
    return p;
}

#if MS_HEAP_THREADS

#include <stdio.h>
#include <stdlib.h>

#if defined(_WIN32)
#include <windows.h>
static SRWLOCK msHeapSharedLock = SRWLOCK_INIT;
#define msHeapLock() AcquireSRWLockExclusive(&msHeapSharedLock)
#define msHeapUnlock() ReleaseSRWLockExclusive(&msHeapSharedLock)
#else
#include <pthread.h>
static pthread_mutex_t msHeapSharedLock = PTHREAD_MUTEX_INITIALIZER;
#define msHeapLock() pthread_mutex_lock(&msHeapSharedLock)
#define msHeapUnlock() pthread_mutex_unlock(&msHeapSharedLock)
#endif

static msHeapHandle* msHeapRetired;
static msHeapHandle msHeapUnattached;
static _Thread_local msHeapHandle* msHeapCurrent = &msHeapUnattached;

extern void msThreadAttach(void);

static msHeapHandle* msHeapAcquire(void) {
    msHeapLock();
    msHeapHandle* handle = msHeapRetired;
    if (handle) msHeapRetired = handle->nextRetired;
    msHeapUnlock();
    if (!handle) {
        handle = msHeapAllocPages(msHeapRound(sizeof(msHeapHandle), MS_HEAP_PAGE_SIZE));
        msHeapZero(handle, sizeof(*handle));
    }
    handle->nextRetired = NULL;
    msHeapCurrent = handle;
    msThreadAttach();
    return handle;
}

static inline msHeapRegion* msHeapHere(void) {
    msHeapHandle* handle = msHeapCurrent;
    if (__builtin_expect(handle == &msHeapUnattached, 0)) handle = msHeapAcquire();
    return MS_HEAP_REGION(handle);
}

static void msHeapPostBatches(msHeapHandle* here);

void msHeapThreadFlush(void) {
    if (msHeapCurrent != &msHeapUnattached) msHeapPostBatches(msHeapCurrent);
}

void msHeapThreadRelease(void) {
    msHeapHandle* handle = msHeapCurrent;
    if (handle == &msHeapUnattached) return;
    msHeapReturnIdle();
    MS_HEAP_REGION(handle)->clockLeft = 0;
    msHeapCurrent = &msHeapUnattached;
    msHeapLock();
    handle->nextRetired = msHeapRetired;
    msHeapRetired = handle;
    msHeapUnlock();
}

static void msHeapPushBatch(msHeapBatch** stack, msHeapBatch* batch) {
    msHeapBatch* head = __atomic_load_n(stack, __ATOMIC_RELAXED);
    do {
        batch->next = head;
    } while (!__atomic_compare_exchange_n(stack, &head, batch, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED));
}

static msHeapBatch* msHeapTakeBatches(msHeapBatch** stack) {
    if (!__atomic_load_n(stack, __ATOMIC_RELAXED)) return NULL;
    return __atomic_exchange_n(stack, NULL, __ATOMIC_ACQUIRE);
}

static size_t msHeapOpenSlot(msHeapHandle* owner) {
    return (size_t)(((uint64_t)(uintptr_t)owner / MS_HEAP_PAGE_SIZE * 0x9e3779b97f4a7c15u) >> 61);
}

static msHeapBatch* msHeapReuseBatch(msHeapBatch** idle, msHeapBatch** returned) {
    if (!*idle) *idle = msHeapTakeBatches(returned);
    msHeapBatch* batch = *idle;
    if (batch) *idle = batch->next;
    return batch;
}

static msHeapBatch* msHeapOpenBatch(msHeapBatch* batch, msHeapBatch** home, msHeapHandle* owner) {
    batch->home = home;
    batch->owner = owner;
    batch->count = 0;
    batch->bytes = 0;
    return batch;
}

static void msHeapPostBatch(msHeapHandle* here, msHeapBatch** open) {
    msHeapBatch* batch = *open;
    *open = NULL;
    here->heldBytes -= batch->bytes;
    msHeapPushBatch(&batch->owner->inbox, batch);
}

static void msHeapPostBatches(msHeapHandle* here) {
    for (size_t i = 0; i < MS_HEAP_OPEN_BATCHES; ++i)
        if (here->open[i]) msHeapPostBatch(here, &here->open[i]);
}

#ifndef MS_HEAP_KEPT_FIRST_PAGES
#define MS_HEAP_KEPT_FIRST_PAGES 1024
#endif

static void* msHeapKept[MS_HEAP_KEPT_FIRST_PAGES];
static size_t msHeapKeptBytes[MS_HEAP_KEPT_FIRST_PAGES];
static size_t msHeapKeptNext;

/* A freed huge chunk keeps its first page, reading as zeros, so a second free of it finds no chunk
 * header instead of whatever the OS maps there next; the oldest kept page goes once a later free
 * would keep one more, since every kept page costs the process one mapping. */
static void msHeapReleaseHuge(void* p, size_t bytes) {
    if (!msHeapKeepFirstPage(p, bytes)) return;
    msHeapLock();
    size_t at = msHeapKeptNext++ % MS_HEAP_KEPT_FIRST_PAGES;
    void* oldest = msHeapKept[at];
    size_t oldestBytes = msHeapKeptBytes[at];
    msHeapKept[at] = p;
    msHeapKeptBytes[at] = bytes;
    msHeapUnlock();
    if (oldest) msHeapDropFirstPage(oldest, oldestBytes);
}

static void* msHeapTakeTracked(size_t size, int* zeroed);

static msHeapBatch* msHeapNewBatch(void) {
    int zeroed;
    return msHeapTakeTracked(MS_HEAP_BATCH_CELL, &zeroed);
}

/* Batches back from their owners stay for reuse up to one per open slot; the rest are freed into
 * the region they came from. */
static void msHeapDropBatches(msHeapHandle* here, size_t keep) {
    msHeapBatch* kept = NULL;
    for (msHeapBatch* batch; (batch = msHeapReuseBatch(&here->idle, &here->returned));) {
        if (keep) {
            --keep;
            batch->next = kept;
            kept = batch;
        } else msHeapFree(batch);
    }
    here->idle = kept;
}

static __attribute__((noinline)) void msHeapSendFreeSlow(msHeapHandle* here, msHeapHandle* owner, void* p, size_t bytes) {
    msHeapBatch** open = &here->open[msHeapOpenSlot(owner)];
    if (*open && (*open)->owner != owner) msHeapPostBatch(here, open);
    if (!*open) {
        msHeapBatch* batch = msHeapReuseBatch(&here->idle, &here->returned);
        *open = msHeapOpenBatch(batch ? batch : msHeapNewBatch(), &here->returned, owner);
    }
    msHeapBatch* batch = *open;
    batch->blocks[batch->count++] = p;
    batch->bytes += bytes;
    here->heldBytes += bytes;
    if (batch->count == MS_HEAP_BATCH_BLOCKS) msHeapPostBatch(here, open);
    if (here->heldBytes >= MS_HEAP_REMOTE_BATCH_BYTES) msHeapPostBatches(here);
}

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

#else

static msHeapHandle msHeapOnly;
#define msHeapHere() MS_HEAP_REGION(&msHeapOnly)
void msHeapThreadRelease(void) {}
void msHeapThreadFlush(void) {}

#endif

static void* msHeapMetadata(msHeapRegion* a, size_t size) {
    msHeapSlab* slab = a->metadata;
    if (!slab || size > slab->remaining) {
        slab = msHeapAllocPages(MS_HEAP_PAGE_SIZE);
        slab->next = a->metadata;
        slab->remaining = MS_HEAP_PAGE_SIZE - sizeof(*slab);
        slab->acc = sizeof(*slab);
        a->metadata = slab;
    }
    void* result = (unsigned char*)slab + slab->acc;
    slab->acc += size;
    slab->remaining -= size;
    msHeapZero(result, size);
    return result;
}

static msHeapTrunk* msHeapFindTrunk(msHeapRegion* a, uintptr_t key) {
    msHeapTrunk* trunk = a->starts[key & 255];
    while (trunk && trunk->key != key) trunk = trunk->next;
    return trunk;
}

static int msHeapContains(msHeapRegion* a, uintptr_t address) {
    uintptr_t page = address / MS_HEAP_PAGE_SIZE;
    msHeapTrunk* trunk = msHeapFindTrunk(a, page >> MS_HEAP_TRUNK_SHIFT);
    size_t bit = page & (MS_HEAP_TRUNK_BITS - 1);
    return trunk && (trunk->bits[bit / MS_HEAP_WORD_BITS] &
                     ((uintptr_t)1 << (bit % MS_HEAP_WORD_BITS))) != 0;
}

static void msHeapInclude(msHeapRegion* a, uintptr_t address) {
    uintptr_t page = address / MS_HEAP_PAGE_SIZE;
    uintptr_t key = page >> MS_HEAP_TRUNK_SHIFT;
    msHeapTrunk* trunk = msHeapFindTrunk(a, key);
    if (!trunk) {
        trunk = msHeapMetadata(a, sizeof(*trunk));
        trunk->key = key;
        trunk->next = a->starts[key & 255];
        a->starts[key & 255] = trunk;
    }
    size_t bit = page & (MS_HEAP_TRUNK_BITS - 1);
    trunk->bits[bit / MS_HEAP_WORD_BITS] |= (uintptr_t)1 << (bit % MS_HEAP_WORD_BITS);
}

static void msHeapExclude(msHeapRegion* a, uintptr_t address) {
    uintptr_t page = address / MS_HEAP_PAGE_SIZE;
    msHeapTrunk* trunk = msHeapFindTrunk(a, page >> MS_HEAP_TRUNK_SHIFT);
    size_t bit = page & (MS_HEAP_TRUNK_BITS - 1);
    if (trunk) trunk->bits[bit / MS_HEAP_WORD_BITS] &=
        ~((uintptr_t)1 << (bit % MS_HEAP_WORD_BITS));
}

static unsigned msHeapMsBit(uint32_t bits) {
    unsigned result = 0;
    while (bits >>= 1) ++result;
    return result;
}

static unsigned msHeapLsBit(uint32_t bits) {
    return msHeapMsBit(bits & (0u - bits));
}

static void msHeapMapping(size_t size, unsigned* fl, unsigned* sl) {
    unsigned high = msHeapMsBit((uint32_t)size);
    *sl = (unsigned)(size >> (high - 5)) - MS_HEAP_SL_COUNT;
    *fl = high - MS_HEAP_FL_OFFSET;
}

static size_t msHeapSearchMapping(size_t size, unsigned* fl, unsigned* sl) {
    unsigned high = msHeapMsBit((uint32_t)size);
    size_t step = msHeapRound((size_t)1 << (high - 5), MS_HEAP_PAGE_SIZE);
    size = msHeapRound(size, step);
    if (size > MS_HEAP_MAX_BIG) size = MS_HEAP_MAX_BIG;
    msHeapMapping(size, fl, sl);
    return size;
}

static void msHeapInsertBig(msHeapRegion* a, msHeapBig* chunk) {
    unsigned fl, sl;
    msHeapMapping(chunk->base.size, &fl, &sl);
    chunk->prev = NULL;
    chunk->next = a->matrix[fl][sl];
    if (chunk->next) chunk->next->prev = chunk;
    a->matrix[fl][sl] = chunk;
    a->slBitmap[fl] |= (uint32_t)1 << sl;
    a->flBitmap |= (uint32_t)1 << fl;
}

static void msHeapRemoveBigFrom(msHeapRegion* a, msHeapBig* chunk, unsigned fl, unsigned sl) {
    if (chunk->next) chunk->next->prev = chunk->prev;
    if (chunk->prev) chunk->prev->next = chunk->next;
    else a->matrix[fl][sl] = chunk->next;
    if (!a->matrix[fl][sl]) {
        a->slBitmap[fl] &= ~((uint32_t)1 << sl);
        if (!a->slBitmap[fl]) a->flBitmap &= ~((uint32_t)1 << fl);
    }
    chunk->next = chunk->prev = NULL;
}

static inline void msHeapRemoveBigHead(msHeapRegion* a, msHeapBig* chunk, unsigned fl, unsigned sl) {
    msHeapBig* next = chunk->next;
    a->matrix[fl][sl] = next;
    if (next) next->prev = NULL;
    else {
        a->slBitmap[fl] &= ~((uint32_t)1 << sl);
        if (!a->slBitmap[fl]) a->flBitmap &= ~((uint32_t)1 << fl);
    }
    chunk->next = chunk->prev = NULL;
}

static void msHeapRemoveBig(msHeapRegion* a, msHeapBig* chunk) {
    unsigned fl, sl;
    msHeapMapping(chunk->base.size, &fl, &sl);
    msHeapRemoveBigFrom(a, chunk, fl, sl);
}

static msHeapBig* msHeapFindBig(msHeapRegion* a, unsigned fl, unsigned sl, unsigned* foundFl, unsigned* foundSl) {
    uint32_t bits = a->slBitmap[fl] & (UINT32_MAX << sl);
    if (!bits) {
        bits = a->flBitmap & (UINT32_MAX << (fl + 1));
        if (!bits) return NULL;
        fl = msHeapLsBit(bits);
        bits = a->slBitmap[fl];
    }
    *foundFl = fl;
    *foundSl = msHeapLsBit(bits);
    return a->matrix[fl][*foundSl];
}

static void msHeapSetNextPrevSize(msHeapBig* chunk, uintptr_t address) {
    msHeapChunk* next = (msHeapChunk*)address;
    next->prevSize = chunk->base.size | (next->prevSize & 1);
}

static void msHeapUpdateNext(msHeapRegion* a, msHeapBig* chunk) {
    uintptr_t address = (uintptr_t)chunk + chunk->base.size;
    if (msHeapContains(a, address)) msHeapSetNextPrevSize(chunk, address);
}

static msHeapBig* msHeapSplit(msHeapRegion* a, msHeapBig* chunk, size_t size) {
    msHeapBig* rest = (msHeapBig*)((unsigned char*)chunk + size);
    msHeapSetSize(&rest->base, chunk->base.size - size);
    rest->base.prevSize = size;
    msHeapSetOwner(&rest->base, msHeapOwnerOf(a));
    rest->next = rest->prev = NULL;
    rest->zeroed = chunk->zeroed;
    msHeapSetSize(&chunk->base, size);
    msHeapInclude(a, (uintptr_t)rest);
    msHeapUpdateNext(a, rest);
    return rest;
}

#if MS_HEAP_THREADS
#ifndef MS_HEAP_NOW_MS
#if defined(_WIN32)
static int64_t msHeapNowMs(void) { return (int64_t)GetTickCount64(); }
#else
#include <time.h>
#if defined(CLOCK_MONOTONIC_COARSE)
#define MS_HEAP_CLOCK CLOCK_MONOTONIC_COARSE
#elif defined(CLOCK_MONOTONIC_RAW_APPROX)
#define MS_HEAP_CLOCK CLOCK_MONOTONIC_RAW_APPROX
#else
#define MS_HEAP_CLOCK CLOCK_MONOTONIC
#endif
static int64_t msHeapNowMs(void) {
    struct timespec t;
    clock_gettime(MS_HEAP_CLOCK, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}
#endif
#define MS_HEAP_NOW_MS() msHeapNowMs()
#endif
#ifndef MS_HEAP_CLOCK_EVERY
#define MS_HEAP_CLOCK_EVERY 64
#endif

static int64_t msHeapReadClock(msHeapRegion* a) {
    a->clockLeft = MS_HEAP_CLOCK_EVERY;
    a->clockMs = MS_HEAP_NOW_MS();
    a->stampMs = a->clockMs - a->clockMs % MS_HEAP_RETURN_STEP_MS;
    return a->clockMs;
}

static inline int64_t msHeapClockOfBigOp(msHeapRegion* a) {
    if (a->clockLeft > 1) {
        --a->clockLeft;
        return a->clockMs;
    }
    return msHeapReadClock(a);
}

static int64_t* msHeapUnusedSince(msHeapBig* chunk) { return (int64_t*)chunk->data; }

static int64_t msHeapUnusedNow(void) {
    int64_t now = MS_HEAP_NOW_MS();
    return now - now % MS_HEAP_RETURN_STEP_MS;
}

static int64_t msHeapUnusedAtBigOp(msHeapRegion* a) {
    msHeapClockOfBigOp(a);
    return a->stampMs;
}

/* Two free chunks joined keep the age of the larger: a small one neither renews a large chunk
 * that stayed unused nor sends back a large one just freed. */
static int64_t msHeapJoinedSince(msHeapBig* joined, size_t size, int64_t since) {
    return !joined->zeroed && joined->base.size >= size ? *msHeapUnusedSince(joined) : since;
}

static int msHeapFreeDiscarded(msHeapRegion* a, uintptr_t address) {
    if (!msHeapContains(a, address)) return 0;
    msHeapBig* chunk = (msHeapBig*)address;
    return !(chunk->base.prevSize & 1) && (chunk->zeroed & MS_HEAP_DISCARDED);
}

static int msHeapNearDiscarded(msHeapRegion* a, msHeapBig* chunk) {
    size_t prevSize = chunk->base.prevSize & ~(size_t)1;
    return (prevSize && msHeapFreeDiscarded(a, (uintptr_t)chunk - prevSize)) ||
           msHeapFreeDiscarded(a, (uintptr_t)chunk + chunk->base.size);
}

static int msHeapReturnable(msHeapRegion* a, msHeapBig* chunk) {
    return chunk->base.size - MS_HEAP_PAGE_SIZE >= MS_HEAP_DISCARD_MIN_BYTES || msHeapNearDiscarded(a, chunk);
}

static void msHeapInsertUnused(msHeapRegion* a, msHeapBig* chunk, int64_t since) {
    *msHeapUnusedSince(chunk) = since;
    msHeapInsertBig(a, chunk);
    int64_t due = since + MS_HEAP_RETURN_AFTER_MS + MS_HEAP_RETURN_STEP_MS;
    if ((!a->returnDue || due < a->returnDue) && msHeapReturnable(a, chunk)) a->returnDue = due;
}

static void msHeapReturnOld(msHeapRegion* a, size_t most);
#else
#define msHeapUnusedNow() 0
#define msHeapUnusedAtBigOp(a) 0
#define msHeapJoinedSince(joined, size, since) (since)
#define msHeapInsertUnused(a, chunk, since) msHeapInsertBig(a, chunk)
#define msHeapReturnOld(a, most) ((void)0)
#endif

static int msHeapReleaseEmpty(msHeapRegion* a, size_t most);

static msHeapBig* msHeapRequest(msHeapRegion* a, size_t size) {
    if (!a->blockChunkGrowth) {
        if (a->occupied < 64 * 1024) a->nextChunkSize = MS_HEAP_PAGE_SIZE * 4;
        else {
            size_t next = msHeapRound(a->occupied >> 2, MS_HEAP_PAGE_SIZE);
            if (next > a->nextChunkSize * 2) next = a->nextChunkSize * 2;
            if (next > MS_HEAP_MAX_BIG) next = MS_HEAP_MAX_BIG;
            a->nextChunkSize = next;
        }
    }
    msHeapBig* chunk;
    if (size > a->nextChunkSize) chunk = msHeapAllocPages(size);
    else {
        chunk = msHeapTryAllocPages(a->nextChunkSize);
        if (chunk) size = a->nextChunkSize;
        else {
            chunk = msHeapAllocPages(size);
            a->blockChunkGrowth = 1;
        }
    }
    msHeapSetSize(&chunk->base, size);
    msHeapSetOwner(&chunk->base, msHeapOwnerOf(a));
    chunk->base.prevSize = 0;
    chunk->next = chunk->prev = NULL;
    chunk->zeroed = MS_HEAP_FRESH_PAGES_ZERO ? MS_HEAP_ZEROED : 0;
    size_t lastSize = a->lastSize ? a->lastSize : MS_HEAP_PAGE_SIZE;
    uintptr_t left = (uintptr_t)chunk - lastSize;
    if (msHeapContains(a, left) && ((msHeapChunk*)left)->size == lastSize)
        chunk->base.prevSize = lastSize;
    a->lastSize = size;
    msHeapUpdateNext(a, chunk);
    return chunk;
}

#if MS_HEAP_THREADS
/* Re-arms the front of a discarded chunk taken off the free lists, `bytes` or a discard's least
 * size, and leaves the rest discarded and free: one syscall then serves many page-sized takes. */
static __attribute__((noinline)) void msHeapRearmDiscarded(msHeapRegion* a, msHeapBig* chunk, size_t bytes) {
    size_t front = bytes < MS_HEAP_DISCARD_MIN_BYTES ? MS_HEAP_DISCARD_MIN_BYTES : bytes;
    int keepsRest = chunk->base.size >= front + MS_HEAP_PAGE_SIZE + MS_HEAP_DISCARD_MIN_BYTES;
    if (!keepsRest) front = chunk->base.size - MS_HEAP_PAGE_SIZE;
    if (!msHeapReusePages((unsigned char*)chunk + MS_HEAP_PAGE_SIZE, front)) msHeapOutOfMemory();
    if (keepsRest) msHeapInsertBig(a, msHeapSplit(a, chunk, front));
    chunk->zeroed = 0;
    *msHeapUnusedSince(chunk) = msHeapUnusedNow();
}

static inline void msHeapRearm(msHeapRegion* a, msHeapBig* chunk, size_t bytes) {
    if (__builtin_expect(chunk->zeroed & MS_HEAP_DISCARDED, 0)) msHeapRearmDiscarded(a, chunk, bytes);
}
#else
#define msHeapRearm(a, chunk, bytes) ((void)0)
#endif

#if MS_HEAP_THREADS
static inline __attribute__((always_inline))
#else
static
#endif
msHeapBig* msHeapGetBigShelvingBody(msHeapRegion* a, size_t size, size_t turnMost, size_t releaseMost) {
    unsigned fl, sl;
    msHeapReturnOld(a, turnMost);
    size = msHeapSearchMapping(size, &fl, &sl);
    unsigned foundFl, foundSl;
    msHeapBig* chunk = msHeapFindBig(a, fl, sl, &foundFl, &foundSl);
    if (!chunk && msHeapReleaseEmpty(a, releaseMost)) chunk = msHeapFindBig(a, fl, sl, &foundFl, &foundSl);
    if (chunk) {
        msHeapRemoveBigHead(a, chunk, foundFl, foundSl);
        msHeapRearm(a, chunk, size);
    } else {
        size_t request = MS_HEAP_MIN_PAGES * (size_t)MS_HEAP_PAGE_SIZE;
        if (request < size) request = size;
        chunk = msHeapRequest(a, request);
    }
    if (chunk->base.size >= size + MS_HEAP_PAGE_SIZE) {
        msHeapBig* rest = msHeapSplit(a, chunk, size);
        if (rest->zeroed) msHeapInsertBig(a, rest);
        else msHeapInsertUnused(a, rest, *msHeapUnusedSince(chunk));
    }
    chunk->base.prevSize |= 1;
    msHeapInclude(a, (uintptr_t)chunk);
    return chunk;
}

#if MS_HEAP_THREADS
static __attribute__((noinline)) msHeapBig* msHeapGetBigShelving(msHeapRegion* a, size_t size, size_t turnMost, size_t releaseMost) {
    return msHeapGetBigShelvingBody(a, size, turnMost, releaseMost);
}
#else
#define msHeapGetBigShelving msHeapGetBigShelvingBody
#endif

static msHeapBig* msHeapGetBig(msHeapRegion* a, size_t size) {
    return msHeapGetBigShelvingBody(a, size, MS_HEAP_TURN_CELLS, SIZE_MAX);
}

#if MS_HEAP_THREADS
static inline __attribute__((always_inline))
#else
static
#endif
void msHeapReleaseBigSinceBody(msHeapRegion* a, msHeapBig* chunk, int64_t since) {
    (void)since;
    chunk->base.prevSize &= ~(size_t)1;
    msHeapSetBigState(chunk, 0);
    if (chunk->base.size > MS_HEAP_MAX_BIG) {
        msHeapExclude(a, (uintptr_t)chunk);
#if MS_HEAP_THREADS
        msHeapReleaseHuge(chunk, chunk->base.size);
#else
        msHeapDeallocPages(chunk, chunk->base.size);
#endif
        return;
    }
    int joined = 0;
    size_t prevSize = chunk->base.prevSize;
    if (prevSize) {
        uintptr_t address = (uintptr_t)chunk - prevSize;
        if (msHeapContains(a, address)) {
            msHeapBig* left = (msHeapBig*)address;
            if (!(left->base.prevSize & 1) && left->base.size == prevSize && !(left->zeroed & MS_HEAP_DISCARDED) &&
                left->base.size < MS_HEAP_MAX_BIG) {
                msHeapRemoveBig(a, left);
                joined = 1;
                since = msHeapJoinedSince(left, chunk->base.size, since);
                msHeapSetSize(&left->base, left->base.size + chunk->base.size);
                msHeapExclude(a, (uintptr_t)chunk);
                chunk = left;
                chunk->zeroed = 0;
                if (chunk->base.size > MS_HEAP_MAX_BIG) {
                    msHeapBig* rest = msHeapSplit(a, chunk, MS_HEAP_MAX_BIG);
                    msHeapInsertUnused(a, chunk, since);
                    chunk = rest;
                }
            }
        }
    }
    uintptr_t address = (uintptr_t)chunk + chunk->base.size;
    int rightHeld = msHeapContains(a, address);
    int rightJoined = 0;
    if (rightHeld) {
        msHeapBig* right = (msHeapBig*)address;
        if (!(right->base.prevSize & 1) && !(right->zeroed & MS_HEAP_DISCARDED) && chunk->base.size < MS_HEAP_MAX_BIG) {
            msHeapRemoveBig(a, right);
            joined = rightJoined = 1;
            since = msHeapJoinedSince(right, chunk->base.size, since);
            msHeapSetSize(&chunk->base, chunk->base.size + right->base.size);
            msHeapExclude(a, address);
            if (chunk->base.size > MS_HEAP_MAX_BIG)
                msHeapInsertUnused(a, msHeapSplit(a, chunk, MS_HEAP_MAX_BIG), since);
        }
    }
    if (joined) {
        if (rightJoined) msHeapUpdateNext(a, chunk);
        else if (rightHeld) msHeapSetNextPrevSize(chunk, address);
    }
    msHeapInsertUnused(a, chunk, since);
}

#if MS_HEAP_THREADS
static __attribute__((noinline)) void msHeapReleaseBigSince(msHeapRegion* a, msHeapBig* chunk, int64_t since) {
    msHeapReleaseBigSinceBody(a, chunk, since);
}
#else
#define msHeapReleaseBigSince msHeapReleaseBigSinceBody
#endif

static void msHeapReleaseBig(msHeapRegion* a, msHeapBig* chunk) {
    msHeapReleaseBigSinceBody(a, chunk, msHeapUnusedAtBigOp(a));
}

static __attribute__((noinline)) void msHeapDeallocBig(msHeapRegion* a, msHeapBig* chunk) {
    if (!(chunk->base.prevSize & 1) || msHeapBigState(chunk) != MS_HEAP_BIG_IN_USE) msHeapFreedTwice(chunk->data);
    a->occupied -= chunk->base.size;
    msHeapReleaseBig(a, chunk);
}

#if MS_HEAP_THREADS
static inline __attribute__((always_inline)) void msHeapLinkPrevIfChanged(msHeapSmall* chunk, msHeapSmall* prev) {
    if (chunk->prev != prev) chunk->prev = prev;
}
#endif

static void msHeapInsertSmall(msHeapRegion* a, msHeapSmall* chunk) {
    size_t slot = chunk->base.size / MS_HEAP_ALIGN;
    chunk->prev = NULL;
    chunk->next = a->small[slot];
    if (chunk->next) chunk->next->prev = chunk;
    a->small[slot] = chunk;
}

static void msHeapRemoveSmall(msHeapRegion* a, msHeapSmall* chunk) {
    size_t slot = chunk->base.size / MS_HEAP_ALIGN;
#if MS_HEAP_THREADS
    if (chunk->next) msHeapLinkPrevIfChanged(chunk->next, chunk->prev);
#else
    if (chunk->next) chunk->next->prev = chunk->prev;
#endif
    if (chunk->prev) chunk->prev->next = chunk->next;
    else a->small[slot] = chunk->next;
    chunk->next = chunk->prev = NULL;
}

static msHeapChunk* msHeapPage(void* p) {
    return (msHeapChunk*)((uintptr_t)p & ~((uintptr_t)MS_HEAP_PAGE_SIZE - 1));
}

static __attribute__((noinline)) void msHeapShelveSmall(msHeapRegion* a, msHeapSmall* chunk) {
    msHeapRemoveSmall(a, chunk);
    chunk->next = a->empties;
    a->empties = chunk;
}

#define MS_HEAP_EMPTIED_END ((msHeapSmall*)1)

static __attribute__((noinline)) void msHeapNoteEmptied(msHeapRegion* a, msHeapSmall* chunk) {
    if (chunk->emptiedNext) return;
    chunk->emptiedNext = a->emptied ? a->emptied : MS_HEAP_EMPTIED_END;
    a->emptied = chunk;
}

static int msHeapShelveEmptied(msHeapRegion* a, int keepHeads, size_t most) {
    msHeapSmall* shelved = NULL;
    msHeapSmall** tail = &shelved;
    while (a->emptied && most--) {
        msHeapSmall* chunk = a->emptied;
        a->emptied = chunk->emptiedNext == MS_HEAP_EMPTIED_END ? NULL : chunk->emptiedNext;
        chunk->emptiedNext = NULL;
        if (chunk->free != MS_HEAP_SMALL_ROOM || (keepHeads && chunk == a->small[chunk->base.size / MS_HEAP_ALIGN])) continue;
        msHeapRemoveSmall(a, chunk);
        *tail = chunk;
        tail = &chunk->next;
    }
    *tail = a->empties;
    a->empties = shelved;
    return a->emptied != NULL;
}

static __attribute__((noinline)) void msHeapRelistSmall(msHeapRegion* a, msHeapSmall* chunk) {
    msHeapSmall* head = a->small[chunk->base.size / MS_HEAP_ALIGN];
    if (!head) {
        msHeapInsertSmall(a, chunk);
        return;
    }
    chunk->prev = head;
    chunk->next = head->next;
    if (chunk->next) chunk->next->prev = chunk;
    head->next = chunk;
    if (chunk->free == MS_HEAP_SMALL_ROOM) msHeapNoteEmptied(a, chunk);
}

static uintptr_t msHeapHomeMark(msHeapSmall* chunk) {
    return (uintptr_t)chunk ^ (uintptr_t)0x9e3779b97f4a7c15u;
}

static size_t msHeapCellOffset(msHeapSmall* chunk, msHeapCell* cell) {
    return (uintptr_t)cell - (uintptr_t)chunk->data;
}

static inline uintptr_t msHeapSentMark(msHeapSmall* chunk) { return ~msHeapHomeMark(chunk); }

static inline uint32_t msHeapHandedOut(msHeapSmall* chunk) { return __atomic_load_n(&chunk->acc, __ATOMIC_RELAXED); }

/* A cell carrying its chunk's home mark is free if it is on the chunk's free list; bytes of a live
 * cell that happen to equal the mark pass. */
static __attribute__((noinline, cold)) void msHeapCheckFree(msHeapSmall* chunk, msHeapCell* cell) {
    for (msHeapCell* home = chunk->freeList; home; home = home->next)
        if (home == cell) msHeapFreedTwice(cell);
}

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

static inline __attribute__((always_inline)) void msHeapLinkHome(msHeapRegion* a, msHeapSmall* chunk, msHeapCell* cell, size_t size) {
    a->occupied -= size;
    msHeapSetMark(cell, msHeapHomeMark(chunk));
    cell->next = chunk->freeList;
    chunk->freeList = cell;
    uint32_t before = chunk->free;
    chunk->free = before + size;
    msHeapGainedRoom(a, chunk, size, before);
}

/* The owner's own free. A cell past the cells the chunk handed out since it last opened is refused
 * before its bytes are read, whatever an earlier life of its page left there. A cell another thread
 * already sent passes here and goes home; its address then reaches the owner without the sent
 * mark, and the receive refuses it. */
static inline __attribute__((always_inline)) void msHeapPutHome(msHeapRegion* a, msHeapSmall* chunk, msHeapCell* cell, size_t size) {
    if (__builtin_expect(msHeapCellOffset(chunk, cell) >= chunk->acc, 0)) msHeapFreedTwice(cell);
    if (__builtin_expect(msHeapMarkOf(cell) == msHeapHomeMark(chunk), 0)) msHeapCheckFree(chunk, cell);
    msHeapLinkHome(a, chunk, cell, size);
}

#if MS_HEAP_THREADS
/* Frees a big chunk another thread sent: only one that still carries the claim its sender made. A
 * second free whose first went home or whose block was handed out again finds no claim. */
static void msHeapFreeOwnedBig(msHeapRegion* a, msHeapBig* chunk) {
    if (msHeapBigState(chunk) != MS_HEAP_BIG_SENT) msHeapFreedTwice(chunk->data);
    msHeapSetBigState(chunk, MS_HEAP_BIG_IN_USE);
    msHeapDeallocBig(a, chunk);
}

/* Consecutive small cells of one chunk, each claimed and marked home, wait here until the chunk's
 * counters are updated once for all of them. */
typedef struct {
    msHeapSmall* chunk;
    msHeapCell* head;
    msHeapCell* tail;
    size_t count;
} msHeapRun;

static void msHeapEndRun(msHeapRegion* a, msHeapRun* run) {
    msHeapSmall* chunk = run->chunk;
    if (!chunk) return;
    size_t size = chunk->base.size, total = run->count * size;
    run->tail->next = chunk->freeList;
    chunk->freeList = run->head;
    a->occupied -= total;
    uint32_t before = chunk->free;
    chunk->free = before + total;
    msHeapGainedRoom(a, chunk, size, before);
    run->chunk = NULL;
}

/* Frees the blocks other threads sent, at most `most`; answers whether any are left. A small cell
 * is claimed only if it still carries the claim its sender made, as a big chunk is; a refusal ends
 * the run first, so the cells before it are home when it is reported. */
static int msHeapReceive(msHeapRegion* a, size_t most) {
    msHeapHandle* here = msHeapOwnerOf(a);
    msHeapRun run = {0};
    for (;;) {
        msHeapBatch* batch = a->received;
        if (!batch) {
            if (!(batch = a->received = msHeapTakeBatches(&here->inbox))) return 0;
            a->receivedAt = 0;
        }
        while (a->receivedAt < batch->count) {
            if (!most--) {
                msHeapEndRun(a, &run);
                return 1;
            }
            void* p = batch->blocks[a->receivedAt++];
            msHeapChunk* base = msHeapPage(p);
            if (base->size > MS_HEAP_SMALL_ROOM) {
                msHeapEndRun(a, &run);
                msHeapFreeOwnedBig(a, (msHeapBig*)base);
                continue;
            }
            msHeapSmall* chunk = (msHeapSmall*)base;
            if (!base->size || base->size % MS_HEAP_ALIGN || msHeapMarkOf(p) != msHeapSentMark(chunk) ||
                msHeapCellOffset(chunk, p) >= chunk->acc) {
                msHeapEndRun(a, &run);
                msHeapFreedTwice(p);
            }
            if (run.chunk != chunk) {
                msHeapEndRun(a, &run);
                run.chunk = chunk;
                run.head = NULL;
                run.tail = p;
                run.count = 0;
            }
            msHeapCell* cell = p;
            msHeapSetMark(cell, msHeapHomeMark(chunk));
            cell->next = run.head;
            run.head = cell;
            ++run.count;
        }
        msHeapEndRun(a, &run);
        a->received = batch->next;
        a->receivedAt = 0;
        msHeapPushBatch(batch->home, batch);
    }
}

static inline int msHeapReceivePending(msHeapRegion* a) {
    return a->received || __atomic_load_n(&msHeapOwnerOf(a)->inbox, __ATOMIC_RELAXED);
}

static inline void msHeapReceiveBeforeBig(msHeapRegion* a) {
    if (msHeapReceivePending(a)) msHeapReceive(a, MS_HEAP_RECEIVE_BLOCKS);
}
#else
#define msHeapReceive(a, most) ((void)0)
#define msHeapReceivePending(a) 0
#define msHeapReceiveBeforeBig(a) ((void)0)
#endif

static __attribute__((noinline)) msHeapSmall* msHeapOpenSmall(msHeapRegion* a, size_t cellSize) {
    size_t slot = cellSize / MS_HEAP_ALIGN;
    msHeapReceive(a, MS_HEAP_RECEIVE_BLOCKS);
    if (a->small[slot]) return a->small[slot];
    for (size_t pops = MS_HEAP_TAKE_POPS; pops && !a->empties && !a->agedEmpties && a->emptied; --pops) msHeapShelveEmptied(a, 1, 1);
    msHeapSmall** list = a->empties ? &a->empties : &a->agedEmpties;
    msHeapSmall* chunk = *list;
    uint16_t zeroed = 0;
    if (chunk) *list = chunk->next;
    else {
        msHeapBig* page = msHeapGetBigShelving(a, MS_HEAP_PAGE_SIZE, 0, 0);
        zeroed = (page->zeroed & MS_HEAP_ZEROED) != 0;
        chunk = (msHeapSmall*)page;
    }
    msHeapSetSize(&chunk->base, cellSize);
    chunk->freeList = NULL;
    chunk->emptiedNext = NULL;
    __atomic_store_n(&chunk->acc, 0, __ATOMIC_RELAXED);
    chunk->free = MS_HEAP_SMALL_ROOM;
    chunk->bumpZeroed = zeroed;
    msHeapRelistSmall(a, chunk);
    return chunk;
}

static int msHeapReleaseSmalls(msHeapRegion* a, msHeapSmall** list, int64_t since, size_t most) {
    int released = *list != NULL;
    while (*list && most--) {
        msHeapSmall* chunk = *list;
        *list = chunk->next;
        msHeapSetSize(&chunk->base, MS_HEAP_PAGE_SIZE);
        msHeapReleaseBigSince(a, (msHeapBig*)chunk, since);
    }
    return released;
}

static int msHeapReleaseEmpty(msHeapRegion* a, size_t most) {
    msHeapReceive(a, SIZE_MAX);
    msHeapShelveEmptied(a, 0, most);
    for (size_t slot = 1; slot < MS_HEAP_SMALL_CLASSES; ++slot) {
        msHeapSmall* head = a->small[slot];
        if (head && head->free == MS_HEAP_SMALL_ROOM) msHeapShelveSmall(a, head);
    }
    int64_t since = msHeapUnusedNow();
    return msHeapReleaseSmalls(a, &a->empties, since, SIZE_MAX) | msHeapReleaseSmalls(a, &a->agedEmpties, since, SIZE_MAX);
}

#if MS_HEAP_THREADS
static int64_t msHeapAgedDue(msHeapRegion* a) {
    return a->agedSince + MS_HEAP_RETURN_AFTER_MS + MS_HEAP_RETURN_STEP_MS;
}

static void msHeapNoteAgedDue(msHeapRegion* a) {
    if (a->agedEmpties && (!a->returnDue || msHeapAgedDue(a) < a->returnDue)) a->returnDue = msHeapAgedDue(a);
}

static int msHeapAgeEmpties(msHeapRegion* a, int64_t now, size_t most) {
    int more = msHeapShelveEmptied(a, 1, most) && most;
    int64_t stamp = now - now % MS_HEAP_RETURN_STEP_MS;
    if (!a->empties) return more;
    if (!a->agedEmpties) {
        a->agedEmpties = a->empties;
        a->empties = NULL;
        a->agedSince = stamp;
        msHeapNoteAgedDue(a);
        return more;
    }
    if (a->agedSince != stamp) return more;
    do {
        msHeapSmall* chunk = a->empties;
        a->empties = chunk->next;
        chunk->next = a->agedEmpties;
        a->agedEmpties = chunk;
    } while (a->empties);
    return more;
}

static int msHeapReleaseAged(msHeapRegion* a, int64_t now, size_t most) {
    int moreLeft = msHeapReceive(a, MS_HEAP_TURN_CELLS);
    if (a->agedEmpties && now >= msHeapAgedDue(a)) msHeapReleaseSmalls(a, &a->agedEmpties, a->agedSince, MS_HEAP_TURN_PAGES);
    return msHeapAgeEmpties(a, now, most) | moreLeft;
}
#endif

static inline __attribute__((always_inline)) void* msHeapTakeBigAt(size_t size, int* zeroed) {
    msHeapRegion* a = msHeapHere();
    msHeapReceiveBeforeBig(a);
    if (size > SIZE_MAX - sizeof(msHeapBig)) msHeapOutOfMemory();
    size_t bytes = msHeapRound(size + sizeof(msHeapBig), MS_HEAP_PAGE_SIZE);
    msHeapBig* chunk;
    if (bytes > MS_HEAP_MAX_BIG) {
        chunk = msHeapAllocPages(bytes);
        msHeapSetSize(&chunk->base, bytes);
        chunk->base.prevSize = 1;
        msHeapSetOwner(&chunk->base, msHeapOwnerOf(a));
        chunk->next = chunk->prev = NULL;
        chunk->zeroed = MS_HEAP_FRESH_PAGES_ZERO ? MS_HEAP_ZEROED : 0;
        msHeapInclude(a, (uintptr_t)chunk);
    } else chunk = msHeapGetBig(a, bytes);
    a->occupied += chunk->base.size;
    if (zeroed) *zeroed = (chunk->zeroed & MS_HEAP_ZEROED) != 0;
    msHeapSetBigState(chunk, MS_HEAP_BIG_IN_USE);
    size_t slots = (chunk->base.size - offsetof(msHeapBig, data) - size) / MS_HEAP_SPREAD_STEP + 1;
    if (slots > MS_HEAP_SPREAD_SLOTS) slots = MS_HEAP_SPREAD_SLOTS;
    return chunk->data + (size_t)(a->spreadSeq++ * MS_HEAP_SPREAD_STRIDE % slots) * MS_HEAP_SPREAD_STEP;
}

static __attribute__((noinline)) void* msHeapTakeBig(size_t size, int* zeroed) {
    return msHeapTakeBigAt(size, zeroed);
}

static inline __attribute__((always_inline)) void* msHeapTakeCell(msHeapRegion* a, msHeapSmall* chunk, size_t cellSize, int* zeroed) {
    void* result;
    if (__builtin_expect(chunk->freeList != NULL, 1)) {
        result = chunk->freeList;
        chunk->freeList = chunk->freeList->next;
        *zeroed = 0;
    } else {
        result = chunk->data + chunk->acc;
        *zeroed = chunk->bumpZeroed;
        __atomic_store_n(&chunk->acc, (uint16_t)(chunk->acc + cellSize), __ATOMIC_RELAXED);
    }
    if (!*zeroed) msHeapSetMark(result, 0);
    chunk->free -= cellSize;
    a->occupied += cellSize;
    if (chunk->free < cellSize) msHeapRemoveSmall(a, chunk);
    return result;
}

static __attribute__((noinline)) void* msHeapTakeSlow(size_t size, int* zeroed) {
    int unused;
    if (!zeroed) zeroed = &unused;
    msHeapRegion* a = msHeapHere();
    size_t cellSize = msHeapRound(size ? size : 1, MS_HEAP_ALIGN);
    if (cellSize > MS_HEAP_SMALL_ROOM) return msHeapTakeBig(size, zeroed);
    msHeapSmall* chunk = a->small[cellSize / MS_HEAP_ALIGN];
    if (!chunk) chunk = msHeapOpenSmall(a, cellSize);
    return msHeapTakeCell(a, chunk, cellSize, zeroed);
}

static inline __attribute__((always_inline)) void* msHeapTakeSmall(size_t size, int* zeroed, int clearing) {
#if MS_HEAP_THREADS
    msHeapHandle* handle = msHeapCurrent;
    msHeapRegion* a = MS_HEAP_REGION(handle);
#else
    msHeapRegion* a = msHeapHere();
#endif
    size_t cellSize = (size + MS_HEAP_ALIGN - 1) & ~((size_t)MS_HEAP_ALIGN - 1);
    msHeapSmall* chunk = a->small[cellSize / MS_HEAP_ALIGN];
    if (__builtin_expect(chunk == NULL, 0)) return NULL;
    void* result = msHeapTakeCell(a, chunk, cellSize, zeroed);
    if (clearing && !*zeroed) msHeapZero(result, size);
    return result;
}

void* msHeapAlloc(size_t size) {
    if (__builtin_expect(size > MS_HEAP_SMALL_ROOM, 0)) return msHeapTakeBig(size, NULL);
    int zeroed;
    void* p = msHeapTakeSmall(size, &zeroed, 0);
    if (__builtin_expect(p == NULL, 0)) return msHeapTakeSlow(size, NULL);
    return p;
}

static __attribute__((noinline)) void* msHeapTakeTracked(size_t size, int* zeroed) {
    if (__builtin_expect(size > MS_HEAP_SMALL_ROOM, 0)) return msHeapTakeBig(size, zeroed);
    void* p = msHeapTakeSmall(size, zeroed, 0);
    if (__builtin_expect(p == NULL, 0)) return msHeapTakeSlow(size, zeroed);
    return p;
}

static __attribute__((noinline)) void* msHeapCallocSlow(size_t bytes) {
    int zeroed;
    void* p = bytes > MS_HEAP_SMALL_ROOM ? msHeapTakeBig(bytes, &zeroed) : msHeapTakeSlow(bytes, &zeroed);
    if (!zeroed) msHeapZero(p, bytes);
    return p;
}

static inline __attribute__((always_inline)) void* msHeapTakeZeroed(size_t bytes) {
    if (__builtin_expect(bytes > MS_HEAP_SMALL_ROOM, 0)) return msHeapCallocSlow(bytes);
    int zeroed;
    void* p = msHeapTakeSmall(bytes, &zeroed, 1);
    if (__builtin_expect(p == NULL, 0)) return msHeapCallocSlow(bytes);
    return p;
}

void* msHeapCalloc(size_t count, size_t size) { return msHeapTakeZeroed(msHeapProduct(count, size)); }

#if MS_HEAP_THREADS
void* msHeapAlloc0(size_t size) { return msHeapTakeZeroed(size); }
#endif

static __attribute__((noinline)) void msHeapFreeSlow(void* p);

#if MS_HEAP_THREADS
/* A free of a block whose chunk another thread owns claims the block before it sends the address:
 * a small cell's second word goes to its chunk's sent mark, a big chunk's state word from in use to
 * sent. A block already freed or sent is refused here, on the freeing thread. */
static __attribute__((noinline)) void msHeapFreeRemote(msHeapHandle* here, msHeapHandle* owner, void* p, size_t size) {
    if (here == &msHeapUnattached) { msHeapFreeSlow(p); return; }
    msHeapChunk* base = msHeapPage(p);
    if (size <= MS_HEAP_SMALL_ROOM) {
        if (!size || size % MS_HEAP_ALIGN) msHeapFreedTwice(p);
        msHeapSmall* chunk = (msHeapSmall*)base;
        if (msHeapCellOffset(chunk, p) >= msHeapHandedOut(chunk)) msHeapFreedTwice(p);
        uintptr_t home = msHeapHomeMark(chunk), seen = msHeapMarkOf(p);
        if (seen == home || seen == ~home ||
            !__atomic_compare_exchange_n(&((msHeapCell*)p)->mark, &seen, ~home, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED))
            msHeapFreedTwice(p);
    } else {
        size_t inUse = MS_HEAP_BIG_IN_USE;
        if (!__atomic_compare_exchange_n(&((msHeapBig*)base)->zeroed, &inUse, MS_HEAP_BIG_SENT, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED))
            msHeapFreedTwice(p);
    }
    msHeapSendFree(here, owner, p, size);
}
#endif

static inline int msHeapNotCellSize(size_t size) {
    _Static_assert(MS_HEAP_ALIGN == 16, "the rotate by 4 below divides by MS_HEAP_ALIGN");
    size_t rest = size - MS_HEAP_ALIGN;
    return (rest >> 4 | rest << (sizeof(size_t) * 8 - 4)) > MS_HEAP_SMALL_ROOM / MS_HEAP_ALIGN - 1;
}

void msHeapFree(void* p) {
    if (__builtin_expect(!p, 0)) return;
    msHeapChunk* base = msHeapPage(p);
    size_t size = msHeapSizeOf(base);
#if MS_HEAP_THREADS
    msHeapHandle* ownerReadAheadOfRegion = __atomic_load_n(&base->owner, __ATOMIC_RELAXED);
    msHeapHandle* here = msHeapCurrent;
    if (ownerReadAheadOfRegion != here) { msHeapFreeRemote(here, ownerReadAheadOfRegion, p, size); return; }
#else
    msHeapHandle* here = &msHeapOnly;
#endif
    if (msHeapNotCellSize(size)) {
#if !(MS_HEAP_THREADS && MS_HEAP_DISCARD_STRICT)
        if (size > MS_HEAP_SMALL_ROOM) { msHeapDeallocBig(MS_HEAP_REGION(here), (msHeapBig*)base); return; }
#endif
        msHeapFreeSlow(p);
        return;
    }
    msHeapSmall* chunk = (msHeapSmall*)base;
    msHeapCell* cell = p;
    if (msHeapCellOffset(chunk, cell) >= chunk->acc) { msHeapFreeSlow(p); return; }
    if (msHeapMarkOf(cell) == msHeapHomeMark(chunk)) { msHeapFreeSlow(p); return; }
    msHeapLinkHome(MS_HEAP_REGION(here), chunk, cell, size);
}

static __attribute__((noinline)) void msHeapFreeSlow(void* p) {
    if (!p) return;
    msHeapChunk* base = msHeapPage(p);
    msHeapHandle* owner = __atomic_load_n(&base->owner, __ATOMIC_RELAXED);
    size_t size = msHeapSizeOf(base);
#if MS_HEAP_THREADS
    msHeapHandle* here = msHeapCurrent;
    if (here == &msHeapUnattached) here = msHeapAcquire();
#else
    msHeapHandle* here = &msHeapOnly;
    (void)owner;
#endif
    if (size <= MS_HEAP_SMALL_ROOM) {
        if (!size || size % MS_HEAP_ALIGN) msHeapFreedTwice(p);
#if MS_HEAP_THREADS
        if (owner != here) {
            msHeapFreeRemote(here, owner, p, size);
            return;
        }
#endif
        msHeapPutHome(MS_HEAP_REGION(here), (msHeapSmall*)base, p, size);
    } else {
#if MS_HEAP_THREADS
        if (owner != here) {
            msHeapFreeRemote(here, owner, p, size);
            return;
        }
#endif
        msHeapDeallocBig(MS_HEAP_REGION(here), (msHeapBig*)base);
#if MS_HEAP_THREADS && MS_HEAP_DISCARD_STRICT
        static _Thread_local unsigned strictFrees;
        if (++strictFrees % 8 == 0) msHeapReturnIdle();
#endif
    }
}

#if MS_HEAP_THREADS
/* Pages of a free chunk that was never handed out were never touched, so only dirty chunks go
 * back. A chunk too small to discard goes with a discarded neighbour, which a second sweep sees. */
static int msHeapDiscardDue(msHeapRegion* a, int64_t now, size_t* pagesLeft) {
    int discarded = 0;
    a->returnDue = 0;
    for (unsigned fl = 0; fl < MS_HEAP_FL_COUNT; ++fl) {
        for (unsigned sl = 0; sl < MS_HEAP_SL_COUNT; ++sl) {
            for (msHeapBig* chunk = a->matrix[fl][sl]; chunk; chunk = chunk->next) {
                if (chunk->zeroed || !msHeapReturnable(a, chunk)) continue;
                int64_t since = *msHeapUnusedSince(chunk);
                int64_t due = since + MS_HEAP_RETURN_AFTER_MS + MS_HEAP_RETURN_STEP_MS;
                if (now < due || !*pagesLeft) {
                    if (!a->returnDue || due < a->returnDue) a->returnDue = due;
                    continue;
                }
                size_t pages = chunk->base.size / MS_HEAP_PAGE_SIZE - 1;
                int cut = pages > *pagesLeft;
                if (cut) {
                    pages = *pagesLeft;
                    msHeapRemoveBig(a, chunk);
                    msHeapInsertUnused(a, msHeapSplit(a, chunk, (pages + 1) * MS_HEAP_PAGE_SIZE), since);
                    msHeapInsertBig(a, chunk);
                }
                if (pages) msHeapDiscardPages((unsigned char*)chunk + MS_HEAP_PAGE_SIZE, pages * MS_HEAP_PAGE_SIZE);
                *pagesLeft -= pages;
                chunk->zeroed = MS_HEAP_DISCARDED;
                if (cut) return 1;
                discarded = 1;
            }
        }
    }
    return discarded;
}

static void msHeapJoinDiscarded(msHeapRegion* a) {
    for (unsigned fl = 0; fl < MS_HEAP_FL_COUNT; ++fl) {
        for (unsigned sl = 0; sl < MS_HEAP_SL_COUNT; ++sl) {
            msHeapBig* chunk = a->matrix[fl][sl];
            while (chunk) {
                uintptr_t address = (uintptr_t)chunk + chunk->base.size;
                msHeapBig* right = (msHeapBig*)address;
                if (!(chunk->zeroed & MS_HEAP_DISCARDED) || !msHeapFreeDiscarded(a, address) ||
                    chunk->base.size + right->base.size > MS_HEAP_MAX_BIG) {
                    chunk = chunk->next;
                    continue;
                }
                msHeapRemoveBig(a, right);
                msHeapRemoveBig(a, chunk);
                msHeapExclude(a, address);
                msHeapSetSize(&chunk->base, chunk->base.size + right->base.size);
                msHeapUpdateNext(a, chunk);
                msHeapInsertBig(a, chunk);
                chunk = a->matrix[fl][sl];
            }
        }
    }
}

static void msHeapReturnMost(msHeapRegion* a, int64_t now, size_t most) {
    msHeapPostBatches(msHeapOwnerOf(a));
    msHeapDropBatches(msHeapOwnerOf(a), now == INT64_MAX ? 0 : MS_HEAP_OPEN_BATCHES);
    int moreLeft = 0;
    size_t pagesLeft = MS_HEAP_TURN_PAGES;
    if (now == INT64_MAX) {
        msHeapReleaseEmpty(a, SIZE_MAX);
        pagesLeft = SIZE_MAX;
    } else moreLeft = msHeapReleaseAged(a, now, most);
    if (msHeapDiscardDue(a, now, &pagesLeft)) {
        while (msHeapDiscardDue(a, now, &pagesLeft)) {}
        msHeapJoinDiscarded(a);
    }
    msHeapNoteAgedDue(a);
    if (moreLeft) a->returnDue = now;
}

static void msHeapReturn(msHeapRegion* a, int64_t now) {
    msHeapReturnMost(a, now, MS_HEAP_TURN_CELLS);
}

static void msHeapReturnOldAt(msHeapRegion* a, int64_t now, size_t most) {
    if (a->returnDue && now >= a->returnDue) msHeapReturnMost(a, now, most);
    else if (msHeapAgeEmpties(a, now, most)) a->returnDue = now;
}

static void msHeapReturnOld(msHeapRegion* a, size_t most) {
    int64_t now = msHeapClockOfBigOp(a);
    if ((a->returnDue && now >= a->returnDue) || a->empties || (a->emptied && most)) msHeapReturnOldAt(a, now, most);
}

void msHeapReturnIdle(void) {
    if (msHeapCurrent != &msHeapUnattached) msHeapReturn(MS_HEAP_REGION(msHeapCurrent), INT64_MAX);
}

void msHeapReturnUnused(void) {
    if (msHeapCurrent == &msHeapUnattached) return;
    msHeapRegion* a = MS_HEAP_REGION(msHeapCurrent);
    int pending = msHeapReceivePending(a);
    if (pending || a->returnDue || a->empties || a->emptied) {
        int64_t now = msHeapReadClock(a);
        if (pending && msHeapReceive(a, MS_HEAP_TURN_CELLS)) a->returnDue = now;
        else msHeapReturnOldAt(a, now, MS_HEAP_TURN_CELLS);
    } else a->clockLeft = 0;
}

int msHeapIdleWaitMs(int waitMs) {
    msHeapHandle* here = msHeapCurrent;
    if (waitMs == 0 || here == &msHeapUnattached) return waitMs;
    msHeapRegion* a = MS_HEAP_REGION(here);
    int pending = msHeapReceivePending(a);
    if (!pending && !a->returnDue && !a->empties && !a->emptied) return waitMs;
    int64_t now = msHeapReadClock(a);
    if (pending && msHeapReceive(a, MS_HEAP_TURN_CELLS)) a->returnDue = now;
    if (msHeapAgeEmpties(a, now, MS_HEAP_TURN_CELLS)) a->returnDue = now;
    if (!a->returnDue) return waitMs;
    int64_t left = a->returnDue - now;
    if (left < 1) left = 1;
    return waitMs < 0 || waitMs > left ? (int)left : waitMs;
}
#endif

static size_t msHeapUsable(void* p) {
    msHeapChunk* base = msHeapPage(p);
    size_t size = msHeapSizeOf(base);
    if (size <= MS_HEAP_SMALL_ROOM) return size;
    return (uintptr_t)base + size - (uintptr_t)p;
}

static int msHeapGrowInPlace(void* p, size_t newSize, size_t* zeroFrom) {
    msHeapChunk* base = msHeapPage(p);
#if MS_HEAP_THREADS
    if (__atomic_load_n(&base->owner, __ATOMIC_RELAXED) != msHeapCurrent) return 0;
#endif
    if (base->size <= MS_HEAP_SMALL_ROOM || base->size > MS_HEAP_MAX_BIG) return 0;
    size_t lead = (uintptr_t)p - (uintptr_t)base;
    if (newSize > MS_HEAP_MAX_BIG - lead) return 0;
    size_t bytes = msHeapRound(newSize + lead, MS_HEAP_PAGE_SIZE);
    msHeapBig* chunk = (msHeapBig*)base;
    msHeapRegion* a = MS_HEAP_REGION(base->owner);
    size_t oldBytes = chunk->base.size;
    uintptr_t address = (uintptr_t)chunk + oldBytes;
    if (!msHeapContains(a, address)) return 0;
    msHeapBig* right = (msHeapBig*)address;
    if ((right->base.prevSize & 1) || oldBytes + right->base.size < bytes) return 0;
    msHeapRemoveBig(a, right);
    msHeapRearm(a, right, bytes - oldBytes);
    size_t rightZeroed = right->zeroed & MS_HEAP_ZEROED;
    msHeapExclude(a, address);
    msHeapSetSize(&chunk->base, oldBytes + right->base.size);
    if (chunk->base.size >= bytes + MS_HEAP_PAGE_SIZE) {
        msHeapBig* rest = msHeapSplit(a, chunk, bytes);
        rest->zeroed = rightZeroed;
        if (rightZeroed) msHeapInsertBig(a, rest);
        else msHeapInsertUnused(a, rest, *msHeapUnusedSince(right));
    } else msHeapUpdateNext(a, chunk);
    a->occupied += chunk->base.size - oldBytes;
    *zeroFrom = rightZeroed ? oldBytes + offsetof(msHeapBig, data) - lead : newSize;
    return 1;
}

/* A resize refuses a block a free on this thread would refuse, before it keeps, grows or copies it. */
static void msHeapCheckLive(void* p) {
    msHeapChunk* base = msHeapPage(p);
    size_t size = msHeapSizeOf(base);
    if (size > MS_HEAP_SMALL_ROOM) {
        if (msHeapBigState((msHeapBig*)base) != MS_HEAP_BIG_IN_USE) msHeapFreedTwice(p);
        return;
    }
    msHeapSmall* chunk = (msHeapSmall*)base;
    if (!size || size % MS_HEAP_ALIGN || msHeapCellOffset(chunk, p) >= msHeapHandedOut(chunk)) msHeapFreedTwice(p);
    uintptr_t mark = msHeapMarkOf(p);
    if (mark == msHeapSentMark(chunk)) msHeapFreedTwice(p);
    if (mark != msHeapHomeMark(chunk)) return;
#if MS_HEAP_THREADS
    if (__atomic_load_n(&base->owner, __ATOMIC_RELAXED) != msHeapCurrent) msHeapFreedTwice(p);
#endif
    msHeapCheckFree(chunk, p);
}

static void* msHeapResize(void* p, size_t newSize, size_t* zeroFrom) {
    *zeroFrom = newSize;
    if (!newSize) {
        msHeapFree(p);
        return NULL;
    }
    int zeroed;
    if (!p) {
        void* fresh = msHeapTakeTracked(newSize, &zeroed);
        if (zeroed) *zeroFrom = 0;
        return fresh;
    }
    msHeapCheckLive(p);
    size_t usable = msHeapUsable(p);
    if (newSize <= usable && newSize >= usable / 2) return p;
    if (newSize > usable && msHeapGrowInPlace(p, newSize, zeroFrom)) return p;
    void* result = msHeapTakeTracked(newSize, &zeroed);
    size_t kept = usable < newSize ? usable : newSize;
    msHeapCopy(result, p, kept);
    msHeapFree(p);
    if (zeroed) *zeroFrom = kept;
    return result;
}

void* msHeapRealloc(void* p, size_t oldSize, size_t newSize) {
    (void)oldSize;
    size_t zeroFrom;
    return msHeapResize(p, newSize, &zeroFrom);
}

void* msHeapRealloc0(void* p, size_t oldSize, size_t newSize) {
    size_t zeroFrom;
    void* result = msHeapResize(p, newSize, &zeroFrom);
    if (newSize > oldSize) {
        size_t end = zeroFrom < newSize ? zeroFrom : newSize;
        if (end > oldSize) msHeapZero((unsigned char*)result + oldSize, end - oldSize);
    }
    return result;
}

void msHeapReset(void) {
#if MS_HEAP_THREADS
    msHeapOutOfMemory();
#else
    msHeapZero(&msHeapOnly, sizeof(msHeapOnly));
    msHeapResetPages();
#endif
}

#endif
#endif

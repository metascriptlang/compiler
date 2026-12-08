#ifndef MS_ALLOCATOR_LAYOUT_H
#define MS_ALLOCATOR_LAYOUT_H

#include <stddef.h>
#include <stdint.h>

#include "allocator.h"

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
    msHeapHandle* regionHandle;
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
#define MS_HEAP_BIG_DATA_OFFSET offsetof(msHeapBig, data)

_Static_assert(offsetof(msHeapBig, data) + (MS_HEAP_SPREAD_SLOTS - 1) * MS_HEAP_SPREAD_STEP < MS_HEAP_PAGE_SIZE,
               "a spread big payload must start in its chunk's first page, where msHeapPage finds the header");

#endif

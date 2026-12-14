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

#include "allocatorInternals.h"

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

msHeapHandle* msHeapRetired;

/* The pool of retired handles: a thread's region goes back to it when the thread releases, and the next thread to take
 * or free adopts one whole, with the pending remote frees on it. The region itself is thread-local storage by value in
 * std/core/system/heap/regionIndex.cms. */
msHeapHandle* msHeapPoolPop(void) {
    msHeapLock();
    msHeapHandle* handle = msHeapRetired;
    if (handle) msHeapRetired = handle->nextRetired;
    msHeapUnlock();
    return handle;
}

void msHeapPoolPush(msHeapHandle* handle) {
    msHeapLock();
    handle->nextRetired = msHeapRetired;
    msHeapRetired = handle;
    msHeapUnlock();
}

void msHeapThreadFlush(void) {
    if (msHeapCurrentHandle()) msHeapPostBatches(msHeapCurrentHandle());
}

void msHeapThreadRelease(void) { msHeapReleaseRegion(); }

#ifndef MS_HEAP_KEPT_FIRST_PAGES
#define MS_HEAP_KEPT_FIRST_PAGES 1024
#endif

static void* msHeapKept[MS_HEAP_KEPT_FIRST_PAGES];
static size_t msHeapKeptBytes[MS_HEAP_KEPT_FIRST_PAGES];
static size_t msHeapKeptNext;

/* A freed huge chunk keeps its first page, reading as zeros, so a second free of it finds no chunk
 * header instead of whatever the OS maps there next; the oldest kept page goes once a later free
 * would keep one more, since every kept page costs the process one mapping. */
void msHeapReleaseHuge(void* p, size_t bytes) {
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

#else

MS_HEAP_API msHeapHandle msHeapOnly;
void msHeapThreadRelease(void) {}
void msHeapThreadFlush(void) {}

#endif

#if MS_HEAP_THREADS
static inline int msHeapReceivePending(msHeapRegion* a) {
    return a->received || __atomic_load_n(&msHeapOwnerOf(a)->inbox, __ATOMIC_RELAXED);
}
#else
#define msHeapReceive(a, most) ((void)0)
#define msHeapReceivePending(a) 0
#endif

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

int msHeapReleaseEmpty(msHeapRegion* a, size_t most) {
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

int msHeapAgeEmpties(msHeapRegion* a, int64_t now, size_t most) {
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

void msHeapReturn(msHeapRegion* a, int64_t now) {
    msHeapReturnMost(a, now, MS_HEAP_TURN_CELLS);
}

void msHeapReturnOldAt(msHeapRegion* a, int64_t now, size_t most) {
    if (a->returnDue && now >= a->returnDue) msHeapReturnMost(a, now, most);
    else if (msHeapAgeEmpties(a, now, most)) a->returnDue = now;
}

void msHeapReturnIdle(void) {
    if (msHeapCurrentHandle()) msHeapReturn(&msHeapThreadRegion, INT64_MAX);
}

void msHeapReturnUnused(void) {
    if (!msHeapCurrentHandle()) return;
    msHeapRegion* a = &msHeapThreadRegion;
    int pending = msHeapReceivePending(a);
    if (pending || a->returnDue || a->empties || a->emptied) {
        int64_t now = msHeapReadClock(a);
        if (pending && msHeapReceive(a, MS_HEAP_TURN_CELLS)) a->returnDue = now;
        else msHeapReturnOldAt(a, now, MS_HEAP_TURN_CELLS);
    } else a->clockLeft = 0;
}

int msHeapIdleWaitMs(int waitMs) {
    if (waitMs == 0 || !msHeapCurrentHandle()) return waitMs;
    msHeapRegion* a = &msHeapThreadRegion;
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
    if (msHeapOwnerRead(base) != msHeapCurrentHandle()) return 0;
#endif
    if (base->size <= MS_HEAP_SMALL_ROOM || base->size > MS_HEAP_MAX_BIG) return 0;
    size_t lead = (uintptr_t)p - (uintptr_t)base;
    if (newSize > MS_HEAP_MAX_BIG - lead) return 0;
    size_t bytes = msHeapRound(newSize + lead, MS_HEAP_PAGE_SIZE);
    msHeapBig* chunk = (msHeapBig*)base;
#if MS_HEAP_THREADS
    msHeapRegion* a = &msHeapThreadRegion;
#else
    msHeapRegion* a = msHeapOnlyRegion();
#endif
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
    if (!size || size % MS_HEAP_ALIGN || msHeapCellOffsetOf(chunk, p) >= msHeapHandedOut(chunk)) msHeapFreedTwice(p);
    uintptr_t mark = msHeapMarkOf(p);
    if (mark == msHeapSentMark(chunk)) msHeapFreedTwice(p);
    if (mark != msHeapHomeMark(chunk)) return;
#if MS_HEAP_THREADS
    if (msHeapOwnerRead(base) != msHeapCurrentHandle()) msHeapFreedTwice(p);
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

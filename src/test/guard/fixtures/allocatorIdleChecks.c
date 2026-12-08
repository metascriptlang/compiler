#include "runtime/allocator.h"
#include "runtime/allocatorInternals.h"
#include <stdint.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <pthread.h>
#endif

#define msHeapCurrent (msHeapCurrentHandle())
static int64_t probeNowMs = 1000300;
static unsigned probeClockReads;
unsigned msProbeClockEvery = 1;
#define probeClockEvery msProbeClockEvery

int64_t msProbeNowMs(void) {
    __atomic_add_fetch(&probeClockReads, 1, __ATOMIC_RELAXED);
    return probeNowMs;
}
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !MS_HEAP_THREADS
#error "allocatorIdleChecks needs the threaded allocator"
#endif

static const char* phase;
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "GUARD-FAIL allocator idle %s line %d: %s\n", phase, __LINE__, #x); abort(); } } while (0)

/* The strictest page source: one reservation carved front to back, whose discarded pages fault
 * on any access until reused and come back holding 0xa5, the bytes no OS promises to clear. */
enum { RESERVED = 1536 << 20, UNCLEARED = 0xa5 };
static unsigned char* reserved;
static size_t carved;
static size_t discardedBytes, reusedBytes;

#if defined(_WIN32)
typedef HANDLE probeThread;
typedef struct { void (*fn)(void*); void* arg; } probeStart;
static DWORD WINAPI probeTrampoline(LPVOID raw) { probeStart s = *(probeStart*)raw; free(raw); s.fn(s.arg); return 0; }
static probeThread probeSpawn(void (*fn)(void*), void* arg) {
    probeStart* s = malloc(sizeof *s); s->fn = fn; s->arg = arg;
    probeThread t = CreateThread(NULL, 0, probeTrampoline, s, 0, NULL); CHECK(t != NULL); return t;
}
static void probeJoin(probeThread t) { WaitForSingleObject(t, INFINITE); CloseHandle(t); }
static void reserve(void) { reserved = VirtualAlloc(NULL, RESERVED, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE); CHECK(reserved != NULL); }
static void protectNone(void* p, size_t n) { DWORD old; CHECK(VirtualProtect(p, n, PAGE_NOACCESS, &old)); }
static int protectRw(void* p, size_t n) { DWORD old; return VirtualProtect(p, n, PAGE_READWRITE, &old) != 0; }
#else
#include <sys/mman.h>
#include <unistd.h>
typedef pthread_t probeThread;
typedef struct { void (*fn)(void*); void* arg; } probeStart;
static void* probeTrampoline(void* raw) { probeStart s = *(probeStart*)raw; free(raw); s.fn(s.arg); return NULL; }
static probeThread probeSpawn(void (*fn)(void*), void* arg) {
    probeStart* s = malloc(sizeof *s); s->fn = fn; s->arg = arg;
    probeThread t; CHECK(pthread_create(&t, NULL, probeTrampoline, s) == 0); return t;
}
static void probeJoin(probeThread t) { pthread_join(t, NULL); }
static void reserve(void) {
    reserved = mmap(NULL, RESERVED, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    CHECK(reserved != MAP_FAILED);
}
static int osPages(void** p, size_t* n, int touched) {
    uintptr_t page = (uintptr_t)sysconf(_SC_PAGESIZE), grow = touched ? page - 1 : 0;
    if (!*n) return 0;
    uintptr_t start = ((uintptr_t)*p + page - 1 - grow) & ~(page - 1), end = ((uintptr_t)*p + *n + grow) & ~(page - 1);
    if (end <= start) return 0;
    *p = (void*)start; *n = end - start;
    return 1;
}
static void protectNone(void* p, size_t n) { if (osPages(&p, &n, 0)) CHECK(mprotect(p, n, PROT_NONE) == 0); }
static int protectRw(void* p, size_t n) { return !osPages(&p, &n, 1) || mprotect(p, n, PROT_READ | PROT_WRITE) == 0; }
#endif

static int reserveLock;
static void reserveOnce(void) {
    if (__atomic_load_n(&reserved, __ATOMIC_ACQUIRE)) return;
    while (__atomic_exchange_n(&reserveLock, 1, __ATOMIC_ACQUIRE)) {}
    if (!reserved) reserve();
    __atomic_store_n(&reserveLock, 0, __ATOMIC_RELEASE);
}

void* msProbeTryAllocPages(size_t bytes) {
    reserveOnce();
    size_t at = __atomic_fetch_add(&carved, bytes, __ATOMIC_RELAXED);
    return at + bytes <= RESERVED ? reserved + at : NULL;
}
void msProbeDeallocPages(void* p, size_t bytes) { (void)p; (void)bytes; }
int msProbeKeepFirstPage(void* p, size_t bytes) { (void)p; (void)bytes; return 1; }
void msProbeDropFirstPage(void* p, size_t bytes) { (void)p; (void)bytes; }
_Noreturn void msProbeFreedTwice(void* p) { (void)p; fprintf(stderr, "GUARD-FAIL allocator idle %s: a block was freed twice\n", phase); abort(); }
void msProbeResetPages(void) {}
_Noreturn void msProbeOutOfMemory(void) { fprintf(stderr, "GUARD-FAIL allocator idle %s: out of memory\n", phase); abort(); }

void msProbeDiscardPages(void* p, size_t bytes) {
    CHECK(((uintptr_t)p & (MS_HEAP_PAGE_SIZE - 1)) == 0);
    CHECK(msHeapContains(MS_HEAP_REGION(msHeapCurrent), (uintptr_t)p) == 0);
    memset(p, UNCLEARED, bytes);
    protectNone(p, bytes);
    __atomic_add_fetch(&discardedBytes, bytes, __ATOMIC_RELAXED);
}

int msProbeReusePages(void* p, size_t bytes) {
    __atomic_add_fetch(&reusedBytes, bytes, __ATOMIC_RELAXED);
    return protectRw(p, bytes);
}

static void checkZeroWritable(unsigned char* p, size_t n) {
    for (size_t i = 0; i < n; ++i) CHECK(p[i] == 0);
    memset(p, 0x5a, n);
}

enum { MIB = 1 << 20, AGE_MS = MS_HEAP_RETURN_AFTER_MS + MS_HEAP_RETURN_STEP_MS };
static msHeapRegion* region(void) { return MS_HEAP_REGION(msHeapCurrent); }

/* A free chunk without the discarded flag must be readable on every page: a flag lost while
 * its pages were still discarded faults here. */
static void freeChunksSound(void) {
    msHeapRegion* a = MS_HEAP_REGION(msHeapCurrent);
    for (unsigned fl = 0; fl < MS_HEAP_FL_COUNT; ++fl)
        for (unsigned sl = 0; sl < MS_HEAP_SL_COUNT; ++sl)
            for (msHeapBig* chunk = a->matrix[fl][sl]; chunk; chunk = chunk->next) {
                CHECK(chunk->base.size <= MS_HEAP_MAX_BIG && chunk->base.size % MS_HEAP_PAGE_SIZE == 0);
                size_t leftSize = chunk->base.prevSize & ~(size_t)1;
                if (leftSize) {
                    uintptr_t left = (uintptr_t)chunk - leftSize;
                    CHECK(msHeapContains(a, left));
                    size_t size = ((msHeapChunk*)left)->size;
                    CHECK(size == leftSize || (leftSize == MS_HEAP_PAGE_SIZE && size <= MS_HEAP_SMALL_ROOM));
                }
                uintptr_t right = (uintptr_t)chunk + chunk->base.size;
                if (msHeapContains(a, right)) {
                    size_t link = ((msHeapChunk*)right)->prevSize & ~(size_t)1;
                    CHECK(link == 0 || link == chunk->base.size);
                }
                if (chunk->zeroed & MS_HEAP_DISCARDED) continue;
                volatile unsigned char* bytes = (volatile unsigned char*)chunk;
                for (size_t at = 0; at < chunk->base.size; at += MS_HEAP_PAGE_SIZE) (void)bytes[at];
            }
}

static void dirtyChunkGoesBack(void) {
    phase = "a dirty free big chunk goes back, a fresh one stays";
    unsigned char* first = msHeapAlloc(100 * 1024);
    msHeapBig* fresh = (msHeapBig*)((uintptr_t)msHeapPage(first) + msHeapPage(first)->size);
    CHECK(!(fresh->base.prevSize & 1) && fresh->zeroed == MS_HEAP_ZEROED && fresh->base.size >= 2 * MS_HEAP_DISCARD_MIN_BYTES);
    unsigned char* p = msHeapAlloc(MIB);
    memset(p, 0x5a, MIB);
    msHeapFree(p);
    CHECK(region()->returnDue != 0);
    size_t before = discardedBytes;
    msHeapReturnIdle();
    CHECK(region()->returnDue == 0);
    CHECK(discardedBytes - before >= MIB - MS_HEAP_PAGE_SIZE);
    CHECK(fresh->zeroed == MS_HEAP_ZEROED);
    before = discardedBytes;
    msHeapReturnIdle();
    CHECK(discardedBytes == before);
    msHeapFree(first);
}

static void discardedChunkReadsZero(void) {
    phase = "calloc of a discarded chunk reads zero";
    size_t before = reusedBytes;
    checkZeroWritable(msHeapCalloc(1, MIB), MIB);
    CHECK(reusedBytes > before);
}

static void splitOfDiscardedChunk(void) {
    phase = "the parts of a split discarded chunk read zero";
    msHeapReturnIdle();
    unsigned char* small = msHeapCalloc(1, 64 * 1024);
    checkZeroWritable(small, 64 * 1024);
    unsigned char* large = msHeapCalloc(1, 200 * 1024);
    checkZeroWritable(large, 200 * 1024);
    msHeapFree(small);
    msHeapFree(large);
}

/* Two used chunks of exactly the sizes a take would give, side by side between two used
 * chunks, split by hand from one allocation: which free chunk a take picks, and what lies on
 * either side of it, depend on what earlier phases left free. */
static int adjacentPair(size_t leftSize, size_t rightSize, unsigned char** left, unsigned char** right) {
    unsigned fl, sl;
    size_t leftBytes = msHeapSearchMapping(msHeapRound(leftSize + sizeof(msHeapBig), MS_HEAP_PAGE_SIZE), &fl, &sl);
    size_t rightBytes = msHeapSearchMapping(msHeapRound(rightSize + sizeof(msHeapBig), MS_HEAP_PAGE_SIZE), &fl, &sl);
    unsigned char* all = msHeapCalloc(1, 2 * MS_HEAP_PAGE_SIZE + leftBytes + rightBytes - sizeof(msHeapBig));
    msHeapBig* l = msHeapSplit(region(), (msHeapBig*)msHeapPage(all), MS_HEAP_PAGE_SIZE);
    msHeapBig* r = msHeapSplit(region(), l, leftBytes);
    msHeapBig* behind = msHeapSplit(region(), r, rightBytes);
    l->base.prevSize |= 1;
    r->base.prevSize |= 1;
    behind->base.prevSize |= 1;
    l->zeroed = r->zeroed = behind->zeroed = MS_HEAP_BIG_IN_USE;
    memset(l->data, 0, leftSize);
    memset(r->data, 0, rightSize);
    *left = l->data;
    *right = r->data;
    return 1;
}

static void coalesceWithDiscardedNeighbour(void) {
    enum { SIDE = 200 * 1024 };
    unsigned char* left;
    unsigned char* right;
    phase = "a chunk freed beside a discarded left neighbour leaves it discarded until both are";
    CHECK(adjacentPair(SIDE, SIDE, &left, &right));
    msHeapChunk* leftChunk = msHeapPage(left);
    msHeapFree(left);
    enum { FRONT = SIDE / 2, TRIES = 32 };
    unsigned char* fronts[TRIES];
    int front = -1;
    for (int i = 0; i < TRIES && front < 0; ++i) {
        fronts[i] = msHeapAlloc(FRONT);
        if (msHeapPage(fronts[i]) == leftChunk) front = i;
    }
    CHECK(front >= 0);
    for (int i = 0; i < front; ++i) msHeapFree(fronts[i]);
    msHeapBig* rest = (msHeapBig*)((uintptr_t)leftChunk + leftChunk->size);
    CHECK((uintptr_t)rest < (uintptr_t)msHeapPage(right) && !(rest->base.prevSize & 1));
    CHECK((msHeapPage(right)->prevSize & ~(size_t)1) == rest->base.size);
    msHeapReturnIdle();
    CHECK(rest->zeroed & MS_HEAP_DISCARDED);
    size_t restSize = rest->base.size, reused = reusedBytes;
    msHeapFree(right);
    CHECK(reusedBytes == reused && (rest->zeroed & MS_HEAP_DISCARDED) && rest->base.size == restSize);
    freeChunksSound();
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    CHECK((rest->zeroed & MS_HEAP_DISCARDED) && rest->base.size >= restSize + SIDE);
    freeChunksSound();
    checkZeroWritable(msHeapCalloc(1, SIDE), SIDE);
    msHeapFree(fronts[front]);
    phase = "a chunk freed beside a discarded right neighbour reads zero";
    CHECK(adjacentPair(SIDE, SIDE, &left, &right));
    msHeapBig* rightChunk = (msHeapBig*)msHeapPage(right);
    msHeapFree(right);
    msHeapReturnIdle();
    CHECK(rightChunk->zeroed & MS_HEAP_DISCARDED);
    msHeapFree(left);
    freeChunksSound();
    checkZeroWritable(msHeapCalloc(1, 2 * SIDE), 2 * SIDE);
}

static void growIntoDiscardedNeighbour(void) {
    phase = "growing in place into a discarded neighbour re-arms the part it takes and reads zero";
    enum { LEFT = 100 * 1024, RIGHT = 2 * MIB, GROWN = 250 * 1024 };
    unsigned char* r;
    unsigned char* rightCell;
    CHECK(adjacentPair(LEFT, RIGHT, &r, &rightCell));
    memset(r, 0x77, LEFT);
    msHeapBig* right = (msHeapBig*)msHeapPage(rightCell);
    msHeapFree(rightCell);
    msHeapReturnIdle();
    CHECK(right->zeroed & MS_HEAP_DISCARDED);
    size_t reused = reusedBytes;
    unsigned char* grown = msHeapRealloc0(r, LEFT, LEFT + GROWN);
    CHECK(grown == r);
    CHECK(reusedBytes - reused <= GROWN + 2 * MS_HEAP_PAGE_SIZE);
    msHeapBig* rest = (msHeapBig*)((uintptr_t)msHeapPage(grown) + msHeapPage(grown)->size);
    CHECK(!(rest->base.prevSize & 1) && (rest->zeroed & MS_HEAP_DISCARDED));
    for (size_t i = 0; i < LEFT; ++i) CHECK(grown[i] == 0x77);
    checkZeroWritable(grown + LEFT, GROWN);
    msHeapFree(grown);
}

enum { HANDED = 64, ROUNDS = 40 };
static void* handed[HANDED];
static volatile int handedReady;
static void freeHanded(void* arg) {
    (void)arg;
    for (int round = 0; round < ROUNDS; ++round) {
        while (!__atomic_load_n(&handedReady, __ATOMIC_ACQUIRE)) {}
        for (int i = 0; i < HANDED; ++i) msHeapFree(handed[i]);
        __atomic_store_n(&handedReady, 0, __ATOMIC_RELEASE);
    }
    msHeapThreadRelease();
}

static void remoteFreesRaceIdleReturns(void) {
    phase = "remote big frees racing idle returns";
    probeThread t = probeSpawn(freeHanded, NULL);
    for (int round = 0; round < ROUNDS; ++round) {
        for (int i = 0; i < HANDED; ++i) {
            size_t n = (size_t)(16 + (i * 7 + round) % 48) * 4096;
            unsigned char* p = msHeapCalloc(1, n);
            checkZeroWritable(p, n);
            handed[i] = p;
        }
        __atomic_store_n(&handedReady, 1, __ATOMIC_RELEASE);
        while (__atomic_load_n(&handedReady, __ATOMIC_ACQUIRE)) msHeapReturnIdle();
    }
    probeJoin(t);
    msHeapReturnIdle();
    CHECK(MS_HEAP_REGION(msHeapCurrent)->received == NULL && __atomic_load_n(&msHeapCurrent->inbox, __ATOMIC_ACQUIRE) == NULL);
    checkZeroWritable(msHeapCalloc(1, 2 * MIB), 2 * MIB);
}

static void allocateFreeRelease(void* arg) {
    (void)arg;
    unsigned char* p = msHeapAlloc(MIB);
    memset(p, 0x5a, MIB);
    msHeapFree(p);
    msHeapThreadRelease();
}

static void releasingThreadReturnsPages(void) {
    phase = "a thread that releases its region returns its free pages";
    size_t before = discardedBytes;
    probeJoin(probeSpawn(allocateFreeRelease, NULL));
    CHECK(discardedBytes - before >= MIB - MS_HEAP_PAGE_SIZE);
}

static int64_t stampOf(int64_t now) { return now - now % MS_HEAP_RETURN_STEP_MS; }

static void unusedChunkWaitsItsAge(void) {
    phase = "a free chunk goes back once it stayed unused for the return age, on a turn that never waits";
    msHeapReturnIdle();
    unsigned char* p = msHeapAlloc(MIB);
    memset(p, 0x5a, MIB);
    probeNowMs += MS_HEAP_RETURN_STEP_MS + 300 - probeNowMs % MS_HEAP_RETURN_STEP_MS;
    msHeapFree(p);
    size_t before = discardedBytes;
    CHECK(msHeapIdleWaitMs(0) == 0);
    int wait = msHeapIdleWaitMs(-1);
    CHECK(wait == stampOf(probeNowMs) + AGE_MS - probeNowMs && msHeapIdleWaitMs(wait + 1) == wait && msHeapIdleWaitMs(5) == 5);
    probeNowMs += wait - 1;
    msHeapReturnUnused();
    CHECK(discardedBytes == before && msHeapIdleWaitMs(-1) == 1);
    probeNowMs += 1;
    msHeapReturnUnused();
    CHECK(discardedBytes - before >= MIB - MS_HEAP_PAGE_SIZE && msHeapIdleWaitMs(-1) == -1);
}

static void splitRestKeepsItsAge(void) {
    phase = "the rest of a split chunk goes back when the whole chunk's age is reached";
    enum { WHOLE = 4 * MIB, TRIES = 32 };
    msHeapReturnIdle();
    unsigned char* p = msHeapAlloc(WHOLE);
    memset(p, 0x5a, WHOLE);
    msHeapFree(p);
    probeNowMs += AGE_MS - 1000;
    unsigned char* takes[TRIES];
    int inside = -1;
    for (int i = 0; i < TRIES && inside < 0; ++i) {
        takes[i] = msHeapAlloc(MIB);
        if (takes[i] >= p && takes[i] < p + WHOLE) inside = i;
    }
    CHECK(inside >= 0);
    size_t before = discardedBytes;
    probeNowMs += 1000;
    msHeapReturnUnused();
    CHECK(discardedBytes - before >= 2 * MIB);
    for (int i = 0; i <= inside; ++i) msHeapFree(takes[i]);
}

/* A take that re-arms a discarded chunk stamps what it leaves of it with the clock rounded down to
 * the return step, so one return turn reads every chunk of that second alike. */
static void rearmStampsTheRoundedClock(void) {
    phase = "the rest of a re-armed discarded chunk carries the clock rounded to the return step";
    enum { WHOLE = 4 * MIB, REQUEST = 20 * 1024, TRIES = 32 };
    const int64_t phaseMs = probeNowMs % MS_HEAP_RETURN_STEP_MS;
    msHeapReturnIdle();
    unsigned char* p = msHeapAlloc(WHOLE);
    memset(p, 0x5a, WHOLE);
    msHeapFree(p);
    probeNowMs += AGE_MS + MS_HEAP_RETURN_STEP_MS + 300 - probeNowMs % MS_HEAP_RETURN_STEP_MS;
    msHeapReturnUnused();
    void* takes[TRIES];
    int taken = 0, rearmed = 0;
    while (taken < TRIES && !rearmed) {
        size_t before = reusedBytes;
        takes[taken++] = msHeapAlloc(REQUEST);
        rearmed = reusedBytes > before;
    }
    CHECK(rearmed);
    msHeapBig* chunk = (msHeapBig*)msHeapPage(takes[taken - 1]);
    msHeapBig* rest = (msHeapBig*)((unsigned char*)chunk + chunk->base.size);
    CHECK(msHeapContains(region(), (uintptr_t)rest) && (rest->base.prevSize & 1) == 0 && rest->zeroed == 0);
    CHECK(*msHeapUnusedSince(rest) == stampOf(probeNowMs));
    for (int i = 0; i < taken; ++i) msHeapFree(takes[i]);
    msHeapReturnIdle();
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    probeNowMs += MS_HEAP_RETURN_STEP_MS + phaseMs - probeNowMs % MS_HEAP_RETURN_STEP_MS;
}

static void joinedChunkKeepsTheOlderAge(void) {
    phase = "a chunk joined to an older free neighbour goes back when the older one's age is reached";
    unsigned char* left;
    unsigned char* right;
    CHECK(adjacentPair(MIB, MIB, &left, &right));
    msHeapReturnIdle();
    msHeapFree(right);
    probeNowMs += AGE_MS - 1000;
    msHeapFree(left);
    size_t before = discardedBytes;
    probeNowMs += 1000;
    msHeapReturnUnused();
    CHECK(discardedBytes - before >= 2 * MIB - MS_HEAP_PAGE_SIZE);
}

static void laterChunkJoinsTheOlderOneOnItsLeft(void) {
    phase = "a chunk freed to the right of an older free one of its size goes back with it";
    unsigned char* left;
    unsigned char* right;
    CHECK(adjacentPair(MIB, MIB, &left, &right));
    msHeapChunk* joined = msHeapPage(left);
    msHeapReturnIdle();
    msHeapFree(left);
    probeNowMs += 5000;
    msHeapFree(right);
    CHECK(joined->size >= 2 * MIB && !msHeapContains(region(), (uintptr_t)msHeapPage(right)));
    probeNowMs += AGE_MS - 5000;
    size_t before = discardedBytes;
    msHeapReturnUnused();
    CHECK(discardedBytes - before >= 2 * MIB - MS_HEAP_PAGE_SIZE && msHeapIdleWaitMs(-1) == -1);
}

static void youngerChunkWaitsItsOwnAge(void) {
    phase = "a chunk freed later stays when an older one that it does not touch goes back";
    unsigned char* keptLeft;
    unsigned char* older;
    unsigned char* keptRight;
    unsigned char* right;
    CHECK(adjacentPair(MIB, MIB, &keptLeft, &older));
    CHECK(adjacentPair(MIB, MIB, &keptRight, &right));
    msHeapBig* younger = (msHeapBig*)msHeapPage(right);
    msHeapReturnIdle();
    msHeapFree(older);
    probeNowMs += 5000;
    msHeapFree(right);
    probeNowMs += AGE_MS - 5000;
    size_t before = discardedBytes;
    msHeapReturnUnused();
    CHECK(discardedBytes - before >= MIB - MS_HEAP_PAGE_SIZE && !younger->zeroed && msHeapIdleWaitMs(-1) == 5000);
    probeNowMs += 5000;
    msHeapReturnUnused();
    CHECK(discardedBytes - before >= 2 * MIB - 2 * MS_HEAP_PAGE_SIZE && msHeapIdleWaitMs(-1) == -1);
}

/* Takes the front of a free chunk as msHeapGetBig does. */
static msHeapBig* takeFront(msHeapBig* chunk, size_t size) {
    msHeapRegion* a = region();
    msHeapRemoveBig(a, chunk);
    msHeapInsertUnused(a, msHeapSplit(a, chunk, size), *msHeapUnusedSince(chunk));
    chunk->base.prevSize |= 1;
    chunk->zeroed = MS_HEAP_BIG_IN_USE;
    return chunk;
}

/* Frees a chunk without joining it, as the size cap of a big chunk leaves two free neighbours. */
static void freeUnjoined(msHeapBig* chunk) {
    chunk->base.prevSize &= ~(size_t)1;
    chunk->zeroed = 0;
    msHeapInsertUnused(region(), chunk, msHeapUnusedNow());
}

static void largeChunkKeepsItsAgeBesideAnOlderSmallOne(void) {
    phase = "a large chunk joined to an older small one waits its own age";
    enum { SMALL = 2 * MS_HEAP_PAGE_SIZE };
    unsigned char* fence;
    unsigned char* right;
    CHECK(adjacentPair(MIB, 4 * MIB, &fence, &right));
    msHeapBig* large = (msHeapBig*)msHeapPage(right);
    msHeapReturnIdle();
    msHeapFree(right);
    takeFront(large, large->base.size - SMALL);
    probeNowMs += AGE_MS - 1000;
    msHeapReleaseBig(region(), large);
    size_t before = discardedBytes;
    probeNowMs += 1000;
    msHeapReturnUnused();
    CHECK(discardedBytes == before && !large->zeroed);
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    CHECK(large->zeroed & MS_HEAP_DISCARDED);
    msHeapFree(fence);
}

static void smallChunkJoinsANeighbourDiscardedInTheSameReturn(void) {
    phase = "a small free chunk joins a neighbour that the same return discards";
    enum { SMALL = 2 * MS_HEAP_PAGE_SIZE };
    unsigned char* fence;
    unsigned char* right;
    CHECK(adjacentPair(MIB, 4 * MIB, &fence, &right));
    msHeapBig* small = (msHeapBig*)msHeapPage(right);
    msHeapReturnIdle();
    msHeapFree(right);
    takeFront(small, SMALL);
    msHeapBig* large = takeFront((msHeapBig*)((uintptr_t)small + SMALL), 2 * MIB);
    freeUnjoined(small);
    freeUnjoined(large);
    CHECK(small->base.size == SMALL && !small->zeroed && !large->zeroed && large->base.size >= 2 * MIB);
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    CHECK((small->zeroed & MS_HEAP_DISCARDED) && small->base.size >= SMALL + 2 * MIB && !msHeapContains(region(), (uintptr_t)large));
    msHeapFree(fence);
}

static void smallChunkBesideDiscardedJoinsIt(void) {
    phase = "a free chunk too small to discard joins a discarded neighbour once its age is reached";
    unsigned char* left;
    unsigned char* right;
    CHECK(adjacentPair(MIB, 2 * MIB, &left, &right));
    msHeapBig* chunk = (msHeapBig*)msHeapPage(right);
    msHeapFree(right);
    msHeapReturnIdle();
    CHECK(chunk->zeroed & MS_HEAP_DISCARDED);
    size_t whole = chunk->base.size;
    msHeapRemoveBig(region(), chunk);
    msHeapRearm(region(), chunk, MS_HEAP_PAGE_SIZE);
    msHeapReleaseBig(region(), chunk);
    uintptr_t rest = (uintptr_t)chunk + chunk->base.size;
    CHECK(chunk->base.size - MS_HEAP_PAGE_SIZE < MS_HEAP_DISCARD_MIN_BYTES && !chunk->zeroed && region()->returnDue != 0);
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    CHECK((chunk->zeroed & MS_HEAP_DISCARDED) && chunk->base.size == whole && !msHeapContains(region(), rest));
    msHeapFree(left);
}

static void smallChunkBesideADiscardedLeftOneJoinsIt(void) {
    phase = "a free chunk too small to discard joins the discarded chunk on its left once its age is reached";
    enum { SIDE = 200 * 1024, SMALL = 32 * 1024 };
    unsigned char* left;
    unsigned char* right;
    CHECK(adjacentPair(SIDE, SMALL, &left, &right));
    msHeapBig* discarded = (msHeapBig*)msHeapPage(left);
    msHeapBig* small = (msHeapBig*)msHeapPage(right);
    msHeapFree(left);
    msHeapReturnIdle();
    CHECK(discarded->zeroed & MS_HEAP_DISCARDED);
    size_t whole = discarded->base.size + small->base.size;
    msHeapFree(right);
    CHECK(small->base.size - MS_HEAP_PAGE_SIZE < MS_HEAP_DISCARD_MIN_BYTES && !small->zeroed && region()->returnDue != 0);
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    CHECK((discarded->zeroed & MS_HEAP_DISCARDED) && discarded->base.size == whole && !msHeapContains(region(), (uintptr_t)small));
}

static msHeapBig* chunkHolding(void* p) {
    uintptr_t at = (uintptr_t)msHeapPage(p);
    while (!msHeapContains(region(), at)) at -= MS_HEAP_PAGE_SIZE;
    return (msHeapBig*)at;
}

static int isSmallChunkOf(void* p, size_t cell) {
    msHeapChunk* page = msHeapPage(p);
    return msHeapContains(region(), (uintptr_t)page) && (page->prevSize & 1) && page->size == cell;
}

enum { SMALL_CELL = 1008, SMALL_PER_PAGE = 4, SMALL_CELLS = 4096, SMALL_RETAKEN = 1024 };
static void* smallCells[SMALL_CELLS];
static void* retaken[SMALL_RETAKEN];

static void emptiedSmallChunksGoBack(void) {
    phase = "small chunks emptied in any order go back once they stayed empty for the return age; one taken again stays";
    for (int i = 0; i < SMALL_CELLS; ++i) {
        smallCells[i] = msHeapAlloc(SMALL_CELL);
        memset(smallCells[i], 0x5a, SMALL_CELL);
    }
    msHeapReturnIdle();
    CHECK(region()->returnDue == 0);
    enum { LATER = SMALL_CELLS - SMALL_RETAKEN };
    for (int i = 0; i < LATER; ++i) msHeapFree(smallCells[SMALL_RETAKEN + (i * 37) % LATER]);
    for (int i = 0; i < SMALL_RETAKEN; ++i) msHeapFree(smallCells[(i * 37) % SMALL_RETAKEN]);
    CHECK(region()->emptied != NULL && region()->empties == NULL && region()->agedEmpties == NULL);
    int wait = msHeapIdleWaitMs(-1);
    CHECK(wait > MS_HEAP_RETURN_AFTER_MS && wait <= AGE_MS);
    CHECK(region()->empties == NULL && region()->agedEmpties != NULL);
    for (int i = 0; i < SMALL_CELLS; ++i) CHECK(isSmallChunkOf(smallCells[i], SMALL_CELL));
    size_t carvedBefore = carved;
    for (int i = 0; i < SMALL_RETAKEN; ++i) {
        retaken[i] = msHeapAlloc(SMALL_CELL);
        memset(retaken[i], 0x5a, SMALL_CELL);
    }
    CHECK(carved == carvedBefore);
    probeNowMs += wait - 1;
    msHeapReturn(region(), probeNowMs);
    for (int i = 0; i < SMALL_CELLS; ++i) CHECK(isSmallChunkOf(smallCells[i], SMALL_CELL));
    CHECK(msHeapIdleWaitMs(-1) == 1);
    size_t before = discardedBytes;
    probeNowMs += 1;
    msHeapReturnUnused();
    int kept = 0;
    for (int i = 0; i < SMALL_CELLS; ++i) {
        if (isSmallChunkOf(smallCells[i], SMALL_CELL)) { ++kept; continue; }
        msHeapBig* chunk = chunkHolding(smallCells[i]);
        CHECK(!(chunk->base.prevSize & 1) && ((chunk->zeroed & MS_HEAP_DISCARDED) || !msHeapReturnable(region(), chunk)));
    }
    CHECK(kept >= SMALL_RETAKEN && kept <= SMALL_RETAKEN + SMALL_PER_PAGE);
    for (int i = 0; i < SMALL_RETAKEN; ++i) CHECK(isSmallChunkOf(retaken[i], SMALL_CELL));
    CHECK(discardedBytes - before >= 2 * MIB);
    freeChunksSound();
    for (int i = 0; i < SMALL_CELLS; ++i) {
        smallCells[i] = msHeapAlloc(SMALL_CELL);
        memset(smallCells[i], 0x5a, SMALL_CELL);
    }
    for (int i = 0; i < SMALL_CELLS; ++i) msHeapFree(smallCells[i]);
    for (int i = 0; i < SMALL_RETAKEN; ++i) msHeapFree(retaken[i]);
}

static void* awayCell;
static int awayStep;
static void awaitStep(int step) { while (__atomic_load_n(&awayStep, __ATOMIC_ACQUIRE) != step) {} }
static void holdInBatch(void* arg) {
    (void)arg;
    msHeapFree(msHeapAlloc(16));
    msHeapFree(awayCell);
    __atomic_store_n(&awayStep, 1, __ATOMIC_RELEASE);
    awaitStep(2);
    msHeapThreadFlush();
    __atomic_store_n(&awayStep, 3, __ATOMIC_RELEASE);
    awaitStep(4);
    msHeapThreadRelease();
}

static void chunkWaitsForACellInAnotherThreadsBatch(void) {
    phase = "a small chunk whose last cell sits in another thread's open batch stays, and joins the big chunks once the cell is home";
    enum { CELL = 2016 };
    unsigned char* kept = msHeapAlloc(CELL);
    unsigned char* mate = msHeapAlloc(CELL);
    unsigned char* other = msHeapAlloc(CELL);
    msHeapSmall* home = (msHeapSmall*)msHeapPage(kept);
    CHECK((msHeapSmall*)msHeapPage(mate) == home && (msHeapSmall*)msHeapPage(other) != home);
    awayCell = kept;
    __atomic_store_n(&awayStep, 0, __ATOMIC_RELEASE);
    probeThread t = probeSpawn(holdInBatch, NULL);
    awaitStep(1);
    msHeapFree(mate);
    msHeapReturnIdle();
    CHECK(isSmallChunkOf(kept, CELL) && home->free == MS_HEAP_SMALL_ROOM - CELL);
    __atomic_store_n(&awayStep, 2, __ATOMIC_RELEASE);
    awaitStep(3);
    CHECK(isSmallChunkOf(kept, CELL) && home->free == MS_HEAP_SMALL_ROOM - CELL);
    msHeapReturnIdle();
    CHECK(!(chunkHolding(kept)->base.prevSize & 1));
    __atomic_store_n(&awayStep, 4, __ATOMIC_RELEASE);
    probeJoin(t);
    msHeapFree(other);
}

/* M10: the owner receives at most MS_HEAP_RECEIVE_BLOCKS blocks at a class's slow path. A chunk
 * with a cell still waiting in the owner's inbox is not empty, and the next return receives the
 * rest and releases the chunk. */
enum { WAIT_PER_PAGE = MS_HEAP_SMALL_ROOM / 16, WAIT_CELLS = 3 * WAIT_PER_PAGE };
_Static_assert(WAIT_CELLS > MS_HEAP_RECEIVE_BLOCKS && WAIT_CELLS < 2 * MS_HEAP_RECEIVE_BLOCKS,
               "the waiting-cell phase needs more cells than one receive takes");
static void* waitCells[WAIT_CELLS];
static void freeWaitCells(void* arg) {
    (void)arg;
    msHeapFree(msHeapAlloc(16));
    for (int i = 0; i < WAIT_CELLS; ++i) msHeapFree(waitCells[i]);
    msHeapThreadRelease();
}

static size_t blocksLeft(msHeapBatch* batch, size_t at) {
    size_t left = 0;
    for (; batch; batch = batch->next, at = 0) left += batch->count - at;
    return left;
}

static void chunkWaitsForACellItsOwnerHasNotReceived(void) {
    phase = "a small chunk with a cell its owner has not received yet stays until a return receives it";
    msHeapReturnIdle();
    for (int i = 0; i < WAIT_CELLS; ++i) waitCells[i] = msHeapAlloc(16);
    void* extra[WAIT_PER_PAGE];
    int extras = 0;
    while (region()->small[1]) {
        CHECK(extras < WAIT_PER_PAGE);
        extra[extras++] = msHeapAlloc(16);
    }
    probeJoin(probeSpawn(freeWaitCells, NULL));
    unsigned char* again = msHeapAlloc(16);
    msHeapBatch* left = region()->received;
    CHECK(left && blocksLeft(left, region()->receivedAt) == WAIT_CELLS - MS_HEAP_RECEIVE_BLOCKS);
    void* waiting = left->blocks[region()->receivedAt];
    msHeapSmall* home = (msHeapSmall*)msHeapPage(waiting);
    CHECK(isSmallChunkOf(waiting, 16) && home->free < MS_HEAP_SMALL_ROOM);
    for (msHeapCell* cell = home->freeList; cell; cell = cell->next) CHECK(cell != waiting);
    msHeapFree(again);
    for (int i = 0; i < extras; ++i) msHeapFree(extra[i]);
    msHeapReturnIdle();
    CHECK(region()->received == NULL && __atomic_load_n(&msHeapCurrent->inbox, __ATOMIC_ACQUIRE) == NULL);
    CHECK(!(chunkHolding(waiting)->base.prevSize & 1));
}

enum { INBOX_BLOCKS = 4 };
static void* inboxBlocks[INBOX_BLOCKS];
static void freeInboxBlocks(void* arg) {
    (void)arg;
    msHeapFree(msHeapAlloc(16));
    for (int i = 0; i < INBOX_BLOCKS; ++i) msHeapFree(inboxBlocks[i]);
    msHeapThreadRelease();
}

static void idleTurnsTakeBackTheInbox(size_t size, int small) {
    msHeapReturnIdle();
    for (int i = 0; i < INBOX_BLOCKS; ++i) {
        inboxBlocks[i] = msHeapAlloc(size);
        memset(inboxBlocks[i], 0x5a, size < MS_HEAP_PAGE_SIZE ? size : MS_HEAP_PAGE_SIZE);
    }
    msHeapReturnIdle();
    CHECK(region()->returnDue == 0 && region()->empties == NULL && region()->agedEmpties == NULL);
    probeJoin(probeSpawn(freeInboxBlocks, NULL));
    CHECK(__atomic_load_n(&msHeapCurrent->inbox, __ATOMIC_ACQUIRE) != NULL);
    size_t before = discardedBytes;
    int wait = msHeapIdleWaitMs(-1);
    CHECK(wait > MS_HEAP_RETURN_AFTER_MS - MS_HEAP_RETURN_STEP_MS && wait <= AGE_MS);
    probeNowMs += wait - 1;
    msHeapReturnUnused();
    CHECK(discardedBytes == before);
    probeNowMs += 1;
    for (int turn = 0; turn < 4; ++turn) msHeapReturnUnused();
    CHECK(msHeapIdleWaitMs(-1) == -1);
    if (small) {
        int kept = 0;
        for (int i = 0; i < INBOX_BLOCKS; ++i) kept += isSmallChunkOf(inboxBlocks[i], size);
        CHECK(kept <= 1);
    } else {
        CHECK(discardedBytes - before >= (INBOX_BLOCKS - 1) * (size_t)MIB);
    }
}

static void idleTurnsTakeBackBigBlocksInTheInbox(void) {
    phase = "a free big chunk that only sits in the owner's inbox goes back on idle loop turns";
    idleTurnsTakeBackTheInbox(MIB, 0);
}

static void idleTurnsTakeBackSmallChunksInTheInbox(void) {
    phase = "a small chunk whose cells only sit in the owner's inbox goes back on idle loop turns";
    idleTurnsTakeBackTheInbox(MS_HEAP_SMALL_ROOM, 1);
}

enum { TURN_CHUNKS = MS_HEAP_TURN_PAGES + 64 };
static unsigned char* turnCells[TURN_CHUNKS];
static int turnChunksLeft(void) {
    int left = 0;
    for (int i = 0; i < TURN_CHUNKS; ++i) left += isSmallChunkOf(turnCells[i], MS_HEAP_SMALL_ROOM);
    return left;
}

static void agedChunksLeaveATurnsShareAtATime(void) {
    phase = "a timed return releases one turn's share of aged empty chunks and the next turn takes the rest";
    for (int i = 0; i < TURN_CHUNKS; ++i) {
        turnCells[i] = msHeapAlloc(MS_HEAP_SMALL_ROOM);
        turnCells[i][0] = 1;
    }
    msHeapReturnIdle();
    CHECK(region()->returnDue == 0 && turnChunksLeft() == TURN_CHUNKS);
    for (int i = 0; i < TURN_CHUNKS; ++i) msHeapFree(turnCells[i]);
    int wait = msHeapIdleWaitMs(-1);
    CHECK(region()->agedEmpties != NULL && wait > MS_HEAP_RETURN_AFTER_MS && wait <= AGE_MS);
    probeNowMs += wait;
    msHeapReturnUnused();
    CHECK(turnChunksLeft() == TURN_CHUNKS - MS_HEAP_TURN_PAGES);
    CHECK(msHeapIdleWaitMs(-1) == 1);
    probeNowMs += 1;
    msHeapReturnUnused();
    CHECK(turnChunksLeft() == 1 && region()->agedEmpties == NULL);
}

_Static_assert(sizeof(msHeapSmall) == 64 && MS_HEAP_SMALL_ROOM == 4032, "the header stays 64 bytes");

enum { EMPTIED_MAX_PER_PAGE = 4 };
static msHeapSmall* chunkOfCell(void* cell) { return (msHeapSmall*)msHeapPage(cell); }

static void sweepFindsNothingToShelve(void) {
    int wait = msHeapIdleWaitMs(-1);
    CHECK(wait == -1 || wait > MS_HEAP_RETURN_AFTER_MS - MS_HEAP_RETURN_STEP_MS);
    CHECK(region()->emptied == NULL && region()->empties == NULL && region()->agedEmpties == NULL);
}

static void emptiedByOwnFreeIsTakenAgainBeforeTheSweep(size_t cell, unsigned perPage) {
    msHeapReturnIdle();
    size_t slot = cell / MS_HEAP_ALIGN;
    CHECK(region()->small[slot] == NULL);
    unsigned char* cells[2 * EMPTIED_MAX_PER_PAGE];
    for (unsigned i = 0; i < 2 * perPage; ++i) cells[i] = msHeapAlloc(cell);
    msHeapSmall* first = chunkOfCell(cells[0]);
    msHeapSmall* second = chunkOfCell(cells[perPage]);
    for (unsigned i = 0; i < 2 * perPage; ++i) CHECK((chunkOfCell(cells[i]) == first) == (i < perPage));
    for (unsigned i = 0; i < perPage; ++i) msHeapFree(cells[i]);
    for (unsigned i = perPage; i < 2 * perPage; ++i) msHeapFree(cells[i]);
    CHECK(region()->small[slot] == first && region()->empties == NULL && region()->emptied == second);
    CHECK(second->free == MS_HEAP_SMALL_ROOM && second->prev == first);
    size_t carvedBefore = carved;
    for (unsigned i = 0; i < 2 * perPage; ++i) {
        cells[i] = msHeapAlloc(cell);
        CHECK(chunkOfCell(cells[i]) == first || chunkOfCell(cells[i]) == second);
        CHECK(region()->empties == NULL && region()->agedEmpties == NULL);
    }
    CHECK(carved == carvedBefore && second->free < MS_HEAP_SMALL_ROOM);
    sweepFindsNothingToShelve();
    for (unsigned i = 0; i < 2 * perPage; ++i) msHeapFree(cells[i]);
    msHeapReturnIdle();
}

static void* remoteCells[2 * EMPTIED_MAX_PER_PAGE];
static unsigned remoteCount;
static void freeRemoteCells(void* arg) {
    (void)arg;
    msHeapFree(msHeapAlloc(16));
    for (unsigned i = 0; i < remoteCount; ++i) msHeapFree(remoteCells[i]);
    msHeapThreadRelease();
}

static void emptiedByRemoteFreesIsTakenAgainBeforeTheSweep(size_t cell, unsigned perPage) {
    msHeapReturnIdle();
    size_t slot = cell / MS_HEAP_ALIGN;
    CHECK(region()->small[slot] == NULL);
    unsigned char* cells[2 * EMPTIED_MAX_PER_PAGE];
    for (unsigned i = 0; i < 2 * perPage; ++i) cells[i] = msHeapAlloc(cell);
    for (unsigned i = 0; i < 2 * perPage; ++i) CHECK((chunkOfCell(cells[i]) == chunkOfCell(cells[0])) == (i < perPage));
    CHECK(region()->small[slot] == NULL);
    remoteCount = 2 * perPage;
    for (unsigned i = 0; i < remoteCount; ++i) remoteCells[i] = cells[i];
    probeJoin(probeSpawn(freeRemoteCells, NULL));
    size_t carvedBefore = carved;
    cells[0] = msHeapAlloc(cell);
    CHECK(region()->empties == NULL && region()->agedEmpties == NULL && region()->emptied != NULL);
    msHeapSmall* listedEmpty = region()->emptied;
    CHECK(listedEmpty->free == MS_HEAP_SMALL_ROOM && listedEmpty != region()->small[slot]);
    for (unsigned i = 1; i < 2 * perPage; ++i) {
        cells[i] = msHeapAlloc(cell);
        CHECK(region()->empties == NULL && region()->agedEmpties == NULL);
    }
    CHECK(carved == carvedBefore && listedEmpty->free < MS_HEAP_SMALL_ROOM);
    sweepFindsNothingToShelve();
    for (unsigned i = 0; i < 2 * perPage; ++i) msHeapFree(cells[i]);
    msHeapReturnIdle();
}

static void emptiedChunkStaysListedAndTakenAgain(void) {
    phase = "a chunk emptied by its owner's frees stays on its class list and its class takes it again before the sweep";
    emptiedByOwnFreeIsTakenAgainBeforeTheSweep(1008, 4);
    phase = "a chunk emptied by its owner's frees stays listed in a class where the header would cost a cell";
    emptiedByOwnFreeIsTakenAgainBeforeTheSweep(2016, 2);
    phase = "a chunk emptied by cells other threads sent stays on its class list and its class takes it again before the sweep";
    emptiedByRemoteFreesIsTakenAgainBeforeTheSweep(2016, 2);
    emptiedByRemoteFreesIsTakenAgainBeforeTheSweep(1008, 4);
}

enum { SWEEP_CHUNKS = 2 * MS_HEAP_TURN_CELLS + 64 };
static unsigned char* sweepCells[SWEEP_CHUNKS];
static size_t shelvedChunks(void) {
    size_t count = 0;
    for (msHeapSmall* c = region()->empties; c; c = c->next) ++count;
    for (msHeapSmall* c = region()->agedEmpties; c; c = c->next) ++count;
    return count;
}

static void sweepShelvesATurnsShareOfEmptiedChunks(void) {
    phase = "a timed return shelves one turn's share of emptied chunks and reports the rest, the next turn takes it";
    msHeapReturnIdle();
    for (int i = 0; i < SWEEP_CHUNKS; ++i) {
        sweepCells[i] = msHeapAlloc(MS_HEAP_SMALL_ROOM);
        sweepCells[i][0] = 1;
    }
    for (int i = 0; i < SWEEP_CHUNKS; ++i) msHeapFree(sweepCells[i]);
    CHECK(shelvedChunks() == 0 && region()->emptied != NULL);
    CHECK(msHeapIdleWaitMs(-1) == 1);
    CHECK(shelvedChunks() == MS_HEAP_TURN_CELLS);
    probeNowMs += 1;
    msHeapReturnUnused();
    CHECK(shelvedChunks() == 2 * MS_HEAP_TURN_CELLS);
    CHECK(msHeapIdleWaitMs(-1) == 1);
    probeNowMs += 1;
    msHeapReturnUnused();
    CHECK(shelvedChunks() == SWEEP_CHUNKS - 1 && region()->emptied == NULL);
    int wait = msHeapIdleWaitMs(-1);
    CHECK(wait > MS_HEAP_RETURN_AFTER_MS - 3 * MS_HEAP_RETURN_STEP_MS && wait <= AGE_MS);
    msHeapReturnIdle();
}

enum { STALE_CHUNKS = 4096, STALE_CELL = MS_HEAP_SMALL_ROOM, OTHER_CELL = 2016, SPARE_CELL = 3024 };
static unsigned char* staleCells[STALE_CHUNKS];
static size_t emptiedLength(void) {
    size_t count = 0;
    for (msHeapSmall* c = region()->emptied; c; c = c->emptiedNext == MS_HEAP_EMPTIED_END ? NULL : c->emptiedNext) ++count;
    return count;
}

static void takeStaleChunksAgain(void) {
    msHeapReturnIdle();
    for (int i = 0; i < STALE_CHUNKS; ++i) staleCells[i] = msHeapAlloc(STALE_CELL);
    for (int i = 0; i < STALE_CHUNKS; ++i) msHeapFree(staleCells[i]);
    CHECK(emptiedLength() >= STALE_CHUNKS - 1 && shelvedChunks() == 0);
    for (int i = 0; i < STALE_CHUNKS; ++i) {
        staleCells[i] = msHeapAlloc(STALE_CELL);
        staleCells[i][0] = (unsigned char)(i * 7 + 1);
    }
    CHECK(emptiedLength() >= STALE_CHUNKS - 1 && shelvedChunks() == 0);
    CHECK(region()->small[OTHER_CELL / MS_HEAP_ALIGN] == NULL);
}

static void staleChunksAreDroppedByTheTimedReturn(void) {
    (void)msHeapIdleWaitMs(-1);
    CHECK(region()->emptied == NULL && shelvedChunks() == 0);
    for (int i = 0; i < STALE_CHUNKS; ++i) CHECK(staleCells[i][0] == (unsigned char)(i * 7 + 1));
    for (int i = 0; i < STALE_CHUNKS; ++i) msHeapFree(staleCells[i]);
    msHeapReturnIdle();
}

static void takeOfAFirstChunkPopsAtMostTheBound(void) {
    phase = "the first chunk of a class pops at most MS_HEAP_TAKE_POPS stale entries and the timed return drops the rest";
    takeStaleChunksAgain();
    size_t before = emptiedLength();
    unsigned char* other = msHeapAlloc(OTHER_CELL);
    CHECK(before - emptiedLength() == MS_HEAP_TAKE_POPS && shelvedChunks() == 0);
    CHECK(region()->small[OTHER_CELL / MS_HEAP_ALIGN] == chunkOfCell(other));
    staleChunksAreDroppedByTheTimedReturn();
    msHeapFree(other);
    msHeapReturnIdle();
}

static void pageCarveLeavesTheEmptiedStackAlone(void) {
    phase = "a page carve of a class with queued stale entries marks no return due and reads the clock no more than with none";
    msHeapReturnIdle();
    CHECK(region()->emptied == NULL);
    unsigned reads = probeClockReads;
    unsigned char* bare = msHeapAlloc(OTHER_CELL);
    unsigned bareReads = probeClockReads - reads;
    msHeapFree(bare);
    msHeapReturnIdle();
    takeStaleChunksAgain();
    int64_t due = region()->returnDue;
    reads = probeClockReads;
    unsigned char* other = msHeapAlloc(OTHER_CELL);
    CHECK(emptiedLength() >= STALE_CHUNKS - MS_HEAP_TAKE_POPS - 1);
    CHECK(region()->returnDue == due);
    CHECK(probeClockReads - reads <= bareReads);
    staleChunksAreDroppedByTheTimedReturn();
    msHeapFree(other);
    msHeapReturnIdle();
}

static void takeUsesAnEmptiedChunkOnTopOfStaleEntries(void) {
    phase = "the first chunk of a class takes an all-free queued chunk on top of the stale entries and carves nothing";
    takeStaleChunksAgain();
    unsigned char* spare0 = msHeapAlloc(SPARE_CELL);
    unsigned char* spare1 = msHeapAlloc(SPARE_CELL);
    msHeapSmall* queued = chunkOfCell(spare0);
    CHECK(chunkOfCell(spare1) != queued);
    msHeapFree(spare1);
    msHeapFree(spare0);
    CHECK(region()->emptied == queued && queued->free == MS_HEAP_SMALL_ROOM);
    size_t before = emptiedLength(), carvedBefore = carved;
    unsigned char* other = msHeapAlloc(OTHER_CELL);
    CHECK(chunkOfCell(other) == queued && carved == carvedBefore);
    CHECK(before - emptiedLength() == 1 && shelvedChunks() == 0);
    staleChunksAreDroppedByTheTimedReturn();
    msHeapFree(other);
    msHeapReturnIdle();
}

static size_t pagesToDiscard(unsigned char** blocks, int count) {
    size_t pages = 0;
    for (int i = 0; i < count; ++i) {
        msHeapBig* chunk = chunkHolding(blocks[i]);
        int counted = 0;
        for (int j = 0; j < i; ++j) counted |= chunkHolding(blocks[j]) == chunk;
        if (!counted) pages += chunk->base.size / MS_HEAP_PAGE_SIZE - 1;
    }
    return pages;
}

static int turnsUntilNothingIsDue(void) {
    int turns = 0;
    while (msHeapIdleWaitMs(-1) == 1) {
        probeNowMs += 1;
        size_t before = discardedBytes;
        msHeapReturnUnused();
        CHECK(discardedBytes - before <= (size_t)MS_HEAP_TURN_PAGES * MS_HEAP_PAGE_SIZE);
        CHECK(++turns < 64);
    }
    return turns;
}

static size_t agedLength(void) {
    size_t count = 0;
    for (msHeapSmall* c = region()->agedEmpties; c; c = c->next) ++count;
    return count;
}

static size_t waitingLength(void) {
    size_t count = 0;
    for (msHeapSmall* c = region()->empties; c; c = c->next) ++count;
    return count;
}

static void emptyBurst(size_t chunks) {
    msHeapReturnIdle();
    for (size_t i = 0; i < chunks; ++i) {
        sweepCells[i] = msHeapAlloc(MS_HEAP_SMALL_ROOM);
        sweepCells[i][0] = 1;
    }
    for (size_t i = 0; i < chunks; ++i) msHeapFree(sweepCells[i]);
    probeNowMs = (probeNowMs / MS_HEAP_RETURN_STEP_MS + 1) * MS_HEAP_RETURN_STEP_MS + 100;
}

static void burstTurnsOfOneSecondShareOneStamp(void) {
    phase = "chunks shelved by the turns of one second are one generation and go back at its due time";
    emptyBurst(SWEEP_CHUNKS);
    int64_t stamp = stampOf(probeNowMs);
    CHECK(msHeapIdleWaitMs(-1) == 1);
    CHECK(agedLength() == MS_HEAP_TURN_CELLS && waitingLength() == 0 && region()->agedSince == stamp);
    probeNowMs += 1;
    msHeapReturnUnused();
    CHECK(agedLength() == 2 * MS_HEAP_TURN_CELLS && waitingLength() == 0 && region()->agedSince == stamp);
    probeNowMs += 1;
    msHeapReturnUnused();
    CHECK(agedLength() == SWEEP_CHUNKS - 1 && waitingLength() == 0 && region()->agedSince == stamp && region()->emptied == NULL);
    probeNowMs = stamp + AGE_MS;
    size_t left = agedLength();
    int turns = 0;
    while (agedLength()) {
        msHeapReturnUnused();
        size_t now = agedLength();
        CHECK(now < left && left - now <= MS_HEAP_TURN_PAGES);
        left = now;
        CHECK(++turns <= 2 * SWEEP_CHUNKS / MS_HEAP_TURN_PAGES);
    }
    CHECK(shelvedChunks() == 0 && region()->empties == NULL);
    msHeapReturnIdle();
}

static void turnOfALaterSecondWaitsForTheNextStamp(void) {
    phase = "chunks shelved in a later second wait for the generation ahead and take their own stamp after it";
    emptyBurst(SWEEP_CHUNKS);
    int64_t first = stampOf(probeNowMs);
    CHECK(msHeapIdleWaitMs(-1) == 1);
    CHECK(agedLength() == MS_HEAP_TURN_CELLS && region()->agedSince == first);
    probeNowMs += MS_HEAP_RETURN_STEP_MS;
    msHeapReturnUnused();
    CHECK(agedLength() == MS_HEAP_TURN_CELLS && region()->agedSince == first);
    CHECK(waitingLength() == MS_HEAP_TURN_CELLS);
    probeNowMs = first + AGE_MS;
    int turns = 0;
    while (region()->agedSince == first) {
        msHeapReturnUnused();
        CHECK(++turns <= 2 * SWEEP_CHUNKS / MS_HEAP_TURN_PAGES);
    }
    CHECK(region()->agedSince == stampOf(probeNowMs) && region()->agedSince > first);
    CHECK(agedLength() == SWEEP_CHUNKS - 1 - MS_HEAP_TURN_CELLS && waitingLength() == 0);
    msHeapReturnIdle();
}

static void mergeTurnMovesAtMostItsBound(void) {
    phase = "a turn that joins the generation of its second moves at most its own share of chunks";
    enum { BOUND = 100 };
    emptyBurst(5 * BOUND);
    CHECK(msHeapAgeEmpties(region(), probeNowMs, BOUND));
    CHECK(agedLength() == BOUND);
    for (int turn = 2; turn <= 4; ++turn) {
        msHeapAgeEmpties(region(), probeNowMs, BOUND);
        CHECK(agedLength() == (size_t)turn * BOUND && waitingLength() == 0);
    }
    msHeapReturnIdle();
}

static void dueChunksGoBackATurnsShareAtATime(void) {
    phase = "a timed return discards one turn's share of due chunks and later turns take the rest";
    enum { BIGS = 24, BIG_PAGES = 512 };
    unsigned char* bigs[BIGS];
    unsigned char* walls[BIGS];
    msHeapReturnIdle();
    for (int i = 0; i < BIGS; ++i) {
        bigs[i] = msHeapAlloc(BIG_PAGES * MS_HEAP_PAGE_SIZE - sizeof(msHeapBig));
        walls[i] = msHeapAlloc(2 * MS_HEAP_PAGE_SIZE);
    }
    for (int i = 0; i < BIGS; ++i) msHeapFree(bigs[i]);
    size_t due = pagesToDiscard(bigs, BIGS);
    CHECK(due > MS_HEAP_TURN_PAGES);
    probeNowMs += AGE_MS;
    size_t before = discardedBytes;
    msHeapReturnUnused();
    CHECK(discardedBytes - before == (size_t)MS_HEAP_TURN_PAGES * MS_HEAP_PAGE_SIZE);
    int turns = 1 + turnsUntilNothingIsDue();
    size_t gone = (discardedBytes - before) / MS_HEAP_PAGE_SIZE;
    CHECK(turns > 1 && gone + turns > due);
    CHECK(region()->returnDue == 0);
    for (int i = 0; i < BIGS; ++i) CHECK(chunkHolding(bigs[i])->zeroed & MS_HEAP_DISCARDED);
    for (int i = 0; i < BIGS; ++i) msHeapFree(walls[i]);
    msHeapReturnIdle();
}

static void chunkLargerThanATurnsShareGoesBackInParts(void) {
    phase = "a due chunk larger than one turn's share goes back a share per turn and is one discarded chunk at the end";
    enum { PAGES = MS_HEAP_TURN_PAGES + MS_HEAP_TURN_PAGES / 2 };
    msHeapReturnIdle();
    unsigned char* p = msHeapAlloc((size_t)PAGES * MS_HEAP_PAGE_SIZE - sizeof(msHeapBig));
    unsigned char* wall = msHeapAlloc(2 * MS_HEAP_PAGE_SIZE);
    msHeapFree(p);
    size_t due = pagesToDiscard(&p, 1);
    CHECK(due >= PAGES - 1);
    probeNowMs += AGE_MS;
    size_t before = discardedBytes;
    msHeapReturnUnused();
    CHECK(discardedBytes - before == (size_t)MS_HEAP_TURN_PAGES * MS_HEAP_PAGE_SIZE);
    int turns = 1 + turnsUntilNothingIsDue();
    size_t gone = (discardedBytes - before) / MS_HEAP_PAGE_SIZE;
    CHECK(turns > 1 && gone + turns > due);
    CHECK(region()->returnDue == 0);
    msHeapBig* chunk = chunkHolding(p);
    CHECK((chunk->zeroed & MS_HEAP_DISCARDED) && chunk->base.size >= (due + 1) * MS_HEAP_PAGE_SIZE);
    size_t bytes = (size_t)PAGES * MS_HEAP_PAGE_SIZE - sizeof(msHeapBig);
    unsigned char* again = msHeapCalloc(1, bytes);
    checkZeroWritable(again, bytes);
    msHeapFree(again);
    msHeapFree(wall);
    msHeapReturnIdle();
}

static void cutAndJoinKeepTheRightNeighboursLink(void) {
    phase = "a chunk cut for a turn's share and joined back keeps its right neighbour's link";
    enum { PAGES = MS_HEAP_TURN_PAGES + MS_HEAP_TURN_PAGES / 2 };
    unsigned char* p;
    unsigned char* wall;
    msHeapReturnIdle();
    CHECK(adjacentPair((size_t)PAGES * MS_HEAP_PAGE_SIZE - sizeof(msHeapBig), 2 * MS_HEAP_PAGE_SIZE, &p, &wall));
    msHeapBig* chunk = (msHeapBig*)msHeapPage(p);
    msHeapChunk* right = msHeapPage(wall);
    msHeapFree(p);
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    msHeapBig* rest = (msHeapBig*)((uintptr_t)chunk + chunk->base.size);
    CHECK((uintptr_t)rest < (uintptr_t)right && (uintptr_t)rest + rest->base.size == (uintptr_t)right);
    CHECK((right->prevSize & ~(size_t)1) == rest->base.size);
    turnsUntilNothingIsDue();
    CHECK((chunk->zeroed & MS_HEAP_DISCARDED) && (uintptr_t)chunk + chunk->base.size == (uintptr_t)right);
    CHECK((right->prevSize & ~(size_t)1) == chunk->base.size);
    msHeapFree(wall);
    msHeapReturnIdle();
}

static void joinPastTheCapSplitsAtIt(void) {
    phase = "a free joined with its left neighbour past the size cap splits at the cap";
    enum { HALF = 1 << 29 };
    _Static_assert(2 * (size_t)HALF > MS_HEAP_MAX_BIG && HALF < MS_HEAP_MAX_BIG, "two halves join past the cap");
    unsigned char* a = msHeapAlloc(HALF - sizeof(msHeapBig));
    unsigned char* b = msHeapAlloc(HALF - sizeof(msHeapBig));
    msHeapBig* left = (msHeapBig*)msHeapPage(a);
    msHeapBig* right = (msHeapBig*)msHeapPage(b);
    CHECK((uintptr_t)left + HALF == (uintptr_t)right && (right->base.prevSize & ~(size_t)1) == HALF);
    left->base.prevSize &= 1;
    uintptr_t cap = (uintptr_t)left + MS_HEAP_MAX_BIG;
    msHeapFree(a);
    msHeapFree(b);
    CHECK(left->base.size == MS_HEAP_MAX_BIG && msHeapContains(region(), cap) && !msHeapContains(region(), (uintptr_t)right));
    CHECK(((msHeapChunk*)cap)->size == 2 * (size_t)HALF - MS_HEAP_MAX_BIG && ((msHeapChunk*)cap)->prevSize == MS_HEAP_MAX_BIG);
    freeChunksSound();
    phase = "a free joined with its right neighbour past the size cap splits at the cap";
    a = msHeapAlloc(HALF - sizeof(msHeapBig));
    b = msHeapAlloc(MS_HEAP_MAX_BIG - HALF - sizeof(msHeapBig));
    CHECK(msHeapPage(a) == &left->base && msHeapPage(b) == &right->base);
    msHeapFree(b);
    CHECK(right->base.size == HALF);
    msHeapFree(a);
    CHECK(left->base.size == MS_HEAP_MAX_BIG && ((msHeapChunk*)cap)->size == 2 * (size_t)HALF - MS_HEAP_MAX_BIG);
    CHECK(((msHeapChunk*)cap)->prevSize == MS_HEAP_MAX_BIG);
    freeChunksSound();
    CHECK(msHeapPage(msHeapAlloc(MS_HEAP_MAX_BIG - sizeof(msHeapBig))) == &left->base);
    CHECK(msHeapPage(msHeapAlloc(2 * (size_t)HALF - MS_HEAP_MAX_BIG - sizeof(msHeapBig))) == (msHeapChunk*)cap);
}

enum { AWAY_CELLS = MS_HEAP_TURN_CELLS + 4096 };
static void* awayCells[AWAY_CELLS];
static void freeAwayCells(void* arg) {
    (void)arg;
    for (int i = 0; i < AWAY_CELLS; ++i) msHeapFree(awayCells[i]);
    msHeapThreadRelease();
}

static size_t blocksNotFreed(void) {
    msHeapBatch* batch = region()->received;
    size_t left = batch ? batch->count - region()->receivedAt : 0;
    if (batch) for (batch = batch->next; batch; batch = batch->next) left += batch->count;
    return left;
}

static void remoteCellsGoHomeATurnsShareAtATime(void) {
    phase = "a timed return frees one turn's share of blocks other threads sent and the next turn the rest";
    msHeapReturnIdle();
    for (int i = 0; i < AWAY_CELLS; ++i) awayCells[i] = msHeapAlloc(MS_HEAP_ALIGN);
    probeJoin(probeSpawn(freeAwayCells, NULL));
    CHECK(region()->received == NULL);
    msHeapReturn(region(), probeNowMs);
    CHECK(blocksNotFreed() == AWAY_CELLS - MS_HEAP_TURN_CELLS);
    CHECK(msHeapIdleWaitMs(-1) == 1);
    probeNowMs += 1;
    msHeapReturnUnused();
    CHECK(region()->received == NULL);
    msHeapReturnIdle();
    CHECK(region()->returnDue == 0);
}

static void bigOpsBetweenTurnsShareAClockReading(void) {
    phase = "between loop turns an owner reads the clock at every MS_HEAP_CLOCK_EVERY-th big take or free and stamps a freed chunk from its last reading";
    msHeapReturnIdle();
    unsigned char* tick = msHeapAlloc(8192);
    unsigned char* left = msHeapAlloc(8192);
    unsigned char* stale = msHeapAlloc(MIB);
    unsigned char* between = msHeapAlloc(8192);
    unsigned char* fresh = msHeapAlloc(MIB);
    memset(stale, 0x5a, MIB);
    memset(fresh, 0x5a, MIB);
    probeClockEvery = 4;
    msHeapFree(fresh);
    msHeapReturnUnused();
    unsigned reads = probeClockReads;
    size_t before = discardedBytes;
    probeNowMs += 5000;
    msHeapFree(tick);
    tick = msHeapAlloc(8192);
    msHeapFree(stale);
    CHECK(probeClockReads == reads);
    msHeapFree(tick);
    CHECK(probeClockReads == reads + 1);
    tick = msHeapAlloc(8192);
    probeNowMs += AGE_MS - 5000;
    msHeapFree(tick);
    tick = msHeapAlloc(8192);
    CHECK(probeClockReads == reads + 1 && discardedBytes == before);
    msHeapReturnUnused();
    CHECK(probeClockReads == reads + 2);
    CHECK(discardedBytes - before >= 2 * (size_t)(MIB - MS_HEAP_PAGE_SIZE));
    probeClockEvery = 1;
    for (int i = 0; i < 4; ++i) msHeapFree(msHeapAlloc(8192));
    msHeapFree(tick);
    msHeapFree(left);
    msHeapFree(between);
}

static void bigTakeRunsTheReturnOnlyWhenWorkIsWaiting(void) {
    phase = "a big take with a return due later and nothing waiting reads the clock and changes nothing; with a return due now or chunks waiting it runs the return";
    enum { WAITING = 3 };
    msHeapReturnIdle();
    unsigned char* waiting[WAITING];
    for (int i = 0; i < WAITING; ++i) waiting[i] = msHeapAlloc(MS_HEAP_SMALL_ROOM);
    unsigned char* wall = msHeapAlloc(8192);
    unsigned char* big = msHeapAlloc(MIB);
    unsigned char* fence = msHeapAlloc(8192);
    memset(big, 0x5a, MIB);
    msHeapFree(big);
    int64_t due = region()->returnDue;
    CHECK(due > probeNowMs && region()->emptied == NULL && shelvedChunks() == 0);
    unsigned reads = probeClockReads;
    size_t before = discardedBytes;
    unsigned char* take = msHeapAlloc(8192);
    CHECK(probeClockReads == reads + 1);
    CHECK(region()->returnDue == due && discardedBytes == before);
    CHECK(region()->emptied == NULL && shelvedChunks() == 0);
    msHeapFree(take);
    probeNowMs += AGE_MS;
    take = msHeapAlloc(8192);
    CHECK(discardedBytes - before >= MIB - MS_HEAP_PAGE_SIZE && region()->returnDue == 0);
    msHeapFree(take);
    msHeapReturnIdle();
    big = msHeapAlloc(MIB);
    memset(big, 0x5a, MIB);
    msHeapFree(big);
    due = region()->returnDue;
    CHECK(due > probeNowMs);
    for (int i = 0; i < WAITING; ++i) msHeapFree(waiting[i]);
    CHECK(region()->emptied != NULL && shelvedChunks() == 0);
    before = discardedBytes;
    take = msHeapAlloc(8192);
    CHECK(region()->emptied == NULL && shelvedChunks() >= 1 && discardedBytes == before);
    msHeapFree(take);
    msHeapFree(wall);
    msHeapFree(fence);
    msHeapReturnIdle();
}

static void freeAfterAQuietSpell(void* unused) {
    (void)unused;
    unsigned char* p = msHeapAlloc(MIB);
    memset(p, 0x5a, MIB);
    size_t before = discardedBytes;
    msHeapFree(p);
    msHeapReturnUnused();
    CHECK(discardedBytes == before);
    msHeapThreadRelease();
}

static void readOnceAndRelease(void* unused) {
    (void)unused;
    msHeapFree(msHeapAlloc(8192));
    msHeapThreadRelease();
}

static void quietTurnsKeepTheNextStampFresh(void) {
    phase = "after loop turns with nothing due, and in a region another thread takes over, a freed chunk is stamped from a fresh reading and waits its whole age";
    msHeapReturnIdle();
    probeClockEvery = 4;
    unsigned char* early = msHeapAlloc(MIB);
    unsigned char* fence = msHeapAlloc(8192);
    unsigned char* late = msHeapAlloc(MIB);
    memset(early, 0x5a, MIB);
    memset(late, 0x5a, MIB);
    msHeapFree(early);
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    CHECK(region()->returnDue == 0 && region()->clockLeft > 1);
    probeNowMs += 60000;
    msHeapReturnUnused();
    size_t before = discardedBytes;
    msHeapFree(late);
    msHeapReturnUnused();
    CHECK(discardedBytes == before);
    probeNowMs += AGE_MS;
    msHeapReturnUnused();
    CHECK(discardedBytes - before >= MIB - MS_HEAP_PAGE_SIZE);
    probeJoin(probeSpawn(readOnceAndRelease, NULL));
    probeNowMs += 60000;
    probeJoin(probeSpawn(freeAfterAQuietSpell, NULL));
    probeClockEvery = 1;
    msHeapFree(fence);
}

int32_t msAllocatorIdleChecks(void) {
    dirtyChunkGoesBack();
    freeChunksSound();
    discardedChunkReadsZero();
    freeChunksSound();
    splitOfDiscardedChunk();
    freeChunksSound();
    coalesceWithDiscardedNeighbour();
    freeChunksSound();
    growIntoDiscardedNeighbour();
    freeChunksSound();
    remoteFreesRaceIdleReturns();
    freeChunksSound();
    releasingThreadReturnsPages();
    unusedChunkWaitsItsAge();
    freeChunksSound();
    splitRestKeepsItsAge();
    rearmStampsTheRoundedClock();
    freeChunksSound();
    joinedChunkKeepsTheOlderAge();
    freeChunksSound();
    laterChunkJoinsTheOlderOneOnItsLeft();
    freeChunksSound();
    youngerChunkWaitsItsOwnAge();
    freeChunksSound();
    smallChunkBesideDiscardedJoinsIt();
    freeChunksSound();
    smallChunkBesideADiscardedLeftOneJoinsIt();
    freeChunksSound();
    smallChunkJoinsANeighbourDiscardedInTheSameReturn();
    freeChunksSound();
    largeChunkKeepsItsAgeBesideAnOlderSmallOne();
    freeChunksSound();
    emptiedSmallChunksGoBack();
    freeChunksSound();
    chunkWaitsForACellInAnotherThreadsBatch();
    freeChunksSound();
    chunkWaitsForACellItsOwnerHasNotReceived();
    freeChunksSound();
    idleTurnsTakeBackBigBlocksInTheInbox();
    freeChunksSound();
    idleTurnsTakeBackSmallChunksInTheInbox();
    freeChunksSound();
    agedChunksLeaveATurnsShareAtATime();
    freeChunksSound();
    emptiedChunkStaysListedAndTakenAgain();
    freeChunksSound();
    sweepShelvesATurnsShareOfEmptiedChunks();
    freeChunksSound();
    burstTurnsOfOneSecondShareOneStamp();
    freeChunksSound();
    turnOfALaterSecondWaitsForTheNextStamp();
    freeChunksSound();
    mergeTurnMovesAtMostItsBound();
    freeChunksSound();
    takeOfAFirstChunkPopsAtMostTheBound();
    freeChunksSound();
    takeUsesAnEmptiedChunkOnTopOfStaleEntries();
    freeChunksSound();
    pageCarveLeavesTheEmptiedStackAlone();
    freeChunksSound();
    dueChunksGoBackATurnsShareAtATime();
    freeChunksSound();
    chunkLargerThanATurnsShareGoesBackInParts();
    freeChunksSound();
    cutAndJoinKeepTheRightNeighboursLink();
    freeChunksSound();
    remoteCellsGoHomeATurnsShareAtATime();
    freeChunksSound();
    bigOpsBetweenTurnsShareAClockReading();
    freeChunksSound();
    bigTakeRunsTheReturnOnlyWhenWorkIsWaiting();
    freeChunksSound();
    quietTurnsKeepTheNextStampFresh();
    freeChunksSound();
    joinPastTheCapSplitsAtIt();
    freeChunksSound();
    return 0;
}

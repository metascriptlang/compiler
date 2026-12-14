#undef madvise
#undef mprotect
#undef sysconf
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>

extern void msHeapDiscardPages(void* p, size_t bytes);
extern int msHeapReusePages(void* p, size_t bytes);

static const char* phase;
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "GUARD-FAIL allocator os pages %s line %d: %s\n", phase, __LINE__, #x); abort(); } } while (0)

enum { HEAP_PAGE = 4096, WINDOW = 256 * 1024 };

static long simulatedOsPage;
static unsigned char* windowStart;
typedef struct { void* p; size_t bytes; int value; int isAdvice; } call;
static call calls[4];
static int callCount;

static int inWindow(void* p) {
    return windowStart && (unsigned char*)p >= windowStart && (unsigned char*)p < windowStart + 2 * WINDOW;
}

long msProbeSysconf(int name) {
    if (name == _SC_PAGESIZE && simulatedOsPage) return simulatedOsPage;
    return sysconf(name);
}

int msProbeMprotect(void* p, size_t bytes, int prot) {
    if (!inWindow(p)) return mprotect(p, bytes, prot);
    CHECK(callCount < 4);
    calls[callCount++] = (call){ p, bytes, prot, 0 };
    return 0;
}

int msProbeMadvise(void* p, size_t bytes, int advice) {
    if (!inWindow(p)) return madvise(p, bytes, advice);
    CHECK(callCount < 4);
    calls[callCount++] = (call){ p, bytes, advice, 1 };
    return 0;
}

static uintptr_t roundDown(uintptr_t x, uintptr_t to) { return x / to * to; }
static uintptr_t roundUp(uintptr_t x, uintptr_t to) { return roundDown(x + to - 1, to); }

#ifdef __APPLE__
#define DISCARD_ADVICE MADV_FREE_REUSABLE
#else
#define DISCARD_ADVICE MADV_DONTNEED
#endif

int32_t msAllocatorOsPageProbe(int64_t osPage, int32_t strict) {
    simulatedOsPage = (long)osPage;
    unsigned char* region = mmap(NULL, 2 * WINDOW + 64 * 1024, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    CHECK(region != MAP_FAILED);
    windowStart = (unsigned char*)roundUp((uintptr_t)region, 64 * 1024);
    unsigned char* base = windowStart;
    phase = strict ? "strict pages" : "plain pages";
    for (size_t at = 0; at < 64 * 1024; at += HEAP_PAGE) {
        for (size_t bytes = 0; bytes <= 96 * 1024; bytes += HEAP_PAGE) {
            uintptr_t begin = (uintptr_t)base + at, end = begin + bytes;
            uintptr_t inner = roundUp(begin, (uintptr_t)osPage), innerEnd = roundDown(end, (uintptr_t)osPage);
            callCount = 0;
            msHeapDiscardPages(base + at, bytes);
            if (bytes == 0 || innerEnd <= inner) CHECK(callCount == 0);
            else CHECK(callCount == 1 && (uintptr_t)calls[0].p == inner && calls[0].bytes == innerEnd - inner &&
                       calls[0].isAdvice == !strict && calls[0].value == (strict ? PROT_NONE : DISCARD_ADVICE));
            callCount = 0;
            CHECK(msHeapReusePages(base + at, bytes) == 1);
            uintptr_t outer = roundDown(begin, (uintptr_t)osPage), outerEnd = roundUp(end, (uintptr_t)osPage);
            if (bytes == 0) CHECK(callCount == 0);
            else if (strict) CHECK(callCount == 1 && (uintptr_t)calls[0].p == outer && calls[0].bytes == outerEnd - outer &&
                                   !calls[0].isAdvice && calls[0].value == (PROT_READ | PROT_WRITE));
#ifdef __APPLE__
            else CHECK(callCount == 1 && (uintptr_t)calls[0].p == outer && calls[0].bytes == outerEnd - outer &&
                       calls[0].isAdvice && calls[0].value == MADV_FREE_REUSE);
#else
            else CHECK(callCount == 0);
#endif
        }
    }
    windowStart = NULL;
    munmap(region, 2 * WINDOW + 64 * 1024);
    return 0;
}

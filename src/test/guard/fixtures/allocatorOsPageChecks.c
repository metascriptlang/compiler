#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
int32_t msAllocatorOsPageChecks(void) { return 0; }
#else
#include <unistd.h>
#include <sys/mman.h>

static const char* phase;
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "GUARD-FAIL allocator os pages %s line %d: %s\n", phase, __LINE__, #x); abort(); } } while (0)

static long osPageNow;
static long probeSysconf(int name) { return name == _SC_PAGESIZE ? osPageNow : sysconf(name); }
typedef struct { void* p; size_t bytes; int prot; } protectCall;
static protectCall protectCalls[4];
static int protectCount;
static int probeMprotect(void* p, size_t bytes, int prot) {
    CHECK(protectCount < 4);
    protectCalls[protectCount++] = (protectCall){ p, bytes, prot };
    return 0;
}
#define sysconf(name) probeSysconf(name)
#define mprotect(p, bytes, prot) probeMprotect(p, bytes, prot)
#undef MSOS_BARE
#undef MS_HEAP_USE_MALLOC
#define MS_HEAP_USE_MALLOC 0
#define MS_HEAP_DISCARD_STRICT 1

#define OS_PAGE_TAG _4k
#include "allocatorOsPageCopy.h"
#undef OS_PAGE_TAG
#define OS_PAGE_TAG _16k
#include "allocatorOsPageCopy.h"
#undef OS_PAGE_TAG
#define OS_PAGE_TAG _64k
#include "allocatorOsPageCopy.h"
#undef OS_PAGE_TAG

enum { HEAP_PAGE = 4096, WINDOW = 256 * 1024 };

static uintptr_t roundDown(uintptr_t x, uintptr_t to) { return x / to * to; }
static uintptr_t roundUp(uintptr_t x, uintptr_t to) { return roundDown(x + to - 1, to); }

/* The copy's OS page is read once, on its first call, so each size has a copy of the file. */
static void checkRanges(size_t osPage, void (*discard)(void*, size_t), int (*reuse)(void*, size_t)) {
    unsigned char* base = (unsigned char*)roundUp((uintptr_t)malloc(2 * WINDOW), 64 * 1024);
    osPageNow = (long)osPage;
    for (size_t at = 0; at < 64 * 1024; at += HEAP_PAGE) {
        for (size_t bytes = 0; bytes <= 96 * 1024; bytes += HEAP_PAGE) {
            uintptr_t begin = (uintptr_t)base + at, end = begin + bytes;
            protectCount = 0;
            discard(base + at, bytes);
            uintptr_t inner = roundUp(begin, osPage), innerEnd = roundDown(end, osPage);
            if (bytes == 0 || innerEnd <= inner) CHECK(protectCount == 0);
            else CHECK(protectCount == 1 && (uintptr_t)protectCalls[0].p == inner && protectCalls[0].bytes == innerEnd - inner &&
                       protectCalls[0].prot == PROT_NONE);
            protectCount = 0;
            CHECK(reuse(base + at, bytes) == 1);
            uintptr_t outer = roundDown(begin, osPage), outerEnd = roundUp(end, osPage);
            if (bytes == 0) CHECK(protectCount == 0);
            else CHECK(protectCount == 1 && (uintptr_t)protectCalls[0].p == outer && protectCalls[0].bytes == outerEnd - outer &&
                       protectCalls[0].prot == (PROT_READ | PROT_WRITE));
        }
    }
}

int32_t msAllocatorOsPageChecks(void) {
    phase = "OS page of 4 KiB";
    checkRanges(4096, copyDiscard_4k, copyReuse_4k);
    phase = "OS page of 16 KiB: a discard covers whole OS pages inside the range, a reuse every one it touches";
    checkRanges(16 * 1024, copyDiscard_16k, copyReuse_16k);
    phase = "OS page of 64 KiB: a discard covers whole OS pages inside the range, a reuse every one it touches";
    checkRanges(64 * 1024, copyDiscard_64k, copyReuse_64k);
    return 0;
}
#endif

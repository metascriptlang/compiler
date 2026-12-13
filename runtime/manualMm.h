/*
 * MetaScript manual memory manager: --mm=manual. No reference counting, nothing is released.
 * runtime/mm.h includes it where a counting build includes runtime/drc.h.
 *
 * Two sub-modes controlled by MSOS_BARE (set via --os=bare):
 *   Without MSOS_BARE: malloc-backed allocation (like drc.h minus RC). Desktop use.
 *   With MSOS_BARE:    static arena, no malloc, no libc dependency. Freestanding.
 */

#ifndef MS_MANUAL_MM_H
#define MS_MANUAL_MM_H

#ifndef MSGC_MANUAL
#error "runtime/manualMm.h is the manual memory manager: a manual build includes runtime/manual.h"
#endif

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#include "runtime/types.h"
#include "runtime/core/export.h"

/* ===== Allocation ===== */

_Noreturn static inline void msRaiseOutOfMemory(void) {
    __builtin_trap();
}

#ifdef MSOS_BARE

#if defined(MS_FREESTANDING_LIBC)

void* msArenaAlloc(size_t size);
void* msRealloc(void* old, size_t old_size, size_t new_size);
void* msRealloc0(void* old, size_t old_size, size_t new_size);
void msArenaReset(void);

#elif defined(MSOS_SOLANA)

#define MS_SOLANA_HEAP_START 0x300000000ULL
#define MS_SOLANA_INPUT_START 0x400000000ULL
#ifndef MS_SOLANA_HEAP_SIZE
#define MS_SOLANA_HEAP_SIZE (32 * 1024)
#endif

typedef struct {
    uint64_t input;
    uint64_t result;
    uint64_t arenaUsed;
    uint64_t accountCount;
    uint64_t accountTable;
    uint64_t instructionData;
    bool err;
    msException* currException;
    uint64_t rent[3];
} msSolanaContext;

static inline msSolanaContext* msSolanaCurrentContext(void) {
    msSolanaContext* context = (msSolanaContext*)MS_SOLANA_HEAP_START;
    __asm__("" : "+r"(context));
    return context;
}

/* The runtime hands every instruction a zeroed heap, so a context whose fields start at zero costs no store. */
#define MS_SOLANA_ARENA_SIZE (MS_SOLANA_HEAP_SIZE - sizeof(msSolanaContext))

static inline uint64_t msSolanaResult(void) {
    return msSolanaCurrentContext()->result;
}

__attribute__((weak, noreturn)) void abort(void) {
    ((void (*)(void))0xb6fc1a11ULL)();
    __builtin_unreachable();
}

#define MS_SOL_LOG_STATIC_SYSCALL_MURMUR3 0x207559bdULL

static inline uint64_t msSolanaPutText(char* line, uint64_t at, const char* text) {
    while (*text) line[at++] = *text++;
    return at;
}

static inline uint64_t msSolanaPutDecimal(char* line, uint64_t at, uint64_t value) {
    char digits[20];
    uint64_t count = 0;
    do {
        digits[count++] = (char)('0' + value % 10);
        value /= 10;
    } while (value != 0);
    while (count != 0) line[at++] = digits[--count];
    return at;
}

__attribute__((weak, noinline, noreturn)) void msSolanaHeapExhausted(uint64_t asked) {
    char line[160];
    if (asked <= UINT64_MAX - 7) asked = (asked + 7) & ~(uint64_t)7;
    uint64_t at = msSolanaPutText(line, 0, "std/solana: the ");
    at = msSolanaPutDecimal(line, at, MS_SOLANA_HEAP_SIZE / 1024);
    at = msSolanaPutText(line, at, " KiB program heap is exhausted (asked ");
    at = msSolanaPutDecimal(line, at, asked);
    at = msSolanaPutText(line, at, " more bytes at ");
    at = msSolanaPutDecimal(line, at, sizeof(msSolanaContext) + msSolanaCurrentContext()->arenaUsed);
    at = msSolanaPutText(line, at, ")");
    ((uint64_t (*)(const char*, uint64_t))MS_SOL_LOG_STATIC_SYSCALL_MURMUR3)(line, at);
    abort();
}

_Static_assert(MS_SOLANA_HEAP_SIZE % 8 == 0, "the bump pointer stays 8-aligned, so room is a multiple of 8");

static inline void* msArenaAlloc(size_t size) {
    msSolanaContext* context = msSolanaCurrentContext();
    uint64_t used = context->arenaUsed;
    if (size > MS_SOLANA_ARENA_SIZE - used) msSolanaHeapExhausted(size);
    void* p = (char*)MS_SOLANA_HEAP_START + sizeof(msSolanaContext) + used;
    /* Keeps the heap base in one register: LLVM folds it into every field offset
       as a 16-byte lddw otherwise (+1.8 KB on the escrow, measured 2026-10-03). */
    __asm__("" : "+r"(p));
    context->arenaUsed = used + ((size + 7) & ~(size_t)7);
    return p;
}

#else

#ifndef MS_ARENA_SIZE
#define MS_ARENA_SIZE (256 * 1024)
#endif

#include "runtime/allocator.h"

static inline void* msArenaAlloc(size_t size) {
    return msHeapCalloc(1, size);
}

#endif

#ifndef MS_FREESTANDING_LIBC
static inline void* msRealloc(void* old, size_t old_size, size_t new_size) {
#ifdef MSOS_SOLANA
    void* p = msArenaAlloc(new_size);
    if (p && old && old_size > 0) {
        size_t copy_size = old_size < new_size ? old_size : new_size;
        __builtin_memcpy(p, old, copy_size);
    }
    return p;
#else
    return msHeapRealloc(old, old_size, new_size);
#endif
}

static inline void* msRealloc0(void* old, size_t old_size, size_t new_size) {
#ifdef MSOS_SOLANA
    return msRealloc(old, old_size, new_size);
#else
    return msHeapRealloc0(old, old_size, new_size);
#endif
}

#ifdef MSOS_SOLANA
static inline void msArenaReset(void) { msSolanaCurrentContext()->arenaUsed = 0; }
#else
static inline void msArenaReset(void) { msHeapReset(); }
#endif
#endif

static inline void* msAlloc(size_t size) {
    void* block = msArenaAlloc(sizeof(msRefHeader) + size);
    if (!block) return (void*)0;
    return (void*)((char*)block + sizeof(msRefHeader));
}

static inline void* msAllocTyped(size_t size, const msTypeInfo* type) {
    void* block = msArenaAlloc(sizeof(msRefHeader) + size);
    if (!block) return (void*)0;
    msRefHeader* h = (msRefHeader*)block;
    h->type = type;
    return (void*)(h + 1);
}

#else /* !MSOS_BARE */

/* --- Desktop: malloc-backed, same as drc.h minus RC --- */

#include <stdlib.h>

static inline void* msAlloc(size_t size) {
    msRefHeader* h = (msRefHeader*)calloc(1, sizeof(msRefHeader) + size);
    if (h == NULL) msRaiseOutOfMemory();
    h->rc = 0;
    h->rootIdx = -1;
    h->type = NULL;
    h->allocSize = (uint32_t)(sizeof(msRefHeader) + size);
    return (void*)(h + 1);
}

static inline void* msAllocTyped(size_t size, const msTypeInfo* type) {
    msRefHeader* h = (msRefHeader*)calloc(1, sizeof(msRefHeader) + size);
    if (h == NULL) msRaiseOutOfMemory();
    h->rc = 0;
    h->rootIdx = -1;
    h->type = type;
    h->allocSize = (uint32_t)(sizeof(msRefHeader) + size);
    return (void*)(h + 1);
}

#endif /* MSOS_BARE */

/* Cells are never freed in manual mode, so an over-aligned payload is the same cell moved up inside spare room. */
static inline void* msAllocTypedAligned(size_t size, const msTypeInfo* type, size_t align) {
    if (align <= _Alignof(msRefHeader)) return msAllocTyped(size, type);
    char* raw = (char*)msAllocTyped(size + align, type);
    char* payload = (char*)(((uintptr_t)raw + align - 1) & ~(uintptr_t)(align - 1));
    if (payload != raw) *((msRefHeader*)payload - 1) = *((msRefHeader*)raw - 1);
    return payload;
}

/* Arc<T> box: manual mode has no RC and never frees, so the rc start value is
 * irrelevant — delegate to msAllocTyped. */
static inline void* msAllocArc(size_t size, const msTypeInfo* type) {
    return msAllocTyped(size, type);
}

static inline void* msAllocArcAligned(size_t size, const msTypeInfo* type, size_t align) {
    return msAllocTypedAligned(size, type, align);
}

/* drc.h's counterpart only skips the zero-fill; the arena and the calloc path
 * both hand back zeroed memory anyway, so there is nothing to skip here. */
static inline void* msAllocTypedUninit(size_t size, const msTypeInfo* type) {
    return msAllocTyped(size, type);
}

/* ===== RC Operations (all no-ops in both modes) ===== */

static inline void  msIncRef(void* p)            { (void)p; }
static inline bool  msDecRefIsLast(void* p)       { (void)p; return false; }
static inline void  msDestroyAndDispose(void* p)  { (void)p; }
#define msWasMoved(p) ((p) = (void*)0)

static inline void msUnownedAssignAt(void** slot, void* p) { *slot = p; }
#define msUnownedAssign(slot, p) msUnownedAssignAt((void**)(slot), (p))
static inline void* msUnownedTake(void* p) { return p; }
static inline void* msUnownedGive(void* p) { return p; }
#define msUnownedPeek(p)      (p)
#define msUnownedIncref(p)    ((void)0)
#define msUnownedDecref(p)    ((void)0)

#define msDropHasRoom() true
#define msDropDefer(o, f, a)  ((void)(o), (void)(f), (void)(a))

/* ===== ORC stubs ===== */
static inline void msOrcCollect(void) {}
static inline void msRootsThreadTeardown(void) {}
static inline void msOrcTraceRef(void* child, void* env) { (void)child; (void)env; }
static inline void msOrcTraceRefRo(void* child, void* env) { (void)child; (void)env; }
static inline void msImmortalize(void* p) { (void)p; }
static inline void* msImmortalBegin(void) { return (void*)0; }
static inline void msImmortalEnd(void) {}
static inline void msFreeImmortals(void) {}

/* ===== libc headers for string/array/buffer ===== */
#ifdef MSOS_SOLANA

/* Solana/BPF: truly freestanding — no libc headers available.
   Use -isystem runtime/freestanding to provide stub headers.
   Provide minimal libc functions inline. */
#include <math.h>
#include <time.h>
#define memcpy __builtin_memcpy
#define memset __builtin_memset
#define memcmp __builtin_memcmp
#define memmove __builtin_memmove
static inline size_t strlen(const char* s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}
static inline void* memchr(const void* p, int c, size_t n) {
    const unsigned char* s = (const unsigned char*)p;
    while (n--) {
        if (*s == (unsigned char)c) return (void*)s;
        s++;
    }
    return (void*)0;
}
static inline void msFreestandingSwap(unsigned char* a, unsigned char* b, size_t size) {
    while (size--) {
        unsigned char t = *a;
        *a++ = *b;
        *b++ = t;
    }
}
static inline void msFreestandingSiftDown(unsigned char* base, size_t root, size_t end, size_t size,
                                          int (*cmp)(const void*, const void*)) {
    while (2 * root + 1 < end) {
        size_t child = 2 * root + 1;
        if (child + 1 < end && cmp(base + child * size, base + (child + 1) * size) < 0) child++;
        if (cmp(base + root * size, base + child * size) >= 0) return;
        msFreestandingSwap(base + root * size, base + child * size, size);
        root = child;
    }
}
static inline void qsort(void* base, size_t count, size_t size, int (*cmp)(const void*, const void*)) {
    unsigned char* b = (unsigned char*)base;
    if (count < 2) return;
    for (size_t i = count / 2; i-- > 0;) msFreestandingSiftDown(b, i, count, size, cmp);
    for (size_t end = count - 1; end > 0; end--) {
        msFreestandingSwap(b, b + end * size, size);
        msFreestandingSiftDown(b, 0, end, size, cmp);
    }
}

/* Redirect libc allocator to arena */
static inline void* _ms_manual_calloc(size_t n, size_t size) {
    return msArenaAlloc(n * size);
}
void* msReallocNeedsOldSize(void* old, size_t size)
    __attribute__((error("realloc has no old size in an arena build: call msRealloc(old, oldSize, newSize)")));
#define malloc(s)     msArenaAlloc(s)
#define calloc(n, s)  _ms_manual_calloc((n), (s))
#define realloc(p, s) msReallocNeedsOldSize((p), (s))
#define free(p)       ((void)(p))

#elif defined(MS_FREESTANDING_LIBC)

#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include <math.h>

#elif defined(MSOS_BARE)

/* Freestanding: system headers available but malloc/free redirected to the heap */
#include "runtime/bareHeap.h"
#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include <math.h>

#else

/* Desktop: standard libc */
#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include <math.h>

#endif

static inline void* msMemAlloc(size_t size) {
    void* p = malloc(size);
    if (p == (void*)0 && size != 0) msRaiseOutOfMemory();
    return p;
}

static inline void* msMemAlloc0(size_t size) {
    void* p = calloc(1, size);
    if (p == (void*)0 && size != 0) msRaiseOutOfMemory();
    return p;
}

static inline void* msMemAllocN0(size_t n, size_t size) {
    void* p = calloc(n, size);
    if (p == (void*)0 && n != 0 && size != 0) msRaiseOutOfMemory();
    return p;
}

static inline void msMemFree(void* p) {
    free(p);
}

#ifndef MSOS_BARE
/* Desktop: drc.h's realloc without its heap. */
static inline void* msRealloc(void* old, size_t oldSize, size_t newSize) {
    (void)oldSize;
    void* p = realloc(old, newSize);
    if (p == (void*)0 && newSize != 0) msRaiseOutOfMemory();
    return p;
}

static inline void* msRealloc0(void* old, size_t oldSize, size_t newSize) {
    void* p = realloc(old, newSize);
    if (p != (void*)0 && newSize > oldSize) memset((char*)p + oldSize, 0, newSize - oldSize);
    if (p == (void*)0 && newSize != 0) msRaiseOutOfMemory();
    return p;
}
#endif

static inline void* msMemCallocAligned(size_t size, size_t align) {
    if (align > 4096 || (align & (align - 1)) != 0) __builtin_trap();
    char* base = (char*)calloc(1, size + align - 1 + sizeof(uint16_t));
    if (base == (void*)0) msRaiseOutOfMemory();
    size_t offset = align - ((uintptr_t)base & (align - 1));
    *(uint16_t*)(base + offset - sizeof(uint16_t)) = (uint16_t)offset;
    return base + offset;
}

static inline void msMemFreeAligned(void* p) {
    free((char*)p - *(uint16_t*)((char*)p - sizeof(uint16_t)));
}

#endif /* MS_MANUAL_MM_H */

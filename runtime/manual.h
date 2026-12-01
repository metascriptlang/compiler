/*
 * MetaScript Manual Runtime — No RC, Optional Freestanding
 *
 * --mm=manual mode. No reference counting, no DRC injection.
 *
 * Two sub-modes controlled by MSOS_BARE (set via --os=bare):
 *   Without MSOS_BARE: malloc-backed allocation (like drc.h minus RC). Desktop use.
 *   With MSOS_BARE:    static arena, no malloc, no libc dependency. Freestanding.
 *
 * Uses same SYSTEM_H guard as core.h so prelude @include("runtime/core/system.h")
 * is a no-op when this header is included first.
 */

#ifndef SYSTEM_H
#define SYSTEM_H

/* Mark manual mode — no ARC, no ORC */
#define MSGC_MANUAL

/* Block DRC/async headers via their guards */
#define MSGC_DRC_H
#define MS_FUTURE_H
#define MS_DISPATCH_H
#define MS_THREAD_H
#define MS_COMBINATOR_H
#define MS_ABORT_H
#define MS_LOCKED_H
#define MS_POOL_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#include "runtime/types.h"
#include "runtime/core/export.h"

#ifndef MS_LIB_PRIVATE
#if defined(_WIN32)
#define MS_LIB_PRIVATE
#else
#define MS_LIB_PRIVATE __attribute__((visibility("hidden")))
#endif
#endif

/* ===== RefHeader (same layout as drc.h) ===== */

typedef struct {
    _Alignas(8) int64_t rc;
    const msTypeInfo* type;
    int32_t rootIdx;
    uint32_t allocSize;
} msRefHeader;

#define MS_RC_IMMORTAL ((int64_t)3 << 61)

static inline msRefHeader* msHeader(void* p) {
    return (msRefHeader*)((char*)p - sizeof(msRefHeader));
}

typedef struct {
    const char* message;
    int code;
} msException;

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

/* ===== String runtime ===== */
#include "runtime/core/string.h"

/* ===== Array runtime ===== */
#include "runtime/core/array.h"

/* ===== Buffer runtime ===== */
#include "runtime/core/buffer.h"

#include "runtime/core/hashBits.h"

/* ===== Type Aliases ===== */
typedef bool MS_BOOL;
#define MS_TRUE  true
#define MS_FALSE false
#define MS_NIL   NULL

/* ===== Closure Types ===== */
typedef void    (*msClosureFn)(void*, ...);
typedef double  (*msClosureFnD)(void*, ...);
typedef MS_BOOL (*msClosureFnB)(void*, ...);
typedef msString (*msClosureFnS)(void*, ...);
typedef int32_t (*msClosureFnI)(void*, ...);
typedef int64_t (*msClosureFnI64)(void*, ...);
typedef void*   (*msClosureFnP)(void*, ...);

#ifndef MS_CLOSURE_DEFINED
#define MS_CLOSURE_DEFINED
typedef struct {
    msClosureFn fn;
    void* env;
} msClosure;
#endif

/* ===== Exception Handling: one program-wide state, defined in core/system.c ===== */
#ifndef MS_UNLIKELY
#if defined(__GNUC__) || defined(__clang__)
#define MS_UNLIKELY(x) __builtin_expect(!!(x), 0)
#else
#define MS_UNLIKELY(x) (x)
#endif
#endif
#ifdef MSOS_SOLANA
#define msErr (msSolanaCurrentContext()->err)
#define msCurrException (msSolanaCurrentContext()->currException)
#elif defined(MSOS_BARE)
extern bool msErr;
extern msException* msCurrException;
#else
#include "runtime/hcrTls.h"
MS_TLS_EXTERN(bool, msErr);
MS_TLS_EXTERN(msException*, msCurrException);
#endif

static inline void msClearException(void) {
    msErr = false;
    msCurrException = (msException*)0;
}

static inline __attribute__((cold, noinline)) void msSetCurrentException(msException* e) {
    msCurrException = e;
}

static inline void msRaise(msException* e) {
    msSetCurrentException(e);
    msErr = true;
}

static inline void msThrow(msString msg) {
    (void)msg;
    msRaise((msException*)0);
}

static inline void msTestErrorFlag(void) {
    if (msErr) __builtin_trap();
}

static inline void msExit(int32_t code) {
    msTestErrorFlag();
#ifdef MSOS_BARE
    (void)code;
    __builtin_trap();
#else
    exit((int)code);
#endif
}

/* ===== I/O ===== */
#ifdef MSOS_SOLANA
/* Solana: log via sol_log_ syscall (provided by Solana runtime) */
static inline void msPrintln(msString s) {
    if (s.p != (void*)0 && s.len > 0) {
        ((uint64_t (*)(const char*, uint64_t))MS_SOL_LOG_STATIC_SYSCALL_MURMUR3)(s.p->data, (uint64_t)s.len);
    }
}
#elif defined(MS_FREESTANDING_LIBC)
void msPrintln(msString s);
#else
static inline void msPrintln(msString s) {
    if (msStrLen(s) > 0) {
        fwrite(msStrData(&s), 1, (size_t)msStrLen(s), stdout);
    }
    fputc('\n', stdout);
}
#endif

/* ===== DRC Lifecycle Macros (all no-ops) ===== */

#define msStringDecref(s)     ((void)0)
#define msStringIncref(s)     ((void)0)
static inline void msStringCopy(msString* dest, msString src) { *dest = src; }
#define msStringWasMoved(s)   do { (s) = MS_EMPTY_STRING; } while(0)
#define msStringSink(d, ...)  do { (d) = (__VA_ARGS__); } while(0)
#define msSwap(a, b)          ({ __typeof__(a) msSwapA_ = (a); __typeof__(a) msSwapB_ = (b); \
	__typeof__(*msSwapA_) msSwapHeld_ = *msSwapA_; *msSwapA_ = *msSwapB_; *msSwapB_ = msSwapHeld_; (void)0; })

#define msArrayDestroy(arr)            ((void)0)
#define msArrayWasMoved(arr)           do { (arr).len = 0; (arr).p = (void*)0; } while(0)
#define msArrayCopy1(arr)              /* no-op */
#define msArrayCopy2(d, s)             do { (d) = (s); } while(0)
#define msArrayCopy_GET(_1, _2, NAME, ...) NAME
#define msArrayCopy(...) msArrayCopy_GET(__VA_ARGS__, msArrayCopy2, msArrayCopy1)(__VA_ARGS__)
#define msArraySetLen(d, s)            do { (d).len = (s).len; } while(0)
#define msArrayCopyPayload(d, s)       do { (d) = (s); } while(0)
#define msArrayNumberWasMoved(arr)     msArrayWasMoved(arr)
#define msArrayNumberSink(d, ...)      do { (d) = (__VA_ARGS__); } while(0)
#define msArrayStringDestroy(arr)      ((void)0)
#define msArrayStringCopy(d, s)        do { (d) = (s); } while(0)
#define msArrayStringWasMoved(arr)     msArrayWasMoved(arr)
#define msArrayStringSink(d, ...)      do { (d) = (__VA_ARGS__); } while(0)
#define msArrayRefDestroy(arr)         ((void)0)
#define msArrayRefCopy(d, s)           do { (d) = (s); } while(0)
#define msArrayRefSink(d, ...)         do { (d) = (__VA_ARGS__); } while(0)
#define msArrayRoRefDestroy(arr)       ((void)0)
#define msArrayRoRefCopy(d, s)         do { (d) = (s); } while(0)
#define msArrayRoRefSink(d, ...)       do { (d) = (__VA_ARGS__); } while(0)
#define msArrayAcyclicRefDestroy(arr)  ((void)0)
#define msArrayAcyclicRefCopy(d, s)    do { (d) = (s); } while(0)
#define msArrayAcyclicRefSink(d, ...)  do { (d) = (__VA_ARGS__); } while(0)
#define msArrayUnownedRefDestroy(arr)  ((void)0)
#define msArrayUnownedRefCopy(d, s)    do { (d) = (s); } while(0)
#define msArrayUnownedRefSink(d, ...)  do { (d) = (__VA_ARGS__); } while(0)
#define msArrayUnownedRoRefDestroy(arr)  ((void)0)
#define msArrayUnownedRoRefCopy(d, s)    do { (d) = (s); } while(0)
#define msArrayUnownedRoRefSink(d, ...)  do { (d) = (__VA_ARGS__); } while(0)
#define msArrayRefTrace(arr, cb)       ((void)0)
#define msArrayRefWasMoved(arr)        msArrayWasMoved(arr)
#define msArrayUint8Destroy(arr)       ((void)0)
#define msArrayUint8WasMoved(arr)      msArrayWasMoved(arr)
#define msArrayUint8Sink(d, ...)       do { (d) = (__VA_ARGS__); } while(0)
#define msArrayClosureDestroy(arr)     ((void)0)
#define msArrayClosureCopy(d, s)       do { (d) = (s); } while(0)
#define msArrayClosureSink(d, ...)     do { (d) = (__VA_ARGS__); } while(0)
#define msArrayClosureWasMoved(arr)    msArrayWasMoved(arr)
#define msArrayClosureRoDestroy(arr)   ((void)0)
#define msArrayClosureRoCopy(d, s)     do { (d) = (s); } while(0)
#define msArrayClosureRoSink(d, ...)   do { (d) = (__VA_ARGS__); } while(0)

#define msIncref(p)           ((void)0)
#define msDecref(p)           ((void)0)
#define msDecrefAny(p)        ((void)0)
#define msDecrefFuture(p)     ((void)0)
#define msPtrWasMoved(p)      do { (p) = (void*)0; } while(0)
#define msIncrefCyclic(p)     ((void)0)
#define msDecrefCyclic(p)     ((void)0)
#define msIncrefRo(p)         ((void)0)
#define msDecrefRo(p)         ((void)0)
#define msIncrefCyclicRo(p)   ((void)0)
#define msDecrefCyclicRo(p)   ((void)0)
#define msDecrefCyclicEdgeRo(o, p) ((void)(o), false)
#define msDecrefEdge(o, p)    ((void)(o), false)
#define msDecrefCyclicEdge(o, p) ((void)(o), false)
#define msDropHasRoom() true
#define msRefArrayDropEdges(o, arr) ((void)(o), (void)(arr), false)
#define msAcyclicRefArrayDropEdges(o, arr) ((void)(o), (void)(arr), false)
#define msDecrefAcyclicEdge(o, p) ((void)(o), false)
#define msDecrefAcyclicEdgeRo(o, p) ((void)(o), false)
#define msDropDefer(o, f, a)  ((void)(o), (void)(f), (void)(a))
#define msAtomicIncref(p)     ((void)0)
#define msAtomicDecref(p)     ((void)0)
#define msUnownedIncref(p)    ((void)0)
#define msUnownedDecref(p)    ((void)0)

static inline void msUnownedAssignAt(void** slot, void* p) { *slot = p; }
#define msUnownedAssign(slot, p) msUnownedAssignAt((void**)(slot), (p))
static inline void* msUnownedTake(void* p) { return p; }
static inline void* msUnownedGive(void* p) { return p; }
#define msUnownedPeek(p)      (p)
#define msUnownedIncrefRo(p)  ((void)0)
#define msUnownedDecrefRo(p)  ((void)0)
#define msUnownedAssignRoAt(slot, p) msUnownedAssignAt((slot), (p))
#define msUnownedAssignRo(slot, p) msUnownedAssignAt((void**)(slot), (p))
#define msUnownedTakeRo(p)    msUnownedTake(p)
#define msUnownedGiveRo(p)    msUnownedGive(p)
#define msUnownedPeekRo(p)    msUnownedPeek(p)

#define msClosureDestroy(c)   do { (c).fn = (msClosureFn)0; (c).env = (void*)0; } while(0)
#define msClosureCopy(c)      ((void)0)
#define msClosureWasMoved(c)  do { (c).fn = (msClosureFn)0; (c).env = (void*)0; } while(0)
#define msClosureSink(d, ...) do { (d) = (__VA_ARGS__); } while(0)
#define msClosureDestroyRo(c) msClosureDestroy(c)
#define msClosureCopyRo(c)    ((void)0)
#define msClosureSinkRo(d, ...) do { (d) = (__VA_ARGS__); } while(0)
#define msClosureTrace(c, e)  ((void)0)
#define msClosureDisown(c)  ((void)0)

/* Cyclic ref =copy - system.h:347 without the refcount traffic. */
#define msRefCopyCyclic(d, s) do { (d) = (s); } while(0)

/* Closure array - mirrors system.h:64-82. manual.h owns the SYSTEM_H guard, so
 * runtime/core/array.c sees these only if we declare them here. */
#ifndef MS_CLOSURE_ARRAY_DEFINED
#define MS_CLOSURE_ARRAY_DEFINED
typedef struct {
    int64_t cap;
    msClosure data[];
} msClosurePayload;

typedef struct {
    int64_t len;
    msClosurePayload* p;
} msClosureArray;

#define MS_EMPTY_CLOSURE_ARRAY ((msClosureArray){0, NULL})

void msClosureArrayDestroy(msClosureArray* arr);
void msClosureArrayPush(msClosureArray* arr, msClosure value);
void msClosureArrayCopy(msClosureArray* dest, const msClosureArray* src);
void msClosureArrayWasMoved(msClosureArray* arr);
#endif

#define msMapFree(m)          ((void)0)
#define msMapCopy(m)          ((void)0)
#define msMapWasMoved(m)      do { (m).len = 0; (m).p = (void*)0; } while(0)
#define msMapSink(d, ...)     do { (d) = (__VA_ARGS__); } while(0)
#define msMapTrace(m)         ((void)0)

#define msObjectWasMoved(p)   /* no-op */

/* ===== Bounds-Checked Access ===== */
_Noreturn static inline void msRaiseIndexError(int64_t idx, int64_t len) {
    (void)idx; (void)len;
    __builtin_trap();
}

_Noreturn static inline void msRaiseSliceError(int64_t start, int64_t end, int64_t len) {
    (void)start; (void)end; (void)len;
    __builtin_trap();
}

_Noreturn static inline void msRaiseUnreachable(const char* text) {
    (void)text;
    __builtin_trap();
}

_Noreturn static inline void msRaiseRangeError(int64_t val, int64_t lo, int64_t hi) {
    (void)val; (void)lo; (void)hi;
    __builtin_trap();
}

_Noreturn static inline void msRaiseRangeErrorF(double val, int64_t lo, int64_t hi) {
    (void)val; (void)lo; (void)hi;
    __builtin_trap();
}

_Noreturn static inline void msRaiseRangeErrorU64(uint64_t val, int64_t lo, int64_t hi) {
    (void)val; (void)lo; (void)hi;
    __builtin_trap();
}

_Noreturn static inline void msRaiseIndexNotInteger(double val) {
    (void)val;
    __builtin_trap();
}

_Noreturn static inline void msRaiseRangeErrorFToU64(double val) {
    (void)val;
    __builtin_trap();
}

#define msArrayAccess(a, i) (*({ \
    int64_t __idx = (i); \
    if ((uint64_t)__idx >= (uint64_t)(a).len) msRaiseIndexError(__idx, (a).len); \
    &((a).p->data[__idx]); \
}))
#define msNumberArrayAccess msArrayAccess
#define msStringArrayAccess msArrayAccess
#define msRefArrayAccess    msArrayAccess
#define msUint8ArrayAccess  msArrayAccess

#define msSizedArrayAccess(a, i, n) (*({ \
    int64_t __idx = (i); \
    if ((uint64_t)__idx >= (uint64_t)(n)) msRaiseIndexError(__idx, (n)); \
    &((a).data[__idx]); \
}))

#define msSpanAccess(a, i) (*({ \
    int64_t __idx = (i); \
    if ((uint64_t)__idx >= (uint64_t)(a).len) msRaiseIndexError(__idx, (a).len); \
    &((a).data[__idx]); \
}))

#define msArrayAccessUnchecked(a, i) ((a).p->data[(int64_t)(i)])
#define msRefArrayAccessUnchecked msArrayAccessUnchecked
#define msSizedArrayAccessUnchecked(a, i, n) ((a).data[(int64_t)(i)])
#define msSpanAccessUnchecked(a, i) ((a).data[(int64_t)(i)])

#define msStringCharAccess(s, i) msStringCharAt((s), (i))

#define msVariantAccess(u, slot, head, labels) (*({ \
    __typeof__(u)* __vu = &(u); \
    if ((int64_t)__vu->_tag != (int64_t)(slot)) __builtin_trap(); \
    __vu; \
}))

#define msVariantAccessVal(u, slot, head, labels) ({ \
    __typeof__(u) __vv = (u); \
    if ((int64_t)__vv._tag != (int64_t)(slot)) __builtin_trap(); \
    __vv; \
})

#define msMaybeAccess(m, head, labels) (*({ \
    __typeof__(m)* __pm = &(m); \
    if (!__pm->present) __builtin_trap(); \
    __pm; \
}))

#define msMaybeAccessVal(m, head, labels) ({ \
    __typeof__(m) __mv = (m); \
    if (!__mv.present) __builtin_trap(); \
    __mv; \
})


_Noreturn static inline void msRaiseDivByZero(void) { __builtin_trap(); }
_Noreturn static inline void msRaiseOverflow(void) { __builtin_trap(); }
_Noreturn static inline void msMapFatal(msString msg) { (void)msg; __builtin_trap(); }
#include "runtime/core/checkedArith.h"

/* ===== Boxing ===== */
static inline void* msBoxString(msString v) {
#ifdef MSOS_BARE
    msString* p = (msString*)msArenaAlloc(sizeof(msString));
#else
    msString* p = (msString*)msMemAlloc(sizeof(msString));
#endif
    *p = v;
    return p;
}
static inline msString msUnboxString(void* p) {
    msString v = *(msString*)p;
#ifndef MSOS_BARE
    free(p);
#endif
    return v;
}

/* ===== Locked<T> stubs (--mm=manual has no threading: the lock is a no-op) =====
 * The cell itself is an ordinary allocation whose payload the backend reaches
 * through the generated struct's field, so only the lock ops need stubbing. */
static inline bool  msLockedHeldHere(void* cell)             { return ((int64_t*)cell)[1] != 0; }
static inline void  msLockedAcquire(void* cell)              { ((int64_t*)cell)[1] = 1; }
static inline void  msLockedRelease(void* cell)              { ((int64_t*)cell)[1] = 0; }

/* ===== ORC stubs ===== */
static inline void msOrcCollect(void) {}
static inline void msRootsThreadTeardown(void) {}
static inline void msOrcTraceRef(void* child, void* env) { (void)child; (void)env; }
static inline void msOrcTraceRefRo(void* child, void* env) { (void)child; (void)env; }
static inline void msImmortalize(void* p) { (void)p; }
static inline void* msImmortalBegin(void) { return (void*)0; }
static inline void msImmortalEnd(void) {}
#define msImmortalizeClosure(c) ((void)(c))
static inline void msFreeImmortals(void) {}

/* ===== Async stubs ===== */
#ifndef MS_THREAD_LOCAL
#define MS_THREAD_LOCAL
#endif

/* Layout mirrors future.h:88-157 exactly. Two properties are load-bearing and
 * neither is cosmetic:
 *   - msFutureBase is TAGGED and MS_FUTURE_STRUCT nests it as the first field.
 *     Codegen emits a forward `typedef struct X X;` and then MS_FUTURE_STRUCT(X,..)
 *     for every instantiated Promise<T> (future.h:127). An untagged macro makes
 *     the expansion a fresh anonymous type, which collides with that forward
 *     declaration - the whole "typedef redefinition" family.
 *   - only the same set of concrete instantiations as future.h. msFuture_msString
 *     is NOT one of them: codegen emits it per module, so declaring it here is a
 *     second definition of the same tag.
 * Atomics are dropped (manual mode is single-threaded) and msFutureCb stays
 * opaque - nothing in this mode fires callbacks. */
typedef struct msFutureCb msFutureCb;

typedef struct msFutureBase {
    bool finished;
    bool failed;
    bool cancelled;
    bool crossThreadPublished;
    void* completionQueue;
    void* error;
    void (*valueDestructor)(void*);
    void (*valueDrop)(void*);
    msFutureCb* callbacks;
    msFutureCb* cbTail;
    bool errorObserved;
} msFutureBase;

#define MS_FUTURE_STRUCT(name, valtype) \
    typedef struct name { msFutureBase base; valtype value; } name

typedef msFutureBase msFuture_void;
MS_FUTURE_STRUCT(msFuture_double, double);
MS_FUTURE_STRUCT(msFuture_int32, int32_t);
MS_FUTURE_STRUCT(msFuture_int64, int64_t);
MS_FUTURE_STRUCT(msFuture_bool, bool);
MS_FUTURE_STRUCT(msFuture_ptr, void*);
typedef msFuture_ptr msFuture;

/* future.h:530 without the refcount check - manual mode never frees. */
#define msFutureDrcDestroy(f) ((void)(f))

static inline void* msWaitFor(void* fut)    { (void)fut; return (void*)0; }
static inline void msWaitForReady(void* fut) { (void)fut; }
static inline void msCallSoon(msClosure cb) { (void)cb; }
typedef void (*msCallSoonFn)(msClosure);
#ifdef MSOS_BARE
extern msCallSoonFn msCallSoonProc;
extern void* msErrPayload;
#else
MS_TLS_EXTERN(msCallSoonFn, msCallSoonProc);
MS_TLS_EXTERN(void*, msErrPayload);
#endif

#endif /* SYSTEM_H */

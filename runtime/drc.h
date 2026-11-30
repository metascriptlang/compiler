/*
 * MetaScript DRC Runtime — ARC + ORC Cycle Collector
 *
 * ARC: refcount primitives (incref/decref).
 * ORC: cycle collector (Bacon's trial deletion), linked in every --mm=drc build.
 *
 * RefHeader prepended to all heap-allocated RC objects.
 * Layout: msRefHeader below, [rc:8][type:8][rootIdx:4][allocSize:4] = 24 bytes on 64-bit,
 * [rc:8][type:4][rootIdx:4][allocSize:4] padded to 24 on 32-bit
 *
 * ORC supplements ARC for cyclic data structures. Non-cyclic objects
 * use plain ARC and never touch the root set. Cyclic objects get registered in the
 * root set; periodically the collector runs a 3-phase mark-scan-collect.
 */

#ifndef MSGC_DRC_H
#define MSGC_DRC_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>
#include <stdatomic.h>

#include "runtime/types.h"
#include "runtime/hcrTls.h"
#include "runtime/bareHeap.h"

/* ===== RC Encoding ===== */
/* rc field = [strong:37][unowned:23][flags:4], a 64-bit word on every target, so a 32-bit target
 * counts Unowned<T> edges as a 64-bit one does.
 * Lower 4 bits reserved for ORC cycle collector (color + maybeCycle).
 * ALL rc operations use MS_RC_INCREMENT to preserve the lower bits.
 * The unowned field counts the Unowned<T> edges that point at the object. The strong
 * count sits on top because trial deletion takes it below zero for a moment. */
typedef int64_t msRc;
#define MS_RC_MASK      15   /* lower 4 bits: color + flags */
#define MS_RC_SHIFT          27
#define MS_UNOWNED_INCREMENT ((msRc)16)
#define MS_UNOWNED_MASK      ((msRc)0x7fffff << 4)
#define MS_UNOWNED_EDGE_LIMIT (MS_UNOWNED_MASK - MS_UNOWNED_INCREMENT)  /* the last count is the destroy's own */
#define MS_RC_INCREMENT      ((msRc)1 << MS_RC_SHIFT)
#define MS_RC_STRONG_MASK    (~(msRc)MS_RC_MASK & ~MS_UNOWNED_MASK)
/* An immortal count sits halfway between the floor and the sign bit ORC's trial deletion uses, so a
 * stray plain increment or decrement leaves it immortal (PEP 683 _Py_IMMORTAL_REFCNT). */
#define MS_RC_IMMORTAL_FLOOR ((msRc)1 << 62)
#define MS_RC_IMMORTAL       ((msRc)3 << 61)

#define MS_COL_BLACK   0
#define MS_COL_GRAY    1
#define MS_COL_WHITE   2
#define MS_MAYBE_CYCLE 4
#define MS_COLLECTING  8  /* in a dead set the collector is finalizing */
#define MS_COLOR_MASK  3

/* ===== Reference Header ===== */

typedef struct {
	_Alignas(8) msRc rc;     /* Reference count (0 = unique, >0 = shared). Plain word: only the SHARE helpers use __atomic builtins on it. */
	const msTypeInfo* type;  /* RTTI (NULL for untyped allocs) */
	int32_t rootIdx;         /* ORC rootset index (-1 = not registered) */
	uint32_t allocSize;      /* Total allocation size (header + payload) — for slab recycling */
} msRefHeader;
_Static_assert(sizeof(msRefHeader) == 24, "msRefHeader is 24 bytes on every target");

/* A destroyed object stays a husk, dead to its Unowned<T> edges, until the last edge goes. Keep the mark
 * out of rc: workers read it during a lend while the owner and its collector count (ULTRALOCK V5). */
#define MS_HDR_DEAD ((uint32_t)1 << 31)

_Noreturn void msRaiseCellTooLarge(size_t total);

static inline uint32_t msCellAllocSize(size_t total) {
	if (__builtin_expect(total >= MS_HDR_DEAD, 0)) msRaiseCellTooLarge(total);
	return (uint32_t)total;
}

static inline uint32_t msCellSize(const msRefHeader* h) {
	return h->allocSize & ~MS_HDR_DEAD;
}

static inline bool msIsDeadToEdges(const msRefHeader* h) {
	return (h->allocSize & MS_HDR_DEAD) != 0;
}

/* Get header from user pointer: header lives right before the object */
static inline msRefHeader* msHeader(void* p) {
	return (msRefHeader*)((char*)p - sizeof(msRefHeader));
}

static inline bool msIsImmortal(void* p) {
	return msHeader(p)->rc >= MS_RC_IMMORTAL_FLOOR;
}

static inline bool msIsInstance(void* p, const msTypeInfo* target) {
	if (p == NULL || target == NULL) return false;
	const msTypeInfo* t = msHeader(p)->type;
	if (t == target) return true;
	return t != NULL && t->display != NULL && target->depth <= t->depth
		&& t->display[target->depth] == target;
}

/* ===== DRC flow counters (perf-only, -DMS_DRC_STAT) ===== */
/* Off by default: every hook expands to nothing. Built with -DMS_DRC_STAT and run with
 * MS_DRC_STAT=<file>, the process appends "drc<TAB>flow<TAB>metric<TAB>value" rows at exit. */
#ifdef MS_DRC_STAT
enum {
	MS_DS_ALLOC, MS_DS_ALLOC_BYTES, MS_DS_FREE,
	MS_DS_RC_INC, MS_DS_RC_DEC, MS_DS_RC_INC_ATOMIC, MS_DS_RC_DEC_ATOMIC, MS_DS_RC_INC_CYC,
	MS_DS_ORC_DEC_LAST, MS_DS_ORC_DEC_LAST_TRUE,
	MS_DS_CYC_REG, MS_DS_COLLECT, MS_DS_COLLECT_TRACED, MS_DS_COLLECT_FREED,
	MS_DS_CELLSEQ_GROW,
	MS_DS_RC_RO_INC, MS_DS_RC_RO_DEC,
	MS_DS_COUNT
};
void msDrcStatAdd(int id, uint64_t n);
void msDrcStatCycle(const msTypeInfo* type);
void msDrcStatTraced(const void* p, const msTypeInfo* type);
#define MS_DRC_STAT_ADD(id, n) msDrcStatAdd((id), (uint64_t)(n))
#define MS_DRC_STAT_CYCLE(t) msDrcStatCycle(t)
#define MS_DRC_STAT_TRACED(p, t) msDrcStatTraced((p), (t))
#else
#define MS_DRC_STAT_ADD(id, n) ((void)0)
#define MS_DRC_STAT_CYCLE(t) ((void)0)
#define MS_DRC_STAT_TRACED(p, t) ((void)0)
#endif

/* ===== DRC Ledger (test-only lifecycle guard) ===== */
/* Built with -DMS_DRC_LEDGER (off by default → zero cost in normal builds).
 * Records alloc/destroy events to catch double-destroy (abort on the 2nd
 * finalize of a live pointer) and leaks (per-type alloc/destroy imbalance
 * dumped at exit). Every last-ref
 * destroyFn dispatch routes through MS_DESTROY_DISPATCH so the ledger sees
 * exactly one finalize per object; a second is the drift signal.
 * See src/test/guard/ and the /nim-guard skill. */
#if defined(MS_HCR_CORE) || defined(MS_HCR_MODULE)
void msHcrCountAdd(const msTypeInfo* type, int32_t delta);
#define MS_HCR_COUNT(t, delta) do { \
	const msTypeInfo* __ct = (t); \
	if (__ct != NULL && (__ct->flags & MS_TYPE_FLAG_HCR)) msHcrCountAdd(__ct, (delta)); \
} while (0)
#else
#define MS_HCR_COUNT(t, delta) ((void)0)
#endif

#ifdef MS_DRC_LEDGER
void msRcFamilyMismatch(void* p, bool wantAtomic, const char* op);
void msPlainRcOnImmortal(void* p, const char* op);
extern bool msImmortalsReleasing;
static inline void msRcFamilyCheck(void* p, bool wantAtomic, const char* op) {
	const msTypeInfo* t = msHeader(p)->type;
	if (t != NULL && ((t->flags & MS_TYPE_FLAG_ATOMIC) != 0) != wantAtomic) msRcFamilyMismatch(p, wantAtomic, op);
	if (msIsImmortal(p) && msHeader(p)->allocSize != 0 && !msImmortalsReleasing) msPlainRcOnImmortal(p, op);
}
#define MS_RC_FAMILY_CHECK(p, wantAtomic, op) msRcFamilyCheck((p), (wantAtomic), (op))
#define MS_PLAIN_ON_IMMORTAL_CHECK(p, op) do { \
	if (msIsImmortal(p) && msHeader(p)->allocSize != 0 && !msImmortalsReleasing) msPlainRcOnImmortal((p), (op)); \
} while (0)
#else
#define MS_RC_FAMILY_CHECK(p, wantAtomic, op) ((void)0)
#define MS_PLAIN_ON_IMMORTAL_CHECK(p, op) ((void)0)
#endif

#ifdef MS_DRC_LEDGER
enum { MS_LEDGER_RC_INC, MS_LEDGER_RC_DEC, MS_LEDGER_SHARE_INC, MS_LEDGER_SHARE_DEC, MS_LEDGER_ROOT_REG, MS_LEDGER_THREAD_START, MS_LEDGER_COUNTERS };
void msLedgerCount(int counter);
void msLedgerReport(void);
#define MS_LEDGER_COUNT(counter)   msLedgerCount(counter)
void msLedgerAlloc(void* p, const msTypeInfo* type);
void msLedgerDestroy(void* p, const msTypeInfo* type);
#define MS_LEDGER_ALLOC(p, t)      msLedgerAlloc((p), (t))
#define MS_DESTROY_DISPATCH(t, p)  do { \
	msLedgerDestroy((p), (t)); \
	msDestroyBegins(p); \
	if ((t) != NULL && (t)->destroyFn != NULL) (t)->destroyFn(p); \
} while (0)
#define MS_RELEASE_DISPATCH(t, p)  do { \
	msLedgerDestroy((p), (t)); \
	msDestroyBegins(p); \
	(t)->releaseFn(p); \
} while (0)
#else
#define MS_LEDGER_COUNT(counter)   ((void)0)
#define MS_LEDGER_ALLOC(p, t)      ((void)0)
#define MS_DESTROY_DISPATCH(t, p)  do { \
	msDestroyBegins(p); \
	if ((t) != NULL && (t)->destroyFn != NULL) (t)->destroyFn(p); \
} while (0)
#define MS_RELEASE_DISPATCH(t, p)  do { \
	msDestroyBegins(p); \
	(t)->releaseFn(p); \
} while (0)
#endif

/* ===== Small-Object Free-List Cache ===== */

/* Thread-local free-list for DRC objects ≤ MS_SLAB_MAX bytes (header + payload).
 * Avoids calloc/free overhead for short-lived objects (e.g., spawn closure envs).
 * Objects are bucketed by rounded-up size. Each bucket is a singly-linked list
 * using the first 8 bytes of the freed block as the next pointer. */
/* Overridable so sanitizer builds can bypass the free-list entirely
 * (-DMS_SLAB_MAX=0): recycling inside the slab hides use-after-free from
 * ASAN/guard-malloc, which only see real malloc/free boundaries. */
#ifndef MS_SLAB_MAX
#if MS_HEAP_ENABLED
#define MS_SLAB_MAX 0          /* msHeap's small chunks already recycle by size class */
#else
#define MS_SLAB_MAX 128        /* max total size (header + payload) for caching */
#endif
#endif
#define MS_SLAB_BUCKET_SIZE 32 /* bucket granularity: 32, 64, 96, 128 */
#define MS_SLAB_BUCKETS 4
#define MS_SLAB_LIMIT 256      /* max cached entries per bucket (prevents unbounded growth) */

/* Keep the range test: a stack pointer above floor + span (an alternate signal stack, a
 * stack the thread did not report) has no known headroom and must drain, never recurse. */
typedef void (*msDropCont)(void* owner, int32_t resume);
typedef union { void* p; msDropCont fn; intptr_t n; } msDropSlot;
typedef struct {
	uintptr_t floor;
	uintptr_t span;
	void* cur;
	msDropSlot* data;
	int32_t len;
	int32_t cap;
	int32_t base;
} msDropState;

typedef struct msSlab {
	void* free[MS_SLAB_BUCKETS];       /* free-list heads per bucket */
	int32_t count[MS_SLAB_BUCKETS];    /* entries per bucket */
	msDropState drop;
} msSlab;

MS_TLS_EXTERN(msSlab, msSlabTLS);

static inline int msSlabBucket(size_t totalSize) {
	if (totalSize > MS_SLAB_MAX) return -1;
	if (totalSize <= 32) return 0;
	if (totalSize <= 64) return 1;
	if (totalSize <= 96) return 2;
	if (totalSize <= 128) return 3;
	return -1;
}

/* Round up to bucket max so any request in the bucket range fits a reused entry. */
static const size_t msSlabBucketSize[] = {32, 64, 96, 128};

/* Every runtime allocation that holds a value goes through these: a failed
 * allocation stops the program at the allocator, so no string, array or object
 * ever carries a NULL payload. */
_Noreturn void msRaiseOutOfMemory(void);

#if MS_HEAP_ENABLED
static inline void* msMemAlloc(size_t size) { return msHeapAlloc(size); }
static inline void* msMemAlloc0(size_t size) { return msHeapAlloc0(size); }
static inline void* msMemAllocN0(size_t n, size_t size) { return msHeapCalloc(n, size); }
static inline void msMemFree(void* p) { msHeapFree(p); }
#else
static inline void* msMemAlloc(size_t size) {
	void* p = malloc(size);
	if (p == NULL && size != 0) msRaiseOutOfMemory();
	return p;
}

static inline void* msMemAlloc0(size_t size) {
	void* p = calloc(1, size);
	if (p == NULL && size != 0) msRaiseOutOfMemory();
	return p;
}

static inline void* msMemAllocN0(size_t n, size_t size) {
	void* p = calloc(n, size);
	if (p == NULL && n != 0 && size != 0) msRaiseOutOfMemory();
	return p;
}

static inline void msMemFree(void* p) { free(p); }
#endif

/* A zeroed block whose start is a multiple of align, for an align the heap's own 16 cannot give. The block
 * start sits `offset` bytes before the returned pointer, in the two bytes right before it. */
#define MS_ALIGN_MAX 4096
_Noreturn void msRaiseAlignTooLarge(size_t align);

static inline void* msMemCallocAligned(size_t size, size_t align) {
	if (align > MS_ALIGN_MAX || (align & (align - 1)) != 0) msRaiseAlignTooLarge(align);
	char* base = (char*)msMemAlloc0(size + align - 1 + sizeof(uint16_t));
	size_t offset = align - ((uintptr_t)base & (align - 1));
	char* result = base + offset;
	*(uint16_t*)(result - sizeof(uint16_t)) = (uint16_t)offset;
	return result;
}

static inline void msMemFreeAligned(void* p) {
	msMemFree((char*)p - *(uint16_t*)((char*)p - sizeof(uint16_t)));
}

/* A cell whose type needs an alignment above 8, the most a header-first cell gives (an 8-aligned header of 24
 * bytes in a 16-aligned block): the block is [padding][header rounded up to align][payload] and the free takes
 * the alignment from the cell's TypeInfo. */
static inline size_t msAlignedHeaderSize(size_t align) {
	return (sizeof(msRefHeader) + align - 1) & ~(align - 1);
}

static inline void msFreeAlignedCell(msRefHeader* h, size_t align) {
	msMemFreeAligned((char*)h + sizeof(msRefHeader) - msAlignedHeaderSize(align));
}

static inline bool msCellIsAligned(const msRefHeader* h) {
	return h->type != NULL && h->type->align > _Alignof(msRefHeader);
}

_Noreturn void msRaiseAlignUnrecorded(size_t align);

/* Slab primitive WITHOUT any zeroing — caller owns the memory state.
 * Returns dirty memory on cache hit; malloc'd (dirty) memory on cache miss.
 * Used by the Uninit alloc variants whose callers guarantee full field coverage. */
static inline void* msSlabAllocRaw(size_t totalSize) {
	int b = msSlabBucket(totalSize);
	if (b >= 0 && msSlabTLS.free[b] != NULL) {
		void* p = msSlabTLS.free[b];
		msSlabTLS.free[b] = *(void**)p;
		msSlabTLS.count[b]--;
		return p;
	}
	/* Allocate bucket max, not exact size — slab reuses by bucket, not by exact size */
	return msMemAlloc(b >= 0 ? msSlabBucketSize[b] : totalSize);
}

/* Safe slab primitive: zero-initialises the caller's requested range on both
 * cache hit and fresh alloc. This is the Nim nimNewObj contract — callers see
 * zero-initialised memory (header + payload) regardless of whether the block
 * was recycled. Only `totalSize` bytes are zeroed (not the whole bucket): the
 * extra slack inside a bucket is never read by the caller. Fresh allocations
 * use calloc so the OS can return zero-pages without an explicit memset. */
static inline void* msSlabAlloc(size_t totalSize) {
	int b = msSlabBucket(totalSize);
	if (b >= 0 && msSlabTLS.free[b] != NULL) {
		void* p = msSlabTLS.free[b];
		msSlabTLS.free[b] = *(void**)p;
		msSlabTLS.count[b]--;
		memset(p, 0, totalSize);
		return p;
	}
	return msMemAlloc0(b >= 0 ? msSlabBucketSize[b] : totalSize);
}

static inline void msSlabFree(void* p, size_t totalSize) {
	int b = msSlabBucket(totalSize);
	if (b >= 0 && msSlabTLS.count[b] < MS_SLAB_LIMIT) {
		*(void**)p = msSlabTLS.free[b];
		msSlabTLS.free[b] = p;
		msSlabTLS.count[b]++;
		return;
	}
	msMemFree(p);
}

static inline void msFreeCell(msRefHeader* h) {
	if (__builtin_expect(msCellIsAligned(h), 0)) { msFreeAlignedCell(h, h->type->align); return; }
	msSlabFree(h, msCellSize(h));
}

/* ===== Allocation ===== */

/* Allocate object with ref header. Returns pointer to user data (past header).
 * Safe default: header + payload are zero-initialised. Matches Nim nimNewObj. */
static inline void* msAlloc(size_t size) {
	size_t total = sizeof(msRefHeader) + size;
	msRefHeader* h = (msRefHeader*)msSlabAlloc(total);   /* full zero */
	/* rc, type already zero from msSlabAlloc; only rootIdx + allocSize need set */
	h->rootIdx = -1;
	h->allocSize = msCellAllocSize(total);
	MS_LEDGER_ALLOC((void*)(h + 1), NULL);
	MS_DRC_STAT_ADD(MS_DS_ALLOC, 1); MS_DRC_STAT_ADD(MS_DS_ALLOC_BYTES, total);
	return (void*)(h + 1);
}

/* Allocate with RTTI — for typed class instances (ORC-aware).
 * Safe default: header + payload are zero-initialised. Matches Nim nimNewObj. */
static inline void* msAllocTyped(size_t size, const msTypeInfo* type) {
	size_t total = sizeof(msRefHeader) + size;
	msRefHeader* h = (msRefHeader*)msSlabAlloc(total);   /* full zero */
	h->rootIdx = -1;
	h->type = type;
	MS_HCR_COUNT(type, 1);
	h->allocSize = msCellAllocSize(total);
	MS_LEDGER_ALLOC((void*)(h + 1), type);
	MS_DRC_STAT_ADD(MS_DS_ALLOC, 1); MS_DRC_STAT_ADD(MS_DS_ALLOC_BYTES, total);
	return (void*)(h + 1);
}

static inline void* msRealloc(void* old, size_t oldSize, size_t newSize) {
#if MS_HEAP_ENABLED
	void* p = msHeapRealloc(old, oldSize, newSize);
#else
	(void)oldSize;
	void* p = realloc(old, newSize);
#endif
	if (p == NULL && newSize != 0) msRaiseOutOfMemory();
	return p;
}

static inline void* msRealloc0(void* old, size_t oldSize, size_t newSize) {
#if MS_HEAP_ENABLED
	void* p = msHeapRealloc0(old, oldSize, newSize);
#else
	void* p = realloc(old, newSize);
	if (p != NULL && newSize > oldSize) memset((char*)p + oldSize, 0, newSize - oldSize);
#endif
	if (p == NULL && newSize != 0) msRaiseOutOfMemory();
	return p;
}

/* Arc<T> box: msAllocTyped, but starts at rc = MS_RC_INCREMENT (sole owner).
 * msAtomicDecRefIsLast frees when fetch_sub sees the old rc == MS_RC_INCREMENT
 * (Rust Arc convention) — an Arc must NOT start at the rc=0 "sole owner" of the
 * non-atomic path, or its first decref would underflow and never free. */
static inline void* msAllocArc(size_t size, const msTypeInfo* type) {
	void* p = msAllocTyped(size, type);
	MS_RC_FAMILY_CHECK(p, true, "msAllocArc");
	msHeader(p)->rc = MS_RC_INCREMENT;
	return p;
}

/* Uninit opt-in: payload stays dirty from the slab free-list (or malloc).
 * ONLY use when the caller guarantees every payload byte is written before
 * the next read. Mirrors Nim nimNewObjUninit. Codegen emits this only for
 * call sites it can prove fully initialise the payload (e.g. new T(args)
 * with args.length === fieldNames.length). */
static inline void* msAllocUninit(size_t size) {
	size_t total = sizeof(msRefHeader) + size;
	msRefHeader* h = (msRefHeader*)msSlabAllocRaw(total);  /* dirty */
	h->rc = 0;
	h->rootIdx = -1;
	h->type = NULL;
	h->allocSize = msCellAllocSize(total);
	MS_LEDGER_ALLOC((void*)(h + 1), NULL);
	MS_DRC_STAT_ADD(MS_DS_ALLOC, 1); MS_DRC_STAT_ADD(MS_DS_ALLOC_BYTES, total);
	return (void*)(h + 1);
}

static inline void* msAllocTypedUninit(size_t size, const msTypeInfo* type) {
	size_t total = sizeof(msRefHeader) + size;
	msRefHeader* h = (msRefHeader*)msSlabAllocRaw(total);  /* dirty */
	h->rc = 0;
	h->rootIdx = -1;
	h->type = type;
	MS_HCR_COUNT(type, 1);
	h->allocSize = msCellAllocSize(total);
	MS_LEDGER_ALLOC((void*)(h + 1), type);
	MS_DRC_STAT_ADD(MS_DS_ALLOC, 1); MS_DRC_STAT_ADD(MS_DS_ALLOC_BYTES, total);
	return (void*)(h + 1);
}

/* A payload that must sit on a multiple of align > 8, the most a header-first cell gives (an 8-byte-aligned
 * header of 24 bytes in a 16-aligned block). Zeroed; align <= 8 is msAllocTyped, which the C compiler folds. */
static inline void* msAllocTypedAligned(size_t size, const msTypeInfo* type, size_t align) {
	if (align <= _Alignof(msRefHeader)) return msAllocTyped(size, type);
	if (type == NULL || type->align != align) msRaiseAlignUnrecorded(align);
	size_t gap = msAlignedHeaderSize(align);
	size_t total = gap + size;
	char* block = (char*)msMemCallocAligned(total, align);
	msRefHeader* h = (msRefHeader*)(block + gap - sizeof(msRefHeader));
	h->rootIdx = -1;
	h->type = type;
	MS_HCR_COUNT(type, 1);
	h->allocSize = msCellAllocSize(total);
	MS_LEDGER_ALLOC((void*)(h + 1), type);
	MS_DRC_STAT_ADD(MS_DS_ALLOC, 1); MS_DRC_STAT_ADD(MS_DS_ALLOC_BYTES, total);
	return (void*)(h + 1);
}

static inline void* msAllocArcAligned(size_t size, const msTypeInfo* type, size_t align) {
	void* p = msAllocTypedAligned(size, type, align);
	MS_RC_FAMILY_CHECK(p, true, "msAllocArc");
	msHeader(p)->rc = MS_RC_INCREMENT;
	return p;
}

/* ===== ARC Operations ===== */
/* All rc arithmetic uses MS_RC_INCREMENT to preserve ORC's lower bits. */

static inline void msIncRef(void* p) {
	if (p != NULL) {
		MS_DRC_STAT_ADD(MS_DS_RC_INC, 1);
		MS_LEDGER_COUNT(MS_LEDGER_RC_INC);
		MS_RC_FAMILY_CHECK(p, false, "msIncRef");
		msHeader(p)->rc += MS_RC_INCREMENT;
	}
}

/* Atomic incref for cross-thread sharing (SHARE rule: const Ref crossing actor boundary).
 * Uses relaxed ordering — sufficient for refcount increment (no data dependency). */
static inline void msAtomicIncRef(void* p) {
	if (p != NULL) {
		MS_DRC_STAT_ADD(MS_DS_RC_INC_ATOMIC, 1);
		MS_LEDGER_COUNT(MS_LEDGER_SHARE_INC);
		MS_RC_FAMILY_CHECK(p, true, "msAtomicIncRef");
		__atomic_fetch_add(&msHeader(p)->rc, MS_RC_INCREMENT, __ATOMIC_RELAXED);
	}
}

void msUnregisterCycle(void* p);

static inline bool msDecRefIsLastKeepRoot(void* p) {
	MS_DRC_STAT_ADD(MS_DS_RC_DEC, 1);
	MS_LEDGER_COUNT(MS_LEDGER_RC_DEC);
	MS_RC_FAMILY_CHECK(p, false, "msDecRefIsLast");
	msRefHeader* h = msHeader(p);
	/* Check count portion (upper bits) is zero — ignores ORC color/flag bits.
	 * rc starts at 0 from msAlloc. (rc & MS_RC_STRONG_MASK)==0 means sole owner. */
	if ((h->rc & MS_RC_STRONG_MASK) != 0) {
		h->rc -= MS_RC_INCREMENT;
		return false;
	}
	return true;
}

static inline bool msDecRefIsLast(void* p) {
	if (p == NULL || !msDecRefIsLastKeepRoot(p)) return false;
	if (msHeader(p)->rootIdx >= 0) msUnregisterCycle(p);
	return true;
}

/* Atomic decref-to-free for Arc<T> (cross-thread shared). The Release on the
 * fetch_sub plus the Acquire fence before the caller destroys is the load-bearing
 * ordering (Rust Arc protocol) — it must not be weakened. fetch_sub by
 * MS_RC_INCREMENT preserves the ORC flag bits; Arc is acyclic so this never routes
 * through the cycle collector. */
static inline bool msAtomicDecRefIsLast(void* p) {
	if (p == NULL) return false;
	MS_DRC_STAT_ADD(MS_DS_RC_DEC_ATOMIC, 1);
	MS_LEDGER_COUNT(MS_LEDGER_SHARE_DEC);
	MS_RC_FAMILY_CHECK(p, true, "msAtomicDecRefIsLast");
	msRc old = __atomic_fetch_sub(&msHeader(p)->rc, MS_RC_INCREMENT, __ATOMIC_RELEASE);
	if ((old & MS_RC_STRONG_MASK) == MS_RC_INCREMENT) {
		__atomic_thread_fence(__ATOMIC_ACQUIRE);
		return true;
	}
	return false;
}

_Noreturn void msRaiseUnownedOverflow(void* p);
_Noreturn void msRaiseUnownedDead(void* p);
void msUnownedFreeHusk(void* p);

static inline void msUnownedIncref(void* p) {
	if (p != NULL) {
		MS_PLAIN_ON_IMMORTAL_CHECK(p, "msUnownedIncref");
		msRefHeader* h = msHeader(p);
		if ((h->rc & MS_UNOWNED_MASK) == MS_UNOWNED_EDGE_LIMIT) msRaiseUnownedOverflow(p);
		if (__builtin_expect((h->rc & MS_UNOWNED_MASK) == 0 && msIsDeadToEdges(h), 0)) h->rc += MS_UNOWNED_INCREMENT;
		h->rc += MS_UNOWNED_INCREMENT;
	}
}

static inline void msUnownedDecref(void* p) {
	if (p != NULL) {
		MS_PLAIN_ON_IMMORTAL_CHECK(p, "msUnownedDecref");
		msRefHeader* h = msHeader(p);
		h->rc -= MS_UNOWNED_INCREMENT;
		if (__builtin_expect((h->rc & MS_UNOWNED_MASK) == 0 && msIsDeadToEdges(h), 0)) msUnownedFreeHusk(p);
	}
}

static inline void msUnownedCheckLive(void* p) {
	if (__builtin_expect(msIsDeadToEdges(msHeader(p)), 0)) msRaiseUnownedDead(p);
}

static inline void msUnownedAssignAt(void** slot, void* p) {
	msUnownedIncref(p);
	void* old = *slot;
	*slot = p;
	msUnownedDecref(old);
}
#define msUnownedAssign(slot, p) msUnownedAssignAt((void**)(slot), (p))

static inline void* msUnownedTake(void* p) {
	msUnownedIncref(p);
	return p;
}

#define msUnownedPeek(p) ({ \
	__typeof__(p) __msPeekP = (p); \
	if (__msPeekP != NULL) msUnownedCheckLive((void*)__msPeekP); \
	__msPeekP; \
})

static inline void* msUnownedGive(void* p) {
	if (p != NULL) msUnownedCheckLive(p);
	msIncRef(p);
	msUnownedDecref(p);
	return p;
}

static inline void msUnownedKeepHusk(msRefHeader* h, void* p) {
	if (h->rootIdx >= 0) msUnregisterCycle(p);
	h->allocSize |= MS_HDR_DEAD;
}

/* The target is dead to its Unowned<T> edges from here, edges made during its destroy included, and while
 * it has an edge it holds one edge count of its own until its destroy ends (msUnownedIncref adds that count
 * for the first edge made during the destroy): without it the last edge released inside the destroy would
 * free the memory under it. */
static inline void msDestroyBegins(void* p) {
	msRefHeader* h = msHeader(p);
	h->allocSize |= MS_HDR_DEAD;
	if (__builtin_expect((h->rc & MS_UNOWNED_MASK) != 0, 0)) h->rc += MS_UNOWNED_INCREMENT;
}

static inline bool msDestroyLeavesHusk(msRefHeader* h, void* p) {
	if (__builtin_expect((h->rc & MS_UNOWNED_MASK) == 0, 1)) return false;
	if (msIsDeadToEdges(h)) {
		h->rc -= MS_UNOWNED_INCREMENT;
		if ((h->rc & MS_UNOWNED_MASK) == 0) return false;
		if (h->rootIdx >= 0) msUnregisterCycle(p);
		return true;
	}
	msUnownedKeepHusk(h, p);
	return true;
}

void msDestroyAndDisposeDyn(void* p);

static inline void msDestroyAndDispose(void* p) {
	if (p != NULL) {
		msRefHeader* h = msHeader(p);
		if (msDestroyLeavesHusk(h, p)) return;
		MS_DRC_STAT_ADD(MS_DS_FREE, 1);
		/* Freeing a node that is still a registered cycle-root (rootIdx >= 0) must
		 * scrub it from msRoots, else msOrcCollect later walks a dangling root
		 * (UAF in markGray/getColor). */
		if (h->rootIdx >= 0) msUnregisterCycle(p);
		MS_HCR_COUNT(h->type, -1);
		msFreeCell(h);
	}
}

static inline void msDropDispose(msSlab* slab, void* p) {
	msRefHeader* h = msHeader(p);
	if (msDestroyLeavesHusk(h, p)) return;
	MS_DRC_STAT_ADD(MS_DS_FREE, 1);
	if (h->rootIdx >= 0) msUnregisterCycle(p);
	MS_HCR_COUNT(h->type, -1);
	if (__builtin_expect(msCellIsAligned(h), 0)) { msFreeAlignedCell(h, h->type->align); return; }
	int b = msSlabBucket(msCellSize(h));
	if (b >= 0 && slab->count[b] < MS_SLAB_LIMIT) {
		*(void**)h = slab->free[b];
		slab->free[b] = h;
		slab->count[b]++;
		return;
	}
	msMemFree(h);
}

static inline __attribute__((always_inline)) uintptr_t msStackPointer(void) {
	uintptr_t sp;
#if defined(__APPLE__) && defined(__aarch64__)
	sp = (uintptr_t)__builtin_frame_address(0);
#elif defined(__aarch64__)
	__asm__("mov %0, sp" : "=r"(sp));
#elif defined(__x86_64__)
	__asm__("mov %%rsp, %0" : "=r"(sp));
#else
	sp = (uintptr_t)__builtin_frame_address(0);
#endif
	return sp;
}


bool msDropEdgeSlow(void* owner, void* p);
void msDropDefer(void* owner, msDropCont fn, int32_t resume);
void msDropRestore(const msDropState* saved);

static inline bool msDropHasRoom(void) {
	return msStackPointer() - msSlabTLS.drop.floor < msSlabTLS.drop.span;
}

static inline bool msDropEdgeLast(void* owner, void* p) {
	msSlab* s = &msSlabTLS;
	if (msStackPointer() - s->drop.floor < s->drop.span) {
		msDestroyAndDisposeDyn(p);
		return false;
	}
	return msDropEdgeSlow(owner, p);
}

#define msWasMoved(p) ((p) = NULL)

/* ===== ORC Cycle Collector ===== */

typedef struct {
	void* ptr;
	const msTypeInfo* type;
} msCell;

typedef struct {
	msCell* data;
	int32_t len;
	int32_t cap;
} msCellSeq;

void msCellSeqInit(msCellSeq* s);
__attribute__((noinline)) void msCellSeqGrow(msCellSeq* s);

static inline void msCellSeqPush(msCellSeq* s, msCell cell) {
	if (s->len >= s->cap) msCellSeqGrow(s);
	s->data[s->len] = cell;
	s->len++;
}

void msCellSeqClear(msCellSeq* s);
void msCellSeqFree(msCellSeq* s);

MS_TLS_EXTERN(msCellSeq, msRoots);
MS_TLS_EXTERN(int32_t, msRootsThreshold);

void msRegisterCycle(void* p, const msTypeInfo* type);
void msUnregisterCycle(void* p);
void msRootsEnterActor(msCellSeq* actorRoots);
void msRootsLeaveActor(msCellSeq* actorRoots);
void msRootsAdopt(msCellSeq* orphan);
void msRootsThreadTeardown(void);
void msRootsAdoptOrphans(void);

/* rememberCycle — register/unregister cycle candidate */
static inline void msRememberCycle(bool isDestroy, void* p, const msTypeInfo* desc) {
	msRefHeader* h = msHeader(p);
	if (isDestroy) {
		if (h->rootIdx >= 0) {
			msUnregisterCycle(p);
		}
	} else {
		if (h->rootIdx < 0 && desc != NULL && desc->isCyclic) {
			h->rc = (h->rc & ~MS_COLOR_MASK) | MS_COL_BLACK;
			msRegisterCycle(p, desc);
		}
	}
}

static inline void msOrcIncRef(void* p) {
	if (p == NULL) return;
	MS_DRC_STAT_ADD(MS_DS_RC_INC_CYC, 1);
	MS_LEDGER_COUNT(MS_LEDGER_RC_INC);
	MS_RC_FAMILY_CHECK(p, false, "msOrcIncRef");
	msHeader(p)->rc += MS_RC_INCREMENT;
}

static inline bool msOrcDecRefIsLastKeepRoot(void* p) {
	MS_LEDGER_COUNT(MS_LEDGER_RC_DEC);
	MS_RC_FAMILY_CHECK(p, false, "msOrcDecRefIsLast");
	msRefHeader* h = msHeader(p);
	bool isLast = (h->rc & MS_RC_STRONG_MASK) == 0;
	MS_DRC_STAT_ADD(MS_DS_ORC_DEC_LAST, 1); MS_DRC_STAT_ADD(MS_DS_ORC_DEC_LAST_TRUE, isLast);
	if (isLast) return true;
	h->rc -= MS_RC_INCREMENT;
	msRememberCycle(false, p, h->type);
	return false;
}

static inline bool msOrcDecRefIsLast(void* p) {
	if (p == NULL || !msOrcDecRefIsLastKeepRoot(p)) return false;
	msRememberCycle(true, p, msHeader(p)->type);
	return true;
}

static inline void msMarkMaybeCycle(void* p) {
	if (p != NULL) {
		msHeader(p)->rc |= MS_MAYBE_CYCLE;
	}
}

/* GC_runOrc / GC_enableOrc / GC_disableOrc parity */
void msOrcCollect(void);
void msOrcDisown(void* p);
void msOrcDisownValue(void* p, msTraceProc custody);
void msImmortalize(void* p);
void* msImmortalBegin(void);
void msImmortalEnd(void);
void msFreeImmortals(void);

static inline void msOrcEnable(void) { msRootsThreshold = 0; }
static inline void msOrcDisable(void) { msRootsThreshold = INT32_MAX; }

typedef struct {
	msCellSeq traceStack;
	msCellSeq toFree;
	int32_t freed;
	int32_t touched;
	intptr_t edges;
	intptr_t rcSum;
	bool keepThreshold;
	uint8_t typeFlags;
} msGcEnv;

static inline void msOrcTraceRef(void* slotAddr, void* env) {
	void* child = *(void**)slotAddr;
	if (child == NULL) return;
	const msTypeInfo* type = msHeader(child)->type;
	if (type != NULL && (type->flags & MS_TYPE_FLAG_ARRAY_CELL) && *(const int64_t*)child == 0) return;
	msCell cell = { slotAddr, type };
	msCellSeqPush(&((msGcEnv*)env)->traceStack, cell);
}

static inline void msOrcTraceRefRo(void* slotAddr, void* env) {
	void* child = *(void**)slotAddr;
	if (child != NULL && !msIsImmortal(child)) msOrcTraceRef(slotAddr, env);
}

#ifdef MSGC_ORC_STATS
MS_TLS_EXTERN(int32_t, msFreedCyclicObjects);
MS_TLS_EXTERN(int32_t, msOrcCollections);
#endif

/* ===== C layer of the ported collector =====
 * std/core/system/drc/*.cms calls these as direct extern functions: they hold what the language
 * cannot spell (a function-pointer call that must not check msErr, macros that vanish without
 * -DMS_DRC_STAT, -DMS_DRC_LEDGER or -DMSGC_ORC_STATS, sizeof, a noreturn over a stack array). */
#define MS_OWNED_CYCLE_NAMES 8
_Noreturn void msRaiseOwnedCycle(const msTypeInfo** types, int32_t count);
_Noreturn void msRootsLeaveUnmatched(void);
void msRootOwnerCheck(void* p, const char* site);
void msOrphanRootsAcquire(void);
void msOrphanRootsRelease(void);

static inline _Noreturn void msOwnedCycleStop(const uint64_t* ids, int32_t count) {
	const msTypeInfo* types[MS_OWNED_CYCLE_NAMES];
	for (int32_t k = 0; k < count; k++) types[k] = (const msTypeInfo*)(uintptr_t)ids[k];
	msRaiseOwnedCycle(types, count);
}
static inline void msCellSeqPushCell(msCellSeq* s, void* p, const msTypeInfo* type) {
	msCell cell = { p, type };
	msCellSeqPush(s, cell);
}
static inline void msCellSeqResize(msCellSeq* s, int32_t newCap) {
	s->data = (msCell*)msRealloc(s->data, (size_t)s->cap * sizeof(msCell), (size_t)newCap * sizeof(msCell));
	s->cap = newCap;
}
static inline void msTypeTraceVisit(const msTypeInfo* t, void* p, void* j) { if (t != NULL && t->traceFn != NULL) t->traceFn(p, j); }
static inline void msTypeCustodyVisit(const msTypeInfo* t, void* p, void* j) { if (t != NULL && t->custodyFn != NULL) t->custodyFn(p, j); }
static inline void msTypeReachVisit(const msTypeInfo* t, void* p, void* j) { if (t != NULL && t->reachFn != NULL) t->reachFn(p, j); }
static inline bool msTypeHasFinalize(const msTypeInfo* t) { return t != NULL && t->finalizeFn != NULL; }
static inline void msTypeFinalize(const msTypeInfo* t, void* p) { t->finalizeFn(p); }
static inline void msProcVisit(msTraceProc fn, void* p, void* env) { fn(p, env); }
static inline void msDestroyDispatch(const msTypeInfo* t, void* p) { MS_DESTROY_DISPATCH(t, p); }
static inline void msReleaseDispatch(const msTypeInfo* t, void* p) { MS_RELEASE_DISPATCH(t, p); }
static inline void msStatCellSeqGrow(void) { MS_DRC_STAT_ADD(MS_DS_CELLSEQ_GROW, 1); }
static inline void msStatCycle(const msTypeInfo* t) { MS_DRC_STAT_CYCLE(t); }
static inline void msStatTraced(const void* p, const msTypeInfo* t) { MS_DRC_STAT_TRACED(p, t); (void)p; (void)t; }
static inline void msStatCollected(int32_t touched) { MS_DRC_STAT_ADD(MS_DS_COLLECT, 1); MS_DRC_STAT_ADD(MS_DS_COLLECT_TRACED, touched); (void)touched; }
static inline void msStatCollectFreed(int32_t freed) { MS_DRC_STAT_ADD(MS_DS_COLLECT_FREED, freed); (void)freed; }
static inline void msLedgerRootRegistered(void) { MS_LEDGER_COUNT(MS_LEDGER_ROOT_REG); }
static inline void msRootGuardRegister(void* p) {
#ifdef MS_DRC_LEDGER
	msRootOwnerCheck(p, "register");
#endif
	(void)p;
}
static inline void msRootGuardCollect(void* p) {
#ifdef MS_DRC_LEDGER
	msRootOwnerCheck(p, "collect");
#endif
	(void)p;
}
static inline void msRootGuardFree(void* p) { msRootOwnerCheck(p, "free"); }
static inline void msOrcStatCollected(int32_t freed) {
#ifdef MSGC_ORC_STATS
	msFreedCyclicObjects += freed;
	msOrcCollections += 1;
#endif
	(void)freed;
}
static inline void msImmortalsReleasingBegin(void) {
#ifdef MS_DRC_LEDGER
	msImmortalsReleasing = true;
#endif
}
static inline int32_t msThresholdShrunk(int32_t t) { t = t / 3 * 2; return t < 16 ? 16 : t; }
static inline int32_t msThresholdGrown(int32_t t) { if (t <= 0) t = 128; return t / 2 + t; }

/* The ported dispose and drop routines read the union slots and the stack through these. */
void msDropBounds(msDropState* d);
static inline msDropSlot* msDropSlotAt(msDropState* d, int32_t i) { return d->data + i; }
static inline void msDropSlotSwap(msDropState* d, int32_t i, int32_t j) { msDropSlot t = d->data[i]; d->data[i] = d->data[j]; d->data[j] = t; }
static inline void* msDropSlotPtr(const msDropSlot* s) { return s->p; }
static inline void msDropSlotSetPtr(msDropSlot* s, void* p) { s->p = p; }
static inline void msDropSlotSetFn(msDropSlot* s, msDropCont fn) { s->fn = fn; }
static inline intptr_t msDropSlotN(const msDropSlot* s) { return s->n; }
static inline void msDropSlotSetN(msDropSlot* s, intptr_t n) { s->n = n; }
static inline void msDropResize(msDropState* d, int32_t cap) {
	d->data = (msDropSlot*)msRealloc(d->data, (size_t)d->cap * sizeof(msDropSlot), (size_t)cap * sizeof(msDropSlot));
	d->cap = cap;
}
static inline void msDropCallSlot(const msDropSlot* s, void* owner, int32_t resume) { s->fn(owner, resume); }
static inline void msStatFree(void) { MS_DRC_STAT_ADD(MS_DS_FREE, 1); }
static inline void msHcrCountDown(const msTypeInfo* t) { MS_HCR_COUNT(t, -1); (void)t; }

#endif /* MSGC_DRC_H */

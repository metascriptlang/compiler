/*
 * MetaScript Type Info — Lightweight RTTI for ORC
 *
 * One static const msTypeInfo per class type.
 * Provides destructor + trace function pointers for cycle collection.
 */

#ifndef MS_TYPEINFO_H
#define MS_TYPEINFO_H

#include <stdint.h>
#include <stdbool.h>

#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ != __ORDER_LITTLE_ENDIAN__
#error "MetaScript targets little-endian CPUs only (x86, ARM, RISC-V, wasm, eBPF); this target is big-endian"
#endif

/* Destructor: called to clean up object fields before freeing */
typedef void (*msDestroyProc)(void*);

/* Trace: called by ORC to visit child references for cycle detection.
 * Second arg is the visitor callback context (opaque). */
typedef void (*msTraceProc)(void*, void*);

typedef struct msTypeInfo {
	const char* name;        /* Class name for diagnostics */
	bool isCyclic;           /* True if type can form reference cycles */
	msTraceProc traceFn;     /* TypeName_trace function (NULL if acyclic) */
	msDestroyProc destroyFn; /* TypeName_destroy function (NULL if no RC fields) */
	uint8_t flags;           /* Amendment H: MS_TYPE_FLAG_FUTURE — defer decref to dispatcher */
	const struct msTypeInfo* base;
	uint32_t depth;
	const struct msTypeInfo* const* display;
	const char* displayName; /* Source spelling for diagnostics (NULL: same as name) */
	msTraceProc custodyFn;   /* msOrcDisown's walk: traceFn, or one that also enters acyclic cells reaching a cycle */
	msDestroyProc finalizeFn; /* the onDestroy part of destroyFn; the cycle collector runs it for a whole dead cycle first */
	msDestroyProc releaseFn;  /* destroyFn without that part */
	msTraceProc reachFn;      /* every counted child, acyclic too: msImmortalize's walk */
	msDestroyProc decrefFn;   /* replaces the count drop: a future's count is released on its owner thread */
	uint32_t align;           /* The type's C alignment when above 8, which the free needs to find the block; 0 otherwise */
} msTypeInfo;

typedef struct {
	const char* message;
	int code;
} msException;

typedef int64_t msRc;
/* An immortal count sits halfway between the floor and the sign bit ORC's trial deletion uses, so a
 * stray plain increment or decrement leaves it immortal (PEP 683 _Py_IMMORTAL_REFCNT). */
#define MS_RC_IMMORTAL_FLOOR ((msRc)1 << 62)
#define MS_RC_IMMORTAL       ((msRc)3 << 61)

typedef struct {
	_Alignas(8) msRc rc;     /* Reference count (0 = unique, >0 = shared). Plain word: only the SHARE helpers use __atomic builtins on it. */
	const msTypeInfo* type;  /* RTTI (NULL for untyped allocs) */
	int32_t rootIdx;         /* ORC rootset index (-1 = not registered) */
	uint32_t allocSize;      /* Total allocation size (header + payload) — for slab recycling */
} msRefHeader;
_Static_assert(sizeof(msRefHeader) == 24, "msRefHeader is 24 bytes on every target");

/* Get header from user pointer: header lives right before the object */
static inline msRefHeader* msHeader(void* p) {
	return (msRefHeader*)((char*)p - sizeof(msRefHeader));
}

#define MS_TYPE_FLAG_FUTURE 1  /* Object is a future — msDecref routes to msFutureDeferredRelease */
#define MS_TYPE_FLAG_ARITY_ADAPTER 2  /* Closure env whose first field is the closure it forwards to */
#define MS_TYPE_FLAG_HCR 4
#define MS_TYPE_FLAG_ARRAY_CELL 8  /* Array cell: the payload starts with int64_t len, and len 0 means no outgoing refs */
#define MS_TYPE_FLAG_ATOMIC 16  /* The cell's own rc is atomic: Arc and Locked boxes */
#define MS_TYPE_FLAG_FINALIZER 32  /* finalizeFn and releaseFn are set */
#define MS_TYPE_FLAG_OWNED_CYCLE 64  /* Under the collector only because this build checks owned cycles: a dead set holding one stops */
#define MS_TYPE_FLAG_CLASS 128  /* Instance of a declared class: a method value's environment is its receiver */

#endif /* MS_TYPEINFO_H */

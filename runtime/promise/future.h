/*
 * MetaScript Future Runtime — Monomorphic Future<T>
 *
 * Base struct (msFutureBase) holds shared fields: finished, error, callbacks.
 * Per-type structs extend base with typed value field (C struct inheritance).
 * Event loop, callbacks, dispatch operate on msFutureBase*.
 * Only complete() and read() are typed — zero boxing overhead.
 */
#ifndef MS_FUTURE_H
#define MS_FUTURE_H

#include <stdbool.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdlib.h>
#include <assert.h>

/* ARC runtime — futures participate in DRC refcounting.
 * arc.h is always included before future.h (via native.h include order).
 * Generated code emits msIncref/msDecref on future variables,
 * so futures must be allocated via msAlloc (with refcount header). */
#include "runtime/drc.h"

/* ===== Thread-Local Storage (Standard reference threadvar pattern) ===== */

#ifndef MS_THREAD_LOCAL
#if defined(MSOS_BARE)
  #define MS_THREAD_LOCAL
#elif defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L && !defined(__STDC_NO_THREADS__)
  #define MS_THREAD_LOCAL _Thread_local
#elif defined(__GNUC__) || defined(__clang__)
  #define MS_THREAD_LOCAL __thread
#elif defined(_MSC_VER)
  #define MS_THREAD_LOCAL __declspec(thread)
#else
  #define MS_THREAD_LOCAL /* fallback: single-threaded */
#endif
#endif

/* Forward decl — msClosure defined in system.h, but we need it here.
 * Re-declare the struct layout to avoid circular include. */
#ifndef MS_CLOSURE_DEFINED
#define MS_CLOSURE_DEFINED
typedef void (*msClosureFn)(void*, ...);
typedef struct {
	msClosureFn fn;
	void* env;
} msClosure;
#endif

/* ===== callSoon routing (Standard reference threadvar pattern) ===== */

typedef void (*msCallSoonFn)(msClosure cb);
MS_TLS_EXTERN(msCallSoonFn, msCallSoonProc); /* set by dispatcher init */

/* Callback-list spinlock — the ONE cross-thread spot in the future machinery.
 * The reference event loop is single-threaded (add and fire on one thread, no
 * lock needed); our actor runtime dispatches async methods on stolen pool
 * workers while the dispatcher thread fires completions, so list mutations
 * must be ordered. Tiny critical sections: pointer swaps only, callbacks
 * always run outside the lock. */
extern _Atomic(int) gMsFutCbLock; /* defined in core/system.c */
static inline void msFutCbLock(void) {
	while (atomic_exchange_explicit(&gMsFutCbLock, 1, memory_order_acquire))
		while (atomic_load_explicit(&gMsFutCbLock, memory_order_relaxed)) {}
}
static inline void msFutCbUnlock(void) {
	atomic_store_explicit(&gMsFutCbLock, 0, memory_order_release);
}

static inline void msCallSoon(msClosure cb) {
	if (msCallSoonProc == NULL) {
		/* No dispatcher — call immediately (Standard reference fallback) */
		((void(*)(void*))cb.fn)(cb.env);
	} else {
		msCallSoonProc(cb);
	}
}

/* ===== Actor jobs (runtime/actor/actor.h, ULTRALOCK A4) ===== */

#if !defined(MSOS_BARE) && !defined(MSOS_WASM) && !defined(MSOS_EMCC)
#define MS_ACTOR_JOBS 1
typedef struct msActor msActor;
MS_TLS_EXTERN(msActor*, msCurrentActor);
#define MS_ACTOR_JOB_PATH __attribute__((cold, noinline))
MS_ACTOR_JOB_PATH msClosure msActorStamp(msClosure cb, void (*drop)(void*), void* chain, void* source);
MS_ACTOR_JOB_PATH msClosure msActorStampCollector(msClosure cb, void (*drop)(void*), void* source);
MS_ACTOR_JOB_PATH void* msActorStampTimer(msClosure cb, int64_t id, bool periodic);
MS_ACTOR_JOB_PATH void* msActorStampEnvRelease(void* env);
MS_ACTOR_JOB_PATH void msActorJobEnvIdle(void* job);
MS_ACTOR_JOB_PATH void msActorJobFire(void* job);
MS_ACTOR_JOB_PATH void* msActorStampCompletion(void* fut);
MS_ACTOR_JOB_PATH void msActorCompletionPost(void* fut);
MS_ACTOR_JOB_PATH void msActorCompletionTimer(void* fut, int64_t id);
MS_ACTOR_JOB_PATH void msActorCompletionRelease(void* fut);
MS_ACTOR_JOB_PATH void msActorJobTick(void* job);
MS_ACTOR_JOB_PATH void msActorJobCancelMark(void* job);
MS_ACTOR_JOB_PATH void msActorJobAbandon(void* job);
MS_ACTOR_JOB_PATH void msActorClearTimerJob(int64_t id);
MS_ACTOR_JOB_PATH void msActorLendNote(void* fut);
typedef struct msActorScope { uint64_t methodCall; uint64_t startOrder; } msActorScope;
MS_ACTOR_JOB_PATH msActorScope msActorScopeNew(void);
MS_ACTOR_JOB_PATH msActorScope msActorScopeSwap(msActorScope next);
MS_ACTOR_JOB_PATH void msActorLendStepped(void* chain);
MS_ACTOR_JOB_PATH void msActorVisitPark(msActor* a);
MS_ACTOR_JOB_PATH void msActorVisitResume(msActor* a);
MS_ACTOR_JOB_PATH bool msActorVisitRunJobs(msActor* a, const void* awaited);

/* Set by the first thread to enter an actor; a thread whose msCurrentActor is set has
 * set it itself, so a relaxed read is enough and a program without actors reads no TLS. */
extern _Atomic(bool) msActorEntered;
MS_ACTOR_JOB_PATH msActor* msActorCurrentNoHoist(void);

/* Where an actor made outside any actor is placed: the scheduler of the code that asked for the
 * work (its parent), whichever thread runs it. A spawn job carries it from its submitter (actor.c). */
enum { MS_PLACE_NONE = -1, MS_PLACE_FOREIGN = -2 };
int32_t msPlaceCapture(void);
int32_t msPlaceEnter(int32_t origin);
void msPlaceLeave(int32_t prev);
int32_t msPlaceOrigin(void);

static inline bool msActorMaybeCurrent(void) {
	return __builtin_expect(atomic_load_explicit(&msActorEntered, memory_order_relaxed), 0);
}

static inline msActor* msActorCurrentForJobs(void) {
	return msActorMaybeCurrent() ? msActorCurrentNoHoist() : NULL;
}

static inline msClosure msActorStampIf(msClosure cb, void (*drop)(void*), void* source) {
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) return msActorStamp(cb, drop, NULL, source);
	return cb;
}

static inline msClosure msActorStampCollectorIf(msClosure cb, void (*drop)(void*), void* source) {
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) return msActorStampCollector(cb, drop, source);
	return cb;
}

/* Work a visit runs that is not the actor's (a nested loop turn, an inline task) runs
 * under the thread's identity and cycle roots (ULTRALOCK M1, A4). */
static inline msActor* msActorStepOut(void) {
	msActor* a = msActorCurrentForJobs();
	if (__builtin_expect(a != NULL, 0)) msActorVisitPark(a);
	return a;
}

static inline void msActorStepBack(msActor* a) {
	if (__builtin_expect(a != NULL, 0)) msActorVisitResume(a);
}

static inline bool msActorWaitRunsJobs(const void* awaited) {
	msActor* a = msActorCurrentForJobs();
	return __builtin_expect(a != NULL, 0) && msActorVisitRunJobs(a, awaited);
}

/* The future that ends a lend the running actor makes: the reply of a CALL that borrows, or
 * a borrowing task it awaits where it is written (ULTRALOCK A4, V6). */
static inline void* msActorLendFuture(void* fut) {
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) msActorLendNote(fut);
	return fut;
}
#else
#define MS_ACTOR_JOBS 0
static inline bool msActorMaybeCurrent(void) { return false; }
static inline bool msActorWaitRunsJobs(const void* awaited) { (void)awaited; return false; }
static inline void* msActorLendFuture(void* fut) {
	return fut;
}
static inline msClosure msActorStampIf(msClosure cb, void (*drop)(void*), void* source) {
	(void)drop; (void)source;
	return cb;
}
static inline msClosure msActorStampCollectorIf(msClosure cb, void (*drop)(void*), void* source) {
	(void)drop; (void)source;
	return cb;
}
#endif

/* ===== Callback list (Standard reference CallbackList pattern — singly-linked) ===== */

/* What a pending callback's env holds, as a closure's env does: drop releases it when the
 * future is destroyed or cancelled before the callback runs, trace visits its counted edges
 * for the cycle collector. A callback without ops holds nothing counted (an actor, a stack
 * slot) or is an actor job, which releases its env itself. */
typedef struct msFutureCbOps {
	void (*drop)(void* env);
	void (*trace)(void** envSlot, void* visit);
} msFutureCbOps;

typedef struct msFutureCb {
	void (*fn)(void*);
	void* env;
	const msFutureCbOps* ops;
	struct msFutureCb* next;
} msFutureCb;

#if MS_ACTOR_JOBS
MS_ACTOR_JOB_PATH static inline void msActorJobsForgetList(msFutureCb* cb) {
	for (; cb != NULL; cb = cb->next) {
		if (cb->fn == (void (*)(void*))msActorJobFire) msActorJobAbandon(cb->env);
	}
}

static inline void msActorJobsForget(msFutureCb* cb) {
	if (msActorMaybeCurrent() && cb != NULL) msActorJobsForgetList(cb);
}
#else
static inline void msActorJobsForget(msFutureCb* cb) { (void)cb; }
#endif

/* The futures a combinator's or an async function's result waits on, so a blocked
 * waiter can run the queued tasks behind them. Owned by the result future. */
typedef struct msFutureEdge {
	int32_t count;
	void* to[];  /* NULL once that input settled or the function resumed */
} msFutureEdge;

/* ===== Future Base (shared fields — used by event loop, callbacks, dispatch) ===== */

typedef struct msFutureBase {
	_Alignas(int64_t) _Atomic(bool) finished; /* atomic: cross-thread visibility for worker await */
	bool failed;          /* set by msFutureFail (even when error payload is NULL) */
	bool cancelled;       /* set by msFutureCancel */
	bool crossThreadPublished; /* Amendment H: set on owner thread at submit incref
	                            * (msSpawn/msSpawnInto/msAwaitGroupSetDoneFut). When
	                            * false, msFutureDeferredRelease inline-decrefs — no
	                            * race because no drain decref can exist for a future
	                            * that never crossed threads. When true, defer to TLS
	                            * to serialize with the dispatcher drain. */
	bool spawned;         /* completed by a spawned task: a waiter on it waits on that task */
	bool actorOwned;      /* made in an actor's visit: completionQueue holds the actor job that settles it (ULTRALOCK M1) */
	bool actorReply;      /* an actor CALL's reply: every count op runs on the sender, so it owns its value (I15/I16) */
	void* completionQueue;
	void* error;          /* error payload (may be NULL even when failed) */
	void (*valueDestructor)(void*); /* optional: frees value on destroy (combinators) */
	/* Drops whatever the slot still holds when the future is destroyed. Set by the
	 * async writer, whose readers copy the value out, and by spawn, whose future
	 * completes across threads: there every reader takes the value, so the drop
	 * meets only a result nobody read. */
	void (*valueDrop)(void* fut);
	void (*valueTrace)(void* fut, void* visit); /* set beside valueDrop when the value can close a cycle */
	msFutureCb* callbacks;
	msFutureCb* cbTail;   /* tail pointer for O(1) append */
	/* Set when a reader consumes the failure (msFutureRaiseFrom) or a callback
	 * is attached to the already-failed future. A future that fires FAILED
	 * with no callback AND errorObserved==false is an unhandled rejection.
	 * Atomic because poll-style readers (waitFor) may run on worker threads
	 * while the dispatcher fires callbacks on the main thread. */
	_Atomic(bool) errorObserved;
	_Atomic(msFutureEdge*) edge;
	struct msFutureLent* lent;
} msFutureBase;

/* Verify: finished is the first field. awaitGroup.c uses msFutureBaseMinimal
 * (a 1-field struct) to set finished without including all of future.h. */
_Static_assert(offsetof(msFutureBase, finished) == 0, "msFutureBase.finished must be at offset 0");
_Static_assert(sizeof(msFutureBase) % _Alignof(int64_t) == 0,
	"msFutureBase must end on an int64 boundary on every target: msFutureValueAt reads msFuture.value "
	"at sizeof(msFutureBase), where a typed future also keeps an int64-aligned value (msString, double)");

/* Primitive boxing stores value bits IN the void* pointer. Reading those bits
 * as typed inline fields (msFuture_double.value, msFuture_int32.value) is only
 * correct on little-endian where the lower bytes of the 8-byte void* contain
 * the value; runtime/types.h refuses a big-endian target. */

/* ===== Monomorphic Future Structs =====
 * Each Future<T> gets a typed struct with base as FIRST field.
 * C guarantees: pointer to struct == pointer to first member.
 * So msFuture_double* can safely cast to msFutureBase*.
 *
 * Codegen emits MS_FUTURE_STRUCT for each instantiated Promise<T>. */

#define MS_FUTURE_STRUCT(name, valtype) \
	typedef struct name { msFutureBase base; valtype value; } name

/* Amendment H: type info tag for futures so msDecref can detect them and
 * route to msFutureDeferredRelease (deferred decref to dispatcher).
 * A future can close a cycle through its value, its error and its callbacks' envs
 * (NIM-REF AN-20), so it is cyclic: msFutureDrcDestroy remembers it on a decref that is
 * not the last, and the collector traces it and destroys it through destroyFn. */
void msFutureDecref(void* fut);
static inline void msFutureTrace(void* fp, void* visit);
static inline void msFutureRelease(void* fp);

static const msTypeInfo msFutureTypeInfo = {
	.name = "msFuture",
	.isCyclic = true,
	.traceFn = msFutureTrace,
	.destroyFn = msFutureRelease,
	.flags = MS_TYPE_FLAG_FUTURE,
	.custodyFn = msFutureTrace,
	.decrefFn = msFutureDecref,
};

/* Common typed futures (always available) */
MS_FUTURE_STRUCT(msFuture_double, double);
MS_FUTURE_STRUCT(msFuture_int32, int32_t);
MS_FUTURE_STRUCT(msFuture_int64, int64_t);
MS_FUTURE_STRUCT(msFuture_bool, bool);

/* Future<void> = just the base (no value field) */
typedef msFutureBase msFuture_void;

/* Future<ptr> — fallback for reference/pointer types (void* value) */
MS_FUTURE_STRUCT(msFuture_ptr, void*);

/* Backward compat: msFuture = msFuture_ptr (used by combinators, dispatch) */
typedef msFuture_ptr msFuture;

/* Note: value field offset varies across future types on 32-bit platforms.
 * msFuture_ptr.value (void*, 4 bytes) sits at offset 20 on WASM32, but
 * msFuture_double.value (double, 8 bytes) sits at offset 24 due to 8-byte
 * alignment. msWaitForStruct and msSpawnInto use the correct typed struct
 * cast / offsetof to handle this — they do NOT cast through msFuture_ptr. */

/* ===== Base Operations (work on any future via msFutureBase*) ===== */

/* ===== CRITICAL: Future Allocation Sizing Contract =====
 *
 * After Session 4 (isBoxed removal), there is NO runtime safety net for
 * undersized future allocations. Every allocation site MUST match the
 * value type that will be written via msFutureCompleteT:
 *
 *   Value type          Allocator to use
 *   ──────────────────  ─────────────────────────────────────
 *   void                msFutureCreate()     [no value field]
 *   double/int32/bool   msFutureCreate()     [fits in void* slot]
 *   void* / Ref<T>      msFutureCreate()     [pointer = 8 bytes]
 *   msString (16 bytes) msFutureCreateInline [codegen-intercepted, sizeof(msFuture_msString)]
 *   struct / tuple       msFutureCreateInline [codegen-intercepted, sizeof(msFuture_<T>)]
 *
 * If you call msFutureCreate() and then write a value larger than
 * sizeof(void*) via msFutureCompleteT, you WILL overflow the heap
 * silently — no assert, no crash, just memory corruption.
 *
 * The transform pipeline enforces this automatically:
 *   - asyncBridge.ms:makeRetFutAlloc    selects allocator by return type
 *   - builtinLower.ms:PromiseSpawn      selects msSpawn vs msSpawnInto
 *   - actorLower.ms:buildCallProxy      selects allocator for reply futures
 *   - combinator.h:MS_DEFINE_FUTURE_*   uses msFutureCreateT(fut_type)
 *
 * When adding a new future allocation site, check isStructLikeType()
 * (exported from builtinLower.ms) to determine which allocator to use.
 */

/* Allocate a typed future by exact size. */
#define msFutureCreateT(type) ((type*)msAllocTyped(sizeof(type), &msFutureTypeInfo))

/* Untyped create — allocates msFuture_ptr (base + void* value = 8 bytes).
 * ONLY safe for: void, double, int32, bool, pointer types.
 * NOT safe for: msString (16 bytes), struct, tuple — use msFutureCreateInline. */
static inline void* msFutureCreate(void) {
	return msFutureCreateT(msFuture_ptr);
}

/* Alias for combinator code clarity */
#define msFutureCreateUntyped msFutureCreate

void msFutureDropError(msFutureBase* f);

/* What a CALL lends, counted by its caller into the reply future (ULTRALOCK V6). A published
 * reply future is destroyed through its own completion queue or its actor's job, so the counts
 * are returned on the caller's side and after the reply. */
typedef struct msFutureLent { struct msFutureLent* next; void* ref; int32_t op; } msFutureLent;
enum { MS_LENT_CYCLIC = 1, MS_LENT_READONLY = 2 };
static inline void msFutureKeepLent(void* fp, void* ref, int32_t op) {
	if (ref == NULL) return;
	msFutureLent* l = (msFutureLent*)msMemAlloc(sizeof(msFutureLent));
	l->ref = ref;
	l->op = op;
	l->next = ((msFutureBase*)fp)->lent;
	((msFutureBase*)fp)->lent = l;
}
void msFutureReturnLent(msFutureBase* f);
static inline void msFutureEndLend(msFutureBase* f) {
	if (__builtin_expect(f->lent != NULL, 0)) msFutureReturnLent(f);
}

/* Callbacks that never ran: each releases what its env holds, as a destroyed closure does. */
static inline void msFutureDropCallbacks(msFutureCb* cb) {
	msActorJobsForget(cb);
	while (cb) {
		msFutureCb* next = cb->next;
		if (cb->ops != NULL && cb->env != NULL) cb->ops->drop(cb->env);
		msMemFree(cb);
		cb = next;
	}
}

/* The future's destroyFn: clean up value (if destructor set), error, callbacks.
 * Works generically on any future type via msFutureBase* cast.
 * valueDestructor is set by combinators (Promise.all) to free the values array. */
static inline void msFutureRelease(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	if (f->valueDestructor != NULL) {
		/* Value is the first field after base — access via msFuture_ptr layout */
		void* val = ((msFuture_ptr*)fp)->value;
		if (val != NULL) f->valueDestructor(val);
	}
	if (f->valueDrop != NULL) f->valueDrop(fp);
	msFutureReturnLent(f);
	msFutureDropError(f);
	msFutureCb* cb = f->callbacks;
	f->callbacks = NULL;
	f->cbTail = NULL;
	msFutureDropCallbacks(cb);
	msMemFree(atomic_load_explicit(&f->edge, memory_order_relaxed));
}

/* A counted edge to a cell that can close a cycle, read from its own header: an error, a
 * callback's env and a value are typed by what they hold, not by the future. */
static inline void msFutureTraceCell(void** slot, void* visit) {
	void* child = *slot;
	if (child == NULL || msIsImmortal(child)) return;
	const msTypeInfo* t = msHeader(child)->type;
	if (t != NULL && t->isCyclic && (t->flags & MS_TYPE_FLAG_ATOMIC) == 0) msOrcTraceRef(slot, visit);
}

/* A future another thread can complete is not traced: the worker writes its value, error
 * and callbacks without the owner, so a trace could read them changing between the gray and
 * the scan phase (ULTRALOCK M2). Its counted edges stay external and keep their targets (M5).
 * crossThreadPublished is set by the owner before the publication and never cleared. */
static inline void msFutureTrace(void* fp, void* visit) {
	msFutureBase* f = (msFutureBase*)fp;
	if (f->crossThreadPublished) return;
	msFutureTraceCell(&f->error, visit);
	if (f->valueTrace != NULL) f->valueTrace(fp, visit);
	for (msFutureCb* cb = f->callbacks; cb != NULL; cb = cb->next) {
		if (cb->ops != NULL && cb->ops->trace != NULL) cb->ops->trace(&cb->env, visit);
	}
}

static inline void msFutureDestroyInner(void* fp) {
	if (fp == NULL) return;
	MS_DESTROY_DISPATCH(msHeader(fp)->type, fp);
	msDestroyAndDispose(fp);
}

/* Non-DRC destroy (direct call) */
static inline void msFutureDestroy(void* f) { msFutureDestroyInner(f); }

/* Orphan-failure tracking (std/core/promise/drain.cms). A future that completes FAILED with no
 * callback attached and is never awaited/rejection-read is an unhandled
 * rejection: reported at process exit with exit code 1 (Node parity). */
void msNoteOrphanFailure(void* fut);
void msClearOrphanFailure(void* fut);
void msNoteOrphanError(void* err);

/* Standard reference future.finished parity */
static inline bool msFutureFinished(void* fp) {
	return atomic_load_explicit(&((msFutureBase*)fp)->finished, memory_order_acquire);
}

/* Global completion notification — wakes worker threads blocking on futures.
 * Implemented in dispatch.c (Change 4: global completion condvar). */
extern void msNotifyFutureComplete(void);

void* msLoopCompletionQueue(void);

void msArmDeferredRelease(void);

static inline void msFuturePublishCrossThread(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	f->crossThreadPublished = true;
	msArmDeferredRelease();
#if MS_ACTOR_JOBS
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) {
		f->actorOwned = true;
		f->completionQueue = msActorStampCompletion(fp);
		return;
	}
#endif
	f->completionQueue = msLoopCompletionQueue();
}

/* Fire all registered callbacks via callSoon (reference parity).
 * Deferred execution prevents reentrancy during msProcessTimers/msFutureComplete. */
static inline void msFutureFireCallbacks(msFutureBase* f) {
	msFutCbLock();
	msFutureCb* cb = f->callbacks;
	f->callbacks = NULL;
	f->cbTail = NULL;
	msFutCbUnlock();
	if (f->failed && cb == NULL && !atomic_load_explicit(&f->errorObserved, memory_order_relaxed)) {
		msNoteOrphanFailure(f);
	}
	while (cb) {
		msCallSoon((msClosure){ .fn = (msClosureFn)cb->fn, .env = cb->env });
		msFutureCb* next = cb->next;
		msMemFree(cb);
		cb = next;
	}
	msNotifyFutureComplete();
}

/* Standard reference fail(fut, err) parity — sets error + fires callbacks.
 * Stores the count the caller hands over and the destroy drops it: an error another
 * owner still holds goes through msFutureFailShared. */
static inline void msFutureFail(void* fp, void* err) {
	msFutureBase* f = (msFutureBase*)fp;
	if (atomic_load_explicit(&f->finished, memory_order_acquire)) return;
	f->error = err;
	f->failed = true;
	atomic_store_explicit(&f->finished, true, memory_order_release);
	msFutureFireCallbacks(f);
}

static inline void msFutureFailShared(void* fp, void* err) {
	if (atomic_load_explicit(&((msFutureBase*)fp)->finished, memory_order_acquire)) return;
	msIncRef(err);
	msFutureFail(fp, err);
}

/* Cancel a pending future — clears callbacks without firing, marks finished+cancelled. */
static inline void msFutureCancel(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	if (atomic_load_explicit(&f->finished, memory_order_acquire)) return;
	msFutCbLock();
	msFutureCb* cb = f->callbacks;
	f->callbacks = NULL;
	f->cbTail = NULL;
	msFutCbUnlock();
	msFutureDropCallbacks(cb);
	f->cancelled = true;
	atomic_store_explicit(&f->finished, true, memory_order_release);
	msNotifyFutureComplete();
}

/* Check if future was failed */
static inline bool msFutureFailed(void* fp) { return ((msFutureBase*)fp)->failed; }

/* Check if future was cancelled */
static inline bool msFutureCancelled(void* fp) { return ((msFutureBase*)fp)->cancelled; }

/* The owner thread makes its dispatcher at the first callback registration, so a callback
 * of a finished future is queued behind the code that registered it (Promise.resolve(1).then(f)
 * runs f after the next statement) instead of running inline. A pool worker has no event loop
 * and keeps running callbacks inline. Defined by each dispatcher variant. */
void msEnsureOwnerDispatcher(void);

/* Add callback — if already finished, defer via callSoon; else append to list.
 * The finished re-check under the list lock closes the add-vs-fire race: either
 * the append lands before a concurrent fire's grab (node is taken by that fire)
 * or after it (we see finished and take the callSoon path). Without it, a node
 * appended between the fire's grab and its NULL-store is stranded forever on
 * the finished future — the lost wakeup behind the spawn-inside-actor hang. */
static inline void msFutureAddCallbackOwned(void* fp, msClosure cb, const msFutureCbOps* ops) {
	msFutureBase* f = (msFutureBase*)fp;
	if (msCallSoonProc == NULL) msEnsureOwnerDispatcher();
	if (atomic_load_explicit(&f->finished, memory_order_acquire)) {
		if (f->failed) {
			atomic_store_explicit(&f->errorObserved, true, memory_order_relaxed);
			msClearOrphanFailure(f);
		}
		msCallSoon(cb);
		return;
	}
	msFutCbLock();
	if (atomic_load_explicit(&f->finished, memory_order_acquire)) {
		msFutCbUnlock();
		if (f->failed) {
			atomic_store_explicit(&f->errorObserved, true, memory_order_relaxed);
			msClearOrphanFailure(f);
		}
		msCallSoon(cb);
		return;
	}
	msFutureCb* node = (msFutureCb*)msMemAlloc(sizeof(msFutureCb));
	node->fn = (void(*)(void*))cb.fn;
	node->env = cb.env;
	node->ops = ops;
	node->next = NULL;
	if (f->cbTail == NULL) {
		f->callbacks = node;
		f->cbTail = node;
	} else {
		f->cbTail->next = node;
		f->cbTail = node;
	}
	msFutCbUnlock();
}

static inline void msFutureAddCallback(void* fp, msClosure cb) {
	msFutureAddCallbackOwned(fp, cb, NULL);
}

/* ===== Typed Complete / Read (monomorphic — no boxing) ===== */

/* Complete a typed future — sets value + fires callbacks.
 * Usage: msFutureCompleteT(myDoubleFut, 3.14);
 * Works for any MS_FUTURE_STRUCT type. For void futures, use msFutureCompleteVoid.
 *
 * Variadic in the value position so callers can pass C99 compound literals
 * — `(MyStruct){ .a = 1, .b = 2 }` — without the inner commas being treated
 * as additional macro arguments by the preprocessor. The whole tail after the
 * future pointer is consumed as a single value expression. */
#define msFutureCompleteT(f, ...) do { \
	if (atomic_load_explicit(&((msFutureBase*)(f))->finished, memory_order_acquire)) break; \
	(f)->value = (__VA_ARGS__); \
	atomic_store_explicit(&((msFutureBase*)(f))->finished, true, memory_order_release); \
	msFutureFireCallbacks((msFutureBase*)(f)); \
} while(0)

/* Complete a void future (no value) */
static inline void msFutureCompleteVoid(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	if (atomic_load_explicit(&f->finished, memory_order_acquire)) return;
	atomic_store_explicit(&f->finished, true, memory_order_release);
	msFutureFireCallbacks(f);
}

/* Complete with void* value (combinators, legacy paths) */
static inline void msFutureComplete(void* fp, void* val) {
	msFuture* f = (msFuture*)fp;
	if (atomic_load_explicit(&f->base.finished, memory_order_acquire)) return;
	f->value = val;
	atomic_store_explicit(&f->base.finished, true, memory_order_release);
	msFutureFireCallbacks(&f->base);
}

/* ===== Error Re-raising (Standard reference read parity) ===== */

MS_TLS_EXTERN(bool, msErr);
MS_TLS_EXTERN(void*, msErrPayload);

/* Failed/cancelled future read surfaces the caught exception object on
 * msCurrException so an enclosing catch binds it (await re-raise). A NULL error
 * payload (cancel / noproc) synthesizes a real Error so the catch-var deref is
 * always safe. The catch gets a count of its own; a future completed across
 * threads keeps Amendment O's take read. Defined in system.c (needs the
 * exception object types). */
void msFutureRaiseFrom(msFutureBase* f);

/* Check error status on a future base (used before typed read) */
static inline bool msFutureCheckErr(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	assert(atomic_load_explicit(&f->finished, memory_order_acquire) && "Future not yet finished");
	if (f->cancelled || f->failed) { msFutureRaiseFrom(f); return true; }
	return false;
}

/* Read typed value. Usage: double v = msFutureReadT(myDoubleFut, 0.0);
 * Sets msErr if failed/cancelled and returns zeroval. */
#define msFutureReadT(f, zeroval) \
	(msFutureCheckErr(f) ? (zeroval) : (f)->value)

/* ===== Value Boxing — Inline (zero-copy, zero-malloc) =====
 * Store small values directly in the void* bits instead of heap-allocating.
 * Safe on 64-bit: sizeof(void*) = 8 >= sizeof(double) = sizeof(int64_t).
 * Double uses memcpy to avoid strict aliasing violation.
 * String boxing (msBoxString in native.h) still heap-allocates (16 bytes > pointer). */

#include <string.h> /* memcpy */

static inline void* msBoxDouble(double v) { void* p = NULL; memcpy(&p, &v, sizeof(double)); return p; }
static inline double msUnboxDouble(void* p) { double v; memcpy(&v, &p, sizeof(double)); return v; }
static inline void* msBoxInt32(int32_t v) { return (void*)(intptr_t)v; }
static inline int32_t msUnboxInt32(void* p) { return (int32_t)(intptr_t)p; }
static inline void* msBoxInt64(int64_t v) { return (void*)(intptr_t)v; }
static inline int64_t msUnboxInt64(void* p) { return (int64_t)(intptr_t)p; }
static inline void* msBoxBool(bool v) { return (void*)(intptr_t)v; }
static inline bool msUnboxBool(void* p) { return (bool)(intptr_t)p; }

/* ===== Per-Type Read Functions =====
 * All futures now store values inline (typed field). No boxing/unboxing.
 * Primitive spawns: msBoxDouble stores double bits IN the void*, which are
 * bit-compatible with the typed field on little-endian (arm64/x86_64).
 * String/struct spawns: msSpawnInto memcpys from heap box into inline slot. */

static inline double msFutureReadDouble(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	assert(atomic_load_explicit(&f->finished, memory_order_acquire) && "Future not yet finished");
	if (f->cancelled || f->failed) { msFutureRaiseFrom(f); return 0.0; }
	return ((msFuture_double*)fp)->value;
}

static inline int32_t msFutureReadInt32(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	assert(atomic_load_explicit(&f->finished, memory_order_acquire) && "Future not yet finished");
	if (f->cancelled || f->failed) { msFutureRaiseFrom(f); return 0; }
	return ((msFuture_int32*)fp)->value;
}

static inline int64_t msFutureReadInt64(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	assert(atomic_load_explicit(&f->finished, memory_order_acquire) && "Future not yet finished");
	if (f->cancelled || f->failed) { msFutureRaiseFrom(f); return 0; }
	return ((msFuture_int64*)fp)->value;
}

static inline bool msFutureReadBool(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	assert(atomic_load_explicit(&f->finished, memory_order_acquire) && "Future not yet finished");
	if (f->cancelled || f->failed) { msFutureRaiseFrom(f); return false; }
	return ((msFuture_bool*)fp)->value;
}

/* msString needs forward declaration from string header — defined after msBoxString in native.h.
 * For now, use msFutureRead (void*) + cast for string reads. */

/* Legacy untyped read (for combinators, backward compat) */
static inline void* msFutureRead(void* fp) {
	msFuture* f = (msFuture*)fp;
	assert(atomic_load_explicit(&f->base.finished, memory_order_acquire) && "Future not yet finished");
	if (f->base.cancelled || f->base.failed) { msFutureRaiseFrom(&f->base); return NULL; }
	void* v = f->value;
	f->value = NULL;
	return v;
}

/* Owning futures (valueDrop set). The drop routine takes the slot without the
 * finished/failed checks: an unfinished or failed future holds an empty slot. */
static inline bool msFutureOwnsValue(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	return f->valueDrop != NULL && !f->failed && (!f->crossThreadPublished || f->actorReply);
}
static inline void msFutureSetValueDrop(void* fp, msClosure drop) {
	((msFutureBase*)fp)->valueDrop = (void (*)(void*))drop.fn;
}
/* The value an owning future holds, traced as Future[T].value is (NIM-REF AN-20): a reference,
 * or a closure in its box. Set after its drop, so a future that does not own its value (one a
 * pool worker completes) leaves it untraced. */
static inline void msFutureTraceRefValue(void* fp, void* visit) {
	msFutureTraceCell(&((msFuture*)fp)->value, visit);
}
static inline void msFutureTraceClosureValue(void* fp, void* visit) {
	msClosure* box = (msClosure*)((msFuture*)fp)->value;
	if (box != NULL) msFutureTraceCell(&box->env, visit);
}
static inline void msFutureValueTracedAsRef(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	if (f->valueDrop != NULL) f->valueTrace = msFutureTraceRefValue;
}
static inline void msFutureValueTracedAsClosure(void* fp) {
	msFutureBase* f = (msFutureBase*)fp;
	if (f->valueDrop != NULL) f->valueTrace = msFutureTraceClosureValue;
}
static inline void* msFutureDropUnread(void* fp, msClosure drop) {
	((msFutureBase*)fp)->valueDrop = (void (*)(void*))drop.fn;
	return fp;
}
static inline void* msFutureTakeRaw(void* fp) {
	msFuture* f = (msFuture*)fp;
	void* v = f->value;
	f->value = NULL;
	return v;
}
/* Where an owning future's reader copies from: the slot itself (string, reference)
 * or the heap box the slot points at (boxed values). Neither moves the value. */
static inline void* msFutureValueAt(void* fp) {
	msFuture* f = (msFuture*)fp;
	assert(atomic_load_explicit(&f->base.finished, memory_order_acquire) && "Future not yet finished");
	if (f->base.cancelled || f->base.failed) { msFutureRaiseFrom(&f->base); return NULL; }
	return &f->value;
}
static inline void* msFutureBoxAt(void* fp) {
	msFuture* f = (msFuture*)fp;
	assert(atomic_load_explicit(&f->base.finished, memory_order_acquire) && "Future not yet finished");
	if (f->base.cancelled || f->base.failed) { msFutureRaiseFrom(&f->base); return NULL; }
	return f->value;
}

/* ===== DRC lifecycle ===== */

/* DRC scope cleanup: decref and destroy only if last reference.
 * Futures may escape via return values (msIncRef'd), so unconditional
 * destroy is wrong — must respect refcount. */
/* A future is a cycle root only while every future has one owning executor (ULTRALOCK M1).
 * A future an actor makes is released by runtime plumbing that runs outside the actor's visit
 * (msActorResumeFromFut), so once a program has entered an actor no future becomes a root;
 * each stays reachable from cells that do, and the collector still traces it. */
static inline void msFutureRememberCycle(void* fp) {
	if (!((msFutureBase*)fp)->crossThreadPublished && !msActorMaybeCurrent()) msRememberCycle(false, fp, msHeader(fp)->type);
}
#define msFutureDrcDestroy(f) do { \
	void* msFutureDrcP_ = (void*)(f); \
	if (msFutureDrcP_ != NULL) { \
		if (msDecRefIsLast(msFutureDrcP_)) msFutureDestroyInner(msFutureDrcP_); \
		else msFutureRememberCycle(msFutureDrcP_); \
	} \
} while(0)
#define msFutureDrcWasMoved(f) do { (f) = NULL; } while(0)

/* (Boxing functions moved above per-type read functions for forward declaration order) */

/* ===== Async Stepper Callback (createCb pattern) ===== */
/* The stepper returns the next msFutureBase* to wait on, or NULL when done.
 * msAsyncCb drives the stepper: calls it, checks the result, re-registers on yielded future.
 * This eliminates the self-referencing closure problem. */

typedef struct {
	msClosure stepper;
	void* retFut;
#if MS_ACTOR_JOBS
	msActorScope scope;
#endif
} msAsyncCbEnv;

/* Wait edges (pool.c): an input of a Promise.all / allSettled result, and the
 * future an async function's body is suspended on. */
void msFutureEdgeAll(void* result, void* const* inputs, int32_t count);
void msFutureEdgeSettle(void* result, int32_t index);
void msFutureEdgeAwait(void* retFut, void* awaited);
bool msFutureWaitsOn(const void* awaited, const void* target);

void msAsyncCb(void* raw);
void msAsyncStart(void* retFut, msClosure stepper);

/* ===== String boxing (kept for spawn pipe boundary) ===== */
/* msBoxString/msUnboxString defined in native.h (needs msString type) */

#endif /* MS_FUTURE_H */

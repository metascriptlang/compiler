/*
 * MetaScript Thread Runtime — spawn() support
 *
 * Runs a closure on a worker pool thread. The worker publishes the closure's
 * result through one of two completion targets, chosen per-task:
 *
 *   1. Future path (msSpawn → msFuture_ptr):
 *      Default single-handle await. The boxed void* return value crosses the
 *      MPSC completion queue onto the dispatcher thread, where
 *      callbacks fire under the event loop. Caller's await code reads the
 *      void* and casts/unboxes as needed.
 *
 *   2. Group path (msSpawnTaskSubmit → msAwaitGroup):
 *      Structured fan-out (PARALOCK.md §6.3). The worker writes its slot in
 *      the caller-provided AwaitGroup and decrements the group's atomic
 *      counter directly — no completion pipe, no dispatcher round-trip, no
 *      per-task future allocation. The submitting thread blocks in
 *      msAwaitGroupBlocking until all slots report.
 *
 * Both paths share msPoolSubmit and the Malebolgia-style fixed worker pool
 * (N = CPU cores). The dispatch branch lives in msSpawnWorkerRun below.
 *
 * Both paths are exercised end-to-end by the transform pipeline:
 *   - awaitLower.ms: fused await(spawn(fn)) single-slot groups
 *   - spawnGroupLower.ms: await [spawn(f), spawn(g), ...] N-slot groups
 */
#ifndef MS_THREAD_H
#define MS_THREAD_H

#include "future.h"
#include "awaitGroup.h"
#include <stdlib.h>

/* Spawn context. Workers execute fn(env) then publish the result.
 *
 * Two completion targets are supported, selected by which field is non-NULL:
 *   - fut != NULL, group == NULL (default):
 *       future path — result goes through MPSC completion queue, serialized
 *       onto the dispatcher thread so callbacks fire under the event loop.
 *   - group != NULL (fut may be NULL):
 *       group path — worker calls msAwaitGroupCompleteSlot / FailSlot
 *       directly from the worker thread. No dispatcher round-trip.
 *       Used by structured fan-out (PARALOCK Phase 2).
 *
 * Existing callers that designated-initialize with only {fn, env, fut} still
 * work: C guarantees group/slot are zero-initialized, so the worker takes
 * the future branch. */
typedef struct msSpawnCtx {
	void* fn;             /* closure function pointer */
	void* env;            /* closure environment (NULL for non-capturing) */
	void* fut;            /* msFuture_ptr* to complete (future path) */
	msAwaitGroup* group;  /* optional: group to complete (group path) */
	int32_t slot;         /* group slot index (only meaningful when group != NULL) */
	_Atomic(bool)* cancelFlag;  /* Phase 3: pointer to group's cancelled flag (NULL if no group) */
	void* slotGroup;            /* msAwaitSlot* — stack-allocated fast path (Malebolgia parity) */
	uint32_t inlineCopySize;    /* >0: closure returns boxed struct/string; worker memcpys
	                               N bytes from *result into fut's inline value slot, frees
	                               box. Requires typed-sized fut allocation. */
	uint32_t inlineValueOffset; /* byte offset of the value field within the typed future struct.
	                               On 64-bit, always == sizeof(msFutureBase). On 32-bit WASM,
	                               may differ due to alignment padding (e.g., double needs 8-byte
	                               alignment but msFutureBase is 20 bytes → 4 bytes padding). */
	void* ownerQueue;           /* the submitting loop's completion queue: the env release runs there */
	void* envJob;               /* submitted in an actor visit: the actor job that releases env (M1, A4) */
	bool claimed;               /* queue slot only, under the pool lock: a waiter took it to run */
	const struct msTaskFrame* parent;  /* queue slot only: the running task that joins this one, or NULL */
	int32_t placeSched;         /* where an actor the task creates is placed: the submitter's scheduler (msPlaceCapture), whichever thread runs it */
} msSpawnCtx;


/* Amendment G: worker-side push that does NOT incref — the owner thread already
 * took the queue's completion ref at submit time (msSpawn / msSpawnInto). */
extern void msCompletionQueuePushOwned(void* fut, bool isFail, void* error);
extern void msCompletionQueuePushEnvRelease(void* env, void* ownerQueue);

/* Forward declaration — pool submit defined in pool.c */
void msPoolSubmit(msSpawnCtx* ctx);

/* awaitGroup.cms: a task starts with a fresh clock reading for its deadline checks */
void msSpawnClockFresh(void);

static inline void msSpawnHoldEnv(msSpawnCtx* ctx) {
	if (ctx->env == NULL) return;
	msIncRef(ctx->env);
#if MS_ACTOR_JOBS
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) ctx->envJob = msActorStampEnvRelease(ctx->env);
#endif
}

/* Spawn a closure on a worker pool thread. Returns void* (msFuture_ptr internally).
 * Reference parity: spawn result compatible with any Future[T] pointer.
 * Takes ownership of the closure env by incrementing its refcount. */
static inline void* msSpawnCancellable(msClosure fn, _Atomic(bool)* cancelFlag) {
	msFuture_ptr* fut = msFutureCreateT(msFuture_ptr);
	fut->base.spawned = true;
	msSpawnCtx ctx = { .fn = (void*)fn.fn, .env = fn.env, .fut = fut, .cancelFlag = cancelFlag, .ownerQueue = msLoopCompletionQueue() };
	msSpawnHoldEnv(&ctx);
#if MS_FUTURE_SUBMIT_REF
	/* Amendment G: queue's completion ref, taken on the owner thread before the
	 * worker can publish `finished` — paired with the dispatcher drain's
	 * msFutureDrcDestroy. Worker completes via msCompletionQueuePushOwned.
	 * Amendment H: mark the future crossThreadPublished so msFutureDeferredRelease
	 * defers its decref to serialize with the drain. */
	msIncRef(fut);
	msFuturePublishCrossThread(fut);
#endif
#ifdef _WIN32
	/* Channel-exists-before-visible, Windows twin of the submit-time
	 * discipline above: ensure the scheduler-0 loop's IOCP exists before the
	 * worker can complete, so its completion post routes to the loop instead of
	 * the I15-violating inline fallback. See msEnsureLoopChannel
	 * (dispatchFull.c). */
	{
		extern void msEnsureLoopChannel(void);
		msEnsureLoopChannel();
	}
#endif
	msPoolSubmit(&ctx);  /* copied into queue slot — ctx can go out of scope */
	return fut;
}


/* Typed-inline spawn: caller pre-allocates a typed future via msFutureCreateInline<T>.
 * Worker runs the closure (still returns boxed void*), then memcpys inlineCopySize
 * bytes from the box into the fut's inline value slot and frees the box.
 * Downstream readers use msWaitForStruct (typed inline read). */
static inline void* msSpawnIntoCancellable(void* fut, msClosure fn, uint32_t copySize, uint32_t valueOffset, _Atomic(bool)* cancelFlag) {
	msSpawnCtx ctx = {
		.fn = (void*)fn.fn, .env = fn.env, .fut = fut, .cancelFlag = cancelFlag, .ownerQueue = msLoopCompletionQueue(),
		.inlineCopySize = copySize, .inlineValueOffset = valueOffset,
	};
	((msFutureBase*)fut)->spawned = true;
	msSpawnHoldEnv(&ctx);
#if MS_FUTURE_SUBMIT_REF
	msIncRef(fut);  /* Amendment G: owner-side queue completion ref (see msSpawn) */
	msFuturePublishCrossThread(fut);  /* Amendment H */
#endif
#ifdef _WIN32
	{
		extern void msEnsureLoopChannel(void);  /* see msSpawn */
		msEnsureLoopChannel();
	}
#endif
	msPoolSubmit(&ctx);
	return fut;
}

static inline void* msSpawn(msClosure fn) {
	return msSpawnCancellable(fn, NULL);
}

static inline void* msSpawnInto(void* fut, msClosure fn, uint32_t copySize, uint32_t valueOffset) {
	return msSpawnIntoCancellable(fut, fn, copySize, valueOffset, NULL);
}

/* Submit a spawn task whose completion targets a group slot instead of a future.
 *
 * Used by PARALOCK structured fan-out (PARALOCK.md §6.3): the caller creates
 * an msAwaitGroup of size N via msAwaitGroupInit, submits N closures via
 * msSpawnTaskSubmit (slots 0..N-1), then calls msAwaitGroupBlocking and
 * finally msAwaitGroupFree. No future is allocated per task — the group's
 * results[] array holds the values, and cross-thread publication is handled
 * by the AwaitGroup's acq_rel counter + mutex protocol (see awaitGroup.c).
 *
 * Argument order matches PARALOCK.md §6.3 lifecycle example: (group, slot, fn).
 *
 * Caller owns the group and must keep it alive until all submitted slots
 * have completed (msAwaitGroupBlocking guarantees this). */
static inline void msSpawnTaskSubmit(msAwaitGroup* group, int32_t slot, msClosure fn) {
	msSpawnCtx ctx = {
		.fn = (void*)fn.fn,
		.env = fn.env,
		.fut = NULL,
		.group = group,
		.slot = slot,
		.cancelFlag = &group->cancelled,
		.ownerQueue = msLoopCompletionQueue(),
	};
	msSpawnHoldEnv(&ctx);
	msPoolSubmit(&ctx);
}

/* Stack-allocated fast path: submit a spawn task targeting an msAwaitSlot.
 * Zero heap allocation — slot lives on caller's stack, waiter blocks via
 * msAwaitSlotWait (spin + help-first). Malebolgia parity. */
static inline void msSpawnSlotSubmit(void* s, int32_t slot, msClosure fn) {
	msSpawnCtx ctx = {
		.fn = (void*)fn.fn,
		.env = fn.env,
		.slotGroup = s,
		.slot = slot,
		.cancelFlag = &((msAwaitSlot*)s)->cancelled,
	};
	/* No msIncRef — fused path guarantees env alive through msAwaitSlotWait.
	 * Worker skips msDecref for slotGroup path (see msSpawnWorkerRun). */
	msPoolSubmit(&ctx);
}

void msAwaitSlotSettle(void* sp);
void* msSpawnHeldCreate(void);
void msSpawnHeldKeep(void* hp, void* fut);
void* msSpawnHeldSubmit(void* hp, msClosure fn);
void* msSpawnIntoHeldSubmit(void* fut, msClosure fn, void* hp, uint32_t copySize, uint32_t valueOffset);
void msSpawnHeldSettle(void* hp);

#endif /* MS_THREAD_H */

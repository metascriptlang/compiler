/*
 * C primitives under the single-threaded dispatcher written in MetaScript
 * (std/core/promise/dispatchWasm.cms): the atomics, macros and raw function pointers
 * a .cms body cannot name itself.
 */
#ifndef MS_DISPATCH_MS_H
#define MS_DISPATCH_MS_H

#include "runtime/promise/dispatch.h"

static inline bool msDispatchFinished(void* f) {
	return atomic_load_explicit(&((msFutureBase*)f)->finished, memory_order_acquire);
}

static inline void msDispatchFinish(void* f) {
	atomic_store_explicit(&((msFutureBase*)f)->finished, true, memory_order_release);
}

static inline void* msDispatchValue(void* f) { return ((msFuture_ptr*)f)->value; }

static inline void msDispatchFire(void* f) { msFutureFireCallbacks((msFutureBase*)f); }

static inline void msDispatchRun(msClosure cb) { ((void (*)(void*))cb.fn)(cb.env); }

static inline void msDispatchRunTimer(msClosure cb) {
	if (cb.env != NULL) ((void (*)(void*))cb.fn)(cb.env);
	else ((void (*)(void))cb.fn)();
}

static inline void msDispatchDecref(void* p) { msDecrefAny(p); }

static inline void msDispatchDrcDestroy(void* f) { msFutureDrcDestroy(f); }

void msDispatchCallSoon(msClosure cb);

#if MS_ACTOR_JOBS
static inline msClosure msTimerStampActorClosure(msClosure cb, int64_t id, bool periodic) {
	return (msClosure){ .fn = (msClosureFn)msActorJobFire, .env = msActorStampTimer(cb, id, periodic) };
}
#endif

static inline void msDispatchInstallCallSoon(void) { msCallSoonProc = msDispatchCallSoon; }

static inline bool msDispatchCallSoonIdle(void) { return msCallSoonProc == NULL; }

#if !defined(MSOS_EMCC) && !defined(MSOS_WASM) && !defined(MSOS_BARE)
#include "runtime/allocator.h"

static inline void msDispatcherInstallCallSoon(void) { msCallSoonProc = msDispatcherCallSoon; }

static inline void msLoopReturnUnused(void) {
#if MS_HEAP_THREADS
	msHeapReturnUnused();
#endif
}

static inline int msLoopIdleWaitMs(int waitMs) {
#if MS_HEAP_THREADS
	return msHeapIdleWaitMs(waitMs);
#else
	return waitMs;
#endif
}

void msDispatcherCloseIo(msDispatcher* d);
extern MS_THREAD_LOCAL msDispatcher* msLoopDispatcher;  /* std/core/promise/loop.cms */
extern MS_THREAD_LOCAL bool msLoopOwnWoken;  /* std/core/promise/loop.cms */
extern MS_THREAD_LOCAL void* msLoopWorkerChannel;  /* std/core/promise/loopChannel.cms */
extern MS_THREAD_LOCAL int32_t msWorkerTakenWork;  /* std/core/promise/dispatch.cms */
#ifndef _WIN32
#include <pthread.h>

void msLoopChannelInit(void);  /* std/core/promise/loopChannel.cms */

static inline void msLoopOnce(void) {
	static pthread_once_t once = PTHREAD_ONCE_INIT;
	pthread_once(&once, msLoopChannelInit);
}
#endif
#ifdef _WIN32
bool msIocpTurn(msDispatcher* d, bool didWork, int adj);
#endif
#endif

static inline void* msDispatchStep(msClosure stepper) {
	return stepper.env != NULL
		? ((void* (*)(void*))stepper.fn)(stepper.env)
		: ((void* (*)(void))stepper.fn)();
}

void msAsyncCb(void* raw);

#if MS_ACTOR_JOBS
void msAsyncCbEnvDrop(void* raw);
void msAsyncCbEnvTrace(void** slot, void* visit);

static inline void msAsyncWatch(msAsyncCbEnv* e, void* next, bool inActor) {
	static const msFutureCbOps ops = { .drop = msAsyncCbEnvDrop, .trace = msAsyncCbEnvTrace };
	msClosure resume = { .fn = (msClosureFn)msAsyncCb, .env = e };
	const msFutureCbOps* held = &ops;
	if (__builtin_expect(inActor, 0)) {
		resume = msActorStamp(resume, msAsyncCbEnvDrop, e, NULL);
		held = NULL;
	}
	msFutureAddCallbackOwned(next, resume, held);
}
#endif

static inline void msDispatchWatchStep(void* next, void* raw) {
	msFutureAddCallback((msFutureBase*)next, (msClosure){ .fn = (msClosureFn)msAsyncCb, .env = raw });
}

#ifdef MSOS_EMCC
#ifdef MSOS_HOST_PUMPED
__attribute__((import_module("env"), import_name("msb_wake"))) void msb_wake(int32_t delayMs);
static inline bool msHostPumped(void) { return true; }
static inline void msHostWake(int32_t delayMs) { msb_wake(delayMs); }
#else
static inline bool msHostPumped(void) { return false; }
static inline void msHostWake(int32_t delayMs) { (void)delayMs; }
#endif
void msEmccIdle(int32_t ms);
_Noreturn void msHostWaitRefused(const char* what);
#endif

#endif /* MS_DISPATCH_MS_H */

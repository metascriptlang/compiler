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

static inline void msDispatchInstallCallSoon(void) { msCallSoonProc = msDispatchCallSoon; }

static inline bool msDispatchCallSoonIdle(void) { return msCallSoonProc == NULL; }

static inline void* msDispatchStep(msClosure stepper) {
	return stepper.env != NULL
		? ((void* (*)(void*))stepper.fn)(stepper.env)
		: ((void* (*)(void))stepper.fn)();
}

void msAsyncCb(void* raw);

static inline void msDispatchWatchStep(void* next, void* raw) {
	msFutureAddCallback((msFutureBase*)next, (msClosure){ .fn = (msClosureFn)msAsyncCb, .env = raw });
}

#endif /* MS_DISPATCH_MS_H */

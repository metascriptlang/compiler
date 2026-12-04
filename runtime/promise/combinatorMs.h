/*
 * C primitives under the combinators written in MetaScript (std/core/promise/combinator.cms):
 * the field reads, macros and allocator calls a .cms body cannot name itself.
 */
#ifndef MS_COMBINATOR_MS_H
#define MS_COMBINATOR_MS_H

#include "runtime/promise/combinator.h"

static inline int32_t msPromiseArrayCount(void* arr) {
	msRefArray* a = (msRefArray*)arr;
	return (a != NULL && a->p != NULL) ? (int32_t)a->len : 0;
}

static inline void* msPromiseArrayAt(void* arr, int32_t i) {
	return ((msRefArray*)arr)->p->data[i];
}

static inline void msPromiseHold(void* p) { msIncref(p); }
static inline __attribute__((always_inline)) void msPromiseRelease(void* p) { msDecrefAny(p); }

static inline void** msPromiseSlots(int32_t count) {
	return (void**)msMemAlloc((size_t)count * sizeof(void*));
}

static inline void** msPromiseSlotsZeroed(int32_t count) {
	return (void**)msMemAllocN0((size_t)count, sizeof(void*));
}

static inline void msPromiseFreeValueOnDestroy(void* fut) {
	((msFuture*)fut)->base.valueDestructor = msMemFree;
}

static inline bool msPromiseInputRejected(void* f) {
	return ((msFuture*)f)->base.failed || ((msFuture*)f)->base.cancelled;
}

static inline void* msPromiseInputError(void* f) { return ((msFuture*)f)->base.error; }
static inline void* msPromiseInputValue(void* f) { return ((msFuture*)f)->value; }

static inline void msPromiseCompleteEmpty(void* fut) { msFutureComplete(fut, NULL); }

static inline void msPromiseCellOnDestroy(void* fut) {
	((msFuture*)fut)->base.valueDestructor = msPromiseAllArrRelease;
}

static inline void* msPromiseVtMake(const void* vt, int32_t count) {
	return ((const msPromiseAllVt*)vt)->make(count);
}

static inline void msPromiseVtCollect(const void* vt, void* arr, int32_t index, void* fut, void* shareFn) {
	((const msPromiseAllVt*)vt)->collect(arr, index, fut, shareFn);
}

static inline int32_t msPromiseLoadAcquire(void* p) {
	return atomic_load_explicit((_Atomic(int32_t)*)p, memory_order_acquire);
}

static inline int32_t msPromiseExchangeAcqRel(void* p, int32_t v) {
	return atomic_exchange_explicit((_Atomic(int32_t)*)p, v, memory_order_acq_rel);
}

static inline int32_t msPromiseFetchSubAcqRel(void* p, int32_t n) {
	return atomic_fetch_sub_explicit((_Atomic(int32_t)*)p, n, memory_order_acq_rel);
}

static inline int32_t msPromiseFetchAddAcqRel(void* p, int32_t n) {
	return atomic_fetch_add_explicit((_Atomic(int32_t)*)p, n, memory_order_acq_rel);
}

static void msPromiseFirstGenericDeliver(void* result, void* input, void* shareFn, void* dropFn, void* dropEnv) {
	(void)shareFn; (void)dropFn; (void)dropEnv;
	msFutureComplete(result, ((msFuture*)input)->value);
}

static const msPromiseFirstVt msPromiseFirstGenericVt = { .futSize = sizeof(msFuture), .deliver = msPromiseFirstGenericDeliver };

static inline void* msPromiseFirstGeneric(void) { return (void*)&msPromiseFirstGenericVt; }

static inline void* msPromiseFirstCreate(const void* vt) {
	return msAllocTyped(((const msPromiseFirstVt*)vt)->futSize, &msFutureTypeInfo);
}

static inline void msPromiseFirstDeliver(const void* vt, void* result, void* input, void* shareFn, void* dropFn, void* dropEnv) {
	((const msPromiseFirstVt*)vt)->deliver(result, input, shareFn, dropFn, dropEnv);
}

static inline void* msPromiseAllRejectedError(void) {
	return msMakeError(msStringFromCStr("All promises were rejected"));
}

void msPromiseFirstCb(void* env);
void msPromiseFirstDrop(void* env);

static inline void msPromiseFirstWatch(void* fut, void* env) {
	msFutureAddCallback(fut, msActorStampCollectorIf((msClosure){ .fn = (msClosureFn)msPromiseFirstCb, .env = env }, msPromiseFirstDrop, fut));
}

void msPromiseAllCb(void* env);
void msPromiseAllDrop(void* env);
void msPromiseAllTypedCb(void* env);
void msPromiseAllTypedDrop(void* env);

static inline void msPromiseAllTypedWatch(void* fut, void* env) {
	msFutureAddCallback(fut, msActorStampCollectorIf((msClosure){ .fn = (msClosureFn)msPromiseAllTypedCb, .env = env }, msPromiseAllTypedDrop, fut));
}

static inline void msPromiseAllWatch(void* fut, void* env) {
	msFutureAddCallback(fut, msActorStampCollectorIf((msClosure){ .fn = (msClosureFn)msPromiseAllCb, .env = env }, msPromiseAllDrop, fut));
}

#define MS_PTR sizeof(void*)
_Static_assert(offsetof(msFutureThenEnv, typeTag) == 6 * MS_PTR && offsetof(msFutureThenEnv, run) == 7 * MS_PTR && sizeof(msFutureThenEnv) == 8 * MS_PTR, "ThenEnv in combinator.cms");
_Static_assert(offsetof(msFutureCatchEnv, typeTag) == 4 * MS_PTR && offsetof(msFutureCatchEnv, ok) == 5 * MS_PTR && sizeof(msFutureCatchEnv) == 6 * MS_PTR, "CatchEnv in combinator.cms");
_Static_assert(offsetof(msFutureFinallyEnv, onSettled) == 2 * MS_PTR && sizeof(msFutureFinallyEnv) == 4 * MS_PTR, "FinallyEnv in combinator.cms");
#undef MS_PTR

static inline void* msPromiseThenEnvNew(void) {
	return msAllocTyped(sizeof(msFutureThenEnv), &msFutureThenEnvTypeInfo);
}

static inline void* msPromiseCatchEnvNew(void) {
	return msAllocTyped(sizeof(msFutureCatchEnv), &msFutureCatchEnvTypeInfo);
}

static inline void* msPromiseFinallyEnvNew(void) {
	return msAllocTyped(sizeof(msFutureFinallyEnv), &msFutureFinallyEnvTypeInfo);
}

static inline void msPromiseEnvFree(void* env) { msDecrefCyclic(env); }

static const msFutureCbOps msFutureThenCbOps = { .drop = msFutureThenEnvDrop, .trace = msFutureTraceCell };
static const msFutureCbOps msFutureCatchCbOps = { .drop = msFutureCatchEnvDrop, .trace = msFutureTraceCell };
static const msFutureCbOps msFutureFinallyCbOps = { .drop = msFutureFinallyEnvDrop, .trace = msFutureTraceCell };

/* The node holds the env's count unless an actor job took it (msActorStampIf): the job then drops it. */
_Static_assert(offsetof(msFutureThenEnv, output) == 0 && offsetof(msFutureCatchEnv, output) == 0 && offsetof(msFutureFinallyEnv, output) == 0, "msPromiseEnvJobDrop reads the output first");

static inline void msPromiseEnvJobDrop(void* env) {
	msFutureEdgeAwait(((msFutureThenEnv*)env)->output, NULL);
	msDecrefCyclic(env);
}

static inline void msPromiseEnvWatch(void* fut, void* output, msClosureFn fn, void* env, const msFutureCbOps* ops) {
	msClosure cb = msActorStampIf((msClosure){ .fn = fn, .env = env }, msPromiseEnvJobDrop, output);
	if (cb.env != env) msFutureEdgeAwait(output, fut);
	msFutureAddCallbackOwned(fut, cb, cb.env == env ? ops : NULL);
}

static inline void msPromiseThenWatch(void* fut, void* env) {
	msPromiseEnvWatch(fut, ((msFutureThenEnv*)env)->output, (msClosureFn)msFutureThenCb, env, &msFutureThenCbOps);
}

static inline void msPromiseCatchWatch(void* fut, void* env) {
	msPromiseEnvWatch(fut, ((msFutureCatchEnv*)env)->output, (msClosureFn)msFutureCatchCb, env, &msFutureCatchCbOps);
}

static inline void msPromiseFinallyWatch(void* fut, void* env) {
	msPromiseEnvWatch(fut, ((msFutureFinallyEnv*)env)->output, (msClosureFn)msFutureFinallyCb, env, &msFutureFinallyCbOps);
}

static inline void msPromiseInvokeRun(void* run, void* env) { ((void (*)(void*))run)(env); }

static inline void msPromiseInvokeOk(void* ok, void* output, void* input) { ((void (*)(void*, void*))ok)(output, input); }

static inline void msPromiseCallError(void* fn, void* env, void* err) {
	if (env) ((void (*)(void*, void*))fn)(err, env);
	else ((void (*)(void*))fn)(err);
}

static inline void msPromiseCallVoid(void* fn, void* env) {
	if (env) ((void (*)(void*))fn)(env);
	else ((void (*)(void))fn)();
}

static inline bool msPromiseThrown(void) { return msErr; }

static inline void* msPromiseTakeThrown(void) {
	void* exception = (void*)msCurrException;
	msErr = false; msCurrException = NULL;
	return exception;
}

/* A closure parameter is a by-value pair a .cms body cannot split, and a raw C function pointer cannot be written in .cms. */
static inline void* msPromiseClosureFn(msClosure c) { return (void*)c.fn; }
static inline void* msPromiseClosureEnv(msClosure c) { return c.env; }
static inline void msPromiseClosureCopy(msClosure c) { msClosureCopy(c); }

/* The value-slot read per type tag calls the handler through a cast function pointer, which .cms cannot express. */
static void msFutureThenRunTagged(void* raw) {
	msFutureThenEnv* e = (msFutureThenEnv*)raw;
	void* val = e->input->value;
	e->input->value = NULL;  /* consumed: valueDestructor must not free it again */
	void* fn = (void*)e->onFulfilled.fn;
	void* env = e->onFulfilled.env;

	switch (e->typeTag) {
	case MS_TYPETAG_INT: {
		int32_t ival = val ? *(int32_t*)val : 0;
		if (val) msMemFree(val);
		if (env) ((void(*)(int32_t, void*))fn)(ival, env);
		else ((void(*)(int32_t))fn)(ival);
		break;
	}
	case MS_TYPETAG_DOUBLE: {
		double dval = val ? *(double*)val : 0.0;
		if (val) msMemFree(val);
		if (env) ((void(*)(double, void*))fn)(dval, env);
		else ((void(*)(double))fn)(dval);
		break;
	}
	case MS_TYPETAG_STRING: {
		msString sval = val ? *(msString*)val : MS_EMPTY_STRING;
		if (val) msMemFree(val);
		if (env) ((void(*)(msString, void*))fn)(sval, env);
		else ((void(*)(msString))fn)(sval);
		break;
	}
	case MS_TYPETAG_VOID:
		if (env) ((void(*)(void*))fn)(env);
		else ((void(*)(void))fn)();
		break;
	default:
		if (env) ((void(*)(void*, void*))fn)(val, env);
		else ((void(*)(void*))fn)(val);
		break;
	}
}

static inline void* msPromiseThenRunTagged(void) { return (void*)msFutureThenRunTagged; }

static void msFutureCatchOkGeneric(void* output, void* input) {
	msFutureComplete(output, ((msFuture*)input)->value);
}

static inline void* msPromiseCatchOkGeneric(void) { return (void*)msFutureCatchOkGeneric; }

void msPromiseAllSettledCb(void* env);
void msPromiseAllSettledDrop(void* env);

static inline void msPromiseAllSettledWatch(void* fut, void* env) {
	msFutureAddCallback(fut, msActorStampCollectorIf((msClosure){ .fn = (msClosureFn)msPromiseAllSettledCb, .env = env }, msPromiseAllSettledDrop, fut));
}

#endif

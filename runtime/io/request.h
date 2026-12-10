/*
 * The request layout and future helpers of the async I/O engine: what std/io/engineReadiness.cms and the C backends share.
 */
#ifndef MS_IO_REQUEST_H
#define MS_IO_REQUEST_H

#include "runtime/promise/future.h"
#include "runtime/core/system.h"
#include <stdint.h>

/* ===== Operation Types ===== */

typedef enum {
	MS_IO_ACCEPT  = 0,
	MS_IO_RECV    = 1,
	MS_IO_SEND    = 2,
	MS_IO_CLOSE   = 3,
	MS_IO_WATCH   = 4,
} msIoOp;

/* ===== I/O Request (SQE equivalent) ===== */

typedef struct msIoRequest {
	msIoOp op;
	int fd;
	char* buf;             /* recv: engine-allocated buffer. send: borrowed data pointer */
	int32_t len;           /* recv: buffer capacity. send: data length */
	int32_t offset;        /* send: offset for partial writes */
	void* fut;             /* msFuture* to complete with result; counted while the request is out, as a timer counts its future */
	void* releaseJob;      /* issued in an actor's visit: the actor job that drops the count on fut (ULTRALOCK M1) */
	msString strRef;       /* send: incref'd string (decref on completion to prevent use-after-free) */
	struct msIoRequest* next;  /* free-list chain */
} msIoRequest;

/* A pending request is what will settle its future, so it holds a count on it until the
 * request is freed: a future awaited by a frame nothing else holds stays reachable from here.
 * The engine frees the request on its own thread, outside any actor's visit, so a count an
 * actor's visit took is dropped by that actor's job, as a spawn's env is. */
static inline void msIoHoldFuture(msIoRequest* r, void* fut) {
	msIncRef(fut);
	r->fut = fut;
#if MS_ACTOR_JOBS
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) r->releaseJob = msActorStampEnvRelease(fut);
#endif
}
/* A typed future and its completion, which the typed macros of future.h spell for C only. */
static inline void* msIoNewInt32Future(void) { return msFutureCreateT(msFuture_int32); }
static inline void msIoCompleteInt32(void* fut, int32_t v) { msFutureCompleteT((msFuture_int32*)fut, v); }
/* The future keeps its own count on the string: a caller's string is borrowed for the call. */
static inline void msIoCompleteString(void* fut, msString v) { msString mine = msStringDup(v); msFutureCompleteT((msFuture_msString*)fut, mine); }

static inline void msIoReleaseFuture(msIoRequest* r) {
	void* fut = r->fut;
	r->fut = NULL;
#if MS_ACTOR_JOBS
	void* job = r->releaseJob;
	r->releaseJob = NULL;
	if (__builtin_expect(job != NULL, 0)) {
		msActorJobEnvIdle(job);
		msActorJobFire(job);
		return;
	}
#endif
	msFutureDrcDestroy(fut);
}

static inline void msIoDropStringValue(void* fut) { msStringDecref(msFutureTakeStringRaw(fut)); }
static inline msFuture_msString* msIoStringFutureCreate(void) {
	msFuture_msString* fut = msFutureCreateT(msFuture_msString);
	((msFutureBase*)fut)->valueDrop = msIoDropStringValue;
	return fut;
}

/* dispatchFull.c: counts a request in flight, so a pool worker knows it has I/O pending. */
void msIoOpsAdd(int32_t delta);

/* Defined in pool.c: the engine a scheduler's cross-thread wake targets, and its removal. */
void msSchedWakeRegister(int sid, void* engine);
void msSchedWakeUnregisterEngine(void* engine);

/* The macOS file-watch half in engineWatchMac.c: completes a watch request; 1 when it armed the request again. */
int msFsWatchComplete(void* engine, msIoRequest* req);

#endif /* MS_IO_REQUEST_H */

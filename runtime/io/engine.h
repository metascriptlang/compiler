/*
 * MetaScript Async I/O Engine — Unified Completion-Based Interface
 *
 * Zig-style design: completion API surface on all platforms.
 * - Readiness platforms (epoll/kqueue/poll): simulate completions internally
 * - io_uring (Linux 5.6+): native completion via SQE/CQE
 *
 * User code is identical regardless of backend:
 *   void* fut = msIoRecv(engine, fd, maxBytes);
 *   // ... event loop runs, engine completes future with data ...
 *   msString data = msUnboxString(msFutureRead(fut));
 */
#ifndef MS_IO_ENGINE_H
#define MS_IO_ENGINE_H

#include "runtime/promise/future.h"
#include "runtime/core/errorf.h"
#ifndef _WIN32
#include "runtime/actor/selector.h"
#endif
#include "runtime/core/system.h"
#include <stdint.h>
#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(__EMSCRIPTEN__) || defined(__wasi__)
#define MS_IO_HAS_ENGINE 0
#else
#define MS_IO_HAS_ENGINE 1
#endif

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

/* ===== Engine (opaque, backend-specific) ===== */

typedef struct msIoEngine msIoEngine;

/* Create/destroy */
msIoEngine* msIoEngineCreate(void);
void msIoEngineDestroy(msIoEngine* e);

/* Thread-local singleton (lazy-init) */
msIoEngine* msGetIoEngine(void);
msIoEngine* msGetIoEngineIfExists(void);
void msIoOpsAdd(int32_t delta);  /* dispatchFull.c */

/* ===== Async Operations ===== */

/* Accept: returns msFuture_int32* (client fd, or -1 on error) */
void* msIoAccept(msIoEngine* e, int listenFd);

static inline void msIoDropStringValue(void* fut) { msStringDecref(msFutureTakeStringRaw(fut)); }
static inline msFuture_msString* msIoStringFutureCreate(void) {
	msFuture_msString* fut = msFutureCreateT(msFuture_msString);
	((msFutureBase*)fut)->valueDrop = msIoDropStringValue;
	return fut;
}

/* Recv: returns msFuture_msString* (inline msString — empty string on close/error) */
void* msIoRecv(msIoEngine* e, int fd, int32_t maxBytes);

/* Send: returns msFuture_int32* (bytes sent, or -1 on error) */
void* msIoSend(msIoEngine* e, int fd, const char* data, int32_t len);

/* Send with msString lifetime management (incref on submit, decref on complete) */
void* msIoSendString(msIoEngine* e, int fd, msString data);

#define MS_FS_WATCH_UNSUPPORTED (-2)

#if defined(_WIN32) || (defined(__linux__) && !defined(MS_USE_EPOLL)) || (defined(__APPLE__) && TARGET_OS_OSX)
#define MS_FS_WATCH_BACKEND 1
int32_t msFsWatchOpen(msIoEngine* e, msString path);
int32_t msFsWatchLastError(void);
void* msIoWatchNext(msIoEngine* e, int32_t handle, int32_t recursive);
void msFsWatchClose(int32_t handle);
int32_t msFsWriteSettled(msString path);
#else
#define MS_FS_WATCH_BACKEND 0
#include <stdio.h>
#include <stdlib.h>
static inline int32_t msFsWatchLastError(void) { return 0; }
static inline void msFsWatchUnsupported(void) {
	msErrorf("std/fs/watch: file watching has no backend for this platform yet\n");
	abort();
}
static inline void* msIoWatchNext(msIoEngine* e, int32_t handle, int32_t recursive) { (void)e; (void)handle; (void)recursive; msFsWatchUnsupported(); return NULL; }
static inline void msFsWatchClose(int32_t handle) { (void)handle; msFsWatchUnsupported(); }
static inline int32_t msFsWriteSettled(msString path) { (void)path; return 1; }
#endif

/* ===== Event Loop Integration ===== */

/* Process completions. Called by msRunOnce or standalone event loop.
 * Returns number of completions processed. */
int msIoEnginePoll(msIoEngine* e, int timeoutMs);

/* Drop pending I/O on fd and complete its future (peer-close shape).
 * Readiness does real cleanup — kqueue/epoll silently drop closed fds
 * so userspace must clear fdMap and complete the future. uring + IOCP
 * stubs: kernel cancels pending ops on close. */
void msIoEngineCancelFd(msIoEngine* e, int fd);

static inline void msIoEngineCancelFd_ms(int32_t fd) {
	msIoEngine* eng = msGetIoEngineIfExists();
	if (eng != NULL) msIoEngineCancelFd(eng, fd);
}

/* Watch an external wake fd (the thread's loop-channel pipe) so cross-thread
 * completions wake the engine immediately; the caller drains the queue it
 * announces. */
void msIoEngineAddWakeFd(msIoEngine* e, int fd);

static inline void msIoEngineAddWakeFd_ms(int32_t fd) {
	msIoEngine* eng = msGetIoEngineIfExists();
	if (eng != NULL) msIoEngineAddWakeFd(eng, fd);
}

/* ===== Targeted Cross-Thread Scheduler Wake (PARALOCK Amendment B / I16) =====
 *
 * A serve loop parks in msIoEnginePoll (backend-specific: kqueue/epoll/io_uring/
 * IOCP), where the pool condvar is invisible. To deliver a cross-thread actor send
 * to such a scheduler, the wake must break that backend's blocking poll — so it is
 * an ENGINE method, implemented per-backend:
 *   readiness → EVFILT_USER (kqueue) / eventfd (epoll) on the selector
 *   io_uring  → eventfd + a re-armed POLL_ADD (a ring-less write() breaks io_uring_enter)
 *   IOCP      → PostQueuedCompletionStatus (NULL-overlapped, skipped by the poll)
 * The poll() fallback (no user-event primitive) is a no-op — the DRIVER_POLL busy-poll
 * still delivers there, just at coarser latency. */
void msIoEngineWake(msIoEngine* e);

/* The engine's scheduler wake eventfd (io_uring backend), -1 where it has none; and whether this thread's loop has work ready. */
int msIoEngineSchedWakeFd(void);
bool msLoopHasReadyWork(void);

/* Per-scheduler registry (defined in pool.c). A serve thread publishes its engine
 * as scheduler `sid`'s wake target via msIoEngineAddWakeFd; msPoolWakeWorker routes
 * a cross-thread send through msIoEngineWake so it reaches a scheduler parked in its
 * engine poll, not just the pool condvar. msSchedWakeUnregisterEngine clears any slot
 * pointing at `e` before it is destroyed. */
void msSchedWakeRegister(int sid, msIoEngine* e);
void msSchedWakeUnregisterEngine(msIoEngine* e);

/* ===== MetaScript Bridge Wrappers ===== */

static inline void* msIoAccept_ms(int32_t listenFd) {
	return msIoAccept(msGetIoEngine(), listenFd);
}

static inline void* msIoRecv_ms(int32_t fd, int32_t maxBytes) {
	return msIoRecv(msGetIoEngine(), fd, maxBytes);
}

static inline void* msIoSend_ms(int32_t fd, msString data) {
	return msIoSendString(msGetIoEngine(), fd, data);
}

#if MS_FS_WATCH_BACKEND
static inline int32_t msFsWatchOpen_ms(msString path) {
	return msFsWatchOpen(msGetIoEngine(), path);
}

static inline void* msIoWatchNext_ms(int32_t handle, int32_t recursive) {
	return msIoWatchNext(msGetIoEngine(), handle, recursive);
}
#else
static inline int32_t msFsWatchOpen_ms(msString path) { (void)path; return MS_FS_WATCH_UNSUPPORTED; }

static inline void* msIoWatchNext_ms(int32_t handle, int32_t recursive) {
	(void)handle; (void)recursive;
	msFsWatchUnsupported();
	return NULL;
}
#endif

static inline int32_t msFsWriteSettled_ms(msString path) {
	return msFsWriteSettled(path);
}

/* Poll engine + dispatcher together (for async server event loops) */
static inline int32_t msIoRunOnce(int32_t timeoutMs) {
	int32_t did = 0;
#if MS_IO_HAS_ENGINE
	msIoEngine* eng = msGetIoEngineIfExists();
	if (eng != NULL) {
		did = (int32_t)msIoEnginePoll(eng, timeoutMs > 0 && msLoopHasReadyWork() ? 0 : timeoutMs);
	}
#else
	(void)timeoutMs;
#endif
	/* Also drain dispatcher callbacks/timers */
	extern bool msRunOnce(int timeoutMs);
	msRunOnce(0);
	return did;
}

#endif /* MS_IO_ENGINE_H */

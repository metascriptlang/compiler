/*
 * MetaScript Async Dispatcher — Standard reference implementation parity
 *
 * Event loop, timer heap, ring buffer callback deque.
 * All future-typed APIs use void* or msFutureBase* for type-erased dispatch.
 */
#ifndef MS_DISPATCH_H
#define MS_DISPATCH_H

#include "future.h"
#include "runtime/core/export.h"
#include <stdint.h>
#include <stdbool.h>
#if !defined(MSOS_EMCC) && !defined(MSOS_WASM) && !defined(MSOS_BARE)
  #ifndef _WIN32
  #include "runtime/actor/selector.h"
  #endif
  #ifdef _WIN32
  struct _OVERLAPPED_ENTRY;
  #endif
#endif

/* ===== Callback Ring Buffer (Standard reference pattern) ===== */

typedef struct msCallbackDeque {
	msClosure* items;
	int head;
	int tail;
	int cap;
} msCallbackDeque;

#if !defined(MSOS_EMCC) && !defined(MSOS_WASM) && !defined(MSOS_BARE)
/* std/core/promise/dispatch.cms */
int msDequeLen(msCallbackDeque* d);
void msDispatcherCallSoon(msClosure cb);
#endif

/* ===== Timer Heap (Standard reference pattern) ===== */

typedef struct msTimer {
	int64_t finishAtMs;    /* monotonic milliseconds */
	void* fut;             /* msFuture_void* to complete; NULL for callback timers */
	msClosure cb;          /* setTimeout/setInterval callback (fut == NULL) */
	int64_t id;            /* handle returned to the caller; 0 for sleep timers */
	int64_t periodMs;      /* > 0 → interval: re-armed after each fire */
	bool cancelled;        /* clearTimeout/clearInterval marks, the loop skips */
	bool actorJob;         /* cb.env is an actor job record (actor.h): posted, never run here */
	struct msAwaitGroup* group; /* a timed await's deadline: expires the group, under the timer lock */
} msTimer;

typedef struct msTimerHeap {
	msTimer* data;
	int len;
	int cap;
	int live;              /* entries not cancelled: only these keep a loop from idling */
} msTimerHeap;

/* ===== Cross-Thread Completion ===== */
#if !defined(MSOS_EMCC) && !defined(MSOS_WASM) && !defined(MSOS_BARE)
typedef struct {
	void* fut;          /* msFuture_ptr* - spawn results use void* value */
	void* value;
	bool isFail;
	void* error;
	int32_t kind;       /* 0 = future completion; -3 = deferred env release (value = env) */
} msCompletionMsg;
#endif

/* ===== Dispatcher ===== */

typedef struct msDispatcher {
#if defined(MSOS_EMCC) || defined(MSOS_WASM) || defined(MSOS_BARE)
	/* Single-threaded targets own their timers per dispatcher — there is one
	 * dispatcher and one thread, so "who services this heap" cannot be asked.
	 * The threaded dispatcher (dispatchFull.c) keeps timers on ONE process-
	 * global heap instead, because the thread that ARMS a timer (a pool worker
	 * running a spawn task) is not the thread that can service it. Exact
	 * complement of the gate below: a target has either this field or a
	 * completion port, never both. */
	msTimerHeap timers;
#endif
	msCallbackDeque callbacks;
#if !defined(MSOS_EMCC) && !defined(MSOS_WASM) && !defined(MSOS_BARE)
  #ifdef _WIN32
	void* iocp;              /* I/O Completion Port (HANDLE) for cross-thread signaling */
  #else
	msSelector* selector;    /* I/O event notification (kqueue/epoll/poll) */
	int completionPipe[2];   /* [0]=read (event loop), [1]=write (pool threads) */
  #endif
#endif
} msDispatcher;

/* ===== API ===== */

msDispatcher* msGetDispatcher(void);
void msDestroyDispatcher(void);
bool msHasDispatcher(void);

/* Returns the dispatcher's selector fd (kqueue/epoll), or -1 if not
 * available. Used by std/http to chain-poll the dispatcher's wake pipe
 * with its own HTTP selector. */
int msGetDispatcherSelectorFd(void);

int msProcessTimers(msDispatcher* d, bool* didWork);
int msNextTimerDelayMs(void);
#if !defined(MSOS_EMCC) && !defined(MSOS_WASM) && !defined(MSOS_BARE)
/* std/core/promise/dispatch.cms: the timer heaps and their locked operations */
int msProcessTimersIn(msDispatcher* d, msTimerHeap* heap, bool* didWork);
bool msMainTimersLive(void);
void msTimersDestroyMain(void);
/* std/core/promise/loopChannel.cms: the heaps that live in a worker's loop channel */
msTimerHeap* msWorkerTimers(void);
msTimerHeap* msWorkerTimerHeapAfter(msTimerHeap* heap);
void msReleaseEnvOnLoop(void* env);
#endif
void msProcessCallbacks(msDispatcher* d, bool* didWork);

/* ===== Timers (the JS-shaped surface behind std setTimeout/setInterval) ===== */
double msSetTimeout(msClosure cb, double ms);
double msSetInterval(msClosure cb, double ms);
void msClearTimeout(double id);
void msClearInterval(double id);
int msAdjustTimeout(msDispatcher* d, int pollTimeout, int nextTimerMs);

/* The main loop thread (std/core/promise/loop.cms): MsMain claims it; the first claimer wins and a second
 * thread's claim aborts. msIsLoopThread is false for every other thread. */
void msClaimLoopThread(void);
bool msTryClaimLoopThread(void);
bool msIsLoopThread(void);

/* ===== Exit drain (drain.c) — Node semantics: program ends when the loop is empty ===== */
void msDrainUntilIdle(void);
typedef void (*msExitHookFn)(void);
#if defined(__GNUC__) || defined(__clang__)
  #define MS_HIDE_FROM_OPTIMIZER(v) __asm__("" : "+r"(v))
#else
  #define MS_HIDE_FROM_OPTIMIZER(v) ((void)0)
#endif
void msSetActorExitHook(msExitHookFn hook);
void msArmExitDrain(void);
MS_LIB_EXPORT void msDrainAtExit(void);
MS_LIB_EXPORT int msReportOrphanFailures(void);
void msNoteOrphanFailure(void* fut);
void msAdoptOrphanFailure(void* fut);
void msCompletionQueuePushOrphanNote(void* fut);
void msClearOrphanFailure(void* fut);
/* Queued-or-running pool task count (pool.c; 0 on single-threaded targets) */
int32_t msPoolPendingPeek(void);
int32_t msPoolThreadPeek(void);
bool msPoolSetWorkerCount(int32_t count);

bool msRunOnce(int timeoutMs);
bool msMainLoopIdle(void);
void msSettleWorkerIo(void);
bool msNothingCanSettle(void);
/* Operations a completion is still owed for, which keep an await and the exit drain waiting */
void msIoOpsAdd(int32_t delta);
int32_t msGetWakePipeFd(void);
void msPoll(int timeoutMs);
void* msWaitFor(void* fut);
void msWaitForReady(void* fut);
void msRunForever(void);

void msPostEnvRelease(void* env);

/* Standard reference sleepAsync(ms) — returns msFuture_void* */
msFuture_void* msSleepAsync(int ms);

int64_t msMonoTimeMs(void);
void msSleepMs(int ms);

#ifndef NDEBUG
int32_t msClockHold(double epochMs);
int32_t msClockAdvance(double ms);
int32_t msClockRelease(void);
double msClockPerformanceNow(double live);
double msClockDateNow(double wall);
double msClockNextDueMs(void);
int32_t msClockSettleAdmit(void);
int32_t msClockPending(int32_t kind);
#endif

/* Global future completion notification — wakes worker threads blocking on futures.
 * Called by msFutureFireCallbacks after setting finished=true. */
void msNotifyFutureComplete(void);

/* Worker-side future wait — blocks on global condvar until any future completes.
 * Used by dual-path msWaitForReady on worker threads (no event loop). */
void msWorkerWaitOnFuture(void* fut);

typedef int (*msIoPollFn)(int timeoutMs);
void msDispatcherWatchIoEngine(int engineFd, msIoPollFn poll);

#if defined(_WIN32) && !defined(MSOS_EMCC) && !defined(MSOS_WASM) && !defined(MSOS_BARE)
#define MS_IOCP_ENGINE_KEY 1
typedef void (*msIocpEntryFn)(struct _OVERLAPPED_ENTRY* entry);
void* msDispatcherShareIocp(msIocpEntryFn engineEntry);
void msDispatcherCompleteEntry(struct _OVERLAPPED_ENTRY* entry);
#endif

#endif /* MS_DISPATCH_H */

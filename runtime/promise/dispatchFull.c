#if !defined(MSOS_BARE) && !defined(MSOS_WASM) && !defined(MSOS_EMCC)
/*
 * MetaScript Async Dispatcher — Standard reference implementation parity
 *
 * Event loop implementation: timer heap, ring buffer callback deque, runOnce/poll/waitFor.
 */
#include "runtime/core/system.h"  /* msIncRef/msDecref for async stepper lifecycle */
#include "runtime/core/errorf.h"
#include <pthread.h>             /* pthread_once for lazy init */
/* selector.h is included via dispatch.h → future.h chain, but MS_EVENT_READ may not be defined.
 * Define it here for the completion pipe registration. */
#ifndef MS_EVENT_READ
#define MS_EVENT_READ 1
#endif
#include "dispatch.h"
#include "pool.h"
#include "locked.h"  /* msTicketLock — the runtime's one lock primitive (Amendment E) */
#include <stdlib.h>
#include <string.h>
#include <assert.h>
#include <stdio.h>
#include <errno.h>
#ifndef NDEBUG
#define MS_SESSION_CLOCK 1
#include <math.h>
#else
#define MS_SESSION_CLOCK 0
#endif
#ifndef _WIN32
#include <unistd.h>
#include <fcntl.h>
#include "runtime/core/cloexec.h"
#else
#include <winsock2.h>
#include <windows.h>
#endif

/* ===== Actor poll hook (set by actor runtime, NULL if no actors) ===== */
typedef bool (*msActorPollFn)(void);
static _Atomic(msActorPollFn) msActorPollHook = NULL;
void msSetActorPollHook(bool (*hook)(void)) { atomic_store_explicit(&msActorPollHook, hook, memory_order_release); }
static _Atomic(msActorPollFn) msActorIdleHook = NULL;
void msSetActorIdleHook(bool (*hook)(void)) { atomic_store_explicit(&msActorIdleHook, hook, memory_order_release); }
static _Atomic(msActorPollFn) msActorParkReadyHook = NULL;
void msSetActorParkReadyHook(bool (*hook)(void)) { atomic_store_explicit(&msActorParkReadyHook, hook, memory_order_release); }
bool msLoopHasReadyWork(void);


/* Actor idle timeout cap: shortest actor idle timeout in ms (0 = no cap).
 * When > 0, msRunOnce caps its sleep to this value so idle timeouts fire on time. */
static int msActorIdleCapMs = 0;
void msSetActorIdleCap(int ms) { msActorIdleCapMs = ms; }

/* A future an actor's visit made settles and releases on that actor (ULTRALOCK M1): its
 * completion is the actor job stamped at publish, never a loop channel message. */
static inline bool msCompletionOnActor(void* fut) {
#if MS_ACTOR_JOBS
	if (__builtin_expect(((msFutureBase*)fut)->actorOwned, 0)) {
		msActorCompletionPost(fut);
		return true;
	}
#endif
	(void)fut;
	return false;
}

static inline void msRefuseActorOwnedOnChannel(void* fut, const char* what) {
#if MS_ACTOR_JOBS
	if (fut != NULL && __builtin_expect(((msFutureBase*)fut)->actorOwned, 0)) {
		msErrorf("internal: %s of a future an actor's visit made reached a loop channel (ULTRALOCK M1)\n", what);
		abort();
	}
#endif
	(void)fut; (void)what;
}

/* ===== Ring Buffer Callback Deque (Standard reference pattern) ===== */

static int msDequeLen(msCallbackDeque* d) {
	if (d->cap == 0) return 0;
	return (d->tail - d->head + d->cap) % d->cap;
}

static void msDequeGrow(msCallbackDeque* d) {
	int oldCap = d->cap;
	int newCap = oldCap == 0 ? 8 : oldCap * 2;
	msClosure* newItems = (msClosure*)msMemAlloc(newCap * sizeof(msClosure));
	/* Copy existing items in order */
	int len = msDequeLen(d);
	for (int i = 0; i < len; i++) {
		newItems[i] = d->items[(d->head + i) % oldCap];
	}
	msMemFree(d->items);
	d->items = newItems;
	d->head = 0;
	d->tail = len;
	d->cap = newCap;
}

static void msDequePush(msCallbackDeque* d, msClosure cb) {
	if (d->cap == 0 || msDequeLen(d) >= d->cap - 1) {
		msDequeGrow(d);
	}
	d->items[d->tail] = cb;
	d->tail = (d->tail + 1) % d->cap;
}

static msClosure msDequePop(msCallbackDeque* d) {
	assert(msDequeLen(d) > 0 && "Deque is empty");
	msClosure cb = d->items[d->head];
	d->head = (d->head + 1) % d->cap;
	return cb;
}

/* ===== Global dispatcher (Standard reference threadvar pattern) ===== */

static MS_THREAD_LOCAL msDispatcher* gDispatcher = NULL;

extern _Thread_local bool msIsPoolWorker;  /* pool.c — true only on pool worker threads */

/* The thread the program entry runs on owns the main loop: it alone reads the main channel,
 * its I/O count and the unsettled-await check, and it alone owns scheduler 0. MsMain claims it
 * before any user code runs; a program that never reached MsMain gives it to the first
 * non-worker thread to open an event loop. */
static _Atomic(int64_t) msLoopThread = 0;
bool msIsLoopThread(void) {
	return atomic_load_explicit(&msLoopThread, memory_order_relaxed) == msLockedSelf();
}
extern MS_THREAD_LOCAL int msMySchedulerID;  /* actor.c */
bool msTryClaimLoopThread(void) {
	int64_t self = msLockedSelf();
	int64_t owner = 0;
	if (!atomic_compare_exchange_strong_explicit(&msLoopThread, &owner, self, memory_order_relaxed, memory_order_relaxed) && owner != self) return false;
	msMySchedulerID = 0;
	return true;
}
void msClaimLoopThread(void) {
	if (!msTryClaimLoopThread()) {
		fputs("internal: an event loop or an await was started on a thread that is neither the main loop thread nor a pool worker\n", stderr);
		abort();
	}
}

extern _Thread_local int msPoolWorkerSchedId;
extern void msPoolWakeWorker(int schedulerID);
extern void msPoolPendingAdd(int32_t delta);
extern void msAwaitGroupExpire(struct msAwaitGroup* g);  /* awaitGroup.c */
static int msProcessTimersIn(msDispatcher* d, msTimerHeap* heap, bool* didWork);

/* Work a worker took out of its channel or timer heap stays pending until the
 * callbacks it queued have run, so the exit drain never sees an idle pool while
 * a worker is about to resume a routine. */
static MS_THREAD_LOCAL int32_t gWorkerTakenWork = 0;

static MS_THREAD_LOCAL bool tlOwnLoopWoken = false;

/* Io requests pending on the pool threads' engines. A finished one leaves the count at the
 * thread's next settle, after its callbacks ran, as a taken timer leaves the pending work. */
static _Atomic(int32_t) gWorkerIoOps = 0;
static MS_THREAD_LOCAL int32_t tlWorkerIoOps = 0;
static MS_THREAD_LOCAL int32_t tlWorkerIoDone = 0;

__attribute__((noinline)) static void msSettleWorkerIo(void) {
	atomic_fetch_sub_explicit(&gWorkerIoOps, tlWorkerIoDone, memory_order_release);
	tlWorkerIoDone = 0;
}

static void msSettleWorkerWork(void) {
	if (tlWorkerIoDone != 0) msSettleWorkerIo();
	if (gWorkerTakenWork == 0) return;
	msPoolPendingAdd(-gWorkerTakenWork);
	gWorkerTakenWork = 0;
}

static int32_t msMainIoOps = 0;
void msIoOpsAdd(int32_t delta) {
	if (msIsPoolWorker) {
		tlWorkerIoOps += delta;
		if (delta > 0) atomic_fetch_add_explicit(&gWorkerIoOps, delta, memory_order_relaxed);
		else tlWorkerIoDone -= delta;
		return;
	}
	if (atomic_load_explicit(&msLoopThread, memory_order_relaxed) != msLockedSelf()) msClaimLoopThread();
	msMainIoOps += delta;
}

bool msWorkerIoPending(void) { return tlWorkerIoOps > 0; }

/* The calling thread's io engine poll, set when the engine is created (engineSelect.c). */
static MS_THREAD_LOCAL msIoPollFn msIoEnginePollFn = NULL;

int msWorkerEnginePoll(int timeoutMs) { return msIoEnginePollFn != NULL ? msIoEnginePollFn(timeoutMs) : 0; }

/* A timer fires on the thread that armed it (ULTRALOCK A1). gTimers is the main
 * thread's heap; a pool worker arms onto the heap of its own loop channel (its
 * loop port on Windows) and services it in msWorkerLoopPump, which every worker
 * wait runs.
 *
 * `msDispatcher.timers` is consequently NOT COMPILED on this target — the
 * field is gated to the single-threaded dispatchers (wasm/emcc/bare) in
 * dispatch.h, which have no worker threads and therefore no such split. A
 * `d->timers` here is a compile error, not a silently dead write.
 *
 * The lock is `msTicketLock` (locked.h) — the runtime's ONE lock primitive,
 * per Amendment E: FIFO-fair, zero-init valid, bounded spin then an
 * address-keyed park. Reusing it rather than hand-rolling a second spinlock
 * keeps one place to fix a locking bug, and the fairness matters here: an
 * arming pool worker must not be starved by a loop thread that re-takes the
 * lock every `msProcessTimers` pass.
 *
 * Amendment E's discipline rule is satisfied by construction — the lock covers
 * heap mutations ONLY, never a timer callback (which may itself call
 * setTimeout/clearTimeout and would deadlock a non-reentrant lock), and never
 * a future completion. Every critical section below is a heap push/pop/scan. */
static msTicketLock gTimerLock = { 0, 0 };
static msTimerHeap gTimers = { NULL, 0, 0 };

static inline void msTimerLock(void) { msTicketLockAcquire(&gTimerLock); }
static inline void msTimerUnlock(void) { msTicketLockRelease(&gTimerLock); }

static void msReleaseEnvOnLoop(void* env) {
	if (env == NULL) return;
	const msTypeInfo* __t = msHeader(env)->type;
	if (msDecRefIsLast(env)) {
		MS_DESTROY_DISPATCH(__t, env);
		msDestroyAndDispose(env);
	}
}

/* callSoon dispatcher impl — registered as msCallSoonProc */
static void msDispatcherCallSoon(msClosure cb) {
	msDispatcher* d = msGetDispatcher();
	msDequePush(&d->callbacks, cb);
}

/* ===== Platform-Specific Cross-Thread Signaling ===== */

#ifdef _WIN32
/* Windows: IOCP — PostQueuedCompletionStatus / GetQueuedCompletionStatusEx.
 * No pipe, no selector. Native completion port handles everything. */

/* The IOCP twin of the POSIX process-global wake pipe — the Layer-2 channel of
 * PARALOCK Amendment A plus the scheduler-0 wake that actor.h's `sid == 0`
 * sends use via msActorWakeEventLoop.
 *
 * POSIX topology (msGetDispatcher below the #else): ONE process-global wake
 * pipe, and EVERY dispatcher's selector registers its read end — a 1-byte
 * write fans out to every event loop. The IOCP mirror therefore cannot be a
 * single first-loop-wins handle: it is a registry, and a wake posts to every
 * registered port. Same fan-out, and a loop that does not exist simply is not
 * in the registry. In every PARALOCK topology exactly one loop exists
 * (scheduler 0 = the main thread; pool workers park on condvars and never run
 * loops — the dual-path wait), so this holds one entry; the shape is kept so a
 * multi-loop topology degrades the way POSIX does rather than silently
 * missing wakes.
 *
 * Registry entry 0 — the first loop created, scheduler 0 in every real
 * topology — doubles as the completion target for threads that own no
 * dispatcher (see msCompletionQueuePushOwned): the POSIX worker pushes to the
 * process-global MPSC that the event loop drains; the IOCP analog is the
 * loop's own port.
 *
 * Publish ordering: reserve the slot (InterlockedIncrement) before storing the
 * handle. A waker may observe a reserved slot whose handle is not yet stored
 * (reads NULL, skips it) — harmless, because the owning thread cannot yet be
 * blocked on a port it has not finished creating. */
#define MS_WAKE_IOCP_MAX 8
static HANDLE volatile gWakeIocps[MS_WAKE_IOCP_MAX];
static volatile LONG gWakeIocpCount = 0;

/* A pool thread gets a loop port when it opens an io engine or arms a timer. The futures it
 * publishes after that name the port (msLoopCompletionQueue), so a completion another thread posts
 * for them goes there and wakes the thread, and its timers fire there, as a POSIX worker's channel
 * does (ULTRALOCK A1, A3); a future a thread without a port publishes completes on the main loop.
 * Never freed: a future may name it until the process ends, reachable from gWorkerPorts for the
 * shutdown drain. */
typedef struct msWorkerLoopPort {
	HANDLE iocp;
	int schedId;
	msTimerHeap timers;
	struct msWorkerLoopPort* nextWorker;
} msWorkerLoopPort;
static MS_THREAD_LOCAL msWorkerLoopPort* tlWorkerLoopPort = NULL;
static _Atomic(msWorkerLoopPort*) gWorkerPorts = NULL;

msDispatcher* msGetDispatcher(void) {
	if (gDispatcher == NULL) {
		if (!msIsPoolWorker) msClaimLoopThread();
		gDispatcher = (msDispatcher*)msMemAlloc0(sizeof(msDispatcher));
		gDispatcher->iocp = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, 0);
		if (msIsPoolWorker) {
			msWorkerLoopPort* port = (msWorkerLoopPort*)msMemAlloc0(sizeof(msWorkerLoopPort));
			port->iocp = gDispatcher->iocp;
			port->schedId = msPoolWorkerSchedId;
			msWorkerLoopPort* head = atomic_load_explicit(&gWorkerPorts, memory_order_relaxed);
			do {
				port->nextWorker = head;
			} while (!atomic_compare_exchange_weak_explicit(&gWorkerPorts, &head, port, memory_order_release, memory_order_relaxed));
			tlWorkerLoopPort = port;
		} else {
			/* Register in the wake registry — the IOCP mirror of POSIX's
			 * msSelectorRegister(gDispatcher->selector, <main channel wake fd>, …) in the
			 * #else branch below. */
			LONG idx = InterlockedIncrement(&gWakeIocpCount) - 1;
			if (idx >= 0 && idx < MS_WAKE_IOCP_MAX) {
				gWakeIocps[idx] = gDispatcher->iocp;
			}
		}
		msCallSoonProc = msDispatcherCallSoon;
		msArmExitDrain();
	}
	return gDispatcher;
}

static HANDLE msFirstLoopIocp(void) {
	LONG n = InterlockedCompareExchange(&gWakeIocpCount, 0, 0);
	return n > 0 ? gWakeIocps[0] : NULL;
}

static HANDLE msLoopPortOf(void* queue) {
	return queue != NULL ? ((msWorkerLoopPort*)queue)->iocp : msFirstLoopIocp();
}

/* A message for a worker's port is pending pool work until that worker ran it, as a POSIX
 * worker channel's message is (msChannelCount). */
static void msPostToLoop(void* queue, HANDLE iocp, msCompletionMsg* msg) {
	msWorkerLoopPort* port = (msWorkerLoopPort*)queue;
	if (port != NULL) msPoolPendingAdd(1);
	PostQueuedCompletionStatus(iocp, 0, 0, (LPOVERLAPPED)msg);
	if (port == NULL) return;
	if (port == tlWorkerLoopPort) tlOwnLoopWoken = true;
	else msPoolWakeWorker(port->schedId);
}

/* Init the cross-thread wake channel early — called by msActorRegister before
 * any actor send can happen. POSIX opens the self-pipe + MPSC queue here
 * (pthread_once); on Windows creating the dispatcher is what registers the
 * wake port, so this is the same contract ("after this returns, a wake from
 * any thread has a target") spelled in IOCP terms. Name kept because actor.h
 * declares one symbol for both platforms. */
void msEnsureWakePipe(void) {
	if (!msIsPoolWorker) (void)msGetDispatcher();
}

/* Wake the event loop(s) from another thread — the IOCP twin of POSIX's 1-byte
 * write to the wake pipe: post to EVERY registered port, because any loop may
 * be the one blocked. lpOverlapped = NULL is the wake itself — the same
 * primitive Amendment B's IOCP engine-wake arm uses (msIoEngineWake,
 * engineIOCP.c) — and the drain in msRunOnce skips NULL entries the same way
 * the engine poll does. One syscall per loop, no allocation: the POSIX wake
 * cost. */
void msActorWakeEventLoop(void) {
	LONG n = InterlockedCompareExchange(&gWakeIocpCount, 0, 0);
	if (n > MS_WAKE_IOCP_MAX) n = MS_WAKE_IOCP_MAX;
	for (LONG i = 0; i < n; i++) {
		HANDLE h = gWakeIocps[i];
		if (h != NULL) PostQueuedCompletionStatus(h, 0, 0, NULL);
	}
}

/* No wake FD exists on Windows — the loop is woken through the IOCP above, not
 * through a pollable descriptor. Same -1 contract as msGetDispatcherSelectorFd
 * on Windows (below) and the wasm/emcc dispatchers, so callers that register
 * the fd in their own selector skip it. */
int32_t msGetWakePipeFd(void) { return -1; }

/* Called from the spawn submit sites (thread.h) on the OWNER thread: ensure
 * the scheduler-0 loop's port exists BEFORE a worker can complete into it —
 * channel-exists-before-visible, the Windows twin of the submit-time
 * discipline Amendment G applies to the completion ref. POSIX needs no
 * counterpart: its completion channel is the process-global MPSC, created
 * lazily by any thread's push. Worker-guarded: a nested spawn from a pool
 * worker must not mint a worker-local port nobody drains — its children's
 * completions route to registry entry 0 via msCompletionQueuePushOwned's fallback,
 * exactly like POSIX's global queue. */
void msEnsureLoopChannel(void) {
	if (!msIsPoolWorker) (void)msGetDispatcher();
}

/* Owned path: the owner-thread submit ref (Amendment G, MS_FUTURE_SUBMIT_REF)
 * already holds the future across the worker's publish and this post, and the
 * IOCP drain in msRunOnce releases it right after msFutureFireCallbacks — a ref
 * here would double-count against that single release.
 *
 * A thread that owns no dispatcher (a pool worker) posts to registry entry 0,
 * the scheduler-0 main loop in every PARALOCK topology. Completing inline
 * instead calls msFutureComplete/msFutureFail, which hit the finished-guard
 * the worker's Step-1 publish already set: callbacks never fire and async
 * steppers hang (Amendment A / I15). */
void msCompletionQueuePushOwned(void* fut, bool isFail, void* error) {
	if (msCompletionOnActor(fut)) return;
	void* queue = ((msFutureBase*)fut)->completionQueue;
	HANDLE iocp = msLoopPortOf(queue);
	if (iocp == NULL) {
		if (isFail) msFutureFail(fut, error);
		else msFutureComplete(fut, NULL);
		return;
	}
	msCompletionMsg* msg = (msCompletionMsg*)msMemAlloc(sizeof(msCompletionMsg));
	msg->fut = fut;
	msg->value = NULL;
	msg->isFail = isFail;
	msg->error = error;
	msg->kind = 0;
	msPostToLoop(queue, iocp, msg);
}

/* Amendment H (Windows): deferred closure-env release — same kind=-3 message
 * msPostEnvRelease posts, reached through the queue-named API thread.h calls
 * under MS_FUTURE_SUBMIT_REF. */
void msCompletionQueuePushEnvRelease(void* env, void* ownerQueue) {
	HANDLE iocp = msLoopPortOf(ownerQueue);
	if (iocp == NULL) {
		msDecrefAny(env);
		return;
	}
	msCompletionMsg* msg = (msCompletionMsg*)msMemAlloc(sizeof(msCompletionMsg));
	msg->fut = NULL;
	msg->value = env;
	msg->isFail = false;
	msg->error = NULL;
	msg->kind = -3;
	msPostToLoop(ownerQueue, iocp, msg);
}

/* Amendment H on Windows: deferred future releases ride the same IOCP as
 * completions, one kind=-2 message per future (POSIX chains them through the
 * MPSC; the IOCP has no chaining, so one post each). The drain decrefs on the
 * loop thread, serializing with the drain's own decref. */
void msCompletionQueuePushReleaseBatch(void** futs, int count) {
	if (count <= 0) return;
	for (int i = 0; i < count; i++) {
		if (futs[i] == NULL) continue;
		msRefuseActorOwnedOnChannel(futs[i], "a deferred release");
		void* queue = ((msFutureBase*)futs[i])->completionQueue;
		HANDLE iocp = msLoopPortOf(queue);
		if (iocp == NULL) {
			/* No loop exists yet — single-threaded process, inline decref is safe. */
			msFutureDrcDestroy(futs[i]);
			continue;
		}
		msCompletionMsg* msg = (msCompletionMsg*)msMemAlloc(sizeof(msCompletionMsg));
		msg->fut = NULL;
		msg->value = futs[i];
		msg->isFail = false;
		msg->error = NULL;
		msg->kind = -2;
		msPostToLoop(queue, iocp, msg);
	}
}

/* A failed future noted off its owner thread rides the IOCP as kind=-4; the loop
 * thread adopts it behind the mailbox release the same poster queues next. */
void msCompletionQueuePushOrphanNote(void* fut) {
	msRefuseActorOwnedOnChannel(fut, "an orphan note");
	void* queue = ((msFutureBase*)fut)->completionQueue;
	HANDLE iocp = msLoopPortOf(queue);
	if (iocp == NULL) {
		fputs("internal: orphan note posted with no loop to adopt it\n", stderr);
		abort();
	}
	msCompletionMsg* msg = (msCompletionMsg*)msMemAlloc(sizeof(msCompletionMsg));
	msg->fut = NULL;
	msg->value = fut;
	msg->isFail = false;
	msg->error = NULL;
	msg->kind = -4;
	msPostToLoop(queue, iocp, msg);
}

static void msIocpDispatchMsg(msCompletionMsg* msg) {
	if (msg->kind == -4) {
		msAdoptOrphanFailure(msg->value);
	} else if (msg->kind == -3) {
		msReleaseEnvOnLoop(msg->value);
	} else if (msg->kind == -2) {
		if (msg->value != NULL) msFutureDrcDestroy(msg->value);
	} else if (msg->kind == -1 || msg->kind == 0) {
		if (msg->fut != NULL) {
			msFutureEndLend((msFutureBase*)msg->fut);
			msFutureFireCallbacks((msFutureBase*)msg->fut);
			msFutureDrcDestroy(msg->fut);
		}
	} else {
		msErrorf("internal: unknown completion kind %d\n", (int)msg->kind);
		abort();
	}
	msMemFree(msg);
}

static MS_THREAD_LOCAL msIocpEntryFn gIocpEngineEntry = NULL;

HANDLE msDispatcherShareIocp(msIocpEntryFn engineEntry) {
	gIocpEngineEntry = engineEntry;
	return msGetDispatcher()->iocp;
}

void msDispatcherCompleteEntry(const OVERLAPPED_ENTRY* entry) {
	if (entry->lpCompletionKey == MS_IOCP_ENGINE_KEY) {
		if (gIocpEngineEntry == NULL) {
			msErrorf("internal: IO engine completion on a thread with no IO engine\n");
			abort();
		}
		gIocpEngineEntry(entry);
	} else if (entry->lpOverlapped != NULL) {
		if (tlWorkerLoopPort != NULL) gWorkerTakenWork++;
		msIocpDispatchMsg((msCompletionMsg*)entry->lpOverlapped);
	}
}

bool msCompletionQueueDrain(void) {
	if (gDispatcher == NULL || gDispatcher->iocp == NULL) return false;
	bool didWork = false;
	OVERLAPPED_ENTRY entries[64];
	ULONG count = 0;
	while (GetQueuedCompletionStatusEx(gDispatcher->iocp, entries, 64, &count, 0, FALSE)) {
		for (ULONG i = 0; i < count; i++) {
			if (entries[i].lpOverlapped == NULL) continue;
			didWork = true;
			msDispatcherCompleteEntry(&entries[i]);
		}
	}
	return didWork;
}

/* Pool shutdown, after every worker has joined: the main thread is the only thread left, so it
 * runs what was still queued for a worker's loop. An io completion still on a port has no engine
 * left to finish it. */
bool msCompletionQueueDrainAll(void) {
	bool didWork = msCompletionQueueDrain();
	for (msWorkerLoopPort* port = atomic_load_explicit(&gWorkerPorts, memory_order_acquire); port != NULL; port = port->nextWorker) {
		OVERLAPPED_ENTRY entries[64];
		ULONG count = 0;
		while (GetQueuedCompletionStatusEx(port->iocp, entries, 64, &count, 0, FALSE)) {
			for (ULONG i = 0; i < count; i++) {
				if (entries[i].lpOverlapped == NULL || entries[i].lpCompletionKey == MS_IOCP_ENGINE_KEY) continue;
				didWork = true;
				gWorkerTakenWork++;
				msIocpDispatchMsg((msCompletionMsg*)entries[i].lpOverlapped);
			}
		}
		if (port->timers.live == 0 && port->timers.len > 0) (void)msProcessTimersIn(gDispatcher, &port->timers, &didWork);
	}
	return didWork;
}

void* msLoopCompletionQueue(void) { return tlWorkerLoopPort; }
bool msWorkerLoopPump(void) {
	if (tlWorkerLoopPort == NULL) return false;
	const msTaskFrame* frame = msPoolFrameSwap(NULL);
	msActor* actor = msActorStepOut();
	bool didWork = msCompletionQueueDrain();
	if (tlWorkerLoopPort->timers.len > 0) (void)msProcessTimers(gDispatcher, &didWork);
	msProcessCallbacks(gDispatcher, &didWork);
	msFutureReleaseFlush();
	msSettleWorkerWork();
	msActorStepBack(actor);
	msPoolFrameSwap(frame);
	return didWork;
}
bool msWorkerLoopPending(void) { return msLoopHasReadyWork(); }
int msWorkerTimerDelayMs(void) {
	if (tlWorkerLoopPort == NULL || tlWorkerLoopPort->timers.len == 0) return -1;
	return msNextTimerDelayMs();
}
void msDispatcherWatchIoEngine(int engineFd, msIoPollFn poll) {
	(void)engineFd;
	if (msIsPoolWorker) msIoEnginePollFn = poll;
}
static msTimerHeap* msThreadTimers(void) {
	if (!msIsPoolWorker) return &gTimers;
	if (tlWorkerLoopPort == NULL) (void)msGetDispatcher();
	return &tlWorkerLoopPort->timers;
}

#else
/* POSIX: MPSC queue for cross-thread completion + wake-only self-pipe.
 * Pony parity: lock-free queue replaces pipe for data delivery (100x faster).
 * The pipe now carries only 1-byte wake signals (no framing issues). */

#include "runtime/actor/mailbox.h"

/* A loop's completion channel: the MPSC its drain pops and the wake-only
 * self-pipe its selector watches. The main thread owns gMainChannel and every
 * pool worker that publishes a future owns one of its own, so a future's
 * callbacks run on the thread whose code published it (ULTRALOCK A1). */
typedef struct msLoopChannel {
	msMpscQueue queue;
	int wake[2];
	msTimerHeap timers;
	int workerSchedId;
	struct msLoopChannel* nextWorker;
} msLoopChannel;

static msLoopChannel gMainChannel = { .wake = {-1, -1} };
static bool gCompletionQueueInited = false;
static pthread_once_t gQueueOnce = PTHREAD_ONCE_INIT;
static _Thread_local msLoopChannel* tlWorkerChannel = NULL;
static _Atomic(msLoopChannel*) gWorkerChannels = NULL;

static void msLoopChannelOpen(msLoopChannel* c) {
	if (c->wake[0] < 0) {
		if (msPipeCloexec(c->wake) != 0) { c->wake[0] = -1; c->wake[1] = -1; }
		for (int i = 0; i < 2 && c->wake[0] >= 0; i++) {
			fcntl(c->wake[i], F_SETFL, fcntl(c->wake[i], F_GETFL) | O_NONBLOCK);
		}
	}
	msMpscInit(&c->queue);
}

static void msInitQueueOnce(void) {
	msArmExitDrain();
	msLoopChannelOpen(&gMainChannel);
	gCompletionQueueInited = true;
}
void msEnsureWakePipe(void);

/* The channel of the calling thread's loop. A pool worker opens its own the
 * first time it publishes a future or runs a loop, and pumps it in every wait
 * (msWorkerLoopPump).
 *
 * Worker channels are never freed: a future a serving thread published may be
 * released into its channel from any thread at any time, so the channel lives
 * as long as the process, reachable from gWorkerChannels for the shutdown drain. */
static msLoopChannel* msThreadChannel(void) {
	msEnsureWakePipe();
	if (!msIsPoolWorker) return &gMainChannel;
	if (tlWorkerChannel == NULL) {
		msLoopChannel* c = (msLoopChannel*)msMemAlloc0(sizeof(msLoopChannel));
		c->wake[0] = c->wake[1] = -1;
		c->workerSchedId = msPoolWorkerSchedId;
		msLoopChannelOpen(c);
		msLoopChannel* head = atomic_load_explicit(&gWorkerChannels, memory_order_relaxed);
		do {
			c->nextWorker = head;
		} while (!atomic_compare_exchange_weak_explicit(&gWorkerChannels, &head, c, memory_order_release, memory_order_relaxed));
		tlWorkerChannel = c;
		if (gDispatcher != NULL && gDispatcher->selector != NULL) {
			msSelectorRegister(gDispatcher->selector, c->wake[0], MS_EVENT_READ, NULL);
		}
	}
	return tlWorkerChannel;
}

void* msLoopCompletionQueue(void) {
	return msIsPoolWorker ? msThreadChannel() : NULL;
}

static msTimerHeap* msThreadTimers(void) {
	return msIsPoolWorker ? &msThreadChannel()->timers : &gTimers;
}

static msLoopChannel* msChannelOf(void* queue) {
	msEnsureWakePipe();
	return queue != NULL ? (msLoopChannel*)queue : &gMainChannel;
}

static void msChannelCount(msLoopChannel* c, int32_t messages) {
	if (c != &gMainChannel) msPoolPendingAdd(messages);
}

static bool msChannelIsOwn(msLoopChannel* c) {
	if (c == tlWorkerChannel) return true;
	return c == &gMainChannel && !msIsPoolWorker
		&& atomic_load_explicit(&msLoopThread, memory_order_relaxed) == msLockedSelf();
}

static void msChannelWake(msLoopChannel* c) {
	if (msChannelIsOwn(c)) {
		tlOwnLoopWoken = true;
		return;
	}
	if (c->wake[1] >= 0) {
		char b = 1;
		(void)write(c->wake[1], &b, 1);
	}
	if (c != &gMainChannel && c != tlWorkerChannel) msPoolWakeWorker(c->workerSchedId);
}

/* Push a future completion to the MPSC queue + wake the selector, from a
 * worker thread; the dispatcher drains the queue and fires callbacks. No incref
 * here: the owner thread already took the queue's in-flight ref at submit time (msSpawn /
 * msSpawnInto / msAwaitGroupSetDoneFut), before the future could become
 * visible-as-finished. That ordering closes the publish->push UAF window —
 * the worker publishes `finished` then pushes, and between those an owner
 * observing `finished` could free the future before a push-time incref ran.
 * The submit-time ref makes the owner's msDecRefIsLast see rc>=1 (not last),
 * so it can't free until the dispatcher drain's msFutureDrcDestroy runs. */
void msCompletionQueuePushOwned(void* fut, bool isFail, void* error) {
    if (msCompletionOnActor(fut)) return;
    msLoopChannel* c = msChannelOf(((msFutureBase*)fut)->completionQueue);
    msMessage* msg = msMsgAlloc(/*kind=*/isFail ? -1 : 0, /*replyFut=*/fut);
    msMsgSetPtr(msg, 0, error);
    msChannelCount(c, 1);
    msMpscPush(&c->queue, msg);
    /* Always wake — no amortization. Two writers (actor send + spawn completion)
     * sharing one flag caused missed wakes and 500ms selector stalls. The wake
     * pipe absorbs duplicates (64KB buffer, 1 byte each, drained in bulk). */
    msChannelWake(c);
}

/* Amendment H: batch release — push N deferred decrefs as a chain with one
 * atomic exchange (msMpscPushChain). Called by msFutureReleaseFlush at batch
 * boundaries. Each message has kind=-2 (release: decref only, no callback).
 * The dispatcher drain processes them single-threaded, serializing with the
 * drain decref — no race on the rc field, no atomic needed. */
void msCompletionQueuePushReleaseBatch(void** futs, int count) {
    int i = 0;
    while (i < count) {
        if (futs[i] == NULL) { i++; continue; }
        void* queue = ((msFutureBase*)futs[i])->completionQueue;
        msMessage* first = NULL;
        msMessage* last = NULL;
        int32_t messages = 0;
        for (; i < count && (futs[i] == NULL || ((msFutureBase*)futs[i])->completionQueue == queue); i++) {
            if (futs[i] == NULL) continue;
            msRefuseActorOwnedOnChannel(futs[i], "a deferred release");
            msMessage* msg = msMsgAlloc(/*kind=*/-2, /*replyFut=*/futs[i]);
            messages++;
            if (last != NULL) {
                atomic_store_explicit(&last->next, msg, memory_order_relaxed);
            } else {
                first = msg;
            }
            last = msg;
        }
        msLoopChannel* c = msChannelOf(queue);
        msChannelCount(c, messages);
        msMpscPushChain(&c->queue, first, last);
        msChannelWake(c);
    }
}

/* A failed future noted off its owner thread: the owner adopts it (kind=-4) before the
 * release the poster queues behind it, so the in-flight ref still holds the future. */
__attribute__((noinline)) static void msChannelPostOne(void* queue, int32_t kind, void* p) {
    msLoopChannel* c = msChannelOf(queue);
    msMessage* msg = msMsgAlloc(kind, /*replyFut=*/p);
    msChannelCount(c, 1);
    msMpscPush(&c->queue, msg);
    msChannelWake(c);
}

void msCompletionQueuePushOrphanNote(void* fut) {
    msRefuseActorOwnedOnChannel(fut, "an orphan note");
    msChannelPostOne(((msFutureBase*)fut)->completionQueue, /*kind=*/-4, fut);
}

void msCompletionQueuePushEnvRelease(void* env, void* ownerQueue) {
    if (env == NULL) return;
    msChannelPostOne(ownerQueue, /*kind=*/-3, env);
}

/* Ensure wake pipe + MPSC queue are initialized (called by actor init).
 * Separate from msGetDispatcher because actors may send messages before
 * any await/event-loop code runs — the wake pipe must exist for those
 * early sends to signal correctly. */
void msEnsureWakePipe(void) {
    pthread_once(&gQueueOnce, msInitQueueOnce);
}

/* Get the read end of the wake pipe fd.
 * Used by HTTP async event loops to register with their own selector,
 * so spawn completions can wake the HTTP selector (not just the dispatcher's). */
int32_t msGetWakePipeFd(void) {
    return msThreadChannel()->wake[0];
}

/* Wake event loop from another thread (Pony-style: unpark scheduler).
 * Used by actor subsystem when scheduling work on the main thread.
 * Always writes (no amortization) — same rationale as msCompletionQueuePushOwned. */
void msActorWakeEventLoop(void) {
    msChannelWake(&gMainChannel);
}

/* Drain all pending completions from the MPSC queue.
 * Fires callbacks on the dispatcher thread (correct thread for async steppers). */
static bool msChannelDrain(msLoopChannel* c) {
    bool didWork = false;
    msMessage* msg;
    while ((msg = msMpscPop(&c->queue)) != NULL) {
        if (c != &gMainChannel) gWorkerTakenWork++;
        void* fut = msg->replyFuture;
        /* Don't free msg — it's the queue's new tail/stub (Vyukov MPSC invariant).
         * It gets freed on the NEXT pop when a newer message takes its place. */
        if (msg->kind == -3) {
            /* Deferred env release — decref only, no callback.
             * Pushed by spawn workers to avoid cross-thread rc races on closure
             * environments. Processed single-threaded on the dispatcher.
             * TypeInfo.destroyFn handles $up (dollarup_) decref — generated by
             * destructorLifting when $up is typed as Ref<parentEnvType>. */
            msReleaseEnvOnLoop(fut);
        } else if (msg->kind == -2) {
            /* Amendment H: deferred release — decref only, no callback.
             * Both this and the drain decref run on the dispatcher thread. */
            if (fut != NULL) msFutureDrcDestroy(fut);
        } else if (msg->kind == -4) {
            msAdoptOrphanFailure(fut);
        } else if (msg->kind != -1 && msg->kind != 0) {
            msErrorf("internal: unknown completion kind %d\n", (int)msg->kind);
            abort();
        } else if (fut != NULL) {
            /* Fire callbacks for BOTH success and failure — the worker pre-set
             * value/error/failed/finished (Step 1), mirroring the Windows IOCP path.
             * msFutureFail here would hit its finished-guard and strand async
             * steppers awaiting a failed spawn (I15). Every isFail producer MUST
             * pre-set failed/error/finished before pushing. */
            msFutureEndLend((msFutureBase*)fut);
            msFutureFireCallbacks((msFutureBase*)fut);
            msFutureDrcDestroy(fut);  /* release the queue's in-flight ref (paired with push incref) */
        }
        didWork = true;
    }
    return didWork;
}

/* Each channel has one consumer, its owner: a pool worker never pops the main
 * channel beside the main thread. */
bool msCompletionQueueDrain(void) {
    msEnsureWakePipe();
    if (msIsPoolWorker) return tlWorkerChannel != NULL && msChannelDrain(tlWorkerChannel);
    return msChannelDrain(&gMainChannel);
}

/* A push into the thread's own channel sends no wake (msChannelWake), so a worker
 * reads its channel before it parks. */
bool msWorkerLoopPending(void) {
    if (tlWorkerChannel != NULL
        && atomic_load_explicit(&tlWorkerChannel->queue.tail->next, memory_order_acquire) != NULL) return true;
    return msLoopHasReadyWork();
}

bool msWorkerLoopPump(void) {
    bool io = msWorkerIoPending();
    if (tlWorkerChannel == NULL && !io) return false;
    const msTaskFrame* frame = msPoolFrameSwap(NULL);
    msActor* actor = msActorStepOut();
    bool didWork = io && msWorkerEnginePoll(0) > 0;
    if (tlWorkerChannel != NULL) {
        char buf[64];
        while (read(tlWorkerChannel->wake[0], buf, sizeof(buf)) > 0) {}
        if (msChannelDrain(tlWorkerChannel)) didWork = true;
        if (tlWorkerChannel->timers.len > 0) (void)msProcessTimers(msGetDispatcher(), &didWork);
    }
    if (gDispatcher != NULL) msProcessCallbacks(gDispatcher, &didWork);
    msFutureReleaseFlush();
    msSettleWorkerWork();
    msActorStepBack(actor);
    msPoolFrameSwap(frame);
    return didWork;
}

int msWorkerTimerDelayMs(void) {
    if (tlWorkerChannel == NULL || tlWorkerChannel->timers.len == 0) return -1;
    return msNextTimerDelayMs();
}

/* Pool shutdown, after every worker has joined: the main thread is the only
 * thread left, so it drains what was still queued for a serving thread's loop. */
bool msCompletionQueueDrainAll(void) {
    bool didWork = msCompletionQueueDrain();
    for (msLoopChannel* c = atomic_load_explicit(&gWorkerChannels, memory_order_acquire); c != NULL; c = c->nextWorker) {
        if (msChannelDrain(c)) didWork = true;
        if (c->timers.live == 0 && c->timers.len > 0) (void)msProcessTimersIn(gDispatcher, &c->timers, &didWork);
    }
    return didWork;
}

/* Thread destruction: this thread's dispatcher. Process-wide state (timers, wake pipe,
 * completion queue) stays for msDestroyDispatcher. Callbacks still queued keep it alive. */
static void msDispatcherThreadDestroy(void) {
	msDispatcher* d = gDispatcher;
	if (d == NULL || msDequeLen(&d->callbacks) > 0) return;
	msMemFree(d->callbacks.items);
	if (d->selector != NULL) msSelectorDestroy(d->selector);
	msMemFree(d);
	gDispatcher = NULL;
}

msDispatcher* msGetDispatcher(void) {
	if (gDispatcher == NULL) {
		if (!msIsPoolWorker) msClaimLoopThread();
		gDispatcher = (msDispatcher*)msMemAlloc0(sizeof(msDispatcher));
		msOnThreadDestruction(msDispatcherThreadDestroy);
		gDispatcher->selector = msSelectorCreate();
		msEnsureWakePipe();
		msLoopChannel* c = msIsPoolWorker ? tlWorkerChannel : &gMainChannel;
		if (gDispatcher->selector && c != NULL) {
			msSelectorRegister(gDispatcher->selector, c->wake[0], MS_EVENT_READ, NULL);
		}
		msCallSoonProc = msDispatcherCallSoon;
		msArmExitDrain();
	}
	return gDispatcher;
}

static MS_THREAD_LOCAL int msIoEngineFd = -1;

void msDispatcherWatchIoEngine(int engineFd, msIoPollFn poll) {
	if (msIsPoolWorker) {
		msIoEnginePollFn = poll;
		return;
	}
	if (engineFd < 0) return;
	msDispatcher* d = msGetDispatcher();
	if (d->selector == NULL) return;
	if (msSelectorRegister(d->selector, engineFd, MS_EVENT_READ, NULL) < 0) {
		msErrorf("internal: the dispatcher selector cannot watch the io engine fd %d: %s\n", engineFd, strerror(errno));
		abort();
	}
	msIoEngineFd = engineFd;
	msIoEnginePollFn = poll;
}

#endif /* _WIN32 */

/* Check if dispatcher exists (without creating one) */
bool msHasDispatcher(void) {
	return gDispatcher != NULL;
}

/* Expose the dispatcher's selector fd (kqueue/epoll). Returns -1 when no
 * dispatcher is initialized or the backend has no fd (poll/Windows). Used
 * by I/O engine to chain-poll the dispatcher's selector with its own. */
int msGetDispatcherSelectorFd(void) {
#ifdef _WIN32
	/* Windows dispatcher uses IOCP, not a selector with an fd. */
	return -1;
#else
	if (gDispatcher == NULL || gDispatcher->selector == NULL) return -1;
	return msSelectorGetFd(gDispatcher->selector);
#endif
}

/* ===== Timer Heap (binary min-heap on finishAtMs) ===== */

static void msTimerHeapGrow(msTimerHeap* h) {
	int newCap = h->cap == 0 ? 8 : h->cap * 2;
	h->data = (msTimer*)msRealloc(h->data, h->cap * sizeof(msTimer), newCap * sizeof(msTimer));
	h->cap = newCap;
}

static void msTimerSiftUp(msTimerHeap* h, int i) {
	while (i > 0) {
		int parent = (i - 1) / 2;
		if (h->data[parent].finishAtMs <= h->data[i].finishAtMs) break;
		msTimer tmp = h->data[parent];
		h->data[parent] = h->data[i];
		h->data[i] = tmp;
		i = parent;
	}
}

static void msTimerSiftDown(msTimerHeap* h, int i) {
	int n = h->len;
	while (1) {
		int smallest = i;
		int left = 2 * i + 1;
		int right = 2 * i + 2;
		if (left < n && h->data[left].finishAtMs < h->data[smallest].finishAtMs)
			smallest = left;
		if (right < n && h->data[right].finishAtMs < h->data[smallest].finishAtMs)
			smallest = right;
		if (smallest == i) break;
		msTimer tmp = h->data[smallest];
		h->data[smallest] = h->data[i];
		h->data[i] = tmp;
		i = smallest;
	}
}

static void msTimerPush(msTimerHeap* h, msTimer t) {
	if (h->len >= h->cap) msTimerHeapGrow(h);
	h->data[h->len] = t;
	msTimerSiftUp(h, h->len);
	h->len++;
}

static msTimer msTimerPop(msTimerHeap* h) {
	assert(h->len > 0);
	msTimer min = h->data[0];
	h->len--;
	if (h->len > 0) {
		h->data[0] = h->data[h->len];
		msTimerSiftDown(h, 0);
	}
	return min;
}

/* ===== Event Loop Functions ===== */

/* Standard reference processTimers pattern
 * Pop expired timers, complete their futures.
 * Returns ms until next timer (+1 margin like standard reference), or -1 if no timers. */
static int msTimerDelayFrom(msTimerHeap* heap, int64_t now) {
	msTimerLock();
	int64_t nextAt = heap->live > 0 ? heap->data[0].finishAtMs : -1;
	msTimerUnlock();
	if (nextAt >= 0) {
		int64_t diff = nextAt - now;
		return (int)(diff > 0 ? diff : 0); /* No margin — step 3 re-processes timers after poll */
	}
	return -1; /* no timers */
}

static int msProcessTimersIn(msDispatcher* d, msTimerHeap* heap, bool* didWork) {
	int64_t now = msMonoTimeMs();
	for (;;) {
		msTimerLock();
		if (heap->len == 0 || (heap->data[0].finishAtMs > now && heap->live > 0)) {
			msTimerUnlock();
			break;
		}
		msTimer t = msTimerPop(heap);
		/* An actor's stop cancels this entry under this lock before it drops the future,
		 * so the future is written here and never after the unlock. */
		if (t.fut != NULL && t.actorJob && !t.cancelled) atomic_store_explicit(&((msFutureBase*)t.fut)->finished, true, memory_order_release);
		/* Re-arm an interval BEFORE releasing the lock so a callback calling
		 * clearInterval(id) finds the next entry in the heap and can cancel it;
		 * the re-armed entry inherits the env reference, so no extra
		 * incref/release pairs. */
		if (t.periodMs > 0 && !t.cancelled && t.cb.fn != NULL) {
			msTimer next = t;
			next.finishAtMs = now + t.periodMs;
			msTimerPush(heap, next);
		} else if (!t.cancelled) {
			heap->live--;
			if (heap != &gTimers) gWorkerTakenWork++;
			if (t.group != NULL) msAwaitGroupExpire(t.group);
		}
		msTimerUnlock();
		*didWork = true;
		/* Everything below runs WITHOUT the lock: a timer callback may arm or
		 * cancel timers, and the spinlock is not reentrant. */
		if (t.fut != NULL && t.actorJob) {
			if (t.cancelled) {
				msActorJobAbandon(t.cb.env);
			} else {
				msNotifyFutureComplete();
				msActorJobEnvIdle(t.cb.env);
				msActorJobFire(t.cb.env);
			}
		} else if (t.fut != NULL) {
			msFutureCompleteVoid(t.fut);
			msFutureDrcDestroy(t.fut);
		} else if (t.cancelled || t.cb.fn == NULL) {
			if (__builtin_expect(t.actorJob, 0)) msActorJobAbandon(t.cb.env);
			else msReleaseEnvOnLoop(t.cb.env);
			continue;
		} else if (__builtin_expect(t.actorJob, 0)) {
			if (t.periodMs > 0) msActorJobTick(t.cb.env);
			else msActorJobFire(t.cb.env);
		} else {
			((void(*)(void*))t.cb.fn)(t.cb.env);
			/* An interval's env rides its re-armed entry; only a one-shot releases. */
			if (t.periodMs == 0) msReleaseEnvOnLoop(t.cb.env);
		}
		if (d != NULL) msProcessCallbacks(d, didWork);
	}
	return msTimerDelayFrom(heap, now);
}

int msProcessTimers(msDispatcher* d, bool* didWork) {
	return msProcessTimersIn(d, msThreadTimers(), didWork);
}

int msNextTimerDelayMs(void) {
	return msTimerDelayFrom(msThreadTimers(), msMonoTimeMs());
}

/* Standard reference processPendingCallbacks pattern
 * Drain ALL pending callbacks (enables eager resume of pre-resolved chains) */
void msProcessCallbacks(msDispatcher* d, bool* didWork) {
	while (msDequeLen(&d->callbacks) > 0) {
		msClosure cb = msDequePop(&d->callbacks);
		((void(*)(void*))cb.fn)(cb.env);
		*didWork = true;
	}
}

/* The one question every loop asks before it sleeps (a worker's condvar, an I/O engine poll, the
 * host's next delay): it drops the amortized actor wake, so a send after it wakes the sleeper. */
bool msLoopHasReadyWork(void) {
	if (tlOwnLoopWoken) {
		tlOwnLoopWoken = false;
		return true;
	}
	if (gDispatcher != NULL && msDequeLen(&gDispatcher->callbacks) > 0) return true;
	msActorPollFn ready = atomic_load_explicit(&msActorParkReadyHook, memory_order_acquire);
	return ready != NULL && ready();
}

int msAdjustTimeout(msDispatcher* d, int pollTimeout, int nextTimerMs) {
	(void)d;
	if (msLoopHasReadyWork()) return 0;
	/* Cap to actor idle timeout if set (ensures idle scan fires on time) */
	if (msActorIdleCapMs > 0 && (pollTimeout < 0 || msActorIdleCapMs < pollTimeout)) {
		pollTimeout = msActorIdleCapMs;
	}
#if MS_HEAP_THREADS
	pollTimeout = msHeapIdleWaitMs(pollTimeout);
#endif
	/* No timers → use poll timeout as-is */
	if (nextTimerMs < 0) return pollTimeout;
	/* Use the smaller of poll timeout and next timer */
	if (pollTimeout < 0) return nextTimerMs;
	return nextTimerMs < pollTimeout ? nextTimerMs : pollTimeout;
}

/* Standard reference runOnce pattern */
static bool msRunOnceIn(int timeoutMs);

bool msRunOnce(int timeoutMs) {
	const msTaskFrame* frame = msPoolFrameSwap(NULL);
	msActor* actor = msActorStepOut();
	bool didWork = msRunOnceIn(timeoutMs);
	msActorStepBack(actor);
	msPoolFrameSwap(frame);
	return didWork;
}

static bool msRunOnceIn(int timeoutMs) {
	msDispatcher* d = msGetDispatcher();
	bool didWork = false;

	/* Step 1: Process expired timers unless callbacks are pending (Step 2's
	 * timeout is then 0 and Step 3 runs them ahead of the timers) */
	int nextTimer = msDequeLen(&d->callbacks) == 0 ? msProcessTimers(d, &didWork) : -1;

	/* Step 1b: Drain actor mailboxes FIRST — actors may re-enqueue and write
	 * to the wake pipe. Processing them before the selector ensures the
	 * selector sees any pending wake bytes from re-enqueue, avoiding a
	 * 500ms stall when actor batches overflow. */
	msActorPollFn actorPoll = atomic_load_explicit(&msActorPollHook, memory_order_acquire);
	if (actorPoll != NULL) {
		bool actorWork = actorPoll();
		didWork = actorWork || didWork;
	}

	/* Step 2: Poll for cross-thread completions + I/O events */
	if (tlOwnLoopWoken) {
		tlOwnLoopWoken = false;
		didWork = true;
	}
	/* A turn that ran work polls without waiting, so only a turn about to sleep asks (and drops the wake token). */
#if MS_HEAP_THREADS
	msHeapReturnUnused();
#endif
	int adj = didWork ? 0 : msAdjustTimeout(d, timeoutMs, nextTimer);
#ifdef _WIN32
	/* Windows: IOCP — drain thread-pool completions (and future I/O engine completions).
	 * Worker already set value + finished (Step 1, see thread.h:99-103); main thread
	 * just fires callbacks (Step 2). Using msFutureComplete/msFutureFail here would
	 * hit the finished-guard and skip callbacks — leaving async steppers stuck. */
	if (d->iocp != NULL) {
		OVERLAPPED_ENTRY entries[64];
		ULONG count = 0;
		/* POSIX parity: its selector poll uses `didWork ? 0 : adj` — zero wait
		 * when this tick already ran work (Step 1b drained actor mailboxes and
		 * completed futures an msWaitFor spinner is polling). Without this,
		 * every poll-style wait pays the full GetQueued timeout AFTER its
		 * future resolved — 15.6ms per iteration at default timer resolution
		 * (probed: actor CALL loop measured 64 it/s vs ~20k it/s with the fix
		 * path; a 100k-iteration CALL program went from ~26 min to ~1 s). */
		DWORD waitMs = didWork ? 0 : (DWORD)(adj >= 0 ? adj : 500);
		BOOL ok = GetQueuedCompletionStatusEx(d->iocp, entries, 64, &count, waitMs, FALSE);
		if (ok) {
			for (ULONG i = 0; i < count; i++) {
				/* NULL = a cross-thread wake (msActorWakeEventLoop - the same
				 * Amendment B IOCP-arm primitive msIoEngineWake uses). Nothing
				 * to dispatch; engineIOCP.c's poll skips these identically.
				 * Counted as work, as POSIX counts a ready wake pipe: wakes
				 * share the port with completions and can fill a whole batch
				 * ahead of them, so a wake-only batch is not an idle loop. */
				didWork = true;
				msDispatcherCompleteEntry(&entries[i]);
			}
		}
	} else if (adj > 0 && msDequeLen(&d->callbacks) == 0) {
		msSleepMs(adj);
	}
#else
	/* POSIX: pre-poll MPSC drain + selector poll + post-poll drain.
	 * Completions arrive via lock-free MPSC queue (not pipe). The wake pipe
	 * only carries 1-byte signals to unblock the selector. */
	int wakeFd = msThreadChannel()->wake[0];
	if (msCompletionQueueDrain()) didWork = true;  /* pre-poll: process without blocking */
	if (d->selector != NULL) {
		msReadyEvent readyBuf[64];
		int nready = msSelectorPoll(d->selector, didWork ? 0 : adj, readyBuf, 64);
		bool ioEngineReady = false;
		for (int i = 0; i < nready; i++) {
			didWork = true;
			/* Wake pipe: drain bytes, actual data is in MPSC queue */
			if (readyBuf[i].fd == wakeFd) {
				char buf[64];
				(void)read(wakeFd, buf, sizeof(buf));
				continue;
			}
			if (readyBuf[i].fd == msIoEngineFd) {
				ioEngineReady = true;
				continue;
			}
			/* I/O events (unchanged) */
			void* ud = readyBuf[i].userdata;
			if (ud != NULL && !msFutureFinished(ud)) {
				msSelectorUnregister(d->selector, readyBuf[i].fd);
				msFutureCompleteVoid(ud);
			}
		}
		if (ioEngineReady) (void)msIoEnginePollFn(0);
		/* Post-poll: drain completions that arrived during selector block */
		if (msCompletionQueueDrain()) didWork = true;
	} else if (adj > 0 && msDequeLen(&d->callbacks) == 0) {
		msSleepMs(adj);  /* fallback: no selector */
	}
#endif

	/* Step 3: Drain callbacks, then timers (may have expired during sleep),
	 * then the callbacks those timers queued */
	msProcessCallbacks(d, &didWork);
	msProcessTimers(d, &didWork);
	msProcessCallbacks(d, &didWork);

	/* Step 6: Actor poll moved to step 1b (before selector). */

	/* Amendment H: flush deferred future releases accumulated on this thread
	 * during actor processing / async stepper execution. Pushes them as a
	 * chain to the completion queue for the drain to process single-threaded. */
	msFutureReleaseFlush();
	msSettleWorkerWork();

	return didWork;
}

/* Standard reference poll pattern */
void msPoll(int timeoutMs) {
	(void)msRunOnce(timeoutMs);
}

/* Dual-path wait: main thread runs event loop (msRunOnce), workers use condvar.
 * Uses the pool's TLS worker flag — set in msPoolWorkerLoop at thread entry. */
static inline bool msIsWorkerWait(void) {
	return msIsPoolWorker;
}

/* Active-wait timeout for msWaitFor/msWaitForReady.
 * Short timeout (5ms) bounds worst-case latency when pipe wakes miss the
 * selector (timing race between worker completion and kqueue poll start).
 * Cost: ~1 kqueue syscall per 5ms while waiting — negligible.
 * Production runtimes use similar bounds (Tokio ~50μs, Go ~10ms, Pony ~1ms). */
#define MS_ACTIVE_WAIT_MS 5
#define MS_LOOP_POLL_MS 500

static inline int msMainWaitMs(void) {
	return msPoolThreadPeek() > 0 ? MS_ACTIVE_WAIT_MS : MS_LOOP_POLL_MS;
}

static void msMarkReached(void* reached) { *(bool*)reached = true; }

static void msResumeBehindQueuedCallbacks(void* fp) {
	msDispatcher* d = msGetDispatcher();
	if (msDequeLen(&d->callbacks) == 0) return;
	bool reached = false;
	msFutureAddCallback(fp, (msClosure){ .fn = (msClosureFn)msMarkReached, .env = &reached });
	while (!reached) {
		msClosure cb = msDequePop(&d->callbacks);
		((void(*)(void*))cb.fn)(cb.env);
	}
}

/* A spawn's task is submitted before its future is returned: once it is not queued,
 * it never will be. A future with edges gains tasks as its inputs and awaits run. */
static inline bool msFutureHasEdge(msFutureBase* f) {
	return atomic_load_explicit(&f->edge, memory_order_acquire) != NULL;
}

/* Read under the pool lock with every worker parked (msPoolQuiescentWith). */
static bool msMainLoopIdle(void) {
	msDispatcher* d = msGetDispatcher();
	if (msDequeLen(&d->callbacks) != 0 || msMainIoOps != 0 || atomic_load_explicit(&gWorkerIoOps, memory_order_relaxed) != 0) return false;
	msTimerLock();
	bool timers = gTimers.live != 0;
	msTimerUnlock();
	if (timers) return false;
	msActorPollFn actorIdle = atomic_load_explicit(&msActorIdleHook, memory_order_acquire);
	return actorIdle == NULL || actorIdle();
}

/* A main-thread wait that found nothing left to run. With every worker parked only
 * this thread can wake one, so a last pass that does no work proves no posted
 * completion was missed between the snapshot and here. */
bool msNothingCanSettle(void) {
	return msPoolQuiescentWith(msMainLoopIdle) && !msRunOnce(0);
}

void msRunUntilNothingCanSettle(void) {
	msGetDispatcher();
	while (msRunOnce(msMainWaitMs()) || !msNothingCanSettle()) {}
}

static void msExitUnsettledAwait(void) {
	fflush(stdout);
	fputs("Warning: Detected unsettled await: no task, timer, message or I/O is left to settle it\n", stderr);
	exit(13);
}

/* A blocked caller that owns the reply ends the lend where it resumes, as the drain does for
 * a caller that waits by callback. */
static inline void msWaitEndsLend(msFutureBase* fut) {
	if (fut->lent != NULL && !fut->actorOwned && fut->completionQueue == msLoopCompletionQueue()) msFutureReturnLent(fut);
}

void* msWaitFor(void* fp) {
	msFutureBase* fut = (msFutureBase*)fp;
	bool worker = msIsWorkerWait();
	if (!worker) msGetDispatcher(); /* ensure event loop exists on main thread */
	/* Re-increment ONLY if the decrement took — see msPoolBusyDec (pool.c). */
	bool dec = worker && msPoolBusyDec();
	bool spare = false;
	bool queued = true;
	while (!atomic_load_explicit(&fut->finished, memory_order_acquire)) {
		if (queued && msPoolRunEdge(fp, true, true)) continue;
		queued = msFutureHasEdge(fut);
		if (msActorWaitRunsJobs(fp)) continue;
		if (!worker) {
			if (!spare) spare = msPoolCompensate(fp, "an await of a promise");
			if (!msRunOnce(msMainWaitMs()) && msNothingCanSettle()) msExitUnsettledAwait();
		} else if (!msWorkerLoopPump()) {
			if (!spare) spare = msPoolCompensate(fp, "an await of a promise");
			msWorkerWaitOnFuture(fp);
		}
	}
	if (spare) msPoolCompensateEnd();
	if (dec) msPoolBusyInc();  /* back to own work */
	msWaitEndsLend(fut);
	if (!worker) msResumeBehindQueuedCallbacks(fp);
	return msFutureRead(fp);
}

void msWaitForReady(void* fp) {
	msFutureBase* fut = (msFutureBase*)fp;
	bool worker = msIsWorkerWait();
	if (!worker) msGetDispatcher(); /* ensure event loop exists on main thread */
	bool dec = worker && msPoolBusyDec();  /* see msWaitFor */
	int spins = 0;
	bool helped = false;
	bool spare = false;
	bool queued = true;
	while (!atomic_load_explicit(&fut->finished, memory_order_acquire)) {
		if (queued && msPoolRunEdge(fp, true, true)) { spins = 0; helped = true; continue; }
		queued = msFutureHasEdge(fut);
		if (msActorWaitRunsJobs(fp)) { spins = 0; continue; }
		if (!worker) {
			if (!spare) spare = msPoolCompensate(fp, "an await of a promise");
			if (!msRunOnce(msMainWaitMs()) && msNothingCanSettle()) msExitUnsettledAwait();
		} else if (msWorkerLoopPump()) {
			spins = 0;
		} else if (helped && spins < 32) {
			spins++;
			msYield();
		} else {
			if (!spare) spare = msPoolCompensate(fp, "an await of a promise");
			msWorkerWaitOnFuture(fp);
			spins = 0;
			helped = false;
		}
	}
	if (spare) msPoolCompensateEnd();
	if (dec) msPoolBusyInc();  /* back to own work */
	msWaitEndsLend(fut);
	if (!worker) msResumeBehindQueuedCallbacks(fp);
}

/* Standard reference runForever pattern */
void msRunForever(void) {
	while (1) {
		msPoll(500);
	}
}

/* Amendment H (Windows mirror of msCompletionQueuePushEnvRelease): deferred
 * closure-env release. Spawn workers must not decref the closure env on their
 * own thread — the env's rc field is non-atomic and races the owning thread's
 * own decref (observed as heap corruption 0xC0000374 after a few thousand
 * struct spawns). POSIX routes the release through the completion queue so it
 * runs single-threaded on the dispatcher drain; post the same kind=-3 message
 * through the IOCP here. POSIX keeps its native queue path. */
#ifdef _WIN32
void msPostEnvRelease(void* env) {
	HANDLE iocp = msFirstLoopIocp();
	if (iocp == NULL) {
		/* No loop exists yet — the process is effectively single-threaded at
		 * this point, so an inline decref is race-free. */
		msDecrefAny(env);
		return;
	}
	msCompletionMsg* msg = (msCompletionMsg*)msMemAlloc(sizeof(msCompletionMsg));
	msg->fut = NULL;
	msg->value = env;
	msg->isFail = false;
	msg->error = NULL;
	msg->kind = -3;
	PostQueuedCompletionStatus(iocp, 0, 0, (LPOVERLAPPED)msg);
}
#else
void msPostEnvRelease(void* env) {
	msCompletionQueuePushEnvRelease(env, NULL);
}
#endif

/* Arm one timer on the calling thread's heap.
 *
 * A non-worker caller also ENSURES the loop exists: it is the thread that will
 * run it, and the exit drain bails out early when the calling thread owns no
 * dispatcher (msDrainUntilIdle's msHasDispatcher guard), so a top-level
 * `await sleepAsync(...)` needs the dispatcher created here as before.
 *
 * A pool worker's timer counts as pending pool work until it is popped, so the
 * exit drain waits for it as it waits for a running task. */
#if MS_SESSION_CLOCK
typedef struct msSessionClock {
	bool held;
	bool advancing;
	double nowMs;
	double takenMs;
	double epochMs;
	double floorMs;
	msTimerHeap timers;
} msSessionClock;
static msSessionClock gClock;

enum { MS_CLOCK_OK, MS_CLOCK_NOT_HOME, MS_CLOCK_HELD, MS_CLOCK_NOT_HELD, MS_CLOCK_NESTED, MS_CLOCK_BAD_ARG, MS_CLOCK_FIRE_LIMIT };
#define MS_CLOCK_FIRES_PER_ADVANCE 4096

static inline bool msSessionClockHome(void) {
	return msIsLoopThread() && msPoolFrame == NULL && msActorCurrentForJobs() == NULL;
}

static inline bool msSessionClockArmsHere(void) {
	return !msIsPoolWorker && gClock.held && msPoolFrame == NULL && msActorCurrentForJobs() == NULL;
}

static int64_t msSessionArmNow(void) {
	return msSessionClockArmsHere() ? (int64_t)gClock.nowMs : msMonoTimeMs();
}

static void msSessionTimerInsert(msTimer t) {
	msTimerHeap* list = &gClock.timers;
	if (list->len >= list->cap) msTimerHeapGrow(list);
	int at = list->len;
	while (at > 0 && list->data[at - 1].finishAtMs > t.finishAtMs) {
		list->data[at] = list->data[at - 1];
		at--;
	}
	list->data[at] = t;
	list->len++;
	if (!t.cancelled) list->live++;
}

static msTimer msSessionTimerTake(void) {
	msTimerHeap* list = &gClock.timers;
	msTimer first = list->data[0];
	list->len--;
	if (list->len > 0) memmove(list->data, list->data + 1, (size_t)list->len * sizeof(msTimer));
	return first;
}

static bool msSessionTimerCancel(int64_t id) {
	msTimerHeap* list = &gClock.timers;
	for (int i = 0; i < list->len; i++) {
		msTimer* t = &list->data[i];
		if (t->id != id || t->fut != NULL) continue;
		if (!t->cancelled) {
			t->cancelled = true;
			t->periodMs = 0;
			list->live--;
		}
		return true;
	}
	return false;
}

int32_t msClockHold(double epochMs) {
	if (msIsPoolWorker || !msTryClaimLoopThread() || !msSessionClockHome()) return MS_CLOCK_NOT_HOME;
	if (gClock.held) return MS_CLOCK_HELD;
	if (!isfinite(epochMs)) return MS_CLOCK_BAD_ARG;
	(void)msGetDispatcher();
	double now = (double)(msMonoTimeMs() + 1);
	gClock.nowMs = now > gClock.floorMs ? now : gClock.floorMs;
	gClock.takenMs = gClock.nowMs;
	gClock.epochMs = epochMs;
	msTimerLock();
	int n = gTimers.len;
	msTimer* all = (msTimer*)msMemAlloc((size_t)(n > 0 ? n : 1) * sizeof(msTimer));
	if (n > 0) memcpy(all, gTimers.data, (size_t)n * sizeof(msTimer));
	gTimers.len = 0;
	for (int i = 0; i < n; i++) {
		if (all[i].actorJob || all[i].group != NULL) {
			msTimerPush(&gTimers, all[i]);
			continue;
		}
		if (!all[i].cancelled) gTimers.live--;
		msSessionTimerInsert(all[i]);
	}
	gClock.held = true;
	msTimerUnlock();
	msMemFree(all);
	return MS_CLOCK_OK;
}

#define MS_CLOCK_LANDING_MS 20000

static bool msClockInFlight(void) {
	return msMainIoOps != 0 || atomic_load_explicit(&gWorkerIoOps, memory_order_relaxed) != 0 || msPoolPendingPeek() > 0;
}

int32_t msClockAdvance(double ms) {
	if (!msSessionClockHome()) return MS_CLOCK_NOT_HOME;
	if (!gClock.held) return MS_CLOCK_NOT_HELD;
	if (gClock.advancing) return MS_CLOCK_NESTED;
	if (!isfinite(ms) || ms < 0) return MS_CLOCK_BAD_ARG;
	msDispatcher* d = msGetDispatcher();
	double target = gClock.nowMs + ms;
	int fired = 0;
	bool didWork = false;
	int64_t landUntil = msMonoTimeMs() + MS_CLOCK_LANDING_MS;
	gClock.advancing = true;
	msProcessCallbacks(d, &didWork);
	for (;;) {
		msTimerLock();
		if (gClock.timers.len == 0 || (double)gClock.timers.data[0].finishAtMs > target) {
			msTimerUnlock();
			break;
		}
		if (fired == MS_CLOCK_FIRES_PER_ADVANCE && !gClock.timers.data[0].cancelled) {
			msTimerUnlock();
			gClock.advancing = false;
			return MS_CLOCK_FIRE_LIMIT;
		}
		if (!gClock.timers.data[0].cancelled && msClockInFlight() && msMonoTimeMs() < landUntil) {
			msTimerUnlock();
			while (msClockInFlight() && msMonoTimeMs() < landUntil) (void)msRunOnce(1);
			continue;
		}
		msTimer t = msSessionTimerTake();
		int64_t at = t.finishAtMs;
		if ((double)at > gClock.nowMs) gClock.nowMs = (double)at;
		if (t.periodMs > 0 && !t.cancelled && t.cb.fn != NULL) {
			msTimer next = t;
			next.finishAtMs = (int64_t)gClock.nowMs + t.periodMs;
			gClock.timers.live--;
			msSessionTimerInsert(next);
		} else if (!t.cancelled) {
			gClock.timers.live--;
		}
		msTimerUnlock();
		if (t.fut != NULL) {
			msFutureCompleteVoid(t.fut);
			msFutureDrcDestroy(t.fut);
		} else if (t.cancelled || t.cb.fn == NULL) {
			msReleaseEnvOnLoop(t.cb.env);
			continue;
		} else {
			((void(*)(void*))t.cb.fn)(t.cb.env);
			if (t.periodMs == 0) msReleaseEnvOnLoop(t.cb.env);
		}
		fired++;
		msProcessCallbacks(d, &didWork);
	}
	if (target > gClock.nowMs) gClock.nowMs = target;
	msProcessCallbacks(d, &didWork);
	gClock.advancing = false;
	return MS_CLOCK_OK;
}

int32_t msClockRelease(void) {
	if (!msSessionClockHome()) return MS_CLOCK_NOT_HOME;
	if (!gClock.held) return MS_CLOCK_NOT_HELD;
	if (gClock.advancing) return MS_CLOCK_NESTED;
	msTimerLock();
	for (int i = 0; i < gClock.timers.len; i++) {
		msTimerPush(&gTimers, gClock.timers.data[i]);
		if (!gClock.timers.data[i].cancelled) gTimers.live++;
	}
	gClock.timers.len = 0;
	gClock.timers.live = 0;
	gClock.held = false;
	gClock.floorMs = gClock.nowMs;
	msTimerUnlock();
	return MS_CLOCK_OK;
}

double msClockPerformanceNow(double live) {
	if (!msSessionClockHome()) return live;
	if (gClock.held) return gClock.nowMs;
	return live < gClock.floorMs ? gClock.floorMs : live;
}

double msClockDateNow(double wall) {
	if (!gClock.held || !msSessionClockHome()) return wall;
	return gClock.epochMs + (gClock.nowMs - gClock.takenMs);
}

double msClockNextDueMs(void) {
	double due = -1;
	msTimerLock();
	for (int i = 0; gClock.held && i < gClock.timers.len; i++) {
		msTimer* t = &gClock.timers.data[i];
		if (t->cancelled || (t->fut == NULL && t->cb.fn == NULL)) continue;
		due = (double)t->finishAtMs;
		break;
	}
	msTimerUnlock();
	return due;
}

enum { MS_CLOCK_COUNT_HELD, MS_CLOCK_COUNT_CALLBACKS, MS_CLOCK_COUNT_IO, MS_CLOCK_COUNT_TASKS, MS_CLOCK_COUNT_WALL_TIMERS, MS_CLOCK_COUNT_IS_HELD };

int32_t msClockSettleAdmit(void) {
	if (msIsPoolWorker || !msTryClaimLoopThread() || !msSessionClockHome()) return MS_CLOCK_NOT_HOME;
	if (gClock.advancing) return MS_CLOCK_NESTED;
	(void)msGetDispatcher();
	return MS_CLOCK_OK;
}

int32_t msClockPending(int32_t kind) {
	int32_t n = 0;
	switch (kind) {
	case MS_CLOCK_COUNT_HELD: msTimerLock(); n = gClock.held ? gClock.timers.live : 0; msTimerUnlock(); return n;
	case MS_CLOCK_COUNT_CALLBACKS: return msDequeLen(&msGetDispatcher()->callbacks);
	case MS_CLOCK_COUNT_IO: return msMainIoOps + atomic_load_explicit(&gWorkerIoOps, memory_order_relaxed);
	case MS_CLOCK_COUNT_TASKS: return msPoolPendingPeek();
	case MS_CLOCK_COUNT_WALL_TIMERS: msTimerLock(); n = gTimers.live; msTimerUnlock(); return n;
	case MS_CLOCK_COUNT_IS_HELD: return gClock.held ? 1 : 0;
	}
	return -1;
}
#define MS_TIMER_NOW() msSessionArmNow()
#else
#define MS_TIMER_NOW() msMonoTimeMs()
#endif

static void msTimerArm(msTimer t) {
	if (!msIsPoolWorker) (void)msGetDispatcher();
#if MS_SESSION_CLOCK
	if (__builtin_expect(gClock.held, 0) && !t.actorJob && t.group == NULL && msSessionClockArmsHere()) {
		msTimerLock();
		msSessionTimerInsert(t);
		msTimerUnlock();
		return;
	}
#endif
	msTimerHeap* heap = msThreadTimers();
	if (heap != &gTimers) msPoolPendingAdd(1);
	msTimerLock();
	msTimerPush(heap, t);
	heap->live++;
	msTimerUnlock();
}

/* True when `fut` is a timer on the heap this thread's own loop fires: a wait on it
 * settles on this thread, whatever the pool does. */
bool msTimerFiresHere(const void* fut) {
	msTimerHeap* heap = msThreadTimers();
	bool found = false;
	msTimerLock();
	for (int i = 0; i < heap->len && !found; i++) found = heap->data[i].fut == fut;
#if MS_SESSION_CLOCK
	if (heap == &gTimers) for (int i = 0; i < gClock.timers.len && !found; i++) found = gClock.timers.data[i].fut == fut;
#endif
	msTimerUnlock();
	return found;
}

static _Atomic(int64_t) gTimerSeq = 0;

/* Standard reference sleepAsync pattern
 * Create timer future, push to heap, return future */
msFuture_void* msSleepAsync(int ms) {
	msFuture_void* fut = (msFuture_void*)msFutureCreate();
	msIncRef(fut);
#ifdef _WIN32
	/* The loop thread completes and releases a worker-armed timer: PARALOCK I16/I17. */
	if (msIsPoolWorker) fut->crossThreadPublished = true;
#endif
	int64_t finishAt = MS_TIMER_NOW() + ms;
	msTimer t = { .finishAtMs = finishAt, .fut = fut };
#if MS_ACTOR_JOBS
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) {
		msFuturePublishCrossThread(fut);
		t.id = (int64_t)atomic_fetch_add_explicit(&gTimerSeq, 1, memory_order_relaxed) + 1;
		t.actorJob = true;
		t.cb.env = ((msFutureBase*)fut)->completionQueue;
		msActorCompletionTimer(fut, t.id);
	}
#endif
	msTimerArm(t);
	return fut;
}

/* ===== setTimeout / setInterval =====
 * The callback outlives the call that scheduled it, so the closure's env is
 * retained here and released once the timer can no longer fire. Cancellation is
 * lazy: the entry stays on the heap and is skipped (and its env released) when
 * it comes due or its heap holds no live entry — cheaper than an O(n) heap
 * removal for a rare operation. Only live entries keep a loop from idling. */

MS_ACTOR_JOB_PATH static void msTimerStampActor(msTimer* t) {
	if (msCurrentActor == NULL) return;
	t->cb = (msClosure){ .fn = (msClosureFn)msActorJobFire, .env = msActorStampTimer(t->cb, t->id, t->periodMs > 0) };
	t->actorJob = true;
}

static int64_t msArmTimer(msClosure cb, double ms, int64_t periodMs) {
	if (cb.env != NULL) msIncRef(cb.env);
	/* The id counter is shared now that any thread can arm; a plain increment
	 * would hand two threads the same id and let one clearTimeout cancel the
	 * other's timer. */
	int64_t id = (int64_t)atomic_fetch_add_explicit(&gTimerSeq, 1, memory_order_relaxed) + 1;
	int64_t delay = (int64_t)ms;
	if (delay < 0) delay = 0;
	msTimer t = {
		.finishAtMs = MS_TIMER_NOW() + delay,
		.fut = NULL,
		.cb = cb,
		.id = id,
		.periodMs = periodMs,
		.cancelled = false,
	};
	if (msActorMaybeCurrent()) msTimerStampActor(&t);
	msTimerArm(t);
	return id;
}

static bool msCancelTimerIn(msTimerHeap* heap, int64_t id) {
	for (int i = 0; i < heap->len; i += 1) {
		if (heap->data[i].id == id && (heap->data[i].fut == NULL || heap->data[i].actorJob)) {
			if (heap->data[i].cancelled) return true;
			heap->data[i].cancelled = true;
			heap->data[i].periodMs = 0;
			heap->live--;
			if (heap != &gTimers) msPoolPendingAdd(-1);
			if (__builtin_expect(heap->data[i].actorJob, 0)) msActorJobCancelMark(heap->data[i].cb.env);
			return true;
		}
	}
	return false;
}

int64_t msArmGroupTimer(struct msAwaitGroup* g, int64_t finishAtMs) {
	int64_t id = (int64_t)atomic_fetch_add_explicit(&gTimerSeq, 1, memory_order_relaxed) + 1;
	msTimer t = { .finishAtMs = finishAtMs, .id = id, .group = g };
	msTimerArm(t);
	return id;
}

static void msCancelTimer(int64_t id) {
	msTimerLock();
	bool found = msCancelTimerIn(&gTimers, id);
#if MS_SESSION_CLOCK
	if (!found) found = msSessionTimerCancel(id);
#endif
#ifdef _WIN32
	for (msWorkerLoopPort* c = atomic_load_explicit(&gWorkerPorts, memory_order_acquire); c != NULL && !found; c = c->nextWorker) {
		found = msCancelTimerIn(&c->timers, id);
	}
#else
	for (msLoopChannel* c = atomic_load_explicit(&gWorkerChannels, memory_order_acquire); c != NULL && !found; c = c->nextWorker) {
		found = msCancelTimerIn(&c->timers, id);
	}
#endif
	msTimerUnlock();
}

double msSetTimeout(msClosure cb, double ms) { return (double)msArmTimer(cb, ms, 0); }

double msSetInterval(msClosure cb, double ms) {
	int64_t period = (int64_t)ms;
	if (period < 1) period = 1;
	return (double)msArmTimer(cb, ms, period);
}

void msTimerCancelId(int64_t id) { msCancelTimer(id); }

void msClearTimeout(double id) {
	if (__builtin_expect(msActorCurrentForJobs() != NULL, 0)) msActorClearTimerJob((int64_t)id);
	msCancelTimer((int64_t)id);
}

void msClearInterval(double id) { msClearTimeout(id); }

/* ===== Async Stepper Callback (createCb pattern) ===== */

static void msAsyncStep(msAsyncCbEnv* e);

static MS_THREAD_LOCAL msAsyncCbEnv* gAsyncChain = NULL;

void* msAsyncCurrentChain(void) { return gAsyncChain; }

/* The env holds a count on the stepper's frame and on the function's result future. The
 * result's wait edge points at the awaited future without a count, so a stepper dropped
 * while suspended clears it before the awaited future can be freed (pool.c gEdgeLock). */
static void msAsyncCbEnvRelease(msAsyncCbEnv* e) {
	if (e->stepper.env != NULL) msDecrefAny(e->stepper.env);
	msFutureDecref(e->retFut);
	msMemFree(e);
}

static void msAsyncCbEnvDrop(void* raw) {
	msAsyncCbEnv* e = (msAsyncCbEnv*)raw;
	msFutureEdgeAwait(e->retFut, NULL);
	msAsyncCbEnvRelease(e);
}

static void msAsyncCbEnvTrace(void** slot, void* visit) {
	msFutureTraceCell(&((msAsyncCbEnv*)*slot)->stepper.env, visit);
}

static const msFutureCbOps msAsyncCbOps = { .drop = msAsyncCbEnvDrop, .trace = msAsyncCbEnvTrace };

/* A step that suspends returns while the tasks it submitted are still queued, so no
 * frame of the thread it runs on joins them: they are submitted with no ancestor. */
void msAsyncCb(void* raw) {
	const msTaskFrame* frame = msPoolFrameSwap(NULL);
	msAsyncStep((msAsyncCbEnv*)raw);
	msPoolFrameSwap(frame);
}

static inline __attribute__((always_inline)) void msAsyncStepAs(msAsyncCbEnv* e, msActor* actor) {
	msFutureEdgeAwait(e->retFut, NULL);
	msAsyncCbEnv* outerChain = NULL;
	msActorScope outerScope = {0};
	if (__builtin_expect(actor != NULL, 0)) {
		outerChain = gAsyncChain;
		gAsyncChain = e;
		outerScope = msActorScopeSwap(e->scope);
	}

	/* Call stepper — returns next msFutureBase* to wait on, or NULL when done.
	 * Stepper returns msFutureBase* (any typed future cast to base).
	 *
	 * DRC convention: stepper increfs the returned future before returning
	 * (caller takes ownership of the +1 ref). msAsyncCb decrefs after using
	 * the pointer to register the callback — the stepper's env field still
	 * holds the future's permanent ref, keeping it alive while suspended. */
	msFutureBase* next = e->stepper.env != NULL
		? ((msFutureBase*(*)(void*))e->stepper.fn)(e->stepper.env)
		: ((msFutureBase*(*)(void))e->stepper.fn)();

	/* A thread with a callback queue (the owner thread) registers on a finished future
	 * like on any other: its continuation runs at the next turn of the queue, behind the
	 * code that follows the call (Amendment P). A pool worker has no queue and a
	 * registered callback would run inline and recurse once per await, so it resumes in
	 * a loop while the yielded future is already resolved.
	 * Each stepper return brings a +1 ref; decref the previous yield
	 * before overwriting `next` to avoid leaking one future per eager step. */
	while (msCallSoonProc == NULL && next != NULL && atomic_load_explicit(&next->finished, memory_order_acquire)) {
		msFutureDrcDestroy(next);
		next = e->stepper.env != NULL
			? ((msFutureBase*(*)(void*))e->stepper.fn)(e->stepper.env)
			: ((msFutureBase*(*)(void))e->stepper.fn)();
	}
	if (__builtin_expect(actor != NULL, 0)) {
		msActorLendStepped(e);
		gAsyncChain = outerChain;
		msActorScopeSwap(outerScope);
	}

	if (next == NULL) {
		/* Stepper completed — drop the env reference taken in msAsyncStart.
		 * The eager path of msAsyncStart runs msAsyncCb synchronously: env count
		 * is still elevated by the runtime's msIncRef at this point, and the
		 * caller's scope-exit msClosureDestroy + msDecref(env) bring it back to
		 * 0 → destroyFn fires.
		 *
		 * The suspended path is more subtle: msClosureDestroy + msDecref(env)
		 * have already run at the original call's scope-exit by the time the
		 * callback fires here. Env memory is held alive only by the runtime's
		 * +1 (this decref here). After this msDecref, msDecRefIsLast sees rc=0
		 * → destroyFn fires → memory freed. The raw msAsyncCbEnv* pointer that
		 * carried env through the callback chain is then released via free(e). */
		msAsyncCbEnvRelease(e);
		return;
	}

	/* Not resolved — register ourselves as callback on the yielded future,
	 * then drop our +1 ref (env field keeps the future alive while suspended). */
	msFutureEdgeAwait(e->retFut, next);
	msClosure resume = { .fn = (msClosureFn)msAsyncCb, .env = e };
	const msFutureCbOps* ops = &msAsyncCbOps;
	if (__builtin_expect(actor != NULL, 0)) {
		resume = msActorStamp(resume, msAsyncCbEnvDrop, e, NULL);
		ops = NULL;
	}
	msFutureAddCallbackOwned(next, resume, ops);
	msFutureDrcDestroy(next);
}

__attribute__((noinline)) static void msAsyncStepActor(msAsyncCbEnv* e) {
	msAsyncStepAs(e, msActorCurrentNoHoist());
}

static void msAsyncStep(msAsyncCbEnv* e) {
	if (msActorMaybeCurrent()) msAsyncStepActor(e);
	else msAsyncStepAs(e, NULL);
}

void msEnsureOwnerDispatcher(void) {
	if (!msIsPoolWorker) (void)msGetDispatcher();
}

void msAsyncStart(void* retFut, msClosure stepper) {
	/* Main thread: ensure dispatcher exists (needs IOCP/pipe for cross-thread completion).
	 * Worker threads: skip dispatcher creation — on Windows too. A worker-local
	 * dispatcher is NOT acceptable: it registers the worker's own IOCP in the wake
	 * registry, and msCompletionQueuePushOwned then routes that worker's completions to
	 * the worker's port — which no thread ever drains (workers never run msRunOnce).
	 * The steppers riding those completions never fire, and a spawn-inside-actor
	 * program hangs with its actor suspended forever (proven 2026-09-05: the
	 * probabilistic spawn-inside-actor hang, Windows-only, was exactly this —
	 * workers steal actor visits and dispatch async methods, minting dead ports).
	 * Workers rely on inline callback execution (msCallSoonProc == NULL → msCallSoon
	 * fires immediately) and msFirstLoopIocp() for completion routing, like POSIX. */
	if (!msIsPoolWorker) {
		msGetDispatcher();
	}
	msAsyncCbEnv* env = (msAsyncCbEnv*)msMemAlloc(sizeof(msAsyncCbEnv));
	env->stepper = stepper;
	env->retFut = retFut;
	env->scope = msActorCurrentForJobs() != NULL ? msActorScopeNew() : (msActorScope){0};
	if (stepper.env) msIncRef(stepper.env);
	msIncRef(retFut);
	msAsyncCb(env);
}

/* Destroy the global dispatcher — cancel timers, drain callbacks, free memory.
 * Matches standard reference closeDispatcher pattern. Resets msCallSoonProc to NULL. */
void msDestroyDispatcher(void) {
	msDispatcher* d = gDispatcher;
	if (d == NULL) return;
	/* Cancel all pending timers. The main thread's heap (see gTimers) is
	 * torn down here unconditionally — the same treatment the other two
	 * process-global resources in this function get (the main channel's wake pipe and queue
	 * below). Under the lock, so a pool worker arming concurrently either lands
	 * its timer before the drain or finds a NULL heap after it, never a half-freed
	 * one. */
	msTimerLock();
	while (gTimers.len > 0) {
		msTimer t = msTimerPop(&gTimers);
		if (t.actorJob) {
			if (t.fut != NULL) msActorJobEnvIdle(t.cb.env);
			msActorJobAbandon(t.cb.env);
		} else if (t.fut != NULL) {
			msFutureCancel(t.fut);
			msFutureDrcDestroy(t.fut);
		} else if (t.cb.env != NULL) msDecrefAny(t.cb.env);
	}
	msMemFree(gTimers.data);
	gTimers.data = NULL;
	gTimers.cap = 0;
	gTimers.live = 0;
	msTimerUnlock();
	/* Drain remaining callbacks (execute them) */
	while (msDequeLen(&d->callbacks) > 0) {
		msClosure cb = msDequePop(&d->callbacks);
		((void(*)(void*))cb.fn)(cb.env);
	}
	msMemFree(d->callbacks.items);
	/* Destroy platform-specific I/O notification */
#ifdef _WIN32
	if (d->iocp != NULL) { CloseHandle(d->iocp); d->iocp = NULL; }
#else
	if (d->selector != NULL) msSelectorDestroy(d->selector);
	if (gMainChannel.wake[0] >= 0) { close(gMainChannel.wake[0]); gMainChannel.wake[0] = -1; }
	if (gMainChannel.wake[1] >= 0) { close(gMainChannel.wake[1]); gMainChannel.wake[1] = -1; }
	if (gCompletionQueueInited) { msMpscDestroy(&gMainChannel.queue); gCompletionQueueInited = false; }
#endif
	/* Reset globals */
	msCallSoonProc = NULL;
	msMemFree(d);
	gDispatcher = NULL;
}

#endif /* !MSOS_BARE && !MSOS_WASM && !MSOS_EMCC */

/* Emscripten dispatcher: see dispatchEmcc.c */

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
#include <stddef.h>
#include <assert.h>
#include <stdio.h>
#include <errno.h>
#ifndef _WIN32
#include <unistd.h>
#include <fcntl.h>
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

/* Work a worker took out of its channel or timer heap stays pending until the
 * callbacks it queued have run, so the exit drain never sees an idle pool while
 * a worker is about to resume a routine. */
extern MS_THREAD_LOCAL int32_t msWorkerTakenWork;  /* std/core/promise/dispatch.cms */

static MS_THREAD_LOCAL bool tlOwnLoopWoken = false;

/* Io requests pending on the pool threads' engines. A finished one leaves the count at the
 * thread's next settle, after its callbacks ran, as a taken timer leaves the pending work. */
static _Atomic(int32_t) gWorkerIoOps = 0;
extern MS_THREAD_LOCAL int32_t msWorkerIoStarted;  /* std/core/promise/dispatch.cms */
extern MS_THREAD_LOCAL int32_t msWorkerIoDone;  /* std/core/promise/dispatch.cms */

void msSettleWorkerIo(void) {
	atomic_fetch_sub_explicit(&gWorkerIoOps, msWorkerIoDone, memory_order_release);
	msWorkerIoDone = 0;
}

void msSettleWorkerWork(void);  /* std/core/promise/dispatch.cms */

static int32_t msMainIoOps = 0;
void msIoOpsAdd(int32_t delta) {
	if (msIsPoolWorker) {
		msWorkerIoStarted += delta;
		if (delta > 0) atomic_fetch_add_explicit(&gWorkerIoOps, delta, memory_order_relaxed);
		else msWorkerIoDone -= delta;
		return;
	}
	if (atomic_load_explicit(&msLoopThread, memory_order_relaxed) != msLockedSelf()) msClaimLoopThread();
	msMainIoOps += delta;
}

/* The calling thread's io engine poll, set when the engine is created (engineSelect.c). */
static MS_THREAD_LOCAL msIoPollFn msIoEnginePollFn = NULL;

int msWorkerEnginePoll(int timeoutMs) { return msIoEnginePollFn != NULL ? msIoEnginePollFn(timeoutMs) : 0; }

void msReleaseEnvOnLoop(void* env) {
	if (env == NULL) return;
	const msTypeInfo* __t = msHeader(env)->type;
	if (msDecRefIsLast(env)) {
		MS_DESTROY_DISPATCH(__t, env);
		msDestroyAndDispose(env);
	}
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
		if (tlWorkerLoopPort != NULL) msWorkerTakenWork++;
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
				msWorkerTakenWork++;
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
msTimerHeap* msWorkerTimers(void) {
	if (tlWorkerLoopPort == NULL) (void)msGetDispatcher();
	return &tlWorkerLoopPort->timers;
}
msTimerHeap* msWorkerTimerHeapAfter(msTimerHeap* heap) {
	msWorkerLoopPort* port = heap == NULL ? atomic_load_explicit(&gWorkerPorts, memory_order_acquire)
		: ((msWorkerLoopPort*)((char*)heap - offsetof(msWorkerLoopPort, timers)))->nextWorker;
	return port == NULL ? NULL : &port->timers;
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
		pipe(c->wake);
		for (int i = 0; i < 2; i++) {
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

msTimerHeap* msWorkerTimers(void) {
	return &msThreadChannel()->timers;
}
msTimerHeap* msWorkerTimerHeapAfter(msTimerHeap* heap) {
	msLoopChannel* c = heap == NULL ? atomic_load_explicit(&gWorkerChannels, memory_order_acquire)
		: ((msLoopChannel*)((char*)heap - offsetof(msLoopChannel, timers)))->nextWorker;
	return c == NULL ? NULL : &c->timers;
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
        if (c != &gMainChannel) msWorkerTakenWork++;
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

/* Read under the pool lock with every worker parked (msPoolQuiescentWith). */
bool msMainLoopIdle(void) {
	msDispatcher* d = msGetDispatcher();
	if (msDequeLen(&d->callbacks) != 0 || msMainIoOps != 0 || atomic_load_explicit(&gWorkerIoOps, memory_order_relaxed) != 0) return false;
	if (msMainTimersLive()) return false;
	msActorPollFn actorIdle = atomic_load_explicit(&msActorIdleHook, memory_order_acquire);
	return actorIdle == NULL || actorIdle();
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

/* Destroy the global dispatcher — cancel timers, drain callbacks, free memory.
 * Matches standard reference closeDispatcher pattern. Resets msCallSoonProc to NULL. */
void msDestroyDispatcher(void) {
	msDispatcher* d = gDispatcher;
	if (d == NULL) return;
	msTimersDestroyMain();
	/* Drain remaining callbacks (execute them) */
	bool ran = false;
	msProcessCallbacks(d, &ran);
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

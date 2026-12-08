#if !defined(MSOS_BARE) && !defined(MSOS_WASM) && !defined(MSOS_EMCC)
/*
 * MetaScript Async Dispatcher — Standard reference implementation parity
 *
 * Event loop implementation: timer heap, ring buffer callback deque, runOnce/poll/waitFor.
 */
#include "runtime/core/system.h"  /* msIncRef/msDecref for async stepper lifecycle */
#include "runtime/core/errorf.h"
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
#ifdef _WIN32
#include <winsock2.h>
#include <windows.h>
#endif

bool msLoopHasReadyWork(void);
void msLoopNoteIoEngine(int32_t engineFd, msIoPollFn poll);  /* std/core/promise/loop.cms */

#ifdef _WIN32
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
#endif

extern MS_THREAD_LOCAL msDispatcher* msLoopDispatcher;  /* std/core/promise/loop.cms */
extern MS_THREAD_LOCAL bool msLoopOwnWoken;  /* std/core/promise/loop.cms */
extern MS_THREAD_LOCAL int32_t msWorkerTakenWork;  /* std/core/promise/dispatch.cms */
extern _Thread_local int msPoolWorkerSchedId;
extern void msPoolWakeWorker(int schedulerID);
extern void msPoolPendingAdd(int32_t delta);
void msSettleWorkerWork(void);  /* std/core/promise/dispatch.cms */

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
	if (msLoopDispatcher == NULL) {
		if (!msIsPoolWorker) msClaimLoopThread();
		msLoopDispatcher = (msDispatcher*)msMemAlloc0(sizeof(msDispatcher));
		msLoopDispatcher->iocp = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, 0);
		if (msIsPoolWorker) {
			msWorkerLoopPort* port = (msWorkerLoopPort*)msMemAlloc0(sizeof(msWorkerLoopPort));
			port->iocp = msLoopDispatcher->iocp;
			port->schedId = msPoolWorkerSchedId;
			msWorkerLoopPort* head = atomic_load_explicit(&gWorkerPorts, memory_order_relaxed);
			do {
				port->nextWorker = head;
			} while (!atomic_compare_exchange_weak_explicit(&gWorkerPorts, &head, port, memory_order_release, memory_order_relaxed));
			tlWorkerLoopPort = port;
		} else {
			/* Register in the wake registry — the IOCP mirror of POSIX's
			 * msSelectorRegister(msLoopDispatcher->selector, <main channel wake fd>, …) in the
			 * #else branch below. */
			LONG idx = InterlockedIncrement(&gWakeIocpCount) - 1;
			if (idx >= 0 && idx < MS_WAKE_IOCP_MAX) {
				gWakeIocps[idx] = msLoopDispatcher->iocp;
			}
		}
		msCallSoonProc = msDispatcherCallSoon;
		msArmExitDrain();
	}
	return msLoopDispatcher;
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
	if (port == tlWorkerLoopPort) msLoopOwnWoken = true;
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
	if (msLoopDispatcher == NULL || msLoopDispatcher->iocp == NULL) return false;
	bool didWork = false;
	OVERLAPPED_ENTRY entries[64];
	ULONG count = 0;
	while (GetQueuedCompletionStatusEx(msLoopDispatcher->iocp, entries, 64, &count, 0, FALSE)) {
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
		if (port->timers.live == 0 && port->timers.len > 0) (void)msProcessTimersIn(msLoopDispatcher, &port->timers, &didWork);
	}
	return didWork;
}

void* msLoopCompletionQueue(void) { return tlWorkerLoopPort; }
bool msWorkerLoopPump(void) {
	if (tlWorkerLoopPort == NULL) return false;
	const msTaskFrame* frame = msPoolFrameSwap(NULL);
	msActor* actor = msActorStepOut();
	bool didWork = msCompletionQueueDrain();
	if (tlWorkerLoopPort->timers.len > 0) (void)msProcessTimers(msLoopDispatcher, &didWork);
	msProcessCallbacks(msLoopDispatcher, &didWork);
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
	if (msIsPoolWorker) msLoopNoteIoEngine(-1, poll);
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

bool msIocpTurn(msDispatcher* d, bool didWork, int adj) {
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
	return didWork;
}

void msDispatcherCloseIo(msDispatcher* d) {
	if (d->iocp != NULL) { CloseHandle(d->iocp); d->iocp = NULL; }
}

/* Amendment H (Windows mirror of msCompletionQueuePushEnvRelease): deferred
 * closure-env release. Spawn workers must not decref the closure env on their
 * own thread — the env's rc field is non-atomic and races the owning thread's
 * own decref (observed as heap corruption 0xC0000374 after a few thousand
 * struct spawns). POSIX routes the release through the completion queue so it
 * runs single-threaded on the dispatcher drain; post the same kind=-3 message
 * through the IOCP here. POSIX keeps its native queue path. */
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
#endif /* _WIN32 */

#endif /* !MSOS_BARE && !MSOS_WASM && !MSOS_EMCC */

/* Emscripten dispatcher: see dispatchEmcc.c */

#ifndef MSOS_BARE
/*
 * MetaScript AwaitGroup implementation — see awaitGroup.h for design.
 *
 * The group's functions and the await-slot pool are std/core/promise/awaitGroup.cms on the POSIX
 * desktop targets. What stays here: the group's Windows implementation (the std module does not
 * serve it yet), the group and slot code of the wasm targets, which have no pool thread to
 * run it, and the thread-local slots published for the hot-reload image.
 *
 * The mutex guards:
 *   - `error` (first-failure winner write, waiter read)
 *   - The condvar itself (signaled under lock, waited under lock)
 *
 * The `pending` counter and `failed` flag are atomics, readable without the
 * mutex for fast-path queries. The waiter acquires the mutex only when it
 * needs to sleep; a fast-path check of `pending == 0` before locking avoids
 * the common case of all-already-done (e.g., zero-sized group).
 *
 * Completion ordering guarantee: a worker writes `results[i]` BEFORE the
 * atomic decrement of `pending`. A reader who observes pending == 0 through
 * acquire semantics is guaranteed to observe all prior writes to results[],
 * which satisfies the contract that msAwaitGroupBlocking's caller may
 * safely read results[] after the wait returns.
 */
#include "runtime/core/system.h"  /* msDecref for a losing slot's error */
#include "awaitGroup.h"
#include "pool.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <assert.h>
#if defined(_WIN32) && !defined(MSOS_BARE)
#include <windows.h>
#define AG_CS(g) ((CRITICAL_SECTION*)(void*)(g)->csStorage)
#define AG_CV(g) ((CONDITION_VARIABLE*)(void*)&(g)->cvStorage)
_Static_assert(sizeof(CRITICAL_SECTION) == sizeof(((msAwaitGroup*)0)->csStorage), "csStorage holds one CRITICAL_SECTION");
_Static_assert(sizeof(CONDITION_VARIABLE) == sizeof(((msAwaitGroup*)0)->cvStorage), "cvStorage holds one CONDITION_VARIABLE");
#endif

/* Phase 3: need monotonic time for deadline-based wait */
extern int64_t msMonoTimeMs(void);
/* Phase 4: route doneFut completion through MPSC queue to dispatcher thread.
 * Worker sets finished directly (for blocking waiters), then pushes to
 * the completion queue so callbacks fire on the dispatcher thread. */
extern void msCompletionQueuePushOwned(void* fut, bool isFail, void* error);
extern void msNotifyFutureComplete(void);
/* Minimal forward declaration: msFutureBase.finished is the first field (_Atomic(bool)).
 * We only need to set it from finishSlot without pulling in all of future.h.
 * Layout verified by _Static_assert in future.h (offsetof(msFutureBase, finished) == 0). */
typedef struct { _Atomic(bool) finished; } msFutureBaseMinimal;

#if defined(_WIN32) || defined(MSOS_WASM) || defined(MSOS_EMCC)
msAwaitGroup* msAwaitGroupInit(int32_t n) {
	if (n < 0) n = 0;

	msAwaitGroup* g = (msAwaitGroup*)msMemAlloc0(sizeof(msAwaitGroup));

	g->size = n;
	atomic_store_explicit(&g->pending, n, memory_order_relaxed);
	atomic_store_explicit(&g->failed, false, memory_order_relaxed);
	atomic_store_explicit(&g->cancelled, false, memory_order_relaxed);
	atomic_store_explicit(&g->finishDone, (n == 0), memory_order_relaxed);
	g->error = NULL;
	g->timedOut = false;
	atomic_store_explicit(&g->doneFut, NULL, memory_order_relaxed);

	if (n > 0) {
		g->results = (void**)msMemAllocN0((size_t)n, sizeof(void*));
	} else {
		g->results = NULL;
	}

#ifdef _WIN32
	InitializeCriticalSection(AG_CS(g));
	InitializeConditionVariable(AG_CV(g));
#else
	pthread_mutex_init(&g->mutex, NULL);
	pthread_cond_init(&g->cv, NULL);
#endif

	return g;
}

void msAwaitGroupFree(msAwaitGroup* g) {
	/* Wait for the last worker to fully exit finishSlot.
	 * Without this, the caller (who saw pending==0 via help-first or
	 * fast-path) could free the group while a worker is still accessing
	 * g->doneFut or g->mutex inside finishSlot. Spin is fine — the
	 * window is nanoseconds (just the condvar signal + doneFut write). */
	while (!atomic_load_explicit(&g->finishDone, memory_order_acquire)) {
		/* yield to avoid burning CPU — sched_yield or just spin */
	}
	/* A failure no await consumed (a timed-out group's late child) is the exit
	 * join's to report: an unhandled rejection at program end. */
	if (g->error != NULL) msNoteOrphanError(g->error);

#ifdef _WIN32
	DeleteCriticalSection(AG_CS(g));
#else
	pthread_mutex_destroy(&g->mutex);
	pthread_cond_destroy(&g->cv);
#endif

	if (g->results != NULL) {
		msMemFree(g->results);
	}
	msMemFree(g);
}

/* Internal: decrement pending and wake waiter if we were the last one.
 * Must be called AFTER the result slot has been written (release ordering
 * on the fetch_sub ensures the waiter's acquire sees our prior store).
 * The mutex acquisition in the signaling branch is necessary on POSIX to
 * avoid a missed-wakeup race: a waiter can be about to block right as we
 * decrement, and without the lock we might signal before it sleeps. */
static void finishSlot(msAwaitGroup* g) {
	int32_t prev = atomic_fetch_sub_explicit(&g->pending, 1, memory_order_acq_rel);
	if (prev <= 1) {
		g->doneAtMs = msMonoTimeMs();
		/* We were the last — wake any waiter. */
#ifdef _WIN32
		EnterCriticalSection(AG_CS(g));
		WakeAllConditionVariable(AG_CV(g));
		LeaveCriticalSection(AG_CS(g));
#else
		pthread_mutex_lock(&g->mutex);
		pthread_cond_broadcast(&g->cv);
		pthread_mutex_unlock(&g->mutex);
#endif
		/* Phase 4: complete done future for async cooperative path.
		 * Set finished directly (blocking waiters), push to MPSC queue
		 * (dispatcher fires callbacks for async steppers). */
		void* df = atomic_load_explicit(&g->doneFut, memory_order_acquire);
		if (df != NULL) {
			atomic_store_explicit(&((msFutureBaseMinimal*)df)->finished, true, memory_order_release);
			msNotifyFutureComplete();
			msCompletionQueuePushOwned(df, false, NULL);
		}
		/* Signal that the last worker has fully exited finishSlot.
		 * msAwaitGroupFree must wait for this before freeing the group,
		 * because the caller may observe pending==0 (via help-first or
		 * fast-path) and call free while we're still in this function. */
		atomic_store_explicit(&g->finishDone, true, memory_order_release);
	}
}

void msAwaitGroupCompleteSlot(msAwaitGroup* g, int32_t slot, void* value) {
	if (slot < 0 || slot >= g->size) return;
	g->results[slot] = value;
	finishSlot(g);
}

void msAwaitGroupCheckFailed(msAwaitGroup* g) {
	if (!atomic_load_explicit(&g->failed, memory_order_acquire)) return;
	void* err = g->error;
	g->error = NULL;
	msAwaitGroupFree(g);
	msRaiseAwaitedError(err);
}

void msAwaitGroupFailSlot(msAwaitGroup* g, int32_t slot, void* error) {
	if (slot < 0 || slot >= g->size) return;

	/* First failure wins. Use compare_exchange to atomically claim the
	 * "failed" state; the loser's error is handled by the group, as a
	 * second rejection is by Promise.all, so this task destroys it. */
	bool expected = false;
	if (atomic_compare_exchange_strong_explicit(
			&g->failed, &expected, true,
			memory_order_acq_rel, memory_order_relaxed)) {
#ifdef _WIN32
		EnterCriticalSection(AG_CS(g));
		g->error = error;
		LeaveCriticalSection(AG_CS(g));
#else
		pthread_mutex_lock(&g->mutex);
		g->error = error;
		pthread_mutex_unlock(&g->mutex);
#endif
	} else {
		msDecrefAny(error);
	}

	/* Still decrement pending so waiters unblock even on failure. */
	g->results[slot] = NULL;
	finishSlot(g);
}

void msAwaitGroupBlocking(msAwaitGroup* g) {
	/* Fast path: everyone already done (including the n==0 case). */
	if (atomic_load_explicit(&g->pending, memory_order_acquire) == 0) {
		return;
	}

	/* Dual-path wait, same split as msWaitFor / msAwaitSlotWait (dispatchFull.c,
	 * awaitGroup.h): a pool worker runs the group's queued tasks and parks on the
	 * group condvar; the LOOP thread must keep pumping its event loop while it
	 * waits. Running them is not enough - a spawn child can be blocked on something only the
	 * loop can complete (a timer armed by sleepAsync, a cross-thread
	 * completion posted to the loop's port), and nobody else will ever run it
	 * while the loop thread waits here. Proven 2026-09-05 by corpus 422.
	 *
	 * Re-increment ONLY if the decrement took - see msPoolBusyDec (pool.c):
	 * the count saturates at 0 and an unconditional Inc drifts it upward. */
	bool worker = msIsPoolWorker;
	bool dec = worker && msPoolBusyDec();  /* available to help while waiting */
	bool queued = true;  /* every task is submitted before the wait: once none is queued, none will be */
	if (!worker) {
		while (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
			if (queued && msPoolRunEdge(g, false, true)) continue;
			queued = false;
			/* Same 5ms active-wait cadence as msWaitFor (MS_ACTIVE_WAIT_MS) -
			 * bounded slice so the deadline variant re-checks on time. */
			msRunOnce(5);
		}
	} else {
	/* Lock ordering: we never hold both group mutex and pool mutex at once.
	 * Drop group lock, msPoolRunEdge (it takes the pool lock),
	 * re-acquire group lock. */
#ifdef _WIN32
		EnterCriticalSection(AG_CS(g));
		while (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
			LeaveCriticalSection(AG_CS(g));
			if (queued && msPoolRunEdge(g, false, true)) {
				EnterCriticalSection(AG_CS(g));
				continue;
			}
			queued = false;
			EnterCriticalSection(AG_CS(g));
			if (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
				SleepConditionVariableCS(AG_CV(g), AG_CS(g), INFINITE);
			}
		}
		LeaveCriticalSection(AG_CS(g));
#else
		pthread_mutex_lock(&g->mutex);
		while (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
			pthread_mutex_unlock(&g->mutex);
			if (queued && msPoolRunEdge(g, false, true)) {
				pthread_mutex_lock(&g->mutex);
				continue;
			}
			queued = false;
			pthread_mutex_lock(&g->mutex);
			if (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
				pthread_cond_wait(&g->cv, &g->mutex);
			}
		}
		pthread_mutex_unlock(&g->mutex);
#endif
	}
	if (dec) msPoolBusyInc();  /* back to own work */
}

static bool msAwaitGroupExpired(msAwaitGroup* g, int64_t deadlineMs) {
	if (msMonoTimeMs() < deadlineMs) return false;
	g->timedOut = true;
	atomic_store_explicit(&g->cancelled, true, memory_order_release);
	return true;
}

void msAwaitGroupExpire(msAwaitGroup* g) {
	if (atomic_load_explicit(&g->pending, memory_order_acquire) == 0) return;
	atomic_store_explicit(&g->cancelled, true, memory_order_release);
}

#if !defined(MSOS_EMCC) && !defined(MSOS_WASM)
extern int64_t msArmGroupTimer(msAwaitGroup* g, int64_t finishAtMs);  /* dispatchFull.c */
extern void msTimerCancelId(int64_t id);

void msAwaitGroupArmDeadline(msAwaitGroup* g, int64_t timeoutMs) {
	g->deadlineMs = msMonoTimeMs() + (timeoutMs > 0 ? timeoutMs : 0);
	g->deadlineTimer = msArmGroupTimer(g, g->deadlineMs);
}

void msAwaitGroupDisarmDeadline(msAwaitGroup* g) {
	msTimerCancelId(g->deadlineTimer);
	g->timedOut = atomic_load_explicit(&g->cancelled, memory_order_acquire) || g->doneAtMs >= g->deadlineMs;
}
#endif

void msAwaitGroupBlockingWithDeadline(msAwaitGroup* g, int64_t deadlineMs) {
	/* Fast path: already done. */
	if (atomic_load_explicit(&g->pending, memory_order_acquire) == 0) {
		return;
	}

	/* Same dual-path split as msAwaitGroupBlocking above (see the comment
	 * there): loop thread pumps, worker parks on the group condvar. */
	bool worker = msIsPoolWorker;
	bool dec = worker && msPoolBusyDec();  /* available to help while waiting */
	bool queued = true;  /* every task is submitted before the wait: once none is queued, none will be */
	if (!worker) {
		while (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
			/* Deadline before and after help: msPoolRunEdge executes a whole
			 * child inline, and a deadline must not be pushed past that.
			 * Measured 2026-09-05 (corpus 422): a 300ms task under a 60ms
			 * deadline returned its value instead of throwing whenever help
			 * won the race and ran the child itself. */
			if (msAwaitGroupExpired(g, deadlineMs)) break;
			if (queued && msPoolRunEdge(g, false, false)) {
				if (msAwaitGroupExpired(g, deadlineMs)) break;
				continue;
			}
			queued = false;
			int64_t remain = deadlineMs - msMonoTimeMs();
			msRunOnce(remain > 5 ? 5 : (int)remain);
		}
	} else {
	/* Same pattern as msAwaitGroupBlocking, with the deadline checked at the
	 * top of every iteration (see the non-worker arm for why the check must
	 * precede running a task). */
#ifdef _WIN32
		EnterCriticalSection(AG_CS(g));
		while (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
			if (msAwaitGroupExpired(g, deadlineMs)) break;
			LeaveCriticalSection(AG_CS(g));
			if (queued && msPoolRunEdge(g, false, false)) {
				EnterCriticalSection(AG_CS(g));
				if (msAwaitGroupExpired(g, deadlineMs)) break;
				continue;
			}
			queued = false;
			EnterCriticalSection(AG_CS(g));
			if (atomic_load_explicit(&g->pending, memory_order_acquire) <= 0) break;
			int64_t remainMs = deadlineMs - msMonoTimeMs();
			/* Clamp: a negative remainder cast to DWORD would sleep ~49 days. */
			SleepConditionVariableCS(AG_CV(g), AG_CS(g), remainMs > 0 ? (DWORD)remainMs : 0);
		}
		LeaveCriticalSection(AG_CS(g));
#else
		pthread_mutex_lock(&g->mutex);
		while (atomic_load_explicit(&g->pending, memory_order_acquire) > 0) {
			if (msAwaitGroupExpired(g, deadlineMs)) break;
			pthread_mutex_unlock(&g->mutex);
			if (queued && msPoolRunEdge(g, false, false)) {
				pthread_mutex_lock(&g->mutex);
				if (msAwaitGroupExpired(g, deadlineMs)) break;
				continue;
			}
			queued = false;
			pthread_mutex_lock(&g->mutex);
			if (atomic_load_explicit(&g->pending, memory_order_acquire) <= 0) break;
			/* Convert remaining time to absolute CLOCK_REALTIME timespec.
			 * POSIX pthread_cond_timedwait requires CLOCK_REALTIME.
			 * macOS lacks pthread_condattr_setclock for CLOCK_MONOTONIC.
			 * Clock-jump risk: NTP adjustments can cause early/late wake -
			 * mitigated by the while-loop recheck of deadline vs monotonic now. */
			struct timespec ts;
			clock_gettime(CLOCK_REALTIME, &ts);
			int64_t remainMs = deadlineMs - msMonoTimeMs();
			if (remainMs > 0) {
				ts.tv_sec += remainMs / 1000;
				ts.tv_nsec += (remainMs % 1000) * 1000000;
				if (ts.tv_nsec >= 1000000000) {
					ts.tv_sec += 1;
					ts.tv_nsec -= 1000000000;
				}
				pthread_cond_timedwait(&g->cv, &g->mutex, &ts);
			}
		}
		pthread_mutex_unlock(&g->mutex);
#endif
	}
	if (dec) msPoolBusyInc();  /* back to own work */
}

#endif /* _WIN32 || MSOS_WASM || MSOS_EMCC */

/* Amendment H: TLS definitions for deferred future release. MUST be defined
 * here (not static in the header) so all TUs share the same per-thread state —
 * a static _Thread_local in a header gives each TU its own copy, breaking
 * the cross-TU "test program msDecref → pool.c msFutureReleaseFlush at exit"
 * flow. */
#if MS_FUTURE_SUBMIT_REF
_Thread_local void* msFutureReleaseBuf[MS_FUTURE_RELEASE_CAP];
MS_TLS_PUBLISH(msFutureReleaseBuf)
_Thread_local int msFutureReleaseCount = 0;
MS_TLS_PUBLISH(msFutureReleaseCount)
#endif

#if defined(MSOS_WASM) || defined(MSOS_EMCC)
/* ===== msAwaitSlot — Thread-Local Pool with Heap Fallback ===== */

#define MS_SLOT_POOL_SIZE 64
static _Thread_local msAwaitSlot msSlotPool[MS_SLOT_POOL_SIZE];
static _Thread_local int32_t msSlotPoolIdx = 0;

void* msAwaitSlotCreate(int32_t n) {
	msAwaitSlot* s;
	if (msSlotPoolIdx < MS_SLOT_POOL_SIZE) {
		s = &msSlotPool[msSlotPoolIdx++];
	} else {
		/* Heap fallback for deep recursion + work stealing (24 bytes) */
		s = (msAwaitSlot*)msMemAlloc(sizeof(msAwaitSlot));
	}
	atomic_store_explicit(&s->pending, n, memory_order_relaxed);
	atomic_store_explicit(&s->failed, false, memory_order_relaxed);
	atomic_store_explicit(&s->cancelled, false, memory_order_relaxed);
	s->error = NULL;
	s->result = NULL;
	return (void*)s;
}

void msAwaitSlotRelease(void* sp) {
	msAwaitSlot* s = (msAwaitSlot*)sp;
	/* Check if pointer is within the TLS pool or heap-allocated */
	if (s >= &msSlotPool[0] && s < &msSlotPool[MS_SLOT_POOL_SIZE]) {
		/* Pool slot — only reclaim if this is the top-of-stack (strict LIFO).
		 * Help-first work stealing causes non-LIFO release order: the outer
		 * frame releases slot 0 before slot 3 (sequential await order).
		 * A blind idx-- would drop below still-active slots, and the next
		 * create would alias an in-use slot — corrupting results.
		 * Fix: only reclaim the topmost. Lower slots stay allocated until
		 * the stack unwinds. Pool has 64 entries (1.5KB), heap fallback
		 * handles overflow from very deep recursion. */
		if (msSlotPoolIdx > 0 && s == &msSlotPool[msSlotPoolIdx - 1]) {
			msSlotPoolIdx--;
		}
	} else {
		/* Heap fallback — free */
		msMemFree(s);
	}
}

#endif /* MSOS_WASM || MSOS_EMCC */

#endif /* !MSOS_BARE */

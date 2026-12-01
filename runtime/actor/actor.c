/*
 * MetaScript Actor — Shared global state definitions (anchor TU).
 *
 * actor.h / mailbox.h / selector.h are header-only with `static inline`
 * functions. Their globals MUST live in a single TU — `static` in a header
 * gives each .ms→.c TU its own private copy, breaking multi-module programs
 * (scheduler fragmentation, pool ID handoff, evt-buffer split).
 *
 * The `static inline` accessors compile per-TU but read/write the single
 * extern set defined below.
 */
#if !defined(MSOS_BARE) && !defined(MSOS_WASM) && !defined(MSOS_EMCC)

#include "runtime/core/system.h"  /* pulls in DRC + futures + msString (needed by actor.h) */
#include "runtime/actor/actor.h"
#include "runtime/actor/mailbox.h"
#include "runtime/actor/selector.h"  /* _msEvtBuf extern definition */

/* Per-thread current actor — set inside msActorProcess. */
MS_THREAD_LOCAL msActor* msCurrentActor = NULL;
MS_TLS_PUBLISH(msCurrentActor)

_Atomic(bool) msActorEntered = false;

msActor* msActorCurrentNoHoist(void) { return msCurrentActor; }

/* Per-thread scheduler ID — main thread = 0, pool worker N = N (1..workerCount).
 * Default -1 means "this thread is not a registered actor poller" so
 * msActorPollLocal early-returns instead of polling msSchedulers[-1]. */
MS_THREAD_LOCAL int msMySchedulerID = -1;
MS_TLS_PUBLISH(msMySchedulerID)

/* Fixed-size scheduler registry. msSchedulerCount is bumped to
 * `pool.workerCount + 1` on first actor registration, then immutable. */
msSchedActors msSchedulers[MS_MAX_SCHEDULERS];
int msSchedulerCount = 0;

pthread_once_t msActorSystemOnce = PTHREAD_ONCE_INIT;
_Atomic(bool) msActorSystemLive = false;

/* Round-robin counter for actor → scheduler assignment. */
_Atomic(int) msNextActorRR = 0;
_Atomic(int64_t) msActorStealCount = 0;

/* Idle-timeout fast path — when 0, msActorPollLocal skips the timeout scan. */
_Atomic(int) msActorsWithTimeout = 0;

/* Stop-pending fast path — when 0, msActorPollLocal skips the reap scan. */
_Atomic(int) msActorsStopPending = 0;

_Atomic(int) msActorsRetirePending = 0;

/* I19: pid table + hazard registry (see actor.h "Pid Table + Hazard Pins"). */
_Atomic(msPidSlot*) msPidSegs[MS_PID_SEG_COUNT] = {0};
_Atomic(uint64_t) msPidFreeHead = 0;
_Atomic(int32_t) msPidNextSlot = 0;
pthread_mutex_t msPidSegLock = PTHREAD_MUTEX_INITIALIZER;
_Atomic(msHazardRec*) msHazardHead = NULL;
MS_THREAD_LOCAL msHazardRec* msMyHazard = NULL;
MS_TLS_PUBLISH(msMyHazard)

/* Monitor ref counter (used by link/monitor primitives). */
_Atomic(int64_t) msNextMonitorRef = 1;

/* Name registry — open-addressed hash for registered actor names. */
msNameEntry* msNameRegistry = NULL;
int msNameRegistryCap = 0;
int msNameRegistryCount = 0;
pthread_mutex_t msNameRegistryLock = PTHREAD_MUTEX_INITIALIZER;
pthread_once_t msNameRegistryOnce = PTHREAD_ONCE_INIT;

/* Cycle detector actor (pinned to scheduler 0, created by msCDInit). */
msActor* msCycleDetectorActor = NULL;

/* Selector per-thread poll result buffer (selector.h). Single TU-shared
 * TLS slot so msSelectorWait/EventFd/EventFlags called across TUs on the
 * same thread share the same event data. */
MS_THREAD_LOCAL msReadyEvent _msEvtBuf[64];
MS_TLS_PUBLISH(_msEvtBuf)


bool msActorVisitRunJobs(msActor* a, const void* awaited) {
    return a->jobs != NULL && msActorRunJobs(a, a->jobs, MS_ACTOR_BATCH, awaited) > 0;
}

#endif /* !MSOS_BARE && !MSOS_WASM && !MSOS_EMCC */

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

/* The scheduler an actor made outside any actor is placed on while a spawn job runs: the job's
 * origin. NONE outside a job. Only these functions touch it. */
static MS_THREAD_LOCAL int32_t placeOrigin = MS_PLACE_NONE;

int32_t msPlaceOrigin(void) { return placeOrigin; }

/* The origin a job submitted here carries: the creating actor's scheduler, else the origin of
 * the job or callback running here, else the scheduler this thread owns (the loop thread owns 0).
 * A thread the runtime did not start has none, and the actor its job creates aborts by name. */
int32_t msPlaceCapture(void) {
    msActor* a = msCurrentActor;
    if (a != NULL) return a->schedulerID;
    if (placeOrigin != MS_PLACE_NONE) return placeOrigin;
    if (msMySchedulerID >= 0) return msMySchedulerID;
    return msIsLoopThread() ? 0 : MS_PLACE_FOREIGN;
}

int32_t msPlaceEnter(int32_t origin) {
    int32_t prev = placeOrigin;
    placeOrigin = origin;
    return prev;
}

/* A spare keeps the origin of the last job it ran: its loop callbacks after a job place like that
 * job's actors instead of aborting, and a spare runs only work submitted by a started thread. */
void msPlaceLeave(int32_t prev) {
    if (prev == MS_PLACE_NONE && msIsPoolWorker && msMySchedulerID < 0) return;
    placeOrigin = prev;
}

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


static msActorJob* msActorJobNew(msClosure cb, void (*drop)(void*), void* chain) {
    msActor* a = msCurrentActor;
    msActorJobs* j = msActorJobsEnsure(a);
    msActorJob* r = (msActorJob*)msMemAlloc0(sizeof(msActorJob));
    atomic_store_explicit(&r->refs, 2, memory_order_relaxed);
    r->pid = a->pid;
    r->cb = cb;
    r->drop = drop;
    r->chain = chain;
    r->startedBy = j->nowRunning;
    r->liveNext = j->live;
    if (j->live != NULL) j->live->livePrev = r;
    j->live = r;
    return r;
}

void msActorVisitPark(msActor* a) {
    msCurrentActor = NULL;
    msRootsLeaveActor(&a->roots);
}

void msActorVisitResume(msActor* a) {
    msRootsEnterActor(&a->roots);
    msCurrentActor = a;
}

bool msActorVisitRunJobs(msActor* a, const void* awaited) {
    return a->jobs != NULL && msActorRunJobs(a, a->jobs, MS_ACTOR_BATCH, awaited) > 0;
}

msClosure msActorStamp(msClosure cb, void (*drop)(void*), void* chain, void* source) {
    msActorJob* r = msActorJobNew(cb, drop, chain);
    if (chain != NULL) r->startedBy = ((msAsyncCbEnv*)chain)->scope;
    r->source = source;
    return (msClosure){ .fn = (msClosureFn)msActorJobFire, .env = r };
}

msActorScope msActorScopeNew(void) {
    msActorJobs* j = msActorJobsEnsure(msCurrentActor);
    uint64_t order = ++j->startCount;
    return (msActorScope){ .methodCall = j->nowRunning.methodCall != 0 ? j->nowRunning.methodCall : order, .startOrder = order };
}

msActorScope msActorScopeSwap(msActorScope next) {
    msActor* a = msCurrentActor;
    if (a == NULL) return (msActorScope){0};
    msActorJobs* j = msActorJobsEnsure(a);
    msActorScope outer = j->nowRunning;
    j->nowRunning = next;
    return outer;
}

msClosure msActorStampCollector(msClosure cb, void (*drop)(void*), void* source) {
    msActorJob* r = msActorJobNew(cb, drop, NULL);
    r->completion = true;
    r->source = source;
    return (msClosure){ .fn = (msClosureFn)msActorJobFire, .env = r };
}

static void msActorEnvDrop(void* env) {
    const msTypeInfo* t = msHeader(env)->type;
    if (msDecRefIsLast(env)) {
        MS_DESTROY_DISPATCH(t, env);
        msDestroyAndDispose(env);
    }
}

void* msActorStampTimer(msClosure cb, int64_t id, bool periodic) {
    msActorJob* r = msActorJobNew(cb, msActorEnvDrop, NULL);
    r->timerId = id;
    r->periodic = periodic;
    r->dropAfterRun = true;
    return r;
}

void* msActorStampEnvRelease(void* env) {
    msActorJob* r = msActorJobNew((msClosure){ .fn = (msClosureFn)msActorEnvDrop, .env = env }, msActorEnvDrop, NULL);
    atomic_store_explicit(&r->envBusy, true, memory_order_relaxed);
    return r;
}

static void msFutureSettleOnActor(void* fut) {
    msFutureEndLend((msFutureBase*)fut);
    msFutureFireCallbacks((msFutureBase*)fut);
    msFutureDrcDestroy(fut);
}

static void msFutureInFlightDrop(void* fut) {
    msFutureDrcDestroy(fut);
}

void* msActorStampCompletion(void* fut) {
    msActorJob* r = msActorJobNew((msClosure){ .fn = (msClosureFn)msFutureSettleOnActor, .env = fut }, msFutureInFlightDrop, NULL);
    r->completion = true;
    r->source = fut;
    atomic_store_explicit(&r->envBusy, true, memory_order_relaxed);
    return r;
}

void msActorCompletionPost(void* fut) {
    msActorJob* r = (msActorJob*)((msFutureBase*)fut)->completionQueue;
    msActorJobEnvIdle(r);
    msActorJobFire(r);
}

void msActorCompletionTimer(void* fut, int64_t id) {
    ((msActorJob*)((msFutureBase*)fut)->completionQueue)->timerId = id;
}

void msActorCompletionRelease(void* fut) {
    if (msCurrentActor == NULL) {
        fputs("internal: a future an actor's visit made is released off that actor (ULTRALOCK M1)\n", stderr);
        abort();
    }
    msFutureDrcDestroy(fut);
}

void msActorJobEnvIdle(void* r) {
    atomic_store_explicit(&((msActorJob*)r)->envBusy, false, memory_order_release);
}

void msActorJobFire(void* r) {
    msActorJobPost((msActorJob*)r);
    msActorJobUnref((msActorJob*)r);
}

void msActorJobTick(void* r) {
    msActorJobPost((msActorJob*)r);
}

void msActorJobCancelMark(void* r) {
    atomic_store_explicit(&((msActorJob*)r)->cancelled, true, memory_order_release);
}

void msActorJobAbandon(void* raw) {
    msActorJob* r = (msActorJob*)raw;
    atomic_store_explicit(&r->cancelled, true, memory_order_release);
    msActorPostJob(r->pid, r);
    msActorJobUnref(r);
}

void msActorClearTimerJob(int64_t id) {
    msActor* a = msCurrentActor;
    if (a != NULL && a->jobs != NULL) msActorJobsCancelTimer(a->jobs, id);
}

extern void* msAsyncCurrentChain(void);  /* dispatchFull.c */

void msActorLendNote(void* fut) {
    msActorLendNoteIn(msCurrentActor, fut, msAsyncCurrentChain());
}

void msActorLendStepped(void* chain) {
    msActor* a = msCurrentActor;
    if (a != NULL && a->jobs != NULL && a->jobs->lentLen > 0) msActorLendJoin(a->jobs, chain);
}

#endif /* !MSOS_BARE && !MSOS_WASM && !MSOS_EMCC */

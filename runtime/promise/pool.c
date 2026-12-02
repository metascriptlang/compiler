#if defined(MSOS_WASM) || defined(MSOS_EMCC)
#include "runtime/core/system.h"
#include "runtime/core/errorf.h"
#include "runtime/promise/pool.h"

/* No worker thread exists on this target: every spawn runs on the spawning thread, so its
 * future is complete before anything awaits it and nothing ever helps or waits on a pool. */
_Thread_local bool msIsPoolWorker = false;
_Thread_local int msPoolWorkerSchedId = 0;
MS_TLS_PUBLISH(msIsPoolWorker)

void msPoolSubmit(struct msSpawnCtx* ctx) { msSpawnWorkerRun(ctx); }
bool msPoolRunEdge(const void* awaited, bool follow, bool descend) { (void)awaited; (void)follow; (void)descend; return false; }
bool msPoolCompensate(const void* awaited, const char* wait) { (void)awaited; (void)wait; return false; }
void msPoolCompensateEnd(void) {}
const msTaskFrame* msPoolFrameSwap(const msTaskFrame* frame) { (void)frame; return NULL; }
int32_t msPoolRunningPeek(void) { return 0; }
int32_t msPoolSparesPeek(void) { return 0; }
void msPoolUnwound(int32_t running, int32_t spares, void* error) { (void)running; (void)spares; (void)error; }
void msFutureEdgeAll(void* result, void** inputs, int32_t count) { (void)result; (void)inputs; (void)count; }
void msFutureEdgeSettle(void* result, int32_t index) { (void)result; (void)index; }
void msFutureEdgeAwait(void* retFut, void* awaited) { (void)retFut; (void)awaited; }
bool msFutureWaitsOn(const void* awaited, const void* target) { return target == awaited; }
bool msPoolBusyDec(void) { return false; }
void msPoolBusyInc(void) {}
int32_t msPoolPendingPeek(void) { return 0; }
int32_t msPoolThreadPeek(void) { return 0; }
bool msPoolSetWorkerCount(int32_t count) { (void)count; return false; }
void msPoolPendingAdd(int32_t delta) { (void)delta; }

#elif !defined(MSOS_BARE)
/*
 * What the thread pool keeps in C (the pool itself is std/core/promise/pool.cms): the thread-local
 * slots the emitted C and kept C name, msPoolRunQueued (it publishes the address of a stack frame in
 * a thread-local, which the checker's escape rule refuses), the Windows thread-exit arming, and the
 * hooks a C compiler flag selects.
 */
#include "runtime/core/system.h"  /* pulls in thread.h + msDecref + msCurrException */
#include "runtime/promise/pool.h"
#include <stdio.h>
#include <stdlib.h>
#include <stdatomic.h>
#ifndef _WIN32
#include <unistd.h>
#endif

_Thread_local bool msIsPoolWorker = false;
_Thread_local int msPoolWorkerSchedId = 0;
MS_TLS_PUBLISH(msIsPoolWorker)

_Thread_local const msTaskFrame* msPoolFrame = NULL;
_Thread_local int32_t msPoolRunning = 0;
_Thread_local int32_t msPoolSpares = 0;

static void msPoolRunsGrow(void) {
    int32_t oldRunsCap = msPoolRunsCap;
    msPoolRunsCap = msPoolRunsCap == 0 ? 8 : msPoolRunsCap * 2;
    msPoolRuns = (struct msSpawnCtx*)msRealloc(msPoolRuns, (size_t)oldRunsCap * sizeof(struct msSpawnCtx), (size_t)msPoolRunsCap * sizeof(struct msSpawnCtx));
    if (msPoolRuns == NULL) {
        msErrorf("msPoolRunQueued: out of memory for %d running tasks\n", msPoolRunsCap);
        abort();
    }
}

extern _Atomic(int32_t) msPoolPendingCount;  /* std/core/promise/pool.cms */

/* The task's frame lives on this stack for the run and is published in a thread-local that the
 * run restores, which the checker's escape rule cannot see as safe. Decrement only after the
 * run: the run posts the task's completion, which the exit drain must see once the count it
 * reads reaches 0. */
void msPoolRunQueued(struct msSpawnCtx* task) {
    msTaskFrame frame = {
        task->fut != NULL ? task->fut : task->slotGroup != NULL ? task->slotGroup : (const void*)task->group,
        task->parent,
    };
    const msTaskFrame* outer = msPoolFrame;
    msPoolFrame = &frame;
    if (msPoolRunning == msPoolRunsCap) msPoolRunsGrow();
    msPoolRuns[msPoolRunning++] = *task;
    msPoolRunTask(task);
    msPoolRunning--;
    msPoolFrame = outer;
    atomic_fetch_sub_explicit(&msPoolPendingCount, 1, memory_order_release);
}

#ifdef MSPOOL_STATS
static _Atomic(int32_t) msPoolEdgeRunCount = 0;

int32_t msPoolEdgeRuns(void) {
    return atomic_load_explicit(&msPoolEdgeRunCount, memory_order_relaxed);
}
#endif

void msPoolEdgeRan(void) {
#ifdef MSPOOL_STATS
    atomic_fetch_add_explicit(&msPoolEdgeRunCount, 1, memory_order_relaxed);
#endif
}

void msPoolLedgerThreadStart(void) { MS_LEDGER_COUNT(MS_LEDGER_THREAD_START); }

void msPoolLedgerCollect(void) {
#ifdef MS_DRC_LEDGER
    msOrcCollect();
#endif
}

int32_t msPoolConfiguredWorkers(void) {
#ifdef MS_POOL_WORKERS
    return MS_POOL_WORKERS;
#else
    return 0;
#endif
}

_Thread_local struct msSpawnCtx* msPoolRuns = NULL;
_Thread_local int32_t msPoolRunsCap = 0;

#ifdef _WIN32
/* The Windows thread-exit arming stays in C: std/core/promise/pool.cms arms it on the other targets. */
void msThreadExit(void);
static INIT_ONCE msThreadExitOnce = INIT_ONCE_STATIC_INIT;
static DWORD msThreadExitKey = FLS_OUT_OF_INDEXES;

static void NTAPI msThreadExitRun(PVOID armed) {
    if (armed != NULL) msThreadExit();
}

static BOOL CALLBACK msThreadExitCreate(PINIT_ONCE once, PVOID param, PVOID* context) {
    (void)once; (void)param; (void)context;
    msThreadExitKey = FlsAlloc(msThreadExitRun);
    return msThreadExitKey != FLS_OUT_OF_INDEXES;
}

void msThreadExitArm(void* armed) {
    if (!InitOnceExecuteOnce(&msThreadExitOnce, msThreadExitCreate, NULL, NULL) || !FlsSetValue(msThreadExitKey, armed)) {
        msErrorf("msThreadAttach: no fiber-local slot for the thread-exit release (error %lu)\n", (unsigned long)GetLastError());
        abort();
    }
}
#endif

#endif /* MSOS_WASM || MSOS_EMCC, else !MSOS_BARE */

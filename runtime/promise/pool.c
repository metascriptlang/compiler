#if !defined(MSOS_BARE) && !defined(MSOS_WASM) && !defined(MSOS_EMCC)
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

#endif

/*
 * Layouts of the thread pool (std/core/promise/pool.cms) that kept C reads, and the symbols the
 * MetaScript pool reads from kept C. Included by pool.h and by pool.cms; declares no routine the
 * pool defines, so the module's own definitions never meet a prototype of another signature.
 */
#ifndef MS_POOL_LAYOUT_H
#define MS_POOL_LAYOUT_H

#include <stdbool.h>
#include <stdint.h>
#include <stdatomic.h>
#include "runtime/hcrTls.h"

#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#endif

struct msSpawnCtx;

#define MS_POOL_MAX_WORKERS 256
#define MS_POOL_IDLE_WORDS (MS_POOL_MAX_WORKERS / 64)

typedef struct {
#ifdef _WIN32
	HANDLE* workers;            /* worker thread handles (CreateThread) */
#else
	pthread_t* workers;         /* worker thread handles (pthread_create) */
#endif
	int workerCount;            /* N = CPU cores (auto-detected) */
	struct msSpawnCtx* queue;   /* circular buffer — structs INLINE (Malebolgia: zero alloc) */
	int head;                   /* dequeue index */
	int tail;                   /* enqueue index */
	int cap;                    /* queue capacity */
#ifdef _WIN32
	CRITICAL_SECTION cs;        /* protects queue + shutdown flag */
	CONDITION_VARIABLE workerConds[MS_POOL_MAX_WORKERS]; /* per-worker: targeted wake */
	CONDITION_VARIABLE space;    /* signaled when task dequeued (backpressure) */
#else
	pthread_mutex_t mutex;      /* protects queue + shutdown flag */
	pthread_cond_t workerConds[MS_POOL_MAX_WORKERS]; /* per-worker: targeted wake (no broadcast) */
	pthread_cond_t space;       /* signaled when task dequeued (backpressure) */
#endif
	_Atomic(uint64_t) idleMask[MS_POOL_IDLE_WORDS]; /* bit i set = pool thread i is sleeping */
	int busyCount;              /* number of workers currently executing tasks */
	bool shutdown;              /* set true to stop workers */
} msThreadPool;

/* A queued task's running ancestor that joins it: a task running on some thread,
 * kept on that thread's stack until it returns, so after its joined descendants. */
typedef struct msTaskFrame {
	const void* target;                 /* the future, slot or group the task completes */
	const struct msTaskFrame* parent;   /* the running task that joins this one, or NULL */
} msTaskFrame;

extern int msSchedulerCount;
extern _Atomic(int) msActorsRetirePending;
MS_TLS_EXTERN(int, msMySchedulerID);
MS_TLS_EXTERN(bool, msIsPoolWorker);
MS_TLS_EXTERN(int, msPoolWorkerSchedId);
MS_TLS_EXTERN(const msTaskFrame*, msPoolFrame);
MS_TLS_EXTERN(int32_t, msPoolRunning);
MS_TLS_EXTERN(int32_t, msPoolSpares);
MS_TLS_EXTERN(struct msSpawnCtx*, msPoolRuns);
MS_TLS_EXTERN(int32_t, msPoolRunsCap);
extern bool msWorkerIoPending(void);
extern int msWorkerEnginePoll(int timeoutMs);
extern int msWorkerTimerDelayMs(void);
extern bool msWorkerLoopPending(void);
extern bool msWorkerLoopPump(void);
extern bool msTimerFiresHere(const void* fut);
void msPoolRunQueued(struct msSpawnCtx* task);
void msPoolRunTask(struct msSpawnCtx* task);
void msPoolEdgeRan(void);
bool msCompletionQueueDrainAll(void);
void msPoolLedgerThreadStart(void);
void msPoolLedgerCollect(void);
void msPoolRunsGrow(void);
/* The worker count a build fixes with -DMS_POOL_WORKERS=N; 0 asks the pool to count the CPUs. */
#ifndef MS_POOL_WORKERS
#define MS_POOL_WORKERS 0
#endif
#ifdef _WIN32
void msThreadExitArm(void* armed);
#endif

#endif

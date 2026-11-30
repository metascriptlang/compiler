/*
 * MetaScript Thread Pool — Malebolgia-style fixed worker pool
 *
 * N worker threads (N = CPU cores) wait on a shared task queue.
 * msSpawn submits tasks to the queue instead of creating threads.
 * Workers pick up tasks and execute them, then wait for the next.
 *
 * O(1) task dispatch vs O(n) thread creation.
 */
#ifndef MS_POOL_H
#define MS_POOL_H

#include <stdbool.h>
#include <stdint.h>
#include <stdatomic.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#endif

/* Forward declaration — msSpawnCtx defined in thread.h */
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

/* Lazy-init singleton pool (first msPoolSubmit call initializes) */
msThreadPool* msPoolGet(void);

/* Submit task to pool — called by msSpawn instead of pthread_create */
void msPoolSubmit(struct msSpawnCtx* ctx);

/* Shutdown pool — drain queue, join all workers. Called at process exit. */
void msPoolShutdown(void);

/* Registers a handler local to the calling thread. A pool worker runs its handlers
 * as it exits, last registered first. */
void msOnThreadDestruction(void (*handler)(void));

/* A queued task's running ancestor that joins it: a task running on some thread,
 * kept on that thread's stack until it returns, so after its joined descendants. */
typedef struct msTaskFrame {
	const void* target;                 /* the future, slot or group the task completes */
	const struct msTaskFrame* parent;   /* the running task that joins this one, or NULL */
} msTaskFrame;

/* A blocked waiter runs one queued task its awaited target depends on and returns
 * true, or returns false when none is queued. `awaited` is a future, an
 * msAwaitGroup or an msAwaitSlot; with `follow`, a future's wait edges are followed
 * (Promise.all / allSettled inputs, the future an async function is suspended on);
 * with `descend`, a queued task a running task of the closure joins counts too. */
bool msPoolRunEdge(const void* awaited, bool follow, bool descend);
#ifdef MSPOOL_STATS
int32_t msPoolEdgeRuns(void);
#endif

/* Sets the running task of this thread and returns the previous one. A callback runs
 * under NULL: what it spawns has no joining ancestor. */
const msTaskFrame* msPoolFrameSwap(const msTaskFrame* frame);

/* The queued tasks this thread is running and the spares its waits started. A fault
 * that unwinds past them hands the counts read before it to msPoolUnwound with the
 * error that reports it: the runs never return, so each one's target fails with
 * `error` (its awaiter would wait forever) and its pending count, which the exit drain
 * waits on, is released; each spare is ended as its wait would have ended it. */
int32_t msPoolRunningPeek(void);
int32_t msPoolSparesPeek(void);
void msPoolUnwound(int32_t running, int32_t spares, void* error);

/* Called where a waiter on the future `awaited` would park. When its closure holds a
 * leaf no spawn completes, tasks stay queued, no worker is idle and fewer than
 * workerCount threads run, it wakes a spare or starts one (true: pair with
 * msPoolCompensateEnd when the wait ends). At the thread limit it fails loud, naming
 * `wait`. A group or slot wait never compensates: its own tasks are queued or running. */
bool msPoolCompensate(const void* awaited, const char* wait);
void msPoolCompensateEnd(void);

/* busyCount signaling for wait paths. Workers decrement on entering wait
 * (msAwaitSlotWait, msWaitForReady) so shouldSend sees available capacity.
 * Re-increment when exiting the wait loop. */
/* Returns whether it decremented — the decrement saturates at 0, so re-increment
 * ONLY when it did, or the counter drifts up and shouldSend inlines spawns an idle pool could take. */
bool msPoolBusyDec(void);
void msPoolBusyInc(void);
int32_t msPoolPendingPeek(void);
bool msPoolQuiescentWith(bool (*mainIdle)(void));

/* Registers the io engine's hooks: wake(engine) breaks that engine's poll, current() answers the
 * calling thread's engine or NULL. The engine registers them when its first engine is created. */
void msPoolSetIoWake(void (*wake)(void* engine), void* (*current)(void));

/* Wake a specific worker by scheduler ID (targeted: no spurious wakeups) */
void msPoolWakeWorker(int schedulerID);
void msPoolWakeThief(int ownerSchedulerID);

/* Wake all pool workers (shutdown, fallback) */
void msPoolWakeWorkers(void);

/* Register actor polling hooks (called by actor.h during init) */
void msPoolSetActorPollHook(bool (*pollFn)(void));

#endif /* MS_POOL_H */

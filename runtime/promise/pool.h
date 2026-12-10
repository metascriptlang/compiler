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
#include "runtime/promise/poolLayout.h"

/* Lazy-init singleton pool (first msPoolSubmit call initializes) */
msThreadPool* msPoolGet(void);

/* Submit task to pool — called by msSpawn instead of pthread_create */
void msPoolSubmit(struct msSpawnCtx* ctx);

/* Shutdown pool — drain queue, join all workers. Called at process exit. */
void msPoolShutdown(void);

/* Registers a handler local to the calling thread. A pool worker runs its handlers
 * as it exits, last registered first. */
void msOnThreadDestruction(void (*handler)(void));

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
void msPoolPendingAdd(int32_t delta);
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

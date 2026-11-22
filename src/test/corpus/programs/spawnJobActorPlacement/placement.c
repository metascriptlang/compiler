#include <stdatomic.h>
#include "runtime/core/system.h"
#include "runtime/actor/actor.h"
#include "placement.h"

enum { OFF_POOL = 0, WORKER = 1, SPARE = 2 };
static _Atomic(int32_t) jobThread = -1;

/* Records the kind of the thread that runs the caller: a pool spare owns no scheduler. */
int32_t msTestNoteJobThread(void) {
	int32_t kind = !msIsPoolWorker ? OFF_POOL : msMySchedulerID < 0 ? SPARE : WORKER;
	atomic_store(&jobThread, kind);
	return kind;
}

int32_t msTestJobThread(void) { return atomic_load(&jobThread); }

int32_t msTestCurrentActorScheduler(void) { return msCurrentActor->schedulerID; }

#include <pthread.h>
#include "runtime/core/system.h"
#include "abortProbe.h"
#include "foreign.h"

static void* createActor(void* unused) {
	(void)unused;
	foreignActorWork();
	return NULL;
}

int32_t msTestActorOnForeignThread(void) {
	msTestExpectActorAbort();
	pthread_t t;
	pthread_create(&t, NULL, createActor, NULL);
	pthread_join(t, NULL);
	return 0;
}

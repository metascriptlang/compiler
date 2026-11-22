#include <pthread.h>
#include "runtime/core/system.h"
#include "foreign.h"

static void* sendToActor(void* unused) {
	(void)unused;
	foreignSendWork();
	return NULL;
}

int32_t msTestSendOnForeignThread(void) {
	pthread_t t;
	pthread_create(&t, NULL, sendToActor, NULL);
	pthread_join(t, NULL);
	return 0;
}

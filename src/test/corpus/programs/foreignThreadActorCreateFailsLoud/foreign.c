#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "runtime/core/system.h"
#include "foreign.h"

static int realStderr;

static void onAbort(int sig) {
	(void)sig;
	char msg[512] = {0};
	lseek(2, 0, SEEK_SET);
	ssize_t n = read(2, msg, sizeof(msg) - 1);
	dup2(realStderr, 2);
	fputs(n > 0 && strstr(msg, "an actor was created on a thread the runtime did not start") ? "aborted foreign actor\n" : "aborted other\n", stdout);
	fflush(stdout);
	exit(7);
}

static void* createActor(void* unused) {
	(void)unused;
	foreignActorWork();
	return NULL;
}

static void* sendToActor(void* unused) {
	(void)unused;
	foreignSendWork();
	return NULL;
}

static int32_t runOnForeignThread(void* (*body)(void*)) {
	pthread_t t;
	pthread_create(&t, NULL, body, NULL);
	pthread_join(t, NULL);
	return 0;
}

int32_t msTestActorOnForeignThread(void) {
	signal(SIGABRT, onAbort);
	realStderr = dup(2);
	dup2(fileno(tmpfile()), 2);
	runOnForeignThread(createActor);
	dup2(realStderr, 2);
	return 0;
}

int32_t msTestSendOnForeignThread(void) {
	return runOnForeignThread(sendToActor);
}

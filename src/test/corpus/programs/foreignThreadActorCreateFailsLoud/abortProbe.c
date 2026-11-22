#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "abortProbe.h"

static int realStderr;
static const char* expected;
static atomic_flag fired = ATOMIC_FLAG_INIT;

static void onAbort(int sig) {
	(void)sig;
	while (atomic_flag_test_and_set(&fired)) sleep(10);
	char msg[512] = {0};
	lseek(2, 0, SEEK_SET);
	ssize_t n = read(2, msg, sizeof(msg) - 1);
	dup2(realStderr, 2);
	fputs(n > 0 && strstr(msg, expected) ? "aborted actor create\n" : "aborted other\n", stdout);
	fflush(stdout);
	_exit(7);
}

void msTestExpectActorAbort(int32_t onSpare) {
	expected = onSpare ? "an actor was created on a pool spare" : "an actor was created on a thread the runtime did not start";
	signal(SIGABRT, onAbort);
	realStderr = dup(2);
	dup2(fileno(tmpfile()), 2);
}

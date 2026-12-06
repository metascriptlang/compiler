#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "runtime/drc.h"
#include "rcFamily.h"

typedef void (*childOp)(void* cell);

static void plainDecref(void* cell) { msDecRefIsLast(cell); }
static void atomicDecref(void* cell) { msAtomicDecRefIsLast(cell); }
static void arcAllocPlainTyped(void* unused) {
	static msTypeInfo plain = { .name = "PlainTyped" };
	(void)unused;
	msAllocArc(32, &plain);
}

static int32_t childAbortsWithMismatch(childOp op, void* cell) {
	FILE* log = tmpfile();
	if (!log) return -1;
	pid_t pid = fork();
	if (pid < 0) { fclose(log); return -1; }
	if (pid == 0) {
		if (dup2(fileno(log), STDERR_FILENO) < 0) _exit(1);
		op(cell);
		_exit(0);
	}
	int status;
	pid_t waited;
	do { waited = waitpid(pid, &status, 0); } while (waited < 0 && errno == EINTR);
	bool mismatch = false;
	if (waited == pid && WIFSIGNALED(status) && WTERMSIG(status) == SIGABRT && fseek(log, 0, SEEK_SET) == 0) {
		char line[512];
		while (fgets(line, sizeof(line), log)) {
			if (strstr(line, "RC-FAMILY MISMATCH")) { mismatch = true; break; }
		}
	}
	fclose(log);
	return mismatch;
}

int32_t msTestPlainDecrefAborts(void* cell) { return childAbortsWithMismatch(plainDecref, cell); }
int32_t msTestAtomicDecrefAborts(void* cell) { return childAbortsWithMismatch(atomicDecref, cell); }
int32_t msTestPlainTypedArcAllocAborts(void) { return childAbortsWithMismatch(arcAllocPlainTyped, NULL); }

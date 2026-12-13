#include <stdatomic.h>
#include <stdio.h>
#include "runtime/core/system.h"
#include "runtime/promise/pool.h"
#include "destroy.h"

static _Thread_local int phase;
static _Atomic int pending;
static _Atomic int total;
static _Atomic int bad;

static void registeredFirst(void) {
	if (phase != 1) atomic_fetch_add(&bad, 1);
	phase = 0;
	if (atomic_fetch_sub(&pending, 1) == 1) {
		int misses = atomic_load(&bad);
		if (misses == 0) fputs("handlers ran last registered first\n", stdout);
		else printf("handlers out of order: %d\n", misses);
		fflush(stdout);
	}
}

static void registeredSecond(void) {
	if (phase != 0) atomic_fetch_add(&bad, 1);
	phase = 1;
}

int32_t msTestRegisterPair(void) {
	if (!msIsPoolWorker) return 0;
	atomic_fetch_add(&pending, 1);
	atomic_fetch_add(&total, 1);
	msOnThreadDestruction(registeredFirst);
	msOnThreadDestruction(registeredSecond);
	return 1;
}

int32_t msTestPairsTotal(void) { return atomic_load(&total); }

#include "runtime/drc.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

#ifdef __APPLE__
#define THREADS 2000
extern void _tlv_atexit(void (*terminator)(void*), void* arg);

static void* lateCells[THREADS];

static void lateAllocate(void* slot) {
    void* p = msMemAlloc(64);
    *(void**)slot = p;
    msMemFree(p);
}

static void* foreignThread(void* slot) {
    _tlv_atexit(lateAllocate, slot);
    msMemFree(msMemAlloc(64));
    return NULL;
}

int32_t msForeignThreadExitLateAlloc(void) {
    for (int i = 0; i < THREADS; ++i) {
        pthread_t t;
        if (pthread_create(&t, NULL, foreignThread, &lateCells[i]) != 0) abort();
        pthread_join(t, NULL);
    }
    int distinct = 0;
    for (int i = 0; i < THREADS; ++i) {
        int seen = 0;
        for (int j = 0; j < i && !seen; ++j) seen = lateCells[j] == lateCells[i];
        distinct += !seen;
    }
    fprintf(stderr, "late-alloc cells: %d distinct of %d\n", distinct, THREADS);
    if (distinct > 8) {
        fprintf(stderr, "GUARD-FAIL late allocation after the exit release left %d regions unreleased\n", distinct);
        return 1;
    }
    return 0;
}
#else
int32_t msForeignThreadExitLateAlloc(void) { return 2; }
#endif

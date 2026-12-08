#ifndef MSOS_BARE
/*
 * The await group and the await-slot pool are std/core/promise/awaitGroup.cms on every target.
 * What stays here is the thread-local slots published for the hot-reload image: a load-time
 * constructor (MS_TLS_PUBLISH) has no spelling in std.
 */
#include "runtime/core/system.h"
#include "awaitGroup.h"
#include "pool.h"

/* Amendment H: TLS definitions for deferred future release. MUST be defined
 * here (not static in the header) so all TUs share the same per-thread state —
 * a static _Thread_local in a header gives each TU its own copy, breaking
 * the cross-TU "test program msDecref → pool.c msFutureReleaseFlush at exit"
 * flow. */
#if MS_FUTURE_SUBMIT_REF
_Thread_local void* msFutureReleaseBuf[MS_FUTURE_RELEASE_CAP];
MS_TLS_PUBLISH(msFutureReleaseBuf)
_Thread_local int msFutureReleaseCount = 0;
MS_TLS_PUBLISH(msFutureReleaseCount)
#endif

#endif /* !MSOS_BARE */

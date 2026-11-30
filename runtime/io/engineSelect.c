/*
 * MetaScript I/O Engine — Backend Selection
 *
 * Linux: io_uring by default (raw syscalls, zero dependency).
 * macOS/BSD: the readiness engine is std/io/engineReadiness.cms; only its macOS file-watch half is C.
 * Emscripten/WASI: no engine; std/fs/watch reports unsupported.
 */

#include "engine.h"
#include "runtime/promise/pool.h"

#if MS_IO_HAS_ENGINE && !defined(MS_IO_ENGINE_IN_MS)
#include "runtime/promise/dispatch.h"
MS_TLS_EXTERN(bool, msIsPoolWorker);  /* pool.c */

static int msIoPollThreadEngine(int timeoutMs) {
	msIoEngine* e = msGetIoEngineIfExists();
	return e == NULL ? 0 : msIoEnginePoll(e, timeoutMs);
}

/* A pool thread parks in its engine while a read is pending (ULTRALOCK A9), wired as a serve
 * loop wires its engine, so a loop message or a targeted wake breaks the poll. */
static void msIoEngineCreated(int engineFd) {
	msPoolSetIoWake((void (*)(void*))msIoEngineWake, (void* (*)(void))msGetIoEngineIfExists);
	msDispatcherWatchIoEngine(engineFd, msIoPollThreadEngine);
	if (msIsPoolWorker) msIoEngineAddWakeFd(msGetIoEngineIfExists(), msGetWakePipeFd());
}
#endif


#if !MS_IO_HAS_ENGINE
#elif defined(__linux__)
  #include "engineUring.c"
#elif defined(_WIN32)
  #include "engineIOCP.c"
#elif defined(__APPLE__) && TARGET_OS_OSX
  #include "engineWatchMac.c"
#endif

#ifndef MS_CORE_CLOEXEC_H
#define MS_CORE_CLOEXEC_H

#if defined(_WIN32) || defined(__EMSCRIPTEN__) || defined(__wasi__)
#define msCloexecOrClose(fd) (fd)
#define msPipeCloexec(fds) pipe(fds)
#else
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include "runtime/spawnLock.h"

static inline int msCloexecOrClose(int fd) {
	if (fd < 0) return fd;
	if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0) {
		int err = errno;
		close(fd);
		errno = err;
		return -1;
	}
	return fd;
}

static inline int msPipeCloexec(int fds[2]) {
	msSpawnLockTake();
	int made = pipe(fds);
	if (made == 0 && (fcntl(fds[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(fds[1], F_SETFD, FD_CLOEXEC) < 0)) {
		int err = errno;
		close(fds[0]);
		close(fds[1]);
		errno = err;
		made = -1;
	}
	msSpawnLockRelease();
	return made;
}
#endif

#endif

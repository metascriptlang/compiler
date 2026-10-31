#ifndef MS_CORE_CLOEXEC_H
#define MS_CORE_CLOEXEC_H

#if defined(_WIN32) || defined(__EMSCRIPTEN__) || defined(__wasi__)
#define msSpawnLock() ((void)0)
#define msSpawnUnlock() ((void)0)
#define msCloexecOrClose(fd) (fd)
#define msPipeCloexec(fds) pipe(fds)
#define msFopenCloexec(path, mode) fopen(path, mode)
#else
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <unistd.h>

extern pthread_mutex_t _msSpawnCreateLock;

static inline void msSpawnLock(void) { pthread_mutex_lock(&_msSpawnCreateLock); }
static inline void msSpawnUnlock(void) { pthread_mutex_unlock(&_msSpawnCreateLock); }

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
	msSpawnLock();
	int made = pipe(fds);
	if (made == 0 && (fcntl(fds[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(fds[1], F_SETFD, FD_CLOEXEC) < 0)) {
		int err = errno;
		close(fds[0]);
		close(fds[1]);
		errno = err;
		made = -1;
	}
	msSpawnUnlock();
	return made;
}

static inline FILE* msFopenCloexec(const char* path, const char* mode) {
	int flags = mode[0] == 'r' ? O_RDONLY : mode[0] == 'w' ? (O_WRONLY | O_CREAT | O_TRUNC) : (O_WRONLY | O_CREAT | O_APPEND);
	int fd = open(path, flags | O_CLOEXEC, 0666);
	if (fd < 0) return NULL;
	FILE* f = fdopen(fd, mode);
	if (f == NULL) {
		int err = errno;
		close(fd);
		errno = err;
	}
	return f;
}
#endif

#endif

#ifndef MS_CORE_CLOEXEC_H
#define MS_CORE_CLOEXEC_H

#if defined(_WIN32) || defined(__EMSCRIPTEN__) || defined(__wasi__)
#define msCloexecOrClose(fd) (fd)
#define msPipeCloexec(fds) pipe(fds)
#else
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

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

#if defined(__linux__) || defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__)
extern int pipe2(int fds[2], int flags);

static inline int msPipeCloexec(int fds[2]) {
	return pipe2(fds, O_CLOEXEC);
}
#else
// The spawn lock is std/process's Locked cell, which runtime C cannot reach before that module's init, so a child
// spawned on another thread between pipe() and the fcntl can still inherit the pair here (macOS has no pipe2).
static inline int msPipeCloexec(int fds[2]) {
	int made = pipe(fds);
	if (made == 0 && (fcntl(fds[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(fds[1], F_SETFD, FD_CLOEXEC) < 0)) {
		int err = errno;
		close(fds[0]);
		close(fds[1]);
		errno = err;
		made = -1;
	}
	return made;
}
#endif
#endif

#endif

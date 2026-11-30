/*
 * MetaScript File System Runtime — POSIX: the one routine that stays C.
 * Selected by compile.ms when --os != windows.
 */
#include "runtime/fs/header.h"
#include <stdlib.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#if defined(__APPLE__)
#include <sys/clonefile.h>
#include <sys/time.h>
#elif defined(__linux__)
#include <fcntl.h>
#include <sys/ioctl.h>
#if __has_include(<linux/fs.h>)
#include <linux/fs.h>
#endif
#endif

/* Stays C: FICLONE exists only where <linux/fs.h> does and defines it, and a MetaScript `when`
 * selects on the target, not on a header or a macro being present. */
int32_t msFsCloneFile(const char* src, const char* dst, int32_t exclusive) {
#if defined(__APPLE__)
	(void)exclusive;
	if (clonefile(src, dst, 0) != 0) return errno;
	if (utimes(dst, NULL) == 0) return 0;
	int err = errno;
	unlink(dst);
	return err;
#elif defined(__linux__) && defined(FICLONE)
	int in = open(src, O_RDONLY | O_CLOEXEC);
	if (in < 0) return errno;
	int out = open(dst, O_WRONLY | O_CREAT | (exclusive ? O_EXCL : O_TRUNC) | O_CLOEXEC, 0666);
	if (out < 0) {
		int err = errno;
		close(in);
		return err;
	}
	int err = ioctl(out, FICLONE, in) == 0 ? 0 : errno;
	close(in);
	close(out);
	if (err != 0) unlink(dst);
	return err;
#else
	(void)src;
	(void)dst;
	(void)exclusive;
	return ENOTSUP;
#endif
}

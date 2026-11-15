/*
 * MetaScript File System Runtime — POSIX implementation
 *
 * macOS, Linux, FreeBSD, etc. Uses stat/opendir/readdir/unlink/mkdir/chmod.
 * Selected by compile.ms when --os != windows.
 */
#include "runtime/fs/header.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <unistd.h>
#include <dirent.h>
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

static _Thread_local int _msFsLastErrno = 0;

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

int32_t msFsLastErrno(void) {
	return (int32_t)_msFsLastErrno;
}

/* ===== Directory ===== */

msString msFsReadDirEntries(msString path) {
	_msFsLastErrno = 0;
	const char* cpath = msStringToCString(path);
	DIR* d = opendir(cpath);
	if (!d) {
		_msFsLastErrno = errno;
		return MS_EMPTY_STRING;
	}
	size_t cap = 4096;
	size_t len = 0;
	char* buf = (char*)msMemAlloc(cap);
	if (!buf) {
		closedir(d);
		_msFsLastErrno = ENOMEM;
		return MS_EMPTY_STRING;
	}
	size_t pathLen = strlen(cpath);
	struct dirent* e;
	while ((e = readdir(d)) != NULL) {
		/* Skip "." and ".." */
		if (e->d_name[0] == '.' &&
		    (e->d_name[1] == '\0' ||
		     (e->d_name[1] == '.' && e->d_name[2] == '\0'))) {
			continue;
		}
		size_t nlen = strlen(e->d_name);
		int isDir = 0;
#ifdef DT_DIR
		if (e->d_type == DT_DIR) {
			isDir = 1;
		} else if (e->d_type == DT_UNKNOWN || e->d_type == DT_LNK) {
#endif
			/* Fall back to stat: build "path/name" and check S_ISDIR */
			char* tmp = (char*)msMemAlloc(pathLen + 1 + nlen + 1);
			memcpy(tmp, cpath, pathLen);
			tmp[pathLen] = '/';
			memcpy(tmp + pathLen + 1, e->d_name, nlen);
			tmp[pathLen + 1 + nlen] = '\0';
			struct stat st;
			if (stat(tmp, &st) == 0 && S_ISDIR(st.st_mode)) {
				isDir = 1;
			}
			msMemFree(tmp);
#ifdef DT_DIR
		}
#endif
		/* Resize buffer if needed: name + optional "/" + "\n" */
		while (len + nlen + 2 >= cap) {
			size_t newCap = cap * 2;
			char* nb = (char*)msRealloc(buf, cap, newCap);
			if (!nb) {
				msMemFree(buf);
				closedir(d);
				_msFsLastErrno = ENOMEM;
				return MS_EMPTY_STRING;
			}
			buf = nb;
			cap = newCap;
		}
		memcpy(buf + len, e->d_name, nlen);
		len += nlen;
		if (isDir) buf[len++] = '/';
		buf[len++] = '\n';
	}
	closedir(d);
	msString result = msStringNew(buf, (int64_t)len);
	msMemFree(buf);
	return result;
}

msString msFsReadDirNames(msString path) {
	_msFsLastErrno = 0;
	const char* cpath = msStringToCString(path);
	if (memchr(cpath, '\0', (size_t)msStrLen(path)) != NULL) {
		_msFsLastErrno = EINVAL;
		return MS_EMPTY_STRING;
	}
	DIR* directory = opendir(cpath);
	if (!directory) {
		_msFsLastErrno = errno;
		return MS_EMPTY_STRING;
	}
	size_t capacity = 4096;
	size_t length = 0;
	char* names = (char*)msMemAlloc(capacity);
	int error = names ? 0 : ENOMEM;
	while (error == 0) {
		errno = 0;
		struct dirent* entry = readdir(directory);
		if (!entry) { error = errno; break; }
		const char* name = entry->d_name;
		if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) continue;
		size_t needed = strlen(name) + 1;
		if (needed > (size_t)MS_LEN_MAX - length) {
			error = EFBIG;
			break;
		}
		if (needed > capacity - length) {
			size_t grown = capacity * 2;
			if (grown < length + needed) grown = length + needed;
			char* next = (char*)msRealloc(names, capacity, grown);
			if (!next) { error = ENOMEM; break; }
			names = next;
			capacity = grown;
		}
		memcpy(names + length, name, needed);
		length += needed;
	}
	if (closedir(directory) != 0 && error == 0) error = errno;
	_msFsLastErrno = error;
	msString result = error == 0 && length > 0 ?
		msStringNew(names, (int64_t)length) : MS_EMPTY_STRING;
	msMemFree(names);
	return result;
}

/* end of posix.c */

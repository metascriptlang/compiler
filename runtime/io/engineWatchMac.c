/*
 * macOS file-watch half of the readiness I/O engine: FSEvents batches signalled through a pipe the engine polls.
 * Included from engineSelect.c; the engine itself is std/io/engineReadiness.cms.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>

#if defined(__APPLE__) && TARGET_OS_OSX
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <strings.h>
#include <sys/stat.h>

#define MS_FS_WATCH_LATENCY 0.01
#define MS_FS_WATCH_BATCH_LIMIT (1 << 20)
#define MS_FSE_SINCE_NOW 0xFFFFFFFFFFFFFFFFULL
#define MS_FSE_CREATE_NO_DEFER 0x00000002u
#define MS_FSE_CREATE_WATCH_ROOT 0x00000004u
#define MS_FSE_CREATE_FILE_EVENTS 0x00000010u
#define MS_FSE_MUST_SCAN_SUB_DIRS 0x00000001u
#define MS_FSE_USER_DROPPED 0x00000002u
#define MS_FSE_KERNEL_DROPPED 0x00000004u
#define MS_FSE_ITEM_RENAMED 0x00000800u
#define MS_FSE_ITEM_IS_FILE 0x00010000u
#define MS_CF_UTF8 0x08000100u

typedef struct {
	long version;
	void* info;
	const void* (*retain)(const void*);
	void (*release)(const void*);
	const void* (*copyDescription)(const void*);
} msFseContext;

typedef void (*msFseCallback)(const void* stream, void* info, size_t count, void* paths,
	const uint32_t* flags, const uint64_t* ids);

static struct {
	void* (*streamCreate)(const void*, msFseCallback, msFseContext*, const void*, uint64_t, double, uint32_t);
	void (*setDispatchQueue)(void*, dispatch_queue_t);
	unsigned char (*start)(void*);
	void (*flushSync)(void*);
	void (*stop)(void*);
	void (*invalidate)(void*);
	void (*release)(void*);
	const void* (*stringCreate)(const void*, const char*, uint32_t);
	const void* (*arrayCreate)(const void*, const void**, long, const void*);
	void (*cfRelease)(const void*);
} msFse;
static pthread_once_t msFseOnce = PTHREAD_ONCE_INIT;
static int msFseLoaded = 0;

static void fsEventsLoad(void) {
	void* lib = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW | RTLD_LOCAL);
	if (lib == NULL) {
		msErrorf("std/fs/watch: cannot load CoreServices: %s\n", dlerror());
		return;
	}
	const char* names[] = {
		"FSEventStreamCreate", "FSEventStreamSetDispatchQueue", "FSEventStreamStart", "FSEventStreamFlushSync",
		"FSEventStreamStop", "FSEventStreamInvalidate", "FSEventStreamRelease",
		"CFStringCreateWithCString", "CFArrayCreate", "CFRelease",
	};
	void** slots[] = {
		(void**)&msFse.streamCreate, (void**)&msFse.setDispatchQueue, (void**)&msFse.start, (void**)&msFse.flushSync,
		(void**)&msFse.stop, (void**)&msFse.invalidate, (void**)&msFse.release,
		(void**)&msFse.stringCreate, (void**)&msFse.arrayCreate, (void**)&msFse.cfRelease,
	};
	for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		*slots[i] = dlsym(lib, names[i]);
		if (*slots[i] == NULL) {
			msErrorf("std/fs/watch: CoreServices has no %s\n", names[i]);
			return;
		}
	}
	msFseLoaded = 1;
}

typedef struct msFsWatcher {
	int readFd;
	int writeFd;
	int open;
	char* root;
	size_t rootLen;
	void* stream;
	dispatch_queue_t queue;
	msIoRequest* pending;
	pthread_mutex_t lock;
	int recursive;
	int overflow;
	char* batch;
	size_t used;
	size_t cap;
} msFsWatcher;

static _Thread_local msFsWatcher** _msFsWatchers = NULL;
static _Thread_local int32_t _msFsWatcherCount = 0;
static _Thread_local int32_t _msFsWatchLastError = 0;

static int32_t fsWatchErrorCode(int err) {
	if (err == ENOENT) return 2;
	if (err == EACCES) return 5;
	if (err == ENOTDIR) return 267;
	return (int32_t)err;
}

int32_t msFsWatchLastError(void) {
	return _msFsWatchLastError;
}

static void fsWatchAppend(msFsWatcher* w, char kind, const char* rel) {
	size_t length = strlen(rel);
	if (w->used + length + 2 > MS_FS_WATCH_BATCH_LIMIT) {
		w->overflow = 1;
		return;
	}
	if (w->used + length + 2 > w->cap) {
		size_t oldCap = w->cap;
		while (w->used + length + 2 > w->cap) w->cap = w->cap == 0 ? 256 : w->cap * 2;
		w->batch = (char*)msRealloc(w->batch, oldCap, w->cap);
	}
	if (w->used > 0) w->batch[w->used++] = '\n';
	w->batch[w->used++] = kind;
	memcpy(w->batch + w->used, rel, length);
	w->used += length;
}

static void fsWatchCollect(const void* stream, void* info, size_t count, void* paths,
	const uint32_t* flags, const uint64_t* ids) {
	(void)stream;
	(void)ids;
	msFsWatcher* w = (msFsWatcher*)info;
	char** names = (char**)paths;
	pthread_mutex_lock(&w->lock);
	int wasEmpty = w->used == 0 && !w->overflow;
	for (size_t i = 0; i < count; i++) {
		if (flags[i] & (MS_FSE_MUST_SCAN_SUB_DIRS | MS_FSE_USER_DROPPED | MS_FSE_KERNEL_DROPPED)) {
			w->overflow = 1;
			continue;
		}
		const char* path = names[i];
		if (strncasecmp(path, w->root, w->rootLen) != 0 || path[w->rootLen] != '/') continue;
		const char* rel = path + w->rootLen + 1;
		if (rel[0] == 0 || (!w->recursive && strchr(rel, '/') != NULL)) continue;
		struct stat entry;
		int renamedIn = (flags[i] & MS_FSE_ITEM_IS_FILE) && (flags[i] & MS_FSE_ITEM_RENAMED) && lstat(path, &entry) == 0;
		fsWatchAppend(w, renamedIn ? 'w' : 'c', rel);
	}
	int signal = wasEmpty && (w->used > 0 || w->overflow);
	pthread_mutex_unlock(&w->lock);
	if (signal) {
		char one = 1;
		(void)write(w->writeFd, &one, 1);
	}
}

static void fsWatchQueueDrained(void* context) {
	(void)context;
}

static void fsWatchStop(msFsWatcher* w) {
	if (w->stream != NULL) {
		msFse.stop(w->stream);
		msFse.invalidate(w->stream);
		msFse.release(w->stream);
		w->stream = NULL;
	}
	if (w->queue != NULL) {
		dispatch_sync_f(w->queue, NULL, fsWatchQueueDrained);
		dispatch_release(w->queue);
		w->queue = NULL;
	}
}

static void fsWatchRelease(int32_t handle) {
	msFsWatcher* w = _msFsWatchers[handle];
	fsWatchStop(w);
	if (w->readFd >= 0) close(w->readFd);
	if (w->writeFd >= 0) close(w->writeFd);
	pthread_mutex_destroy(&w->lock);
	msMemFree(w->root);
	msMemFree(w->batch);
	msMemFree(w);
	_msFsWatchers[handle] = NULL;
}

int32_t msFsWatchOpen(msIoEngine* e, msString path) {
	(void)e;
	_msFsWatchLastError = 0;
	char* given = (char*)msMemAlloc((size_t)msStrLen(path) + 1);
	memcpy(given, msStrData(&path), (size_t)msStrLen(path));
	given[msStrLen(path)] = 0;
	struct stat info;
	char resolved[PATH_MAX];
	int err = 0;
	if (stat(given, &info) != 0) err = errno;
	else if (!S_ISDIR(info.st_mode)) err = ENOTDIR;
	else if (realpath(given, resolved) == NULL) err = errno;
	msMemFree(given);
	if (err != 0) {
		_msFsWatchLastError = fsWatchErrorCode(err);
		return -1;
	}
	pthread_once(&msFseOnce, fsEventsLoad);
	if (!msFseLoaded) {
		_msFsWatchLastError = ENOSYS;
		return -1;
	}
	int fds[2];
	if (pipe(fds) != 0) {
		_msFsWatchLastError = fsWatchErrorCode(errno);
		return -1;
	}
	for (int i = 0; i < 2; i++) {
		fcntl(fds[i], F_SETFL, fcntl(fds[i], F_GETFL) | O_NONBLOCK);
		fcntl(fds[i], F_SETFD, FD_CLOEXEC);
	}
	msFsWatcher* w = (msFsWatcher*)msMemAlloc0(sizeof(msFsWatcher));
	w->readFd = fds[0];
	w->writeFd = fds[1];
	w->open = 1;
	w->rootLen = strlen(resolved);
	w->root = (char*)msMemAlloc(w->rootLen + 1);
	memcpy(w->root, resolved, w->rootLen + 1);
	pthread_mutex_init(&w->lock, NULL);
	int32_t handle = _msFsWatcherCount;
	for (int32_t i = 0; i < _msFsWatcherCount; i++) {
		if (_msFsWatchers[i] == NULL) { handle = i; break; }
	}
	if (handle == _msFsWatcherCount) {
		_msFsWatchers = (msFsWatcher**)msRealloc(_msFsWatchers, (size_t)_msFsWatcherCount * sizeof(msFsWatcher*), (size_t)(_msFsWatcherCount + 1) * sizeof(msFsWatcher*));
		_msFsWatcherCount++;
	}
	_msFsWatchers[handle] = w;
	const void* root = msFse.stringCreate(NULL, w->root, MS_CF_UTF8);
	const void* roots = root != NULL ? msFse.arrayCreate(NULL, &root, 1, NULL) : NULL;
	msFseContext context = { 0, w, NULL, NULL, NULL };
	if (roots != NULL) {
		w->stream = msFse.streamCreate(NULL, fsWatchCollect, &context, roots, MS_FSE_SINCE_NOW, MS_FS_WATCH_LATENCY,
			MS_FSE_CREATE_NO_DEFER | MS_FSE_CREATE_WATCH_ROOT | MS_FSE_CREATE_FILE_EVENTS);
		msFse.cfRelease(roots);
	}
	if (root != NULL) msFse.cfRelease(root);
	if (w->stream == NULL) {
		_msFsWatchLastError = ENOMEM;
		fsWatchRelease(handle);
		return -1;
	}
	w->queue = dispatch_queue_create("metascript.fs.watch", DISPATCH_QUEUE_SERIAL);
	msFse.setDispatchQueue(w->stream, w->queue);
	if (!msFse.start(w->stream)) {
		_msFsWatchLastError = EIO;
		fsWatchRelease(handle);
		return -1;
	}
	msFse.flushSync(w->stream);
	return handle;
}

static void fsWatchArm(msIoEngine* e, msFsWatcher* w, msIoRequest* req) {
	w->pending = req;
	msIoArmRequest(e, req);
}

void* msIoWatchNext(msIoEngine* e, int32_t handle, int32_t recursive) {
	msFuture_msString* fut = msIoStringFutureCreate();
	if (handle < 0 || handle >= _msFsWatcherCount || _msFsWatchers[handle] == NULL || !_msFsWatchers[handle]->open) {
		msFutureCompleteT(fut, MS_EMPTY_STRING);
		return fut;
	}
	msFsWatcher* w = _msFsWatchers[handle];
	pthread_mutex_lock(&w->lock);
	w->recursive = recursive != 0;
	pthread_mutex_unlock(&w->lock);
	msIoRequest* req = msIoAllocRequest(e);
	req->op = MS_IO_WATCH;
	req->fd = w->readFd;
	req->offset = handle;
	req->fut = msIoHoldFuture(fut);
	fsWatchArm(e, w, req);
	return fut;
}

int32_t msFsWriteSettled(msString path) {
	char* name = (char*)msMemAlloc((size_t)msStrLen(path) + 1);
	if (msStrLen(path) > 0) memcpy(name, msStrData(&path), (size_t)msStrLen(path));
	name[msStrLen(path)] = 0;
	int absent = access(name, F_OK) != 0;
	msMemFree(name);
	return absent ? 1 : 0;
}

void msFsWatchClose(int32_t handle) {
	if (handle < 0 || handle >= _msFsWatcherCount || _msFsWatchers[handle] == NULL) return;
	msFsWatcher* w = _msFsWatchers[handle];
	if (!w->open) return;
	w->open = 0;
	fsWatchStop(w);
	if (w->pending == NULL) {
		fsWatchRelease(handle);
		return;
	}
	char one = 1;
	(void)write(w->writeFd, &one, 1);
}

static void fsWatchDrainWakeBeforeTakingBatch(msFsWatcher* w) {
	char drained[64];
	while (read(w->readFd, drained, sizeof(drained)) > 0) {}
}

int msFsWatchComplete(void* engine, msIoRequest* req) {
	msIoEngine* e = (msIoEngine*)engine;
	msFsWatcher* w = _msFsWatchers[req->offset];
	w->pending = NULL;
	fsWatchDrainWakeBeforeTakingBatch(w);
	if (!w->open) {
		fsWatchRelease((int32_t)req->offset);
		msFutureCompleteT((msFuture_msString*)req->fut, MS_EMPTY_STRING);
		return 0;
	}
	pthread_mutex_lock(&w->lock);
	int overflow = w->overflow;
	int empty = w->used == 0;
	msString changes = overflow ? msStringNew("*", 1) : empty ? MS_EMPTY_STRING : msStringNew(w->batch, (int64_t)w->used);
	w->overflow = 0;
	w->used = 0;
	pthread_mutex_unlock(&w->lock);
	if (!overflow && empty) {
		fsWatchArm(e, w, req);
		return 1;
	}
	msFutureCompleteT((msFuture_msString*)req->fut, changes);
	return 0;
}
#endif

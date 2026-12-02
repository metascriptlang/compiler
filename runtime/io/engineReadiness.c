/*
 * MetaScript I/O Engine — Readiness Simulation Backend
 *
 * Wraps epoll/kqueue/poll selector to present completion-based semantics.
 * For each submitted I/O op: register fd → poll for readiness → perform syscall → complete future.
 *
 * Used on all platforms except when MS_USE_IO_URING is defined on Linux.
 */
/* Included from engineSelect.c — engine.h already included by parent */
#include <stdio.h>
#include "runtime/core/errorf.h"
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <errno.h>
#include <fcntl.h>
#include "runtime/core/cloexec.h"

#ifdef MSG_NOSIGNAL
#define MS_IO_SEND_FLAGS MSG_NOSIGNAL
#else
#define MS_IO_SEND_FLAGS 0
#endif

#define ENGINE_INIT_FDMAP 1024
#define ENGINE_INIT_POOL  64

/* ===== Engine State ===== */

typedef struct {
	msIoRequest* read;
	msIoRequest* write;
} msIoFdSlot;

struct msIoEngine {
	msSelector* selector;
	msIoFdSlot* fdMap;        /* fd → pending read-side and write-side request (O(1) lookup) */
	int fdMapCap;
	msIoRequest* freeList;    /* pre-allocated request pool */
	int freeCount;
};

/* ===== Request Pool ===== */

static msIoRequest* allocRequest(msIoEngine* e) {
	msIoOpsAdd(1);
	if (e->freeList != NULL) {
		msIoRequest* r = e->freeList;
		e->freeList = r->next;
		e->freeCount--;
		memset(r, 0, sizeof(msIoRequest));
		return r;
	}
	return (msIoRequest*)msMemAlloc0(sizeof(msIoRequest));
}

static void freeRequest(msIoEngine* e, msIoRequest* r) {
	msIoReleaseFuture(r);
	msIoOpsAdd(-1);
	r->next = e->freeList;
	e->freeList = r;
	e->freeCount++;
}

/* ===== fdMap Management ===== */

static void growFdMap(msIoEngine* e, int fd) {
	if (fd < e->fdMapCap) return;
	int newCap = e->fdMapCap;
	while (newCap <= fd) newCap *= 2;
	e->fdMap = (msIoFdSlot*)msRealloc(e->fdMap, e->fdMapCap * sizeof(msIoFdSlot), newCap * sizeof(msIoFdSlot));
	memset(e->fdMap + e->fdMapCap, 0, (newCap - e->fdMapCap) * sizeof(msIoFdSlot));
	e->fdMapCap = newCap;
}

static uint32_t slotEvents(const msIoFdSlot* s) {
	uint32_t events = 0;
	if (s->read != NULL) events |= MS_EVENT_READ | (s->read->op == MS_IO_ACCEPT ? MS_EVENT_EXCLUSIVE : 0);
	if (s->write != NULL) events |= MS_EVENT_WRITE;
	return events;
}

/* A request waits on the side its op reads or writes; the selector holds the union of both sides. */
static void armRequest(msIoEngine* e, msIoRequest* req) {
	growFdMap(e, req->fd);
	msIoFdSlot* s = &e->fdMap[req->fd];
	int registered = s->read != NULL || s->write != NULL;
	if (req->op == MS_IO_SEND) s->write = req; else s->read = req;
	uint32_t events = slotEvents(s);
	if (registered) msSelectorUpdate(e->selector, req->fd, events, req);
	else msSelectorRegister(e->selector, req->fd, events, req);
}

static void disarmSide(msIoEngine* e, int fd, int writeSide) {
	msIoFdSlot* s = &e->fdMap[fd];
	if (writeSide) s->write = NULL; else s->read = NULL;
	uint32_t events = slotEvents(s);
	if (events == 0) msSelectorUnregister(e->selector, fd);
	else msSelectorUpdate(e->selector, fd, events, s->read != NULL ? s->read : s->write);
}

/* ===== Create / Destroy ===== */

msIoEngine* msIoEngineCreate(void) {
	msIoEngine* e = (msIoEngine*)msMemAlloc0(sizeof(msIoEngine));
	e->selector = msSelectorCreate();
	if (e->selector == NULL) { msMemFree(e); return NULL; }
	e->fdMapCap = ENGINE_INIT_FDMAP;
	e->fdMap = (msIoFdSlot*)msMemAllocN0(ENGINE_INIT_FDMAP, sizeof(msIoFdSlot));
	/* Pre-allocate request pool */
	for (int i = 0; i < ENGINE_INIT_POOL; i++) {
		msIoRequest* r = (msIoRequest*)msMemAlloc0(sizeof(msIoRequest));
		r->next = e->freeList;
		e->freeList = r;
		e->freeCount++;
	}
	return e;
}

void msIoEngineDestroy(msIoEngine* e) {
	if (e == NULL) return;
	msSchedWakeUnregisterEngine(e);  /* Amendment B: drop targeted-wake reg before freeing */
	msSelectorDestroy(e->selector);
	/* Free pool */
	msIoRequest* r = e->freeList;
	while (r != NULL) {
		msIoRequest* next = r->next;
		msMemFree(r);
		r = next;
	}
	msMemFree(e->fdMap);
	msMemFree(e);
}

/* ===== Thread-Local Singleton ===== */

static _Thread_local msIoEngine* _tlEngine = NULL;

static void msIoEngineThreadDestroy(void) {
	msIoEngineDestroy(_tlEngine);
	_tlEngine = NULL;
}

msIoEngine* msGetIoEngine(void) {
	if (_tlEngine == NULL) {
		_tlEngine = msIoEngineCreate();
		if (_tlEngine != NULL) {
			msOnThreadDestruction(msIoEngineThreadDestroy);
			msIoEngineCreated(msSelectorGetFd(_tlEngine->selector));
		}
	}
	return _tlEngine;
}

msIoEngine* msGetIoEngineIfExists(void) {
	return _tlEngine;
}

/* ===== Submit Operations ===== */

void* msIoAccept(msIoEngine* e, int listenFd) {
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_ACCEPT;
	req->fd = listenFd;
	msFuture_int32* fut = msFutureCreateT(msFuture_int32);
	msIoHoldFuture(req, fut);
	armRequest(e, req);
	return fut;
}

void* msIoRecv(msIoEngine* e, int fd, int32_t maxBytes) {
	if (maxBytes <= 0) maxBytes = 4096;
	if (maxBytes > 16777216) maxBytes = 16777216;
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_RECV;
	req->fd = fd;
	req->buf = (char*)msMemAlloc((size_t)maxBytes + 1);
	req->len = maxBytes;
	msFuture_msString* fut = msIoStringFutureCreate();
	msIoHoldFuture(req, fut);
	armRequest(e, req);
	return fut;
}

void* msIoSend(msIoEngine* e, int fd, const char* data, int32_t len) {
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_SEND;
	req->fd = fd;
	req->buf = (char*)data;
	req->len = len;
	req->offset = 0;
	msFuture_int32* fut = msFutureCreateT(msFuture_int32);
	msIoHoldFuture(req, fut);
	armRequest(e, req);
	return fut;
}

/* Watch-only — no req, no fdMap entry. msIoEnginePoll skips it via the
 * req==NULL `continue` branch. Caller's poll drains the underlying fd. */
void msIoEngineAddWakeFd(msIoEngine* e, int fd) {
	if (e == NULL || fd < 0) return;
	msSelectorRegister(e->selector, fd, MS_EVENT_READ, NULL);
	/* Amendment B: this serve thread's engine is also its scheduler's targeted
	 * cross-thread actor wake target (this runs once per serve thread, as it wires up). */
	extern MS_THREAD_LOCAL int msMySchedulerID;  /* actor.c */
	msSchedWakeRegister(msMySchedulerID, e);
}

/* Readiness arm of the engine wake (Amendment B / I16): break a thread parked in
 * msIoEnginePoll → msSelectorPoll via the selector's EVFILT_USER/eventfd channel. */
void msIoEngineWake(msIoEngine* e) {
	if (e != NULL) msSelectorWake(e->selector);
}

void* msIoSendString(msIoEngine* e, int fd, msString data) {
	msStringIncref(data);  /* keep alive during async send */
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_SEND;
	req->fd = fd;
	req->buf = (char*)msStrData(&data);
	req->len = (int32_t)msStrLen(data);
	req->offset = 0;
	req->strRef = data;  /* stored for decref on completion */
	msFuture_int32* fut = msFutureCreateT(msFuture_int32);
	msIoHoldFuture(req, fut);
	armRequest(e, req);
	return fut;
}

/* ===== Process Completions ===== */

static int completeRecv(msIoEngine* e, msIoRequest* req) {
	ssize_t n;
	do {
		n = recv(req->fd, req->buf, (size_t)req->len, 0);
	} while (n < 0 && errno == EINTR);

	msString result;
	if (n > 0) {
		req->buf[n] = '\0';
		result = msStringNew(req->buf, (int64_t)n);
	} else if (n == 0) {
		/* Legitimate EOF — peer sent FIN. */
		result = MS_EMPTY_STRING;
	} else if (errno == EAGAIN || errno == EWOULDBLOCK) {
		armRequest(e, req);
		return 1;
	} else {
		/* Real socket error (ECONNRESET, EPIPE, EBADF, ...) — surface as EOF
		 * for the caller. The fd will be closed by the caller's close path. */
		result = MS_EMPTY_STRING;
	}
	/* Typed completion — no heap boxing, msFutureReadString reads inline value */
	msFutureCompleteT((msFuture_msString*)req->fut, result);
	msMemFree(req->buf);
	req->buf = NULL;
	return 0;
}

static int completeAccept(msIoEngine* e, msIoRequest* req) {
	struct sockaddr_storage addr;
	socklen_t addrLen = sizeof(addr);
	int cfd;
	do {
#if defined(__linux__) && defined(SOCK_CLOEXEC)
		cfd = accept4(req->fd, (struct sockaddr*)&addr, &addrLen, SOCK_CLOEXEC);
#else
		cfd = msCloexecOrClose(accept(req->fd, (struct sockaddr*)&addr, &addrLen));
#endif
	} while (cfd < 0 && errno == EINTR);

	if (cfd < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
		armRequest(e, req);
		return 1;
	}
	if (cfd >= 0 && (addr.ss_family == AF_INET || addr.ss_family == AF_INET6)) {
		int flag = 1;
		setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &flag, sizeof(flag));
	}
	msFutureCompleteT((msFuture_int32*)req->fut, (int32_t)cfd);
	return 0;
}

static int completeSend(msIoEngine* e, msIoRequest* req) {
	/* The fd belongs to the caller's sync API too, so it is non-blocking only for this one send:
	 * a blocking send of the whole remainder would wait for the peer to read. */
	int flags = fcntl(req->fd, F_GETFL);
	int scoped = flags >= 0 && (flags & O_NONBLOCK) == 0;
	if (scoped) fcntl(req->fd, F_SETFL, flags | O_NONBLOCK);
	ssize_t bytesSent;
	do {
		bytesSent = send(req->fd, req->buf + req->offset, (size_t)(req->len - req->offset), MS_IO_SEND_FLAGS);
	} while (bytesSent < 0 && errno == EINTR);
	int sendErrno = errno;
	if (scoped) fcntl(req->fd, F_SETFL, flags);

	int wouldBlock = bytesSent < 0 && (sendErrno == EAGAIN || sendErrno == EWOULDBLOCK);
	if (wouldBlock || (bytesSent >= 0 && req->offset + (int32_t)bytesSent < req->len)) {
		if (!wouldBlock) req->offset += (int32_t)bytesSent;
		armRequest(e, req);
		return 1;
	}

	/* Decref the msString that msIoSendString incref'd */
	msStringDecref(req->strRef);
	req->strRef = MS_EMPTY_STRING;

	msFutureCompleteT((msFuture_int32*)req->fut, bytesSent < 0 ? (int32_t)bytesSent : req->len);
	return 0;
}

static void cancelRequest(msIoEngine* e, msIoRequest* req);

/* msFutureCompleteT (not msFutureCancel) — Cancel skips callbacks so the
 * stepper would never resume; CompleteT with empty/-1 mimics peer-close
 * and the fiber takes its existing close path. */
void msIoEngineCancelFd(msIoEngine* e, int fd) {
	if (e == NULL || fd < 0 || fd >= e->fdMapCap) return;
	msIoRequest* pending[2] = { e->fdMap[fd].read, e->fdMap[fd].write };
	if (pending[0] == NULL && pending[1] == NULL) return;
	e->fdMap[fd].read = NULL;
	e->fdMap[fd].write = NULL;
	msSelectorUnregister(e->selector, fd);
	for (int i = 0; i < 2; i++) {
		if (pending[i] != NULL) cancelRequest(e, pending[i]);
	}
}

static void cancelRequest(msIoEngine* e, msIoRequest* req) {
	msStringDecref(req->strRef);
	req->strRef = MS_EMPTY_STRING;
	if (req->fut != NULL) {
		switch (req->op) {
		case MS_IO_RECV:
			msFutureCompleteT((msFuture_msString*)req->fut, MS_EMPTY_STRING);
			break;
		case MS_IO_ACCEPT:
		case MS_IO_SEND:
			msFutureCompleteT((msFuture_int32*)req->fut, (int32_t)-1);
			break;
		case MS_IO_CLOSE:
			msFutureCompleteVoid(req->fut);
			break;
		}
	}
	if (req->op == MS_IO_RECV && req->buf != NULL) { msMemFree(req->buf); req->buf = NULL; }
	freeRequest(e, req);
}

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
	if (msPipeCloexec(fds) != 0) {
		_msFsWatchLastError = fsWatchErrorCode(errno);
		return -1;
	}
	for (int i = 0; i < 2; i++) {
		fcntl(fds[i], F_SETFL, fcntl(fds[i], F_GETFL) | O_NONBLOCK);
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
	armRequest(e, req);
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
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_WATCH;
	req->fd = w->readFd;
	req->offset = handle;
	msIoHoldFuture(req, fut);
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

static int fsWatchComplete(msIoEngine* e, msIoRequest* req) {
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

int msIoEnginePoll(msIoEngine* e, int timeoutMs) {
	msReadyEvent readyBuf[64];
	int n = msSelectorPoll(e->selector, timeoutMs, readyBuf, 64);
	if (n <= 0) return n;

	for (int i = 0; i < n; i++) {
		int fd = readyBuf[i].fd;
		if (fd < 0 || fd >= e->fdMapCap) continue;
		uint32_t ready = readyBuf[i].events & (MS_EVENT_READ | MS_EVENT_WRITE);
		if (ready == 0) ready = MS_EVENT_READ | MS_EVENT_WRITE;

		for (int side = 0; side < 2; side++) {
			if ((ready & (side == 0 ? MS_EVENT_READ : MS_EVENT_WRITE)) == 0) continue;
			msIoRequest* req = side == 0 ? e->fdMap[fd].read : e->fdMap[fd].write;
			if (req == NULL) continue;
			disarmSide(e, fd, side);

			switch (req->op) {
			case MS_IO_RECV:   if (completeRecv(e, req)) continue; break;
			case MS_IO_ACCEPT: if (completeAccept(e, req)) continue; break;
			case MS_IO_SEND:   if (completeSend(e, req)) continue; break;
			case MS_IO_CLOSE:
				close(fd);
				msFutureCompleteVoid(req->fut);
				break;
#if defined(__APPLE__) && TARGET_OS_OSX
			case MS_IO_WATCH:
				if (fsWatchComplete(e, req)) continue;
				break;
#endif
			}

			freeRequest(e, req);
		}
	}

	return n;
}

/* end readiness backend */

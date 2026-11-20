/*
 * MetaScript I/O Engine — IOCP Backend (Windows)
 *
 * Native completion-based I/O via Windows I/O Completion Ports.
 * Mirrors io_uring backend: submit overlapped I/O → poll completions → complete futures.
 * No selector needed — IOCP is inherently completion-based.
 *
 * Included from engineSelect.c on Windows (automatic — no flags needed).
 */

/* Included from engineSelect.c — engine.h already included by parent */
#include <winsock2.h>
#include <mswsock.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stdlib.h>
#include <string.h>
#include "runtime/promise/dispatch.h"

static void iocpEngineEntry(const OVERLAPPED_ENTRY* entry);

/* AcceptEx function pointer (loaded dynamically via WSAIoctl) */
static LPFN_ACCEPTEX _fnAcceptEx = NULL;

static LPFN_ACCEPTEX getAcceptEx(SOCKET s) {
	if (_fnAcceptEx) return _fnAcceptEx;
	GUID guid = WSAID_ACCEPTEX;
	DWORD bytes;
	WSAIoctl(s, SIO_GET_EXTENSION_FUNCTION_POINTER,
	         &guid, sizeof(guid), &_fnAcceptEx, sizeof(_fnAcceptEx),
	         &bytes, NULL, NULL);
	return _fnAcceptEx;
}

/* ===== OVERLAPPED Wrapper ===== */
/* Embeds OVERLAPPED as first field so Windows can cast back.
 * Back-pointer to msIoRequest carries the request through the kernel. */

typedef struct msIocpOv {
	OVERLAPPED ov;         /* MUST be first field */
	msIoRequest* req;      /* back-pointer to our request */
	WSABUF wsaBuf;         /* buffer descriptor for WSARecv/WSASend */
	SOCKET acceptSocket;   /* pre-created socket for AcceptEx */
	char acceptBuf[2 * (sizeof(struct sockaddr_storage) + 16)];   /* address buffer for AcceptEx */
	struct msIoEngine* owner;  /* the engine that issued the operation and completes it */
} msIocpOv;

#define ENGINE_INIT_POOL 64

/* ===== Engine State ===== */

struct msIoEngine {
	HANDLE iocp;
	msIoRequest* freeList;
	int freeCount;
	msIocpOv* ovFreeList;
	int ovFreeCount;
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

/* ===== OVERLAPPED Wrapper Pool ===== */

static msIocpOv* allocOv(msIoEngine* e, msIoRequest* req) {
	msIocpOv* iov;
	if (e->ovFreeList != NULL) {
		iov = e->ovFreeList;
		e->ovFreeList = *(msIocpOv**)iov;  /* reuse first pointer-sized bytes as next */
		e->ovFreeCount--;
		memset(iov, 0, sizeof(msIocpOv));
	} else {
		iov = (msIocpOv*)msMemAlloc0(sizeof(msIocpOv));
	}
	iov->req = req;
	iov->owner = e;
	return iov;
}

static void freeOv(msIoEngine* e, msIocpOv* iov) {
	*(msIocpOv**)iov = e->ovFreeList;  /* reuse first pointer-sized bytes as next */
	e->ovFreeList = iov;
	e->ovFreeCount++;
}

/* ===== IOCP Socket Association ===== */
/* A socket completes on one port, so a read an actor starts on another thread's visit moves the
 * socket to that thread's port and completes there, as the readiness and io_uring engines do
 * (ULTRALOCK A9). CreateIoCompletionPort binds a socket once; FileReplaceCompletionInformation
 * (Windows 8.1) moves a bound socket, and refuses while any operation on it is pending, as on a
 * listen socket several serve loops accept on. The socket then stays on its port, and that port's
 * engine hands each completion to the engine that issued it (completeEntries). */

typedef struct { HANDLE port; ULONG_PTR key; } msIocpCompletionInfo;
typedef struct { LONG_PTR status; ULONG_PTR information; } msIocpStatusBlock;
typedef LONG (NTAPI* msNtSetInformationFileFn)(HANDLE, msIocpStatusBlock*, void*, ULONG, int);
enum { MS_FILE_REPLACE_COMPLETION_INFORMATION = 61 };

static void iocpAssociate(msIoEngine* e, SOCKET s) {
	if (CreateIoCompletionPort((HANDLE)s, e->iocp, MS_IOCP_ENGINE_KEY, 0) != NULL) return;
	static msNtSetInformationFileFn setInfo = NULL;
	if (setInfo == NULL) setInfo = (msNtSetInformationFileFn)(void*)GetProcAddress(GetModuleHandleA("ntdll.dll"), "NtSetInformationFile");
	msIocpCompletionInfo info = { e->iocp, MS_IOCP_ENGINE_KEY };
	msIocpStatusBlock status;
	(void)setInfo((HANDLE)s, &status, &info, sizeof(info), MS_FILE_REPLACE_COMPLETION_INFORMATION);
}

/* ===== Create / Destroy ===== */

/* WSAStartup — ensure Winsock is initialized */
static void ensureWsa(void) {
	static int _wsaReady = 0;
	if (!_wsaReady) {
		WSADATA d;
		WSAStartup(MAKEWORD(2, 2), &d);
		_wsaReady = 1;
	}
}

msIoEngine* msIoEngineCreate(void) {
	ensureWsa();
	msIoEngine* e = (msIoEngine*)msMemAlloc0(sizeof(msIoEngine));
	e->iocp = msDispatcherShareIocp(iocpEngineEntry);
	if (e->iocp == NULL) { msMemFree(e); return NULL; }
	/* Pre-allocate request + OVERLAPPED pools */
	for (int i = 0; i < ENGINE_INIT_POOL; i++) {
		msIoRequest* r = (msIoRequest*)msMemAlloc0(sizeof(msIoRequest));
		r->next = e->freeList;
		e->freeList = r;
		e->freeCount++;

		msIocpOv* iov = (msIocpOv*)msMemAlloc0(sizeof(msIocpOv));
		*(msIocpOv**)iov = e->ovFreeList;
		e->ovFreeList = iov;
		e->ovFreeCount++;
	}
	return e;
}

void msIoEngineDestroy(msIoEngine* e) {
	if (e == NULL) return;
	msSchedWakeUnregisterEngine(e);  /* Amendment B: drop targeted-wake reg before freeing */
	msIoRequest* r = e->freeList;
	while (r != NULL) {
		msIoRequest* next = r->next;
		msMemFree(r);
		r = next;
	}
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
			msIoEngineCreated(-1);
		}
	}
	return _tlEngine;
}

msIoEngine* msGetIoEngineIfExists(void) {
	return _tlEngine;
}

/* ===== Submit Operations ===== */

void* msIoAccept(msIoEngine* e, int listenFd) {
	SOCKET listenSock = (SOCKET)(intptr_t)listenFd;
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_ACCEPT;
	req->fd = listenFd;
	msFuture_int32* fut = msFutureCreateT(msFuture_int32);
	req->fut = msIoHoldFuture(fut);

	/* Allocate OVERLAPPED wrapper */
	msIocpOv* iov = allocOv(e, req);

	/* Associate listen socket with IOCP */
	iocpAssociate(e, listenSock);

	/* Pre-create accept socket (AcceptEx requirement) */
	struct sockaddr_storage bound;
	int boundLen = sizeof(bound);
	iov->acceptSocket = getsockname(listenSock, (struct sockaddr*)&bound, &boundLen) == 0
		? WSASocketW(bound.ss_family, SOCK_STREAM, 0, NULL, 0, WSA_FLAG_OVERLAPPED)
		: INVALID_SOCKET;
	if (iov->acceptSocket == INVALID_SOCKET) {
		msFutureCompleteT((msFuture_int32*)fut, (int32_t)-1);
		freeRequest(e, req);
		freeOv(e, iov);
		return fut;
	}

	/* Load AcceptEx function pointer */
	LPFN_ACCEPTEX fnAcceptEx = getAcceptEx(listenSock);
	if (fnAcceptEx == NULL) {
		closesocket(iov->acceptSocket);
		msFutureCompleteT((msFuture_int32*)fut, (int32_t)-1);
		freeRequest(e, req);
		freeOv(e, iov);
		return fut;
	}

	DWORD bytes = 0;
	DWORD addrLen = sizeof(struct sockaddr_storage) + 16;
	BOOL ok = fnAcceptEx(listenSock, iov->acceptSocket,
	                     iov->acceptBuf, 0,
	                     addrLen, addrLen,
	                     &bytes, &iov->ov);
	if (!ok && WSAGetLastError() != ERROR_IO_PENDING) {
		closesocket(iov->acceptSocket);
		msFutureCompleteT((msFuture_int32*)fut, (int32_t)-1);
		freeRequest(e, req);
		freeOv(e, iov);
		return fut;
	}

	return fut;
}

void* msIoRecv(msIoEngine* e, int fd, int32_t maxBytes) {
	SOCKET sock = (SOCKET)(intptr_t)fd;
	if (maxBytes <= 0) maxBytes = 4096;
	if (maxBytes > 16777216) maxBytes = 16777216;

	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_RECV;
	req->fd = fd;
	req->buf = (char*)msMemAlloc((size_t)maxBytes + 1);
	req->len = maxBytes;
	msFuture_msString* fut = msIoStringFutureCreate();
	req->fut = msIoHoldFuture(fut);

	msIocpOv* iov = allocOv(e, req);
	iov->wsaBuf.buf = req->buf;
	iov->wsaBuf.len = (ULONG)maxBytes;

	iocpAssociate(e, sock);

	DWORD flags = 0;
	int rc = WSARecv(sock, &iov->wsaBuf, 1, NULL, &flags, &iov->ov, NULL);
	if (rc == SOCKET_ERROR && WSAGetLastError() != WSA_IO_PENDING) {
		msMemFree(req->buf);
		req->buf = NULL;
		msFutureCompleteT(fut, MS_EMPTY_STRING);
		freeRequest(e, req);
		freeOv(e, iov);
		return fut;
	}

	return fut;
}

void* msIoSend(msIoEngine* e, int fd, const char* data, int32_t len) {
	SOCKET sock = (SOCKET)(intptr_t)fd;
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_SEND;
	req->fd = fd;
	req->buf = (char*)data;
	req->len = len;
	msFuture_int32* fut = msFutureCreateT(msFuture_int32);
	req->fut = msIoHoldFuture(fut);

	msIocpOv* iov = allocOv(e, req);
	iov->wsaBuf.buf = (char*)data;
	iov->wsaBuf.len = (ULONG)len;

	iocpAssociate(e, sock);

	int rc = WSASend(sock, &iov->wsaBuf, 1, NULL, 0, &iov->ov, NULL);
	if (rc == SOCKET_ERROR && WSAGetLastError() != WSA_IO_PENDING) {
		msFutureCompleteT((msFuture_int32*)fut, (int32_t)-1);
		freeRequest(e, req);
		freeOv(e, iov);
		return fut;
	}

	return fut;
}

void* msIoSendString(msIoEngine* e, int fd, msString data) {
	msStringIncref(data);
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_SEND;
	req->fd = fd;
	req->buf = (char*)msStrData(&data);
	req->len = (int32_t)msStrLen(data);
	req->strRef = data;
	msFuture_int32* fut = msFutureCreateT(msFuture_int32);
	req->fut = msIoHoldFuture(fut);

	msIocpOv* iov = allocOv(e, req);
	iov->wsaBuf.buf = req->buf;
	iov->wsaBuf.len = (ULONG)req->len;

	iocpAssociate(e, (SOCKET)(intptr_t)fd);

	int rc = WSASend((SOCKET)(intptr_t)fd, &iov->wsaBuf, 1, NULL, 0, &iov->ov, NULL);
	if (rc == SOCKET_ERROR && WSAGetLastError() != WSA_IO_PENDING) {
		msStringDecref(data);
		msFutureCompleteT((msFuture_int32*)fut, (int32_t)-1);
		freeRequest(e, req);
		freeOv(e, iov);
		return fut;
	}

	return fut;
}

#define MS_FS_WATCH_BUFFER 65536
#define MS_FS_WATCH_STATUS_OVERFLOW 0x0000010C

static _Thread_local DWORD _msFsWatchLastError = 0;

int32_t msFsWatchLastError(void) {
	return (int32_t)_msFsWatchLastError;
}

int32_t msFsWatchOpen(msIoEngine* e, msString path) {
	_msFsWatchLastError = 0;
	int wideLen = MultiByteToWideChar(CP_UTF8, 0, msStrData(&path), (int)msStrLen(path), NULL, 0);
	WCHAR* wide = (WCHAR*)msMemAlloc(((size_t)wideLen + 1) * sizeof(WCHAR));
	MultiByteToWideChar(CP_UTF8, 0, msStrData(&path), (int)msStrLen(path), wide, wideLen);
	wide[wideLen] = 0;
	HANDLE dir = CreateFileW(wide, FILE_LIST_DIRECTORY,
	                         FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
	                         FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED, NULL);
	msMemFree(wide);
	if (dir == INVALID_HANDLE_VALUE) {
		_msFsWatchLastError = GetLastError();
		return -1;
	}
	if (CreateIoCompletionPort(dir, e->iocp, MS_IOCP_ENGINE_KEY, 0) == NULL) {
		_msFsWatchLastError = GetLastError();
		CloseHandle(dir);
		return -1;
	}
	return (int32_t)(intptr_t)dir;
}

void* msIoWatchNext(msIoEngine* e, int32_t handle, int32_t recursive) {
	msIoRequest* req = allocRequest(e);
	req->op = MS_IO_WATCH;
	req->fd = handle;
	req->buf = (char*)msMemAlloc(MS_FS_WATCH_BUFFER);
	req->len = MS_FS_WATCH_BUFFER;
	msFuture_msString* fut = msIoStringFutureCreate();
	req->fut = msIoHoldFuture(fut);
	msIocpOv* iov = allocOv(e, req);
	BOOL armed = ReadDirectoryChangesW((HANDLE)(intptr_t)handle, req->buf, MS_FS_WATCH_BUFFER, recursive != 0,
	                                   FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME |
	                                   FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_SIZE,
	                                   NULL, &iov->ov, NULL);
	if (!armed) {
		_msFsWatchLastError = GetLastError();
		msMemFree(req->buf);
		req->buf = NULL;
		msFutureCompleteT(fut, MS_EMPTY_STRING);
		freeRequest(e, req);
		freeOv(e, iov);
	}
	return fut;
}

void msFsWatchClose(int32_t handle) {
	CloseHandle((HANDLE)(intptr_t)handle);
}

int32_t msFsWriteSettled(msString path) {
	int wideLen = MultiByteToWideChar(CP_UTF8, 0, msStrData(&path), (int)msStrLen(path), NULL, 0);
	WCHAR* wide = (WCHAR*)msMemAlloc(((size_t)wideLen + 1) * sizeof(WCHAR));
	MultiByteToWideChar(CP_UTF8, 0, msStrData(&path), (int)msStrLen(path), wide, wideLen);
	wide[wideLen] = 0;
	HANDLE file = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	msMemFree(wide);
	if (file == INVALID_HANDLE_VALUE) return GetLastError() == ERROR_SHARING_VIOLATION ? 0 : 1;
	CloseHandle(file);
	return 1;
}

static msString watchChanges(const char* buf, DWORD bytes, ULONG_PTR status) {
	if (status == MS_FS_WATCH_STATUS_OVERFLOW || (status == 0 && bytes == 0)) return msStringNew("*", 1);
	if (status != 0) return MS_EMPTY_STRING;
	size_t cap = 256, used = 0;
	char* out = (char*)msMemAlloc(cap);
	DWORD offset = 0;
	for (;;) {
		const FILE_NOTIFY_INFORMATION* info = (const FILE_NOTIFY_INFORMATION*)(buf + offset);
		int wideLen = (int)(info->FileNameLength / sizeof(WCHAR));
		int utf8Len = WideCharToMultiByte(CP_UTF8, 0, info->FileName, wideLen, NULL, 0, NULL, NULL);
		if (used + (size_t)utf8Len + 3 > cap) {
			size_t oldCap = cap;
			while (used + (size_t)utf8Len + 3 > cap) cap *= 2;
			out = (char*)msRealloc(out, oldCap, cap);
		}
		if (used > 0) out[used++] = '\n';
		out[used++] = info->Action == FILE_ACTION_RENAMED_NEW_NAME ? 'w' : 'c';
		WideCharToMultiByte(CP_UTF8, 0, info->FileName, wideLen, out + used, utf8Len, NULL, NULL);
		for (int i = 0; i < utf8Len; i++) {
			if (out[used + (size_t)i] == '\\') out[used + (size_t)i] = '/';
		}
		used += (size_t)utf8Len;
		if (info->NextEntryOffset == 0) break;
		offset += info->NextEntryOffset;
	}
	msString result = msStringNew(out, (int64_t)used);
	msMemFree(out);
	return result;
}

/* ===== Process Completions ===== */

void msIoEngineCancelFd(msIoEngine* e, int fd) {
	if (e != NULL && fd >= 0) CancelIoEx((HANDLE)(intptr_t)fd, NULL);
}

void msIoEngineAddWakeFd(msIoEngine* e, int fd) {
	(void)fd;  /* external-fd chained-poll is PR-2's concern; the actor wake uses PostQueued below */
	if (e == NULL) return;
	/* Amendment B / I16: register this engine as its scheduler's targeted cross-thread actor-wake
	 * target — mirrors the readiness + io_uring backends' msSchedWakeRegister. */
	extern MS_THREAD_LOCAL int msMySchedulerID;  /* actor.c */
	msSchedWakeRegister(msMySchedulerID, e);
}

/* IOCP arm of the engine wake (Amendment B / I16): post a NULL-overlapped completion to break a
 * thread parked in GetQueuedCompletionStatusEx. The poll loop already skips NULL-overlapped
 * entries (no req to dispatch), so the wake just returns the poll without side effects. No
 * pre-arm needed — fire-and-forget, unlike io_uring's re-armed POLL_ADD. */
void msIoEngineWake(msIoEngine* e) {
	if (e != NULL) PostQueuedCompletionStatus(e->iocp, 0, 0, NULL);
}

static int completeEntries(msIoEngine* e, const OVERLAPPED_ENTRY* entries, ULONG count) {
	int processed = 0;
	for (ULONG i = 0; i < count; i++) {
		OVERLAPPED* lpOv = entries[i].lpOverlapped;
		if (lpOv == NULL) continue;

		msIocpOv* iov = (msIocpOv*)lpOv;
		if (iov->owner != e) {
			/* Issued by another engine on a socket bound to this port: its own engine completes it. */
			PostQueuedCompletionStatus(iov->owner->iocp, entries[i].dwNumberOfBytesTransferred, MS_IOCP_ENGINE_KEY, lpOv);
			continue;
		}
		msIoRequest* req = iov->req;
		DWORD bytes = entries[i].dwNumberOfBytesTransferred;
		bool failed = lpOv->Internal != 0;

		switch (req->op) {
		case MS_IO_RECV: {
			msString recvResult;
			if (failed || bytes == 0) {
				recvResult = MS_EMPTY_STRING;
			} else {
				req->buf[bytes] = '\0';
				recvResult = msStringNew(req->buf, (int64_t)bytes);
			}
			msFutureCompleteT((msFuture_msString*)req->fut, recvResult);
			msMemFree(req->buf);
			req->buf = NULL;
			break;
		}
		case MS_IO_ACCEPT: {
			SOCKET accepted = iov->acceptSocket;
			SOCKET listenSock = (SOCKET)(intptr_t)req->fd;
			if (failed) {
				closesocket(accepted);
				msFutureCompleteT((msFuture_int32*)req->fut, (int32_t)-1);
				break;
			}
			/* Finalize accepted socket — inherit listen socket properties */
			setsockopt(accepted, SOL_SOCKET, SO_UPDATE_ACCEPT_CONTEXT,
			           (const char*)&listenSock, sizeof(listenSock));
			/* Set TCP_NODELAY for low latency */
			int flag = 1;
			setsockopt(accepted, IPPROTO_TCP, TCP_NODELAY,
			           (const char*)&flag, sizeof(flag));
			msFutureCompleteT((msFuture_int32*)req->fut, (int32_t)(intptr_t)accepted);
			break;
		}
		case MS_IO_SEND: {
			msStringDecref(req->strRef);
			req->strRef = MS_EMPTY_STRING;
			msFutureCompleteT((msFuture_int32*)req->fut, failed ? (int32_t)-1 : (int32_t)bytes);
			break;
		}
		case MS_IO_CLOSE: {
			closesocket((SOCKET)(intptr_t)req->fd);
			msFutureCompleteVoid(req->fut);
			break;
		}
		case MS_IO_WATCH: {
			msString changes = watchChanges(req->buf, bytes, entries[i].Internal);
			msMemFree(req->buf);
			req->buf = NULL;
			msFutureCompleteT((msFuture_msString*)req->fut, changes);
			break;
		}
		}

		freeRequest(e, req);
		freeOv(e, iov);
		processed++;
	}

	return processed;
}

static void iocpEngineEntry(const OVERLAPPED_ENTRY* entry) {
	msIoEngine* e = msGetIoEngineIfExists();
	if (e != NULL) (void)completeEntries(e, entry, 1);
}

int msIoEnginePoll(msIoEngine* e, int timeoutMs) {
	OVERLAPPED_ENTRY entries[64];
	ULONG count = 0;

	BOOL ok = GetQueuedCompletionStatusEx(e->iocp, entries, 64, &count,
	                                       (DWORD)(timeoutMs >= 0 ? timeoutMs : INFINITE), FALSE);
	if (!ok || count == 0) return 0;

	int processed = 0;
	for (ULONG i = 0; i < count; i++) {
		if (entries[i].lpCompletionKey == MS_IOCP_ENGINE_KEY) {
			processed += completeEntries(e, &entries[i], 1);
		} else {
			msDispatcherCompleteEntry(&entries[i]);
		}
	}
	return processed;
}

/* end IOCP backend */

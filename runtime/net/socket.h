/**
 * MetaScript Network Runtime (C Backend)
 *
 * The sockets themselves are MetaScript in std/net/sys.cms. What stays here is what only C can hold:
 * the Sun path layout, the header-line string that aliases thread-local storage, and the static
 * response cache, whose msStrings are counted memory a thread-local cannot free at thread exit.
 *
 * msHttpDateLine and the cache keep msString's layout (`cap` first, then data) visible to the
 * compiler's string-layout sites.
 */

#ifndef MS_STD_NET_H
#define MS_STD_NET_H

#include <stdio.h>
#include <stdlib.h>
#include <stddef.h>
#include <string.h>
#include <time.h>
#include "runtime/core/system.h"

#ifndef MS_LIKELY
#define MS_LIKELY(x)   __builtin_expect(!!(x), 1)
#endif

#ifdef _WIN32
  #include <winsock2.h>
  #include <ws2tcpip.h>
  #include <afunix.h>
  #include <windows.h>
  #define ms_gmtime(t, tm)     (gmtime_s((tm), (t)), (tm))
#else
  #include <sys/types.h>
  #include <sys/un.h>
  #define ms_gmtime(t, tm)     gmtime_r(t, tm)
#endif

/* Capacity of sockaddr_un.sun_path and where it starts: a layout only the platform's header knows. */
#define MS_SUN_PATH_MAX ((uint64_t)sizeof(((struct sockaddr_un*)0)->sun_path))
#define MS_SUN_PATH_AT ((uint64_t)offsetof(struct sockaddr_un, sun_path))

#ifdef __cplusplus
extern "C" {
#endif

/* ===== HTTP Performance Helpers ===== */

/* Fast headers check — O(1) last-4-bytes (httpbeast pattern).
 * Returns position after \r\n\r\n, or -1 if not found.
 * Assumes common case: full headers arrive in one read. */
static inline int32_t msFastHeadersCheck(msString data) {
	int32_t len = (int32_t)msStrLen(data);
	if (len < 4) return -1;
	const char* d = msStrData(&data);
	if (MS_LIKELY(d[len-4]=='\r' && d[len-3]=='\n' && d[len-2]=='\r' && d[len-1]=='\n'))
		return len;
	return -1;
}

/* Slow headers check — linear scan for \r\n\r\n (fallback for partial headers). */
static inline int32_t msSlowHeadersCheck(msString data) {
	int32_t len = (int32_t)msStrLen(data);
	const char* d = msStrData(&data);
	for (int32_t i = 0; i + 3 < len; i++) {
		if (d[i]=='\r' && d[i+1]=='\n' && d[i+2]=='\r' && d[i+3]=='\n')
			return i + 4;
	}
	return -1;
}

/* Fast method parse — returns method enum (0=GET..6=OPTIONS) and method length, or -1 on error.
 * Avoids msString creation + parseMethod() match. */
static inline int32_t msFastParseMethod(msString data) {
	if (msStrLen(data) < 14) return -1;  /* minimum: "GET / HTTP/1.1" */
	const char* d = msStrData(&data);
	int32_t len = (int32_t)msStrLen(data);
	switch (d[0]) {
	case 'G': if (d[1]=='E' && d[2]=='T' && d[3]==' ') return 0; break;
	case 'P':
		if (d[1]=='O' && d[2]=='S' && d[3]=='T' && d[4]==' ') return 1;
		if (d[1]=='U' && d[2]=='T' && d[3]==' ') return 2;
		if (len > 5 && d[1]=='A' && d[2]=='T' && d[3]=='C' && d[4]=='H' && d[5]==' ') return 4;
		break;
	case 'D': if (len > 6 && d[1]=='E' && d[2]=='L' && d[3]=='E' && d[4]=='T' && d[5]=='E' && d[6]==' ') return 3; break;
	case 'H': if (d[1]=='E' && d[2]=='A' && d[3]=='D' && d[4]==' ') return 5; break;
	case 'O': if (len > 7 && d[1]=='P' && d[2]=='T' && d[3]=='I' && d[4]=='O' && d[5]=='N' && d[6]=='S' && d[7]==' ') return 6; break;
	}
	return -1;
}

/* Fast path extract into existing buffer — zero-alloc after warmup.
 * Same logic as msFastParsePath but writes into dest instead of allocating. */
static inline void msFastParsePathInto(msString* dest, msString data) {
	if (msStrLen(data) < 14) { msStrSetLen(dest, 0); return; }
	const char* d = msStrData(&data);
	int32_t len = (int32_t)msStrLen(data);
	int32_t i = 0;
	while (i < len && d[i] != ' ') i++;
	if (i >= len) { msStrSetLen(dest, 0); return; }
	int32_t pathStart = i + 1;
	int32_t pathEnd = pathStart;
	while (pathEnd < len && d[pathEnd] != ' ') pathEnd++;
	if (pathEnd >= len) { msStrSetLen(dest, 0); return; }
	int32_t pathLen = pathEnd - pathStart;
	msStrSetLen(dest, 0);
	memcpy(msStrReserve(dest, (int64_t)pathLen), d + pathStart, pathLen);
	msStrCommit(dest, pathLen);
}

/* Shift string left by offset (memmove in-place, zero alloc).
 * Used for HTTP pipelining: discard processed request, keep remainder. */
static inline void msStringShiftLeft(msString* s, int32_t offset) {
	if (offset <= 0) return;
	if (offset >= (int32_t)msStrLen(*s)) {
		msStringClear(s);
		return;
	}
	int32_t remaining = (int32_t)msStrLen(*s) - offset;
	char* w = msStrWritable(s);
	memmove(w, w + offset, remaining);
	msStrSetLen(s, remaining);
	w[remaining] = '\0';
}

/* Thread-local cached Date header line (httpbeast/Bun pattern).
 * Updated at most once per second — avoids strftime per response.
 *
 * Bakes the full header line "Date: <imf-fixdate>\r\n" (37 bytes) into a
 * payload structure with msStrPayload's binary layout. The cap field gets
 * MS_STRLIT_FLAG set so DRC treats the returned msString as a literal —
 * no refcount touch, no free attempt on the thread-local backing buffer.
 *
 * Result: msHttpDateLine() returns a zero-alloc msString that MS code can
 * append into response buffers via the standard msStringAppend path.
 *
 * Layout invariant: _msDatePayloadBox MUST share msStrPayload's prefix —
 * `int64_t cap` first, then char data. Verified at compile time via the
 * static asserts below. If msStrPayload changes, these break the build. */
typedef struct {
	int64_t cap;        /* matches msStrPayload.cap (holds MS_STRLIT_FLAG | len) */
	char data[48];      /* "Date: Sun, 06 Nov 1994 08:49:37 GMT\r\n" + nul */
} _msDatePayloadBox;

_Static_assert(offsetof(_msDatePayloadBox, cap) == offsetof(msStrPayload, cap),
               "_msDatePayloadBox cap offset must match msStrPayload");
_Static_assert(offsetof(_msDatePayloadBox, data) == offsetof(msStrPayload, data),
               "_msDatePayloadBox data offset must match msStrPayload");

static _Thread_local _msDatePayloadBox _msDatePayload;
static _Thread_local int64_t _msDateLen = 0;
static _Thread_local time_t _msDateEpoch = 0;

static inline void _msEnsureDate(void) {
	time_t now = time(NULL);
	if (now != _msDateEpoch) {
		_msDateEpoch = now;
		struct tm tm;
		ms_gmtime(&now, &tm);
		/* "Date: " (6) + IMF-fixdate (29) + "\r\n" (2) = 37 bytes */
		int n = (int)strftime(_msDatePayload.data, sizeof(_msDatePayload.data),
		                      "Date: %a, %d %b %Y %H:%M:%S GMT\r\n", &tm);
		_msDateLen = (int64_t)n;
		_msDatePayload.cap = _msDateLen | MS_STRLIT_FLAG;
	}
}

/* Zero-alloc msString accessor — bakes full "Date: ...\r\n" header line.
 * Caller is expected to msStringAppend this into a response buffer; the
 * literal flag prevents DRC from freeing the thread-local backing. */
static inline msString msHttpDateLine(void) {
	_msEnsureDate();
	return MS_STRING_LIT(&_msDatePayload, _msDateLen);
}

/* ===== Static response cache (Layer D — Bun parity for hello-world hot path) =====
 *
 * Per-thread cache of complete HTTP responses for endpoints whose status,
 * headers, and body don't change request-to-request. Bun's `Bun.serve` does
 * the same for `new Response("body")` returned from `fetch`.
 *
 * Lifecycle:
 *   - Caller picks a slotId (0..63) at the call site — same slot per endpoint.
 *   - On hit (same wall-clock second), the cached msString is returned for
 *     the caller to msStringAppend into the response buffer. ZERO allocation,
 *     zero rebuild work in the hot path.
 *   - On miss (first call OR second rolled over OR slot empty), caller rebuilds
 *     the full response, then msStaticCachePut stores a fresh copy.
 *
 * Why per-thread (not shared):
 *   - serveConcurrent runs N event loops; each owns the client fds it accepted.
 *   - Sharing would require atomics or a CAS pointer swap for safety.
 *   - Thread-local removes the race entirely at the cost of N copies of
 *     ~100 bytes each (negligible).
 *
 * Why per-second invalidation:
 *   - The Date header changes every second (RFC 7231). Cached responses
 *     bake in the Date header at build time, so the cache must refresh
 *     in lockstep with the date.
 *
 * Cache ownership:
 *   - Stored msString has its own payload (allocated by msStringNew during put).
 *   - The literal flag is set so DRC treats it as immutable when shared with
 *     MS callers. The cache explicitly frees the old payload on overwrite,
 *     bypassing the literal check via direct free(). */
#define MS_STATIC_SLOTS 64

/* Two-generation cache to avoid use-after-free under load.
 *
 * Naive single-generation design races with in-flight io_uring SEND:
 *   1. Hot path: response shares cache.fullResponse payload via msString
 *      struct copy; SEND submitted, kernel reads bytes async.
 *   2. Wall second rolls; msStaticCachePut frees the old payload BEFORE
 *      the kernel finishes reading it → UAF, garbage on the wire.
 *
 * Two-generation fix: each slot keeps `current` + `prev`. On eviction we
 * shift current→prev and only free prev (which is guaranteed >= 1 second
 * older than any possibly-in-flight SEND, since the kernel processes the
 * ring well within that window). Cost: 2× cache RAM per slot (~200 bytes
 * total for a /health response). Trivial. */
typedef struct {
	int64_t epoch;          /* Wall-clock second when `current` was filled */
	msString current;       /* Active response — readers point here */
	msString prev;           /* Previous generation — freed on next rollover */
	uint8_t valid;          /* 0 = empty slot, 1 = filled */
} _msStaticSlot;

static _Thread_local _msStaticSlot _msStaticCache[MS_STATIC_SLOTS];

/* Current wall-clock second — used as cache key. */
static inline int64_t msEpochSec(void) {
	return (int64_t)time(NULL);
}

/* Cache hit predicate: slot filled AND epoch matches current second. */
static inline int32_t msStaticCacheHit(int32_t slotId, int64_t currentSec) {
	if (slotId < 0 || slotId >= MS_STATIC_SLOTS) return 0;
	return (_msStaticCache[slotId].valid && _msStaticCache[slotId].epoch == currentSec) ? 1 : 0;
}

/* Return the current generation's msString. Readers may share this payload
 * (via msString struct copy) for the duration of one io_uring SEND; it is
 * guaranteed alive until at least the NEXT eviction (which only happens
 * when the wall second changes, see msStaticCachePut). */
static inline msString msStaticCacheGet(int32_t slotId) {
	if (slotId < 0 || slotId >= MS_STATIC_SLOTS) return MS_EMPTY_STRING;
	return _msStaticCache[slotId].current;
}

/* Rotate generations and install `source` as `current`.
 *
 * Sequence: free prev (older than 1 second now → no SENDs possibly still
 * referencing it) → prev = current (cooling generation) → current = new
 * copy of source. The "still in-flight" SEND submissions from the previous
 * second now point at `prev`, which is alive for one more second. */
static inline void msStaticCachePut(int32_t slotId, int64_t currentSec, msString source) {
	if (slotId < 0 || slotId >= MS_STATIC_SLOTS) return;
	if (_msStaticCache[slotId].valid) {
		/* Free the GRAND-prev (2 seconds old) — any SEND referencing it
		 * has long since completed. The previous `current` becomes `prev`. */
		msStringDestroyForce(_msStaticCache[slotId].prev);
		_msStaticCache[slotId].prev = _msStaticCache[slotId].current;
	}
	if (msStrLen(source) > 0) {
		_msStaticCache[slotId].current = msStringNew(msStrData(&source), msStrLen(source));
		msStrMarkLiteral(&_msStaticCache[slotId].current);
	} else {
		_msStaticCache[slotId].current = MS_EMPTY_STRING;
	}
	_msStaticCache[slotId].epoch = currentSec;
	_msStaticCache[slotId].valid = 1;
}

#ifdef __cplusplus
}
#endif

#endif /* MS_STD_NET_H */

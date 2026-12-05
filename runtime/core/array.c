/*
 * MetaScript Array Runtime — Implementation
 */

#include "runtime/core/system.h"
#include "runtime/core/string.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

/* ===== Type-Erased Core ===== */

/* Reference parity: payloads are uniquely owned — no refcount field.
   DRC handles ownership (move vs deep copy) at compile time. */

/* A count is a length: outside 0 .. MS_LEN_MAX is a range error, and a payload
   size that does not fit int64 is an overflow, both before any allocation, so no
   array reports a length its block does not hold. */
static int64_t msArrayBytes(int64_t cap, int64_t elemSize) {
	int64_t body, total;
	if (cap < 0 || cap > MS_LEN_MAX) msRaiseRangeError(cap, 0, MS_LEN_MAX);
	if (__builtin_mul_overflow(cap, elemSize, &body)) msRaiseOverflow();
	if (__builtin_add_overflow(body, (int64_t)sizeof(msArrayPayloadBase), &total)) msRaiseOverflow();
	return total;
}

static int64_t msArrayCountAdd(int64_t len, int64_t addLen) {
	int64_t sum;
	if (__builtin_add_overflow(len, addLen, &sum)) msRaiseOverflow();
	return sum;
}

void* msArrayPayloadNew(int64_t cap, int64_t elemSize) {
	if (cap == 0) return NULL;
	int64_t totalSize = msArrayBytes(cap, elemSize);
	msArrayPayloadBase* p = (msArrayPayloadBase*)msMemAlloc0(totalSize);
	p->cap = cap;
	return p;
}

void* msArrayPayloadNewAligned(int64_t cap, int64_t elemSize, int64_t elemAlign) {
	if (cap == 0) return NULL;
	int64_t totalSize = msArrayBytes(cap, elemSize) - (int64_t)sizeof(msArrayPayloadBase);
	if (__builtin_add_overflow(totalSize, elemAlign, &totalSize)) msRaiseOverflow();
	msArrayPayloadBase* p = (msArrayPayloadBase*)msMemCallocAligned((size_t)totalSize, (size_t)elemAlign);
	p->cap = cap;
	return p;
}

void* msArrayPayloadDupAligned(const void* src, int64_t len, int64_t elemSize, int64_t elemAlign) {
	int64_t cap = ((const msArrayPayloadBase*)src)->cap & MS_CAP_MASK;
	void* q = msArrayPayloadNewAligned(cap, elemSize, elemAlign);
	memcpy((char*)q + elemAlign, (const char*)src + elemAlign, (size_t)(len * elemSize));
	return q;
}

void* msArrayPrepareAddAligned(int64_t len, void* p, int64_t addLen, int64_t elemSize, int64_t elemAlign) {
	if (addLen <= 0) return p;
	if (p == NULL) return msArrayPayloadNewAligned(msArrayCountAdd(len, addLen), elemSize, elemAlign);
	int64_t oldCap = ((msArrayPayloadBase*)p)->cap & MS_CAP_MASK;
	int64_t needed = msArrayCountAdd(len, addLen);
	int64_t owned = (((msArrayPayloadBase*)p)->cap & ~MS_CAP_MASK) == 0;
	if (needed <= oldCap && owned) return p;
	int64_t newCap = msArrayResizeCap(oldCap);
	if (newCap < needed) newCap = needed;
	void* q = msArrayPayloadNewAligned(newCap, elemSize, elemAlign);
	memcpy((char*)q + elemAlign, (char*)p + elemAlign, (size_t)(len * elemSize));
	if (owned) msArrayPayloadFreeAligned(p);
	return q;
}

void* msArrayReserveAligned(int64_t len, void* p, int64_t cap, int64_t elemSize, int64_t elemAlign) {
	if (p == NULL) return msArrayPayloadNewAligned(cap, elemSize, elemAlign);
	if (cap <= len) return p;
	return msArrayPrepareAddAligned(len, p, cap - len, elemSize, elemAlign);
}

void* msArrayPayloadNewUninit(int64_t cap, int64_t elemSize) {
	if (cap == 0) return NULL;
	int64_t totalSize = msArrayBytes(cap, elemSize);
	msArrayPayloadBase* p = (msArrayPayloadBase*)msMemAlloc(totalSize);
	p->cap = cap;
	return p;
}

/* A payload whose cap carries string flag bits reached us through the byte-view
   bridge (string literal = static memory, or lazily ASCII-cached heap string).
   It is NOT uniquely owned: copy the live prefix to a fresh payload — never
   realloc, never free the source (Nim prepareSeqAddUninit copy-on-flag parity).
   Stale ASCII-cache bits are dropped with the copy. */
static void* msArrayPayloadCopyFlagged(int64_t len, void* p, int64_t needed, int64_t elemSize) {
	int64_t headerSize = sizeof(msArrayPayloadBase);
	int64_t oldCap = ((msArrayPayloadBase*)p)->cap & MS_CAP_MASK;
	int64_t newCap = msArrayResizeCap(oldCap);
	if (newCap < needed) newCap = needed;
	int64_t newSize = msArrayBytes(newCap, elemSize);
	msArrayPayloadBase* q = (msArrayPayloadBase*)msMemAlloc(newSize);
	memcpy((char*)q + headerSize, (char*)p + headerSize, len * elemSize);
	memset((char*)q + headerSize + len * elemSize, 0, newSize - headerSize - len * elemSize);
	q->cap = newCap;
	return q;
}

#if defined(__EMSCRIPTEN__)
__attribute__((noinline))
#endif
void* msArrayPrepareAdd(int64_t len, void* p, int64_t addLen, int64_t elemSize) {
	int64_t headerSize = sizeof(msArrayPayloadBase);
	if (addLen <= 0) return p;
	if (p == NULL) {
		return msArrayPayloadNew(msArrayCountAdd(len, addLen), elemSize);
	}
	msArrayPayloadBase* base = (msArrayPayloadBase*)p;
	if ((base->cap & ~MS_CAP_MASK) != 0) {
		return msArrayPayloadCopyFlagged(len, p, msArrayCountAdd(len, addLen), elemSize);
	}
	/* Payload is uniquely owned — safe to realloc in place */
	int64_t oldCap = base->cap;
	int64_t needed = msArrayCountAdd(len, addLen);
	if (needed <= oldCap) return p;

	int64_t newCap = msArrayResizeCap(oldCap);
	if (newCap < needed) newCap = needed;

	int64_t oldSize = headerSize + oldCap * elemSize;
	int64_t newSize = msArrayBytes(newCap, elemSize);
	msArrayPayloadBase* q = (msArrayPayloadBase*)msRealloc0(p, oldSize, newSize);
	if (q) q->cap = newCap;
	return q;
}

void* msArrayFitCap(int64_t len, void* p, int64_t elemSize) {
	if (p == NULL || (((msArrayPayloadBase*)p)->cap & ~MS_CAP_MASK) != 0) return p;
	int64_t cap = ((msArrayPayloadBase*)p)->cap;
	if (cap <= msArrayResizeCap(len)) return p;
	if (len == 0) {
		msArrayPayloadFree(p);
		return NULL;
	}
	msArrayPayloadBase* q = (msArrayPayloadBase*)msRealloc0(p, msArrayBytes(cap, elemSize), msArrayBytes(len, elemSize));
	q->cap = len;
	return q;
}

/* Capacity only: length is unchanged and slots past it are never read. */
void* msArrayReserve(int64_t len, void* p, int64_t cap, int64_t elemSize) {
	if (p == NULL) return msArrayPayloadNewUninit(cap, elemSize);
	if (cap <= len) return p;
	return msArrayPrepareAdd(len, p, cap - len, elemSize);
}

/* ===== Number Array ===== */

msNumberArray msNumberArrayNew(int64_t cap) {
	msNumberArray arr;
	arr.len = 0;
	arr.p = (msNumberPayload*)msArrayPayloadNew(cap, sizeof(double));
	return arr;
}

#ifndef MSOS_SOLANA
msNumberArray msNumberArrayFrom(int64_t count, ...) {
	if (count <= 0) return MS_EMPTY_NUMBER_ARRAY;
	msNumberArray arr = msNumberArrayNew(count);
	va_list args;
	va_start(args, count);
	for (int64_t i = 0; i < count; i++) {
		arr.p->data[i] = va_arg(args, double);
	}
	va_end(args);
	arr.len = count;
	return arr;
}
#endif

void msNumberArrayDestroy(msNumberArray* arr) {
	if (arr->p != NULL) {
		msArrayPayloadFree(arr->p);
		arr->p = NULL;
	}
	arr->len = 0;
}

void msNumberArrayPush(msNumberArray* arr, double value) {
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msNumberPayload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(double));
	}
	arr->p->data[arr->len] = value;
	arr->len++;
}

double msNumberArrayPop(msNumberArray* arr) {
	if (arr->len <= 0) msRaiseIndexError(arr->len - 1, arr->len);
	arr->len--;
	return arr->p->data[arr->len];
}

double msNumberArrayShift(msNumberArray* arr) {
	if (arr->len <= 0) return 0.0;
	double first = arr->p->data[0];
	memmove(arr->p->data, arr->p->data + 1, (arr->len - 1) * sizeof(double));
	arr->len--;
	return first;
}

double msNumberArrayAt(msNumberArray* arr, int64_t idx) {
	int64_t i = idx < 0 ? arr->len + idx : idx;
	if ((uint64_t)i >= (uint64_t)arr->len) msRaiseIndexError(idx, arr->len);
	return arr->p->data[i];
}

int64_t msNumberArrayIndexOf(msNumberArray* arr, double value, int64_t fromIndex) {
	if (arr->p == NULL) return -1;
	int64_t i = fromIndex < 0 ? arr->len + fromIndex : fromIndex;
	if (i < 0) i = 0;
	for (; i < arr->len; i++) {
		if (arr->p->data[i] == value) return i;
	}
	return -1;
}

bool msNumberArrayIncludes(msNumberArray* arr, double value, int64_t fromIndex) {
	return msNumberArrayIndexOf(arr, value, fromIndex) >= 0;
}

msNumberArray msNumberArraySlice(msNumberArray* arr, int64_t start, int64_t end) {
	if (start < 0) start = arr->len + start;
	if (end < 0) end = arr->len + end;
	if (start < 0) start = 0;
	if (end > arr->len) end = arr->len;
	if (start >= end) return MS_EMPTY_NUMBER_ARRAY;

	int64_t newLen = end - start;
	msNumberArray result = msNumberArrayNew(newLen);
	memcpy(result.p->data, arr->p->data + start, newLen * sizeof(double));
	result.len = newLen;
	return result;
}

msNumberArray msNumberArrayConcat(msNumberArray* a, const msNumberArray* b) {
	int64_t totalLen = a->len + b->len;
	if (totalLen == 0) return MS_EMPTY_NUMBER_ARRAY;
	msNumberArray result = msNumberArrayNew(totalLen);
	if (a->len > 0 && a->p) {
		memcpy(result.p->data, a->p->data, a->len * sizeof(double));
	}
	if (b->len > 0 && b->p) {
		memcpy(result.p->data + a->len, b->p->data, b->len * sizeof(double));
	}
	result.len = totalLen;
	return result;
}

void msNumberArrayReverse(msNumberArray* arr) {
	if (arr->len <= 1 || arr->p == NULL) return;
	for (int64_t i = 0, j = arr->len - 1; i < j; i++, j--) {
		double tmp = arr->p->data[i];
		arr->p->data[i] = arr->p->data[j];
		arr->p->data[j] = tmp;
	}
}

static int msNumberCmp(const void* a, const void* b) {
	double da = *(const double*)a;
	double db = *(const double*)b;
	if (da < db) return -1;
	if (da > db) return 1;
	return 0;
}

void msNumberArraySort(msNumberArray* arr) {
	if (arr->len <= 1 || arr->p == NULL) return;
	qsort(arr->p->data, arr->len, sizeof(double), msNumberCmp);
}

void msNumberArrayFill(msNumberArray* arr, double value) {
	if (arr->p == NULL) return;
	for (int64_t i = 0; i < arr->len; i++) {
		arr->p->data[i] = value;
	}
}

int64_t msNumberArrayCount(msNumberArray* arr, double value) {
	if (arr->p == NULL) return 0;
	int64_t count = 0;
	for (int64_t i = 0; i < arr->len; i++) {
		if (arr->p->data[i] == value) count++;
	}
	return count;
}

msString msNumberArrayJoin(msNumberArray* arr, msString sep) {
	if (arr->len == 0) return MS_EMPTY_STRING;

	/* Convert all numbers to strings first */
	msString result = msStringNewCap(arr->len * 8);
	for (int64_t i = 0; i < arr->len; i++) {
		if (i > 0) msStringAppend(&result, sep);
		msString numStr = msNumberToString(arr->p->data[i]);
		msStringAppend(&result, numStr);
		msStringDestroy(numStr);
	}
	return result;
}

void msArrayRotateBytes(char* data, int64_t lo, int64_t mid, int64_t hi, int64_t elemSize) {
	int64_t left = (mid - lo) * elemSize;
	int64_t right = (hi - mid) * elemSize;
	int64_t small = left < right ? left : right;
	char few[256];
	char* tmp = small <= (int64_t)sizeof(few) ? few : (char*)msMemAlloc(small);
	char* base = data + lo * elemSize;
	if (left <= right) {
		memcpy(tmp, base, left);
		memmove(base, base + left, right);
		memcpy(base + right, tmp, left);
	} else {
		memcpy(tmp, base + left, right);
		memmove(base + right, base, left);
		memcpy(base, tmp, right);
	}
	if (tmp != few) msMemFree(tmp);
}

/* ===== Number Array Lifecycle ===== */

void msNumberArrayShrink(msNumberArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	if (newLen >= arr->len) return;
	/* No destructors needed for doubles */
	arr->len = newLen;
}

void msNumberArrayGrow(msNumberArray* arr, int64_t newLen, double value) {
	if (newLen <= arr->len) return;
	/* Ensure capacity */
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < newLen) {
		arr->p = (msNumberPayload*)msArrayPrepareAdd(arr->len, arr->p, newLen - arr->len, sizeof(double));
	}
	/* Fill new slots */
	for (int64_t i = arr->len; i < newLen; i++) {
		arr->p->data[i] = value;
	}
	arr->len = newLen;
}

void msNumberArraySetLen(msNumberArray* arr, int64_t newLen) {
	if (newLen < arr->len) {
		msNumberArrayShrink(arr, newLen);
	} else if (newLen > arr->len) {
		msNumberArrayGrow(arr, newLen, 0.0);
	}
}

int64_t msNumberArrayCapacity(msNumberArray* arr) {
	return arr->p ? (arr->p->cap & MS_CAP_MASK) : 0;
}

/* ===== String Array ===== */

msStringArray msStringArrayNew(int64_t cap) {
	msStringArray arr;
	arr.len = 0;
	arr.p = (msStringPayload*)msArrayPayloadNew(cap, sizeof(msString));
	return arr;
}

msStringArray msStringArrayFromArr(const msString* src, int64_t count) {
	if (count <= 0) return MS_EMPTY_STRING_ARRAY;
	msStringArray arr = msStringArrayNew(count);
	for (int64_t i = 0; i < count; i++) {
		/* Move: each element arrives already independently owned — the analyzer
		   copies aliased occurrences (`[s, s]` → incref the non-last-read one) and
		   moves last-read ones, so taking the handle as-is is correct. Deep-copying
		   here would allocate a redundant second buffer and orphan the analyzer's
		   owned element → leak. Mirrors msGenericArrayPush (ref/object arrays). */
		arr.p->data[i] = src[i];
	}
	arr.len = count;
	return arr;
}

void msStringArrayDestroy(msStringArray* arr) {
	if (arr->p != NULL) {
		for (int64_t i = 0; i < arr->len; i++) {
			msStringDestroy(arr->p->data[i]);
		}
		msArrayPayloadFree(arr->p);
		arr->p = NULL;
	}
	arr->len = 0;
}

void msStringArrayPush(msStringArray* arr, msString value) {
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msStringPayload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(msString));
	}
	/* Sink semantics — take ownership of value. The analyzer marks the source
	   wasMoved at the call site (push value param is sink-bound). No deep copy:
	   the original heap is transferred into the array and freed when the array
	   element is destroyed. Reference parity: seq.add(x: sink T) in standard
	   reference compilers. Literals store by value (no heap to transfer). */
	arr->p->data[arr->len] = value;
	arr->len++;
}

msString msStringArrayPop(msStringArray* arr) {
	if (arr->len <= 0) msRaiseIndexError(arr->len - 1, arr->len);
	arr->len--;
	return arr->p->data[arr->len];
}

int64_t msStringArrayIndexOf(msStringArray* arr, msString value, int64_t fromIndex) {
	if (arr->p == NULL) return -1;
	int64_t i = fromIndex < 0 ? arr->len + fromIndex : fromIndex;
	if (i < 0) i = 0;
	for (; i < arr->len; i++) {
		if (msStringEquals(arr->p->data[i], value)) return i;
	}
	return -1;
}

int64_t msStringArrayLastIndexOf(msStringArray* arr, msString value, int64_t fromIndex) {
	if (arr->p == NULL) return -1;
	int64_t i = fromIndex < 0 ? arr->len + fromIndex : fromIndex;
	if (i >= arr->len) i = arr->len - 1;
	for (; i >= 0; i--) {
		if (msStringEquals(arr->p->data[i], value)) return i;
	}
	return -1;
}

msStringArray msStringArraySlice(msStringArray* arr, int64_t start, int64_t end) {
	if (start < 0) start = arr->len + start;
	if (end < 0) end = arr->len + end;
	if (start < 0) start = 0;
	if (end > arr->len) end = arr->len;
	if (start >= end) return MS_EMPTY_STRING_ARRAY;

	int64_t newLen = end - start;
	msStringArray result = msStringArrayNew(newLen);
	for (int64_t i = 0; i < newLen; i++) {
		/* Deep-copy non-literal strings so result owns its elements independently.
		   Without this, destroying either array would free the shared payload and
		   corrupt the other (use-after-free). Same rule as msStringArrayPush/From. */
		result.p->data[i] = msStringDup(arr->p->data[start + i]);
	}
	result.len = newLen;
	return result;
}

msStringArray msStringArrayConcat(msStringArray* a, const msStringArray* b) {
	int64_t totalLen = a->len + b->len;
	if (totalLen == 0) return MS_EMPTY_STRING_ARRAY;
	msStringArray result = msStringArrayNew(totalLen);
	/* Deep-copy non-literal strings — same rule as Slice/Push/From. */
	for (int64_t i = 0; i < a->len; i++) {
		result.p->data[i] = msStringDup(a->p->data[i]);
	}
	for (int64_t i = 0; i < b->len; i++) {
		result.p->data[a->len + i] = msStringDup(b->p->data[i]);
	}
	result.len = totalLen;
	return result;
}

void msStringArrayReverse(msStringArray* arr) {
	if (arr->len <= 1 || arr->p == NULL) return;
	for (int64_t i = 0, j = arr->len - 1; i < j; i++, j--) {
		msString tmp = arr->p->data[i];
		arr->p->data[i] = arr->p->data[j];
		arr->p->data[j] = tmp;
	}
}

msString msStringArrayShift(msStringArray* arr) {
	if (arr->len <= 0) return MS_EMPTY_STRING;
	msString first = arr->p->data[0];
	memmove(arr->p->data, arr->p->data + 1, (arr->len - 1) * sizeof(msString));
	arr->len--;
	return first;
}

bool msStringArrayIncludes(msStringArray* arr, msString value, int64_t fromIndex) {
	return msStringArrayIndexOf(arr, value, fromIndex) >= 0;
}

int64_t msStringArrayCount(msStringArray* arr, msString value) {
	if (arr->p == NULL) return 0;
	int64_t count = 0;
	for (int64_t i = 0; i < arr->len; i++) {
		if (msStringEquals(arr->p->data[i], value)) count++;
	}
	return count;
}

static int msStringCmp(const void* a, const void* b) {
	return msStringCompare(*(const msString*)a, *(const msString*)b);
}

void msStringArraySort(msStringArray* arr) {
	if (arr->len <= 1 || arr->p == NULL) return;
	qsort(arr->p->data, arr->len, sizeof(msString), msStringCmp);
}

void msStringArrayFill(msStringArray* arr, msString value) {
	if (arr->p == NULL) return;
	/* Destroy existing strings first */
	for (int64_t i = 0; i < arr->len; i++) {
		msStringDestroy(arr->p->data[i]);
	}
	/* Fill with copies — for literals, struct copy is sufficient */
	for (int64_t i = 0; i < arr->len; i++) {
		arr->p->data[i] = msStringDup(value);
	}
}

msString msStringArrayJoin(msStringArray* arr, msString sep) {
	return msStringJoin(arr, sep);
}

void msStringArrayShrink(msStringArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	if (newLen >= arr->len) return;
	/* Destroy evicted strings */
	for (int64_t i = newLen; i < arr->len; i++) {
		msStringDestroy(arr->p->data[i]);
	}
	arr->len = newLen;
}

void msStringArrayGrow(msStringArray* arr, int64_t newLen, msString value) {
	if (newLen <= arr->len) return;
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < newLen) {
		arr->p = (msStringPayload*)msArrayPrepareAdd(arr->len, arr->p, newLen - arr->len, sizeof(msString));
	}
	for (int64_t i = arr->len; i < newLen; i++) {
		arr->p->data[i] = msStringDup(value);
	}
	arr->len = newLen;
}

void msStringArraySetLen(msStringArray* arr, int64_t newLen) {
	if (newLen < arr->len) {
		msStringArrayShrink(arr, newLen);
	} else if (newLen > arr->len) {
		msStringArrayGrow(arr, newLen, MS_EMPTY_STRING);
	}
}

int64_t msStringArrayCapacity(msStringArray* arr) {
	return arr->p ? (arr->p->cap & MS_CAP_MASK) : 0;
}

/* ===== Uint8 Array ===== */

void msUint8ArrayDestroy(msUint8Array* arr) {
	if (arr->p != NULL) {
		msArrayPayloadFree(arr->p);
		arr->p = NULL;
	}
	arr->len = 0;
}

void msUint8ArrayPush(msUint8Array* arr, uint8_t value) {
	/* Masked compare + flag divert: a byte view of a string carries flag bits in
	   cap (raw compare reads them as astronomically large capacity and writes
	   in place — into static memory for a literal). */
	if (arr->p == NULL || (arr->p->cap & ~MS_CAP_MASK) != 0
		|| (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msUint8Payload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(uint8_t));
	}
	arr->p->data[arr->len] = value;
	arr->len++;
}

/* ===== Ref Array ===== */

static void msRefPayloadFreeAfterDrop(void* payload, int32_t resume) {
	(void)resume;
	msArrayPayloadFree(payload);
}

static bool msRefPayloadDropElems(void* owner, msRefPayload* p, int64_t len) {
	bool pending = false;
	if (msDropHasRoom()) {
		for (int64_t i = 0; i < len; i++) msDecrefCyclic(p->data[i]);
	} else for (int64_t i = 0; i < len; i++) {
		void* e = p->data[i];
		if (e != NULL && msHeader(e)->type != NULL && !msHeader(e)->type->isCyclic) msDecrefCyclic(e);
		else pending |= msDecrefCyclicEdge(owner, e);
	}
	return pending;
}

void msRefArrayDestroy(msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p == NULL) return;
	if (msRefPayloadDropElems(arr, p, len)) {
		msDropDefer(p, msRefPayloadFreeAfterDrop, 0);
		return;
	}
	msArrayPayloadFree(p);
}

bool msRefArrayDropEdgesOf(void* owner, msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p == NULL) return false;
	bool pending = msRefPayloadDropElems(owner, p, len);
	msArrayPayloadFree(p);
	return pending;
}

void msRefArrayShrink(msRefArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	while (arr->len > newLen) {
		arr->len--;
		void* evicted = arr->p->data[arr->len];
		arr->p->data[arr->len] = NULL;
		msDecrefCyclic(evicted);
	}
}

void msRefArrayGrow(msRefArray* arr, int64_t newLen, void* value) {
	if (newLen <= arr->len) return;
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < newLen) {
		arr->p = (msRefPayload*)msArrayPrepareAdd(arr->len, arr->p, newLen - arr->len, sizeof(void*));
	}
	for (int64_t i = arr->len; i < newLen; i++) {
		arr->p->data[i] = value;
		if (value != NULL) msIncRef(value);
	}
	arr->len = newLen;
}

void msRefArraySetLen(msRefArray* arr, int64_t newLen) {
	if (newLen < arr->len) {
		msRefArrayShrink(arr, newLen);
	} else if (newLen > arr->len) {
		msRefArrayGrow(arr, newLen, NULL);
	}
}

/* Atomic-rc elements (Locked<T>, Arc<T>): eviction releases atomically. A cell
 * is born at MS_RC_INCREMENT, so a plain msDecref never reaches last. Growth
 * fills with NULL and takes no share, so it reuses msRefArrayGrow. */
void msAtomicRefArrayShrink(msRefArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	while (arr->len > newLen) {
		arr->len--;
		void* evicted = arr->p->data[arr->len];
		arr->p->data[arr->len] = NULL;
		msAtomicDecref(evicted);
	}
}

void msAtomicRefArraySetLen(msRefArray* arr, int64_t newLen) {
	if (newLen < arr->len) {
		msAtomicRefArrayShrink(arr, newLen);
	} else if (newLen > arr->len) {
		msRefArrayGrow(arr, newLen, NULL);
	}
}

static bool msAcyclicRefPayloadDropElems(void* owner, msRefPayload* p, int64_t len) {
	bool pending = false;
	if (msDropHasRoom()) {
		for (int64_t i = 0; i < len; i++) msDecrefAny(p->data[i]);
	} else for (int64_t i = 0; i < len; i++) pending |= msDecrefEdge(owner, p->data[i]);
	return pending;
}

void msAcyclicRefArrayDestroy(msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p == NULL) return;
	if (msAcyclicRefPayloadDropElems(arr, p, len)) {
		msDropDefer(p, msRefPayloadFreeAfterDrop, 0);
		return;
	}
	msArrayPayloadFree(p);
}

bool msAcyclicRefArrayDropEdgesOf(void* owner, msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p == NULL) return false;
	bool pending = msAcyclicRefPayloadDropElems(owner, p, len);
	msArrayPayloadFree(p);
	return pending;
}

void msUnownedRefArrayDestroy(msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p != NULL) {
		for (int64_t i = 0; i < len; i++) msUnownedDecref(p->data[i]);
		msArrayPayloadFree(p);
	}
}

void msUnownedRefArraySetLen(msRefArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	if (newLen > arr->len) {
		msRefArrayGrow(arr, newLen, NULL);
		return;
	}
	while (arr->len > newLen) {
		arr->len--;
		void* evicted = arr->p->data[arr->len];
		arr->p->data[arr->len] = NULL;
		msUnownedDecref(evicted);
	}
}

void msAcyclicRefArrayShrink(msRefArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	while (arr->len > newLen) {
		arr->len--;
		void* evicted = arr->p->data[arr->len];
		arr->p->data[arr->len] = NULL;
		msDecrefAny(evicted);
	}
}

void msAcyclicRefArraySetLen(msRefArray* arr, int64_t newLen) {
	if (newLen < arr->len) {
		msAcyclicRefArrayShrink(arr, newLen);
	} else if (newLen > arr->len) {
		msRefArrayGrow(arr, newLen, NULL);
	}
}

/* ===== Splice — remove deleteCount elements starting at index ===== */

static int64_t msSpliceStart(int64_t start, int64_t len) {
	if (start < 0) return start < -len ? 0 : start + len;
	return start > len ? len : start;
}

void msNumberArraySplice(msNumberArray* arr, int64_t start, int64_t deleteCount) {
	start = msSpliceStart(start, arr->len);
	if (arr->p == NULL || start >= arr->len) return;
	if (deleteCount <= 0) return;
	if (deleteCount > arr->len - start) deleteCount = arr->len - start;
	int64_t remaining = arr->len - start - deleteCount;
	if (remaining > 0) {
		memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(double));
	}
	arr->len -= deleteCount;
}

void msStringArraySplice(msStringArray* arr, int64_t start, int64_t deleteCount) {
	start = msSpliceStart(start, arr->len);
	if (arr->p == NULL || start >= arr->len) return;
	if (deleteCount <= 0) return;
	if (deleteCount > arr->len - start) deleteCount = arr->len - start;
	for (int64_t i = start; i < start + deleteCount; i++) msStringDestroy(arr->p->data[i]);
	int64_t remaining = arr->len - start - deleteCount;
	if (remaining > 0) {
		memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(msString));
	}
	arr->len -= deleteCount;
}

/* splice3's item is a borrowed value (the caller keeps its own copy), so the
 * string variant stores a copy — same convention as msStringArrayFill. */
void msNumberArraySplice3(msNumberArray* arr, int64_t start, int64_t deleteCount, double item) {
	start = msSpliceStart(start, arr->len);
	if (deleteCount > 0 && arr->p != NULL && start < arr->len) {
		if (deleteCount > arr->len - start) deleteCount = arr->len - start;
		int64_t remaining = arr->len - start - deleteCount;
		if (remaining > 0) {
			memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(double));
		}
		arr->len -= deleteCount;
	}
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msNumberPayload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(double));
	}
	if (start > arr->len) start = arr->len;
	int64_t tail = arr->len - start;
	if (tail > 0) {
		memmove(arr->p->data + start + 1, arr->p->data + start, tail * sizeof(double));
	}
	arr->p->data[start] = item;
	arr->len += 1;
}

void msStringArraySplice3(msStringArray* arr, int64_t start, int64_t deleteCount, msString item) {
	item = msStringDup(item);
	start = msSpliceStart(start, arr->len);
	if (deleteCount > 0 && arr->p != NULL && start < arr->len) {
		if (deleteCount > arr->len - start) deleteCount = arr->len - start;
		for (int64_t i = start; i < start + deleteCount; i++) msStringDestroy(arr->p->data[i]);
		int64_t remaining = arr->len - start - deleteCount;
		if (remaining > 0) {
			memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(msString));
		}
		arr->len -= deleteCount;
	}
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msStringPayload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(msString));
	}
	if (start > arr->len) start = arr->len;
	int64_t tail = arr->len - start;
	if (tail > 0) {
		memmove(arr->p->data + start + 1, arr->p->data + start, tail * sizeof(msString));
	}
	arr->p->data[start] = item;
	arr->len += 1;
}

void msUint8ArraySplice3(msUint8Array* arr, int64_t start, int64_t deleteCount, uint8_t item) {
	start = msSpliceStart(start, arr->len);
	if (deleteCount > 0 && arr->p != NULL && start < arr->len) {
		if (deleteCount > arr->len - start) deleteCount = arr->len - start;
		int64_t remaining = arr->len - start - deleteCount;
		if (remaining > 0) {
			memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(uint8_t));
		}
		arr->len -= deleteCount;
	}
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msUint8Payload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(uint8_t));
	}
	if (start > arr->len) start = arr->len;
	int64_t tail = arr->len - start;
	if (tail > 0) {
		memmove(arr->p->data + start + 1, arr->p->data + start, tail * sizeof(uint8_t));
	}
	arr->p->data[start] = item;
	arr->len += 1;
}

void msRefArraySplice(msRefArray* arr, int64_t start, int64_t deleteCount) {
	start = msSpliceStart(start, arr->len);
	if (arr->p == NULL || start >= arr->len) return;
	if (deleteCount <= 0) return;
	if (deleteCount > arr->len - start) deleteCount = arr->len - start;
	for (int64_t i = start; i < start + deleteCount; i++) msDecrefCyclic(arr->p->data[i]);
	int64_t remaining = arr->len - start - deleteCount;
	if (remaining > 0) {
		memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(void*));
	}
	arr->len -= deleteCount;
}

/* Atomic-rc elements (Locked<T>, Arc<T>) — same walk, atomic ops. A cell is
 * born at MS_RC_INCREMENT, so a plain msDecref never reaches last and leaks. */
void msAtomicRefArrayDestroy(msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p != NULL) {
		for (int64_t i = 0; i < len; i++) msAtomicDecref(p->data[i]);
		msArrayPayloadFree(p);
	}
}

/* splice(start, deleteCount, item): delete deleteCount then insert item.
 * The array owns a ref to each element (delete decrefs), so insert increfs. */
static void msReleaseCyclic(void* p) { msDecrefCyclic(p); }
static void msReleaseAtomic(void* p) { msAtomicDecref(p); }
static void msReleaseAcyclic(void* p) { msDecrefAny(p); }

static void msRefArraySpliceThenRelease(msRefArray* arr, int64_t start, int64_t deleteCount, void* item, void (*release)(void*)) {
	start = msSpliceStart(start, arr->len);
	void* fewRemoved[8];
	void** removed = fewRemoved;
	int64_t removedLen = 0;
	if (deleteCount > 0 && arr->p != NULL && start < arr->len) {
		removedLen = deleteCount > arr->len - start ? arr->len - start : deleteCount;
		if (removedLen > 8) removed = (void**)msMemAlloc(removedLen * sizeof(void*));
		memcpy(removed, arr->p->data + start, removedLen * sizeof(void*));
		int64_t remaining = arr->len - start - removedLen;
		if (remaining > 0) {
			memmove(arr->p->data + start, arr->p->data + start + removedLen, remaining * sizeof(void*));
		}
		arr->len -= removedLen;
	}
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msRefPayload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(void*));
	}
	if (start > arr->len) start = arr->len;
	int64_t tail = arr->len - start;
	if (tail > 0) {
		memmove(arr->p->data + start + 1, arr->p->data + start, tail * sizeof(void*));
	}
	arr->p->data[start] = item;
	arr->len += 1;
	for (int64_t i = 0; i < removedLen; i++) release(removed[i]);
	if (removed != fewRemoved) msMemFree(removed);
}

void msRefArraySplice3(msRefArray* arr, int64_t start, int64_t deleteCount, void* item) {
	if (item != NULL) msIncref(item);
	msRefArraySpliceThenRelease(arr, start, deleteCount, item, msReleaseCyclic);
}

void msAtomicRefArraySplice(msRefArray* arr, int64_t start, int64_t deleteCount) {
	start = msSpliceStart(start, arr->len);
	if (arr->p == NULL || start >= arr->len) return;
	if (deleteCount <= 0) return;
	if (deleteCount > arr->len - start) deleteCount = arr->len - start;
	for (int64_t i = start; i < start + deleteCount; i++) msAtomicDecref(arr->p->data[i]);
	int64_t remaining = arr->len - start - deleteCount;
	if (remaining > 0) {
		memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(void*));
	}
	arr->len -= deleteCount;
}

void msAtomicRefArraySplice3(msRefArray* arr, int64_t start, int64_t deleteCount, void* item) {
	if (item != NULL) msAtomicIncref(item);
	msRefArraySpliceThenRelease(arr, start, deleteCount, item, msReleaseAtomic);
}

void msAcyclicRefArraySplice3(msRefArray* arr, int64_t start, int64_t deleteCount, void* item) {
	if (item != NULL) msIncref(item);
	msRefArraySpliceThenRelease(arr, start, deleteCount, item, msReleaseAcyclic);
}

/* Elements reached through Readonly<T>: each may be an immortal module const cell. */
static void msReleaseRo(void* p) { msDecrefCyclicRo(p); }

void msRoRefArrayDestroy(msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p != NULL) {
		for (int64_t i = 0; i < len; i++) msDecrefCyclicRo(p->data[i]);
		msArrayPayloadFree(p);
	}
}

void msUnownedRoRefArrayDestroy(msRefArray* arr) {
	msRefPayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p != NULL) {
		for (int64_t i = 0; i < len; i++) msUnownedDecrefRo(p->data[i]);
		msArrayPayloadFree(p);
	}
}

void msUnownedRoRefArraySetLen(msRefArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	if (newLen > arr->len) {
		msRefArrayGrow(arr, newLen, NULL);
		return;
	}
	while (arr->len > newLen) {
		arr->len--;
		void* evicted = arr->p->data[arr->len];
		arr->p->data[arr->len] = NULL;
		msUnownedDecrefRo(evicted);
	}
}

void msRoRefArraySetLen(msRefArray* arr, int64_t newLen) {
	if (newLen < 0) newLen = 0;
	if (newLen > arr->len) {
		msRefArrayGrow(arr, newLen, NULL);
		return;
	}
	while (arr->len > newLen) {
		arr->len--;
		void* evicted = arr->p->data[arr->len];
		arr->p->data[arr->len] = NULL;
		msDecrefCyclicRo(evicted);
	}
}

void msRoRefArraySplice(msRefArray* arr, int64_t start, int64_t deleteCount) {
	start = msSpliceStart(start, arr->len);
	if (arr->p == NULL || start >= arr->len) return;
	if (deleteCount <= 0) return;
	if (deleteCount > arr->len - start) deleteCount = arr->len - start;
	for (int64_t i = start; i < start + deleteCount; i++) msDecrefCyclicRo(arr->p->data[i]);
	int64_t remaining = arr->len - start - deleteCount;
	if (remaining > 0) {
		memmove(arr->p->data + start, arr->p->data + start + deleteCount, remaining * sizeof(void*));
	}
	arr->len -= deleteCount;
}

void msRoRefArraySplice3(msRefArray* arr, int64_t start, int64_t deleteCount, void* item) {
	msIncrefRo(item);
	msRefArraySpliceThenRelease(arr, start, deleteCount, item, msReleaseRo);
}

/* ===== Closure Array =====
 * Per-element destroy: decref env (function pointer is untracked). The env's
 * own typeInfo handles deeper field cleanup via msDecref's virtual dispatch.
 * Layout: msClosure structs stored inline (16B stride), NOT void* indirection. */

void msClosureArrayDestroy(msClosureArray* arr) {
	msClosurePayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p != NULL) {
		for (int64_t i = 0; i < len; i++) {
			if (p->data[i].env != NULL) {
				msDecrefCyclic(p->data[i].env);
			}
		}
		msArrayPayloadFree(p);
	}
}

void msClosureArrayPush(msClosureArray* arr, msClosure value) {
	if (arr->p == NULL || (arr->p->cap & MS_CAP_MASK) < arr->len + 1) {
		arr->p = (msClosurePayload*)msArrayPrepareAdd(arr->len, arr->p, 1, sizeof(msClosure));
	}
	/* Sink semantics: caller already incref'd env if needed; we take ownership. */
	arr->p->data[arr->len] = value;
	arr->len++;
}

void msClosureArrayCopy(msClosureArray* dest, const msClosureArray* src) {
	/* Self-assignment safety: snapshot src FIRST, build new payload from
	 * snapshot, THEN destroy dest. Matches msArrayStringCopy / msArrayRefCopy
	 * pattern (system.h). If we destroyed dest first and dest === src, the
	 * snapshot would read freed memory. */
	const int64_t len = src->len;
	const int64_t cap = src->p != NULL ? (src->p->cap & MS_CAP_MASK) : 0;
	msClosurePayload* newp = NULL;
	if (src->p != NULL) {
		const size_t sz = sizeof(msClosurePayload) + (size_t)cap * sizeof(msClosure);
		newp = (msClosurePayload*)msMemAlloc0(sz);
		newp->cap = cap;
		for (int64_t i = 0; i < len; i++) {
			newp->data[i] = src->p->data[i];
			/* Incref env — both dest and src now hold a reference. */
			if (newp->data[i].env != NULL) {
				msIncRef(newp->data[i].env);
			}
		}
	}
	msClosureArray old = *dest;
	dest->len = len;
	dest->p = newp;
	msClosureArrayDestroy(&old);
}

void msRoClosureArrayDestroy(msClosureArray* arr) {
	msClosurePayload* p = arr->p;
	int64_t len = arr->len;
	arr->p = NULL;
	arr->len = 0;
	if (p != NULL) {
		for (int64_t i = 0; i < len; i++) msDecrefCyclicRo(p->data[i].env);
		msArrayPayloadFree(p);
	}
}

void msRoClosureArrayCopy(msClosureArray* dest, const msClosureArray* src) {
	const int64_t len = src->len;
	const int64_t cap = src->p != NULL ? (src->p->cap & MS_CAP_MASK) : 0;
	msClosurePayload* newp = NULL;
	if (src->p != NULL) {
		newp = (msClosurePayload*)msMemAlloc0(sizeof(msClosurePayload) + (size_t)cap * sizeof(msClosure));
		newp->cap = cap;
		for (int64_t i = 0; i < len; i++) {
			newp->data[i] = src->p->data[i];
			msIncrefRo(newp->data[i].env);
		}
	}
	msClosureArray old = *dest;
	dest->len = len;
	dest->p = newp;
	msRoClosureArrayDestroy(&old);
}

void msClosureArrayWasMoved(msClosureArray* arr) {
	arr->len = 0;
	arr->p = NULL;
}

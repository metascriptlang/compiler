/*
 * MetaScript String Runtime — Implementation
 * Following the standard reference string patterns.
 */

#include "runtime/core/system.h"
#include "runtime/core/array.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <ctype.h>
#include <math.h>

/* ===== Single-Char Interning Table (zero-alloc s[i]) ===== */

#define MS_CHAR_CAP (MS_STRLIT_FLAG | MS_ASCII_CHECKED | MS_ASCII_FLAG | 1)
#define MS_CP(c) { MS_CHAR_CAP, { (char)(c), '\0' } }
#define MS_CP_ROW(b) MS_CP(b), MS_CP((b)+1), MS_CP((b)+2), MS_CP((b)+3), \
	MS_CP((b)+4), MS_CP((b)+5), MS_CP((b)+6), MS_CP((b)+7)

const msCharPayload msCharPayloads[128] = {
	MS_CP_ROW(0),   MS_CP_ROW(8),   MS_CP_ROW(16),  MS_CP_ROW(24),
	MS_CP_ROW(32),  MS_CP_ROW(40),  MS_CP_ROW(48),  MS_CP_ROW(56),
	MS_CP_ROW(64),  MS_CP_ROW(72),  MS_CP_ROW(80),  MS_CP_ROW(88),
	MS_CP_ROW(96),  MS_CP_ROW(104), MS_CP_ROW(112), MS_CP_ROW(120)
};

#define MS_CHAR_LIT_DEF(c) const msCharPayload msCharLit##c = MS_CP(c);
MS_CHAR_LITS(MS_CHAR_LIT_DEF)
#undef MS_CHAR_LIT_DEF

/* ===== Internal Allocation Helpers ===== */

static void checkCap(int64_t cap) {
	if (cap < 0 || cap > MS_LEN_MAX) msRaiseRangeError(cap, 0, MS_LEN_MAX);
}

static msStrPayload* allocPayload(int64_t cap) {
	checkCap(cap);
	msStrPayload* p = (msStrPayload*)msMemAlloc(msStrContentSize(cap));
	p->cap = cap;
	return p;
}

static msStrPayload* allocPayload0(int64_t cap) {
	checkCap(cap);
	msStrPayload* p = (msStrPayload*)msMemAlloc0(msStrContentSize(cap));
	p->cap = cap;
	return p;
}

/* ===== Lifecycle ===== */

msString msStringFromCStr(const char* cstr) {
	if (cstr == NULL) return MS_EMPTY_STRING;
	int64_t len = (int64_t)strlen(cstr);
	return msStringNew(cstr, len);
}

msString msStringNewCap(int64_t cap) {
	if (cap <= 0) return MS_EMPTY_STRING;
	msStrPayload* p = allocPayload(cap);
	p->data[0] = '\0';
	return (msString){ .len = 0, .p = p };
}

msString msStringNewLen(int64_t len) {
	if (len <= 0) return MS_EMPTY_STRING;
	msStrPayload* p = allocPayload0(len);
	return (msString){ .len = len, .p = p };
}

#include "runtime/bigint/bigint.h"
#include "runtime/core/errorf.h"
#include "runtime/drc.h"
#include "runtime/core/system.h"
#include "mbedtls/private/bignum.h"

#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void msBigIntDestroy(void* p) {
	mbedtls_mpi_free(&((msBigInt*)p)->v);
}

const msTypeInfo msBigIntTypeInfo = { "bigint", false, NULL, msBigIntDestroy, 0, NULL };

static void bigFail(const char* msg) {
	msErrorf("BigInt: %s\n", msg);
	abort();
}

#define CHK(f) do { if ((f) != 0) bigFail("out of memory"); } while (0)

msBigInt* msBigIntNew(void) {
	msBigInt* r = (msBigInt*)msAllocTyped(sizeof(msBigInt), &msBigIntTypeInfo);
	mbedtls_mpi_init(&r->v);
	return r;
}

msBigInt* msBigIntFromInt64(int64_t v) {
	msBigInt* r = msBigIntNew();
	CHK(mbedtls_mpi_lset(&r->v, (mbedtls_mpi_sint)v));
	return r;
}

msBigInt* msBigIntFromUint64(uint64_t v) {
	uint8_t buf[8];
	for (int i = 7; i >= 0; i--) { buf[i] = (uint8_t)(v & 0xff); v >>= 8; }
	msBigInt* r = msBigIntNew();
	CHK(mbedtls_mpi_read_binary(&r->v, buf, 8));
	return r;
}

msBigInt* msBigIntFromString(const char* s, size_t len) {
	while (len > 0 && isspace((unsigned char)s[0])) { s++; len--; }
	while (len > 0 && isspace((unsigned char)s[len - 1])) len--;
	if (len > 0 && s[len - 1] == 'n') len--;
	int neg = 0;
	if (len > 0 && (s[0] == '-' || s[0] == '+')) { neg = (s[0] == '-'); s++; len--; }
	int radix = 10;
	if (len >= 2 && s[0] == '0') {
		char c = (char)tolower((unsigned char)s[1]);
		if (c == 'x') { radix = 16; s += 2; len -= 2; }
		else if (c == 'b') { radix = 2; s += 2; len -= 2; }
		else if (c == 'o') { radix = 8; s += 2; len -= 2; }
	}
	char* clean = (char*)msMemAlloc(len + 2);
	if (clean == NULL) bigFail("out of memory");
	size_t n = 0;
	if (neg) clean[n++] = '-';
	for (size_t i = 0; i < len; i++) {
		if (s[i] == '_') continue;
		clean[n++] = s[i];
	}
	clean[n] = '\0';
	size_t digitCount = n - (neg ? 1u : 0u);
	msBigInt* r = msBigIntNew();
	if (digitCount == 0) {
		if (neg) bigFail("cannot convert string to a BigInt");
		CHK(mbedtls_mpi_lset(&r->v, 0));
	} else if (mbedtls_mpi_read_string(&r->v, radix, clean) != 0) {
		bigFail("cannot convert string to a BigInt");
	}
	msMemFree(clean);
	return r;
}

msBigInt* msBigIntFromLit(msString s) {
	return msBigIntFromString(msStrData(&s), (size_t)msStrLen(s));
}

static int digitIn(char c, int radix) {
	int d = isdigit((unsigned char)c) ? c - '0' : isalpha((unsigned char)c) ? tolower((unsigned char)c) - 'a' + 10 : radix;
	return d < radix;
}

static int bigSyntax(msString str, const char** body, size_t* bodyLen, int* radix, int* neg) {
	const char* s = msStrData(&str);
	size_t len = (size_t)msStrLen(str);
	while (len > 0 && isspace((unsigned char)s[0])) { s++; len--; }
	while (len > 0 && isspace((unsigned char)s[len - 1])) len--;
	*neg = 0;
	*radix = 10;
	*body = s;
	*bodyLen = 0;
	if (len == 0) return 1;
	char c = len >= 2 && s[0] == '0' ? (char)tolower((unsigned char)s[1]) : 0;
	if (c == 'x' || c == 'o' || c == 'b') {
		*radix = c == 'x' ? 16 : c == 'o' ? 8 : 2;
		s += 2; len -= 2;
	} else if (s[0] == '-' || s[0] == '+') {
		*neg = s[0] == '-';
		s++; len--;
	}
	if (len == 0) return 0;
	for (size_t i = 0; i < len; i++) {
		if (!digitIn(s[i], *radix)) return 0;
	}
	*body = s;
	*bodyLen = len;
	return 1;
}

bool msBigIntParses(msString str) {
	const char* body;
	size_t len;
	int radix, neg;
	return bigSyntax(str, &body, &len, &radix, &neg);
}

msBigInt* msBigIntParse(msString str) {
	const char* s;
	size_t len;
	int radix, neg;
	if (!bigSyntax(str, &s, &len, &radix, &neg)) bigFail("cannot convert string to a BigInt");
	if (len == 0) return msBigIntFromInt64(0);
	char* clean = (char*)msMemAlloc(len + 2);
	if (clean == NULL) bigFail("out of memory");
	size_t n = 0;
	if (neg) clean[n++] = '-';
	memcpy(clean + n, s, len);
	clean[n + len] = '\0';
	msBigInt* r = msBigIntNew();
	if (mbedtls_mpi_read_string(&r->v, radix, clean) != 0) bigFail("cannot convert string to a BigInt");
	msMemFree(clean);
	return r;
}

msString msBigIntToString(const msBigInt* a, int32_t radix) {
	char* raw = msBigIntToCString(a, radix);
	msString out = msStringNew(raw, (int64_t)strlen(raw));
	msMemFree(raw);
	return out;
}

msString msBigIntToDebugString(const msBigInt* a) {
	char* raw = msBigIntToCString(a, 10);
	size_t n = strlen(raw);
	char* buf = (char*)msMemAlloc(n + 2);
	if (buf == NULL) bigFail("out of memory");
	memcpy(buf, raw, n);
	buf[n] = 'n';
	buf[n + 1] = '\0';
	msMemFree(raw);
	msString out = msStringNew(buf, (int64_t)(n + 1));
	msMemFree(buf);
	return out;
}

msBigInt* msBigIntFromFloat64(double v) {
	if (!isfinite(v) || trunc(v) != v) bigFail("the number cannot be converted to a BigInt because it is not an integer");
	int e;
	uint64_t m = (uint64_t)ldexp(frexp(fabs(v), &e), 53);
	e -= 53;
	if (e < 0) { m >>= -e; e = 0; }
	msBigInt* r = msBigIntFromUint64(m);
	if (e > 0) CHK(mbedtls_mpi_shift_l(&r->v, (size_t)e));
	if (v < 0) {
		mbedtls_mpi zero;
		mbedtls_mpi_init(&zero);
		CHK(mbedtls_mpi_lset(&zero, 0));
		CHK(mbedtls_mpi_sub_mpi(&r->v, &zero, &r->v));
		mbedtls_mpi_free(&zero);
	}
	return r;
}

char* msBigIntToCString(const msBigInt* a, int32_t radix) {
	if (radix < 2 || radix > 36) bigFail("toString() radix must be between 2 and 36");
	if (radix == 2 || radix == 4 || radix == 8 || radix == 16) {
		size_t olen = 0;
		mbedtls_mpi_write_string(&a->v, radix, NULL, 0, &olen);
		char* buf = (char*)msMemAlloc(olen);
		if (buf == NULL) bigFail("out of memory");
		CHK(mbedtls_mpi_write_string(&a->v, radix, buf, olen, &olen));
		for (char* p = buf; *p; p++) *p = (char)tolower((unsigned char)*p);
		char* d = buf;
		if (*d == '-') d++;
		while (d[0] == '0' && d[1] != '\0') {
			memmove(d, d + 1, strlen(d));
		}
		return buf;
	}
	/* mbedtls_mpi_write_string divides once per digit and caps at radix 16 */
	static const char digits[] = "0123456789abcdefghijklmnopqrstuvwxyz";
	mbedtls_mpi_sint chunk = radix;
	int k = 1;
	while (chunk <= INT64_MAX / radix) { chunk *= radix; k++; }
	int neg = mbedtls_mpi_cmp_int(&a->v, 0) < 0;
	mbedtls_mpi m, zero, q, r;
	mbedtls_mpi_init(&m); mbedtls_mpi_init(&zero); mbedtls_mpi_init(&q); mbedtls_mpi_init(&r);
	CHK(mbedtls_mpi_lset(&zero, 0));
	if (neg) CHK(mbedtls_mpi_sub_mpi(&m, &zero, &a->v));
	else CHK(mbedtls_mpi_copy(&m, &a->v));
	size_t cap = mbedtls_mpi_bitlen(&m) + (size_t)k + 2;
	char* tmp = (char*)msMemAlloc(cap);
	if (tmp == NULL) bigFail("out of memory");
	size_t n = 0;
	while (mbedtls_mpi_cmp_int(&m, 0) > 0) {
		CHK(mbedtls_mpi_div_int(&q, &r, &m, chunk));
		mbedtls_mpi_swap(&m, &q);
		uint8_t rb[8];
		CHK(mbedtls_mpi_write_binary(&r, rb, sizeof rb));
		uint64_t rem = 0;
		for (int i = 0; i < 8; i++) rem = (rem << 8) | rb[i];
		int more = mbedtls_mpi_cmp_int(&m, 0) > 0;
		for (int i = 0; i < k && (more || rem > 0); i++) {
			tmp[n++] = digits[rem % (uint64_t)radix];
			rem /= (uint64_t)radix;
		}
	}
	if (n == 0) tmp[n++] = '0';
	char* out = (char*)msMemAlloc(n + 2);
	if (out == NULL) bigFail("out of memory");
	size_t w = 0;
	if (neg) out[w++] = '-';
	while (n > 0) out[w++] = tmp[--n];
	out[w] = '\0';
	msMemFree(tmp);
	mbedtls_mpi_free(&m); mbedtls_mpi_free(&zero); mbedtls_mpi_free(&q); mbedtls_mpi_free(&r);
	return out;
}

double msBigIntToFloat64(const msBigInt* a) {
	size_t n = mbedtls_mpi_bitlen(&a->v);
	if (n <= 53) return (double)msBigIntToInt64(a);
	int neg = mbedtls_mpi_cmp_int(&a->v, 0) < 0;
	size_t shift = n - 53;
	uint64_t m = 0;
	for (size_t i = n; i-- > shift;) m = (m << 1) | (uint64_t)mbedtls_mpi_get_bit(&a->v, i);
	int half = mbedtls_mpi_get_bit(&a->v, shift - 1);
	int sticky = mbedtls_mpi_lsb(&a->v) < shift - 1;
	if (half && (sticky || (m & 1u) != 0)) m++;
	double r = shift > 1024 ? INFINITY : ldexp((double)m, (int)shift);
	return neg ? -r : r;
}

int64_t msBigIntToInt64(const msBigInt* a) {
	msBigInt* t = msBigIntAsIntN(64, (msBigInt*)a);
	int neg = mbedtls_mpi_cmp_int(&t->v, 0) < 0;
	mbedtls_mpi m, zero;
	mbedtls_mpi_init(&m); mbedtls_mpi_init(&zero);
	CHK(mbedtls_mpi_lset(&zero, 0));
	if (neg) CHK(mbedtls_mpi_sub_mpi(&m, &zero, &t->v));
	else CHK(mbedtls_mpi_copy(&m, &t->v));
	uint8_t buf[8] = {0};
	CHK(mbedtls_mpi_write_binary(&m, buf, 8));
	uint64_t u = 0;
	for (int i = 0; i < 8; i++) u = (u << 8) | buf[i];
	mbedtls_mpi_free(&m); mbedtls_mpi_free(&zero);
	// msBigIntDestroy only frees the mpi limbs — the msAllocTyped cell itself and
	// the ledger's destroy count both hang off the decref path.
	msDecref(t);
	return neg ? -(int64_t)(u - 1) - 1 : (int64_t)u;
}

static _Noreturn void bigRangeFail(const msBigInt* a, int64_t lo, int64_t hi) {
	char* s = msBigIntToCString(a, 10);
	msErrorf("Error: value %s not in range %lld .. %lld\n", s, (long long)lo, (long long)hi);
	msMemFree(s);
	if (msFatalTrap != NULL) msFatalTrap();
	exit(1);
}

int64_t msBigIntToSigned(const msBigInt* a, int32_t bits) {
	size_t n = mbedtls_mpi_bitlen(&a->v);
	int neg = mbedtls_mpi_cmp_int(&a->v, 0) < 0;
	size_t width = (size_t)bits - 1;
	int fits = n <= width || (neg && n == width + 1 && mbedtls_mpi_lsb(&a->v) == width);
	if (!fits) {
		int64_t hi = (int64_t)(((uint64_t)1 << width) - 1);
		bigRangeFail(a, -hi - 1, hi);
	}
	return msBigIntToInt64(a);
}

float msBigIntToFloat32(const msBigInt* a) {
	size_t n = mbedtls_mpi_bitlen(&a->v);
	if (n <= 24) return (float)msBigIntToInt64(a);
	int neg = mbedtls_mpi_cmp_int(&a->v, 0) < 0;
	size_t shift = n - 24;
	uint32_t m = 0;
	for (size_t i = n; i-- > shift;) m = (m << 1) | (uint32_t)mbedtls_mpi_get_bit(&a->v, i);
	int half = mbedtls_mpi_get_bit(&a->v, shift - 1);
	int sticky = mbedtls_mpi_lsb(&a->v) < shift - 1;
	if (half && (sticky || (m & 1u) != 0)) m++;
	float r = shift > 128 ? INFINITY : ldexpf((float)m, (int)shift);
	return neg ? -r : r;
}

msBigInt* msBigIntClone(const msBigInt* a) {
	msBigInt* r = msBigIntNew();
	CHK(mbedtls_mpi_copy(&r->v, &a->v));
	return r;
}

int32_t msBigIntCompareFloat64(const msBigInt* a, double d, int32_t unordered) {
	if (isnan(d)) return unordered;
	if (isinf(d)) return d > 0 ? -1 : 1;
	double whole = floor(d);
	msBigInt* w = msBigIntFromFloat64(whole);
	int32_t c = msBigIntCmp((msBigInt*)a, w);
	msDecref(w);
	if (c != 0) return c;
	return whole == d ? 0 : -1;
}

int32_t msFloat64CompareBigInt(double d, const msBigInt* a, int32_t unordered) {
	if (isnan(d)) return unordered;
	return -msBigIntCompareFloat64(a, d, 0);
}

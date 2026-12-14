#include "runtime/core/system.h"
#include "guardFuzz.h"

static uint64_t gfState = 88172645463325252ull;
static int64_t gfStops = 0;
static int64_t gfFast = 0;

static uint64_t gfNext(void) {
	gfState ^= gfState << 13;
	gfState ^= gfState >> 7;
	gfState ^= gfState << 17;
	return gfState;
}

static int64_t gfPick(int mode, int bits) {
	uint64_t r = gfNext();
	int64_t max = bits == 64 ? INT64_MAX : ((int64_t)1 << (bits - 1)) - 1;
	int64_t min = -max - 1;
	switch (mode) {
	case 0: return bits == 64 ? (int64_t)r : (int64_t)(r % ((uint64_t)max - (uint64_t)min + 1)) + min;
	case 1: return (int64_t)(r % 21) - 10;
	case 2: {
		int64_t edges[] = {max, min, max - 1, min + 1, 0, 1, -1};
		return edges[r % 7];
	}
	case 3: {
		int64_t lim = max / 2048 + 1;
		return (int64_t)(r % (uint64_t)(2 * lim + 1)) - lim;
	}
	default: {
		int64_t v = bits == 64 ? (int64_t)(r >> 1) : (int64_t)(r % ((uint64_t)max + 1));
		v >>= r % (uint64_t)bits;
		return (r & 1) ? v : -v - (int64_t)((r >> 1) & 1);
	}
	}
}

static int64_t gfLength(int64_t t) {
	return (int64_t)(gfNext() % (t % 10 == 0 ? 5000 : 40));
}

#define GF_SUM(A, AT, AW, E, ET, EW) \
typedef MS_ARRAY(ET) gfArr##A##E; \
static int gfRef##A##E(AT acc, const ET* x, int64_t n, int sub, AT* out, int64_t* at) { \
	for (int64_t i = 0; i < n; i++) { \
		if (sub ? __builtin_sub_overflow(acc, (AT)x[i], &acc) : __builtin_add_overflow(acc, (AT)x[i], &acc)) { *at = i; return 1; } \
	} \
	*out = acc; \
	return 0; \
} \
static int gfBlk##A##E(AT acc, gfArr##A##E a, int sub, AT* out, int64_t* at) { \
	for (int64_t i = 0; i < a.len;) { \
		int64_t e = msBlockEndOf(i, a.len, 1024); \
		if (sub ? msSumTrySub##A##E(acc, a, i, e) : msSumTryAdd##A##E(acc, a, i, e)) { \
			gfFast++; \
			i = e; \
			continue; \
		} \
		for (; i < e; i++) { \
			if (sub ? __builtin_sub_overflow(acc, (AT)a.p->data[i], &acc) : __builtin_add_overflow(acc, (AT)a.p->data[i], &acc)) { *at = i; return 1; } \
		} \
	} \
	*out = acc; \
	return 0; \
} \
static int64_t gfFuzz##A##E(int64_t cases, int (*blk)(AT, gfArr##A##E, int, AT*, int64_t*)) { \
	int64_t bad = 0; \
	gfArr##A##E a; \
	a.p = malloc(sizeof(*a.p) + 5000 * sizeof(ET)); \
	for (int64_t t = 0; t < cases; t++) { \
		int64_t n = gfLength(t); \
		int mode = (int)(gfNext() % 5); \
		for (int64_t i = 0; i < n; i++) a.p->data[i] = (ET)gfPick(gfNext() % 3 == 0 ? mode : 1, EW); \
		a.len = n; \
		AT acc = (AT)gfPick(gfNext() % 2 ? 1 : mode, AW); \
		int sub = (int)(gfNext() & 1); \
		AT r1 = 0, r2 = 0; \
		int64_t i1 = -1, i2 = -1; \
		int s1 = gfRef##A##E(acc, a.p->data, n, sub, &r1, &i1); \
		int s2 = blk(acc, a, sub, &r2, &i2); \
		gfStops += s1; \
		if (s1 != s2 || (!s1 && r1 != r2) || (s1 && i1 != i2)) bad++; \
	} \
	free(a.p); \
	return bad; \
}
GF_SUM(I8, int8_t, 8, I8, int8_t, 8)
GF_SUM(I16, int16_t, 16, I8, int8_t, 8)
GF_SUM(I16, int16_t, 16, I16, int16_t, 16)
GF_SUM(I32, int32_t, 32, I8, int8_t, 8)
GF_SUM(I32, int32_t, 32, I16, int16_t, 16)
GF_SUM(I32, int32_t, 32, I32, int32_t, 32)
GF_SUM(I64, int64_t, 64, I8, int8_t, 8)
GF_SUM(I64, int64_t, 64, I16, int16_t, 16)
GF_SUM(I64, int64_t, 64, I32, int32_t, 32)
GF_SUM(I64, int64_t, 64, I64, int64_t, 64)

#define msOnesMagnitude_(U, v) ((U)((v) ^ ((v) >> (sizeof(v) * 8 - 1))))
#define GF_MAG(NAME, MAG, A, AT, AMIN, AMAX, UA, E, ET, UM) \
static int NAME##A##E(AT acc, gfArr##A##E a, int sub, AT* out, int64_t* at) { \
	for (int64_t i = 0; i < a.len;) { \
		int64_t e = msBlockEndOf(i, a.len, 1024); \
		UA s = 0; \
		UM m = 0; \
		for (int64_t j = i; j < e; j++) { \
			ET x = a.p->data[j]; \
			s += (UA)x; \
			m |= MAG(UM, x); \
		} \
		int64_t hi = msBlockMagnitude(m); \
		if (msBlockRangeFits(acc, e - i, -1 - hi, hi, sub, AMIN, AMAX)) { \
			gfFast++; \
			acc = (AT)(sub ? (UA)acc - s : (UA)acc + s); \
			i = e; \
			continue; \
		} \
		for (; i < e; i++) { \
			if (sub ? __builtin_sub_overflow(acc, (AT)a.p->data[i], &acc) : __builtin_add_overflow(acc, (AT)a.p->data[i], &acc)) { *at = i; return 1; } \
		} \
	} \
	*out = acc; \
	return 0; \
}
GF_MAG(gfMag, msAbsOf_, I8, int8_t, INT8_MIN, INT8_MAX, uint32_t, I8, int8_t, uint32_t)
GF_MAG(gfMag, msAbsOf_, I16, int16_t, INT16_MIN, INT16_MAX, uint32_t, I16, int16_t, uint32_t)
GF_MAG(gfMag, msAbsOf_, I32, int32_t, INT32_MIN, INT32_MAX, uint32_t, I16, int16_t, uint32_t)
GF_MAG(gfMag, msAbsOf_, I32, int32_t, INT32_MIN, INT32_MAX, uint32_t, I32, int32_t, uint32_t)
GF_MAG(gfMag, msAbsOf_, I64, int64_t, INT64_MIN, INT64_MAX, uint64_t, I32, int32_t, uint32_t)
GF_MAG(gfMag, msAbsOf_, I64, int64_t, INT64_MIN, INT64_MAX, uint64_t, I64, int64_t, uint64_t)
GF_MAG(gfOnes, msOnesMagnitude_, I8, int8_t, INT8_MIN, INT8_MAX, uint32_t, I8, int8_t, uint32_t)
GF_MAG(gfOnes, msOnesMagnitude_, I16, int16_t, INT16_MIN, INT16_MAX, uint32_t, I16, int16_t, uint32_t)
GF_MAG(gfOnes, msOnesMagnitude_, I32, int32_t, INT32_MIN, INT32_MAX, uint32_t, I16, int16_t, uint32_t)
GF_MAG(gfOnes, msOnesMagnitude_, I32, int32_t, INT32_MIN, INT32_MAX, uint32_t, I32, int32_t, uint32_t)
GF_MAG(gfOnes, msOnesMagnitude_, I64, int64_t, INT64_MIN, INT64_MAX, uint64_t, I32, int32_t, uint32_t)
GF_MAG(gfOnes, msOnesMagnitude_, I64, int64_t, INT64_MIN, INT64_MAX, uint64_t, I64, int64_t, uint64_t)

#define GE_CASE(A, E, blk, acc, ...) do { \
	ET##E##_ v[] = {__VA_ARGS__}; \
	int64_t n = (int64_t)(sizeof(v) / sizeof(v[0])); \
	gfArr##A##E a; \
	a.p = malloc(sizeof(*a.p) + sizeof(v)); \
	memcpy(a.p->data, v, sizeof(v)); \
	a.len = n; \
	for (int sub = 0; sub < 2; sub++) { \
		AT##A##_ r1 = 0, r2 = 0; \
		int64_t i1 = -1, i2 = -1; \
		int s1 = gfRef##A##E(acc, a.p->data, n, sub, &r1, &i1); \
		int s2 = blk(acc, a, sub, &r2, &i2); \
		if (s1 != s2 || (!s1 && r1 != r2) || (s1 && i1 != i2)) bad++; \
	} \
	free(a.p); \
} while (0)
typedef int32_t ETI32_;
typedef int64_t ETI64_;
typedef int32_t ATI32_;
typedef int64_t ATI64_;

int64_t msTestBlockReduceEdgeMismatches(void) {
	int64_t bad = 0;
	GE_CASE(I64, I64, gfBlkI64I64, 0, INT64_MIN);
	GE_CASE(I64, I64, gfBlkI64I64, -1, INT64_MIN, 0);
	GE_CASE(I64, I64, gfBlkI64I64, 0, INT64_MIN + 1, INT64_MAX);
	GE_CASE(I64, I64, gfMagI64I64, 0, INT64_MIN);
	GE_CASE(I64, I64, gfMagI64I64, -1, INT64_MIN, 0);
	GE_CASE(I64, I32, gfBlkI64I32, 0, INT32_MIN, INT32_MIN, INT32_MAX);
	GE_CASE(I64, I32, gfMagI64I32, INT64_MAX - 1, INT32_MIN, 1);
	GE_CASE(I32, I32, gfBlkI32I32, 0, INT32_MIN);
	GE_CASE(I32, I32, gfBlkI32I32, -1, INT32_MIN, 0);
	GE_CASE(I32, I32, gfMagI32I32, 0, INT32_MIN);
	GE_CASE(I32, I32, gfMagI32I32, 1, INT32_MIN, -1);
	GE_CASE(I32, I32, gfMagI32I32, 0, -1073741824, -1073741824);
	GE_CASE(I64, I64, gfOnesI64I64, 0, INT64_MIN);
	GE_CASE(I64, I64, gfOnesI64I64, -1, INT64_MIN, 0);
	GE_CASE(I64, I32, gfOnesI64I32, INT64_MAX - 1, INT32_MIN, 1);
	GE_CASE(I32, I32, gfOnesI32I32, 0, INT32_MIN);
	GE_CASE(I32, I32, gfOnesI32I32, 1, INT32_MIN, -1);
	GE_CASE(I32, I32, gfOnesI32I32, 0, -1073741824, -1073741824);
	return bad;
}

#define GF_DOT(T, ET, W) \
typedef MS_ARRAY(ET) gfDot##T; \
static int gfDotRef##T(ET acc, const ET* x, const ET* y, int64_t n, int sub, ET* out, int64_t* at) { \
	ET p; \
	for (int64_t i = 0; i < n; i++) { \
		if (__builtin_mul_overflow(x[i], y[i], &p) || (sub ? __builtin_sub_overflow(acc, p, &acc) : __builtin_add_overflow(acc, p, &acc))) { *at = i; return 1; } \
	} \
	*out = acc; \
	return 0; \
} \
static int gfDotBlk##T(ET acc, gfDot##T a, gfDot##T b, int sub, ET* out, int64_t* at) { \
	ET p; \
	for (int64_t i = 0; i < a.len;) { \
		int64_t e = msBlockEndOf(i, a.len, 1024); \
		if (msDotFits##T(acc, a, b, i, e)) { \
			gfFast++; \
			acc = sub ? msDotSub##T(acc, a, b, i, e) : msDotAdd##T(acc, a, b, i, e); \
			i = e; \
			continue; \
		} \
		for (; i < e; i++) { \
			if (__builtin_mul_overflow(a.p->data[i], b.p->data[i], &p) || (sub ? __builtin_sub_overflow(acc, p, &acc) : __builtin_add_overflow(acc, p, &acc))) { *at = i; return 1; } \
		} \
	} \
	*out = acc; \
	return 0; \
} \
static int64_t gfDotFuzz##T(int64_t cases) { \
	int64_t bad = 0; \
	gfDot##T a, b; \
	a.p = malloc(sizeof(*a.p) + 5000 * sizeof(ET)); \
	b.p = malloc(sizeof(*b.p) + 5000 * sizeof(ET)); \
	for (int64_t t = 0; t < cases; t++) { \
		int64_t n = gfLength(t); \
		int mode = (int)(gfNext() % 5); \
		for (int64_t i = 0; i < n; i++) { \
			a.p->data[i] = (ET)gfPick(gfNext() % 3 == 0 ? mode : 1, W); \
			b.p->data[i] = (ET)gfPick(gfNext() % 3 == 0 ? mode : 1, W); \
		} \
		a.len = n; \
		b.len = n; \
		ET acc = (ET)gfPick(gfNext() % 2 ? 1 : mode, W); \
		int sub = (int)(gfNext() & 1); \
		ET r1 = 0, r2 = 0; \
		int64_t i1 = -1, i2 = -1; \
		int s1 = gfDotRef##T(acc, a.p->data, b.p->data, n, sub, &r1, &i1); \
		int s2 = gfDotBlk##T(acc, a, b, sub, &r2, &i2); \
		gfStops += s1; \
		if (s1 != s2 || (!s1 && r1 != r2) || (s1 && i1 != i2)) bad++; \
	} \
	free(a.p); \
	free(b.p); \
	return bad; \
}
GF_DOT(I8, int8_t, 8)
GF_DOT(I16, int16_t, 16)
GF_DOT(I32, int32_t, 32)
GF_DOT(I64, int64_t, 64)

static uint64_t gaState = 2463534242ull;

static int64_t gaPick(int bits) {
	gaState ^= gaState << 13;
	gaState ^= gaState >> 7;
	gaState ^= gaState << 17;
	int64_t max = bits == 64 ? INT64_MAX : ((int64_t)1 << (bits - 1)) - 1;
	int64_t edges[] = {max, -max - 1, max - 1, -max, 0, 1, -1, 2, -2, max / 2, -max / 2 - 1, max / 2 + 1};
	switch (gaState % 4) {
	case 0: return edges[(gaState >> 8) % 12];
	case 1: return (int64_t)((gaState >> 8) % 41) - 20;
	default: return bits == 64 ? (int64_t)gaState : (int64_t)((gaState >> 8) % ((uint64_t)max * 2 + 2)) - max - 1;
	}
}

#define GA_CASE(T, a, b, stickyOp, builtin) do { \
	T want; int wantBad = builtin((T)(a), (T)(b), &want); \
	int bad = 0; T got = stickyOp(a, b, bad); \
	if (bad != wantBad || (!wantBad && got != want)) mismatches++; \
} while (0)
#define GA_WIDTH(W, T, BITS) \
static int64_t gaFuzz##W(int64_t cases) { \
	int64_t mismatches = 0; \
	for (int64_t t = 0; t < cases * 8; t++) { \
		T a = (T)gaPick(BITS), b = (T)gaPick(BITS); \
		GA_CASE(T, a, b, msStickyAdd##W, __builtin_add_overflow); \
		GA_CASE(T, a, b, msStickySub##W, __builtin_sub_overflow); \
		GA_CASE(T, a, b, msStickyMul##W, __builtin_mul_overflow); \
		GA_CASE(T, a, 2, msStickyMul##W, __builtin_mul_overflow); \
		GA_CASE(T, -3, a, msStickyMul##W, __builtin_mul_overflow); \
		GA_CASE(T, a, 1, msStickyAdd##W, __builtin_add_overflow); \
		GA_CASE(T, a, -1, msStickySub##W, __builtin_sub_overflow); \
		GA_CASE(T, 0, a, msStickySub##W, __builtin_sub_overflow); \
	} \
	return mismatches; \
}
GA_WIDTH(I8, int8_t, 8)
GA_WIDTH(I16, int16_t, 16)
GA_WIDTH(I32, int32_t, 32)
GA_WIDTH(I64, int64_t, 64)

int64_t msTestBlockReduceMismatches(int64_t cases) {
	return gaFuzzI8(cases) + gaFuzzI16(cases) + gaFuzzI32(cases) + gaFuzzI64(cases) + gfFuzzI8I8(cases, gfBlkI8I8) + gfFuzzI16I8(cases, gfBlkI16I8) + gfFuzzI16I16(cases, gfBlkI16I16)
		+ gfFuzzI32I8(cases, gfBlkI32I8) + gfFuzzI32I16(cases, gfBlkI32I16) + gfFuzzI32I32(cases, gfBlkI32I32)
		+ gfFuzzI64I8(cases, gfBlkI64I8) + gfFuzzI64I16(cases, gfBlkI64I16) + gfFuzzI64I32(cases, gfBlkI64I32)
		+ gfFuzzI64I64(cases, gfBlkI64I64)
		+ gfFuzzI8I8(cases, gfMagI8I8) + gfFuzzI16I16(cases, gfMagI16I16) + gfFuzzI32I16(cases, gfMagI32I16)
		+ gfFuzzI32I32(cases, gfMagI32I32) + gfFuzzI64I32(cases, gfMagI64I32) + gfFuzzI64I64(cases, gfMagI64I64)
		+ gfFuzzI8I8(cases, gfOnesI8I8) + gfFuzzI16I16(cases, gfOnesI16I16) + gfFuzzI32I16(cases, gfOnesI32I16)
		+ gfFuzzI32I32(cases, gfOnesI32I32) + gfFuzzI64I32(cases, gfOnesI64I32) + gfFuzzI64I64(cases, gfOnesI64I64)
		+ gfDotFuzzI8(cases) + gfDotFuzzI16(cases) + gfDotFuzzI32(cases) + gfDotFuzzI64(cases);
}

int64_t msTestBlockReduceStops(void) { return gfStops; }
int64_t msTestBlockReduceFastBlocks(void) { return gfFast; }

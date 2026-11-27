#include "src/test/c/bigintOracle.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef MBEDTLS_DECLARE_PRIVATE_IDENTIFIERS
#define MBEDTLS_DECLARE_PRIVATE_IDENTIFIERS
#endif
#include "mbedtls/private/bignum.h"

_Static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "limb bytes are read as little-endian");

static void check(int rc, const char* call) {
	if (rc == 0) return;
	fprintf(stderr, "bigintOracle: %s failed with -0x%04x\n", call, (unsigned)-rc);
	abort();
}

static void load(mbedtls_mpi* x, int32_t negative, const uint64_t* limbs, int64_t count) {
	if (count > 0) check(mbedtls_mpi_read_binary_le(x, (const unsigned char*)limbs, (size_t)count * 8), "mbedtls_mpi_read_binary_le");
	if (negative && mbedtls_mpi_cmp_int(x, 0) != 0) x->MBEDTLS_PRIVATE(s) = -1;
}

static int32_t store(const mbedtls_mpi* x, uint64_t* out, int64_t capacity) {
	size_t bytes = mbedtls_mpi_size(x);
	if (bytes > (size_t)capacity * 8) {
		fprintf(stderr, "bigintOracle: result needs %zu bytes, capacity is %lld limbs\n", bytes, (long long)capacity);
		abort();
	}
	if (capacity > 0) memset(out, 0, (size_t)capacity * 8);
	if (bytes > 0) check(mbedtls_mpi_write_binary_le(x, (unsigned char*)out, bytes), "mbedtls_mpi_write_binary_le");
	return mbedtls_mpi_cmp_int(x, 0) < 0;
}

typedef int (*Binary)(mbedtls_mpi*, const mbedtls_mpi*, const mbedtls_mpi*);

static int32_t binary(Binary op, const char* name, int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity) {
	mbedtls_mpi x, y, r;
	mbedtls_mpi_init(&x);
	mbedtls_mpi_init(&y);
	mbedtls_mpi_init(&r);
	load(&x, aNeg, a, aCount);
	load(&y, bNeg, b, bCount);
	check(op(&r, &x, &y), name);
	int32_t negative = store(&r, out, capacity);
	mbedtls_mpi_free(&x);
	mbedtls_mpi_free(&y);
	mbedtls_mpi_free(&r);
	return negative;
}

int32_t msBigintOracleAdd(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity) {
	return binary(mbedtls_mpi_add_mpi, "mbedtls_mpi_add_mpi", aNeg, a, aCount, bNeg, b, bCount, out, capacity);
}

int32_t msBigintOracleSub(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity) {
	return binary(mbedtls_mpi_sub_mpi, "mbedtls_mpi_sub_mpi", aNeg, a, aCount, bNeg, b, bCount, out, capacity);
}

int32_t msBigintOracleMul(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity) {
	return binary(mbedtls_mpi_mul_mpi, "mbedtls_mpi_mul_mpi", aNeg, a, aCount, bNeg, b, bCount, out, capacity);
}

static int quotient(mbedtls_mpi* r, const mbedtls_mpi* a, const mbedtls_mpi* b) {
	return mbedtls_mpi_div_mpi(r, NULL, a, b);
}

static int remainder_(mbedtls_mpi* r, const mbedtls_mpi* a, const mbedtls_mpi* b) {
	return mbedtls_mpi_div_mpi(NULL, r, a, b);
}

int32_t msBigintOracleQuo(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity) {
	return binary(quotient, "mbedtls_mpi_div_mpi (quotient)", aNeg, a, aCount, bNeg, b, bCount, out, capacity);
}

int32_t msBigintOracleRem(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity) {
	return binary(remainder_, "mbedtls_mpi_div_mpi (remainder)", aNeg, a, aCount, bNeg, b, bCount, out, capacity);
}

int32_t msBigintOracleCompareAbs(const uint64_t* a, int64_t aCount, const uint64_t* b, int64_t bCount) {
	mbedtls_mpi x, y;
	mbedtls_mpi_init(&x);
	mbedtls_mpi_init(&y);
	load(&x, 0, a, aCount);
	load(&y, 0, b, bCount);
	int32_t order = mbedtls_mpi_cmp_abs(&x, &y);
	mbedtls_mpi_free(&x);
	mbedtls_mpi_free(&y);
	return order;
}

int32_t msBigintOracleShiftRightFloor(int32_t aNeg, const uint64_t* a, int64_t aCount, int64_t bits, uint64_t* out, int64_t capacity) {
	mbedtls_mpi x, q, back;
	mbedtls_mpi_init(&x);
	mbedtls_mpi_init(&q);
	mbedtls_mpi_init(&back);
	load(&x, 0, a, aCount);
	check(mbedtls_mpi_copy(&q, &x), "mbedtls_mpi_copy");
	check(mbedtls_mpi_shift_r(&q, (size_t)bits), "mbedtls_mpi_shift_r");
	check(mbedtls_mpi_copy(&back, &q), "mbedtls_mpi_copy");
	check(mbedtls_mpi_shift_l(&back, (size_t)bits), "mbedtls_mpi_shift_l");
	if (aNeg && mbedtls_mpi_cmp_mpi(&back, &x) != 0) check(mbedtls_mpi_add_int(&q, &q, 1), "mbedtls_mpi_add_int");
	if (aNeg && mbedtls_mpi_cmp_int(&q, 0) != 0) q.MBEDTLS_PRIVATE(s) = -1;
	int32_t negative = store(&q, out, capacity);
	mbedtls_mpi_free(&x);
	mbedtls_mpi_free(&q);
	mbedtls_mpi_free(&back);
	return negative;
}

int32_t msBigintOracleShiftLeft(int32_t aNeg, const uint64_t* a, int64_t aCount, int64_t bits, uint64_t* out, int64_t capacity) {
	mbedtls_mpi x;
	mbedtls_mpi_init(&x);
	load(&x, aNeg, a, aCount);
	check(mbedtls_mpi_shift_l(&x, (size_t)bits), "mbedtls_mpi_shift_l");
	int32_t negative = store(&x, out, capacity);
	mbedtls_mpi_free(&x);
	return negative;
}

int32_t msBigintOracleModPow2(int32_t aNeg, const uint64_t* a, int64_t aCount, int64_t bits, uint64_t* out, int64_t capacity) {
	mbedtls_mpi x, modulus, r;
	mbedtls_mpi_init(&x);
	mbedtls_mpi_init(&modulus);
	mbedtls_mpi_init(&r);
	load(&x, aNeg, a, aCount);
	check(mbedtls_mpi_lset(&modulus, 1), "mbedtls_mpi_lset");
	check(mbedtls_mpi_shift_l(&modulus, (size_t)bits), "mbedtls_mpi_shift_l");
	check(mbedtls_mpi_mod_mpi(&r, &x, &modulus), "mbedtls_mpi_mod_mpi");
	int32_t negative = store(&r, out, capacity);
	mbedtls_mpi_free(&x);
	mbedtls_mpi_free(&modulus);
	mbedtls_mpi_free(&r);
	return negative;
}

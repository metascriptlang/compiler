/*
 * The hardware kernels the portable std/crypto modules dispatch to on C (std/crypto/pure/hw.cms). Each entry
 * checks msPureCpuFeatures first and returns 0, having touched nothing, when the CPU lacks the extension or
 * MS_CRYPTO_PORTABLE forces the portable code; the caller then runs its own .ms code for everything. Offsets
 * and lengths come from the caller's checked spans.
 */

#ifndef MS_CRYPTO_PURE_HW_H
#define MS_CRYPTO_PURE_HW_H

#include <stdint.h>
#include <string.h>
#include "runtime/crypto/cpuFeatures.h"
#include "runtime/crypto/ciphers/chacha20Simd.h"

static inline void msPureHwWipe(void *p, size_t n) {
	if (n == 0) return;
	memset(p, 0, n);
	__asm__ __volatile__("" : : "r"(p) : "memory");
}

/* IETF ChaCha20 (key words, nonce words, 32-bit counter) over the leading whole blocks the vector kernel batches:
 * returns the bytes done, a multiple of 64; the caller finishes the rest from counter + done / 64. The kernel's
 * 64-bit djb counter is the IETF counter with the first nonce word above it, which the caller keeps from wrapping. */
static inline int64_t msPureChachaXor(const uint32_t *key, int64_t keyLen, const uint32_t *nonce, int64_t nonceLen,
		uint32_t counter, const uint8_t *src, int64_t srcLen, int64_t srcOff, uint8_t *dst, int64_t dstLen,
		int64_t dstOff, int64_t length) {
	(void)keyLen; (void)nonceLen; (void)srcLen; (void)dstLen;
#ifdef MS_CHACHA20_SIMD
	if (msCryptoPortableForced()) return 0;
	uint8_t keyBytes[32], nonceBytes[8];
	for (int i = 0; i < 8; i++) {
		for (int b = 0; b < 4; b++) keyBytes[4 * i + b] = (uint8_t)(key[i] >> (8 * b));
	}
	for (int i = 0; i < 2; i++) {
		for (int b = 0; b < 4; b++) nonceBytes[4 * i + b] = (uint8_t)(nonce[1 + i] >> (8 * b));
	}
	uint64_t ctr = (uint64_t)counter | ((uint64_t)nonce[0] << 32);
	const size_t done = msChacha20SimdXor(dst + dstOff, src + srcOff, (size_t)length, keyBytes, nonceBytes, &ctr);
	msPureHwWipe(keyBytes, sizeof(keyBytes));
	return (int64_t)done;
#else
	(void)key; (void)nonce; (void)counter; (void)src; (void)srcOff; (void)dst; (void)dstOff; (void)length;
	return 0;
#endif
}

#endif /* MS_CRYPTO_PURE_HW_H */

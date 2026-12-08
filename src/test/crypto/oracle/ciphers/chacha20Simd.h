/*
 * Four-block ChaCha20 keystream XOR on targets with 128-bit vector registers.
 */

#ifndef MS_CRYPTO_CHACHA20SIMD_H
#define MS_CRYPTO_CHACHA20SIMD_H

#include <stddef.h>
#include <stdint.h>

#if (defined(__aarch64__) && defined(__ARM_NEON)) || (defined(__x86_64__) && defined(__SSE2__))
#define MS_CHACHA20_SIMD 1

/* XORs in with the djb-layout keystream (64-bit counter at *ctr, 8-byte nonce) into out, for the
 * leading 64-byte blocks it batches, in chunks of 256 or 576 bytes. Advances *ctr by the blocks used and returns the bytes done;
 * the caller finishes the rest. in may equal out. */
size_t msChacha20SimdXor(uint8_t *out, const uint8_t *in, size_t n, const uint8_t key[32],
                         const uint8_t nonce[8], uint64_t *ctr);

/* On x86-64, 1 makes msChacha20SimdXor use only its 4-block path; 0 restores the CPU's choice. */
void msOracleChachaForceSse2(int on);
#else
static inline void msOracleChachaForceSse2(int on) { (void)on; }
#endif

/* The IETF form the .ms kernel (std/crypto/pure/kernels/chacha20Simd.ms) is checked against: key and nonce as
 * words, a 32-bit counter with the first nonce word above it; the bytes done, 0 on a target without the kernel. */
static inline int64_t msOracleChachaXor(const uint32_t *key, int64_t keyLen, const uint32_t *nonce, int64_t nonceLen,
		uint32_t counter, const uint8_t *src, int64_t srcLen, int64_t srcOff, uint8_t *dst, int64_t dstLen,
		int64_t dstOff, int64_t length) {
	(void)keyLen; (void)nonceLen; (void)srcLen; (void)dstLen;
#ifdef MS_CHACHA20_SIMD
	uint8_t keyBytes[32], nonceBytes[8];
	for (int i = 0; i < 8; i++) {
		for (int b = 0; b < 4; b++) keyBytes[4 * i + b] = (uint8_t)(key[i] >> (8 * b));
	}
	for (int i = 0; i < 2; i++) {
		for (int b = 0; b < 4; b++) nonceBytes[4 * i + b] = (uint8_t)(nonce[1 + i] >> (8 * b));
	}
	uint64_t ctr = (uint64_t)counter | ((uint64_t)nonce[0] << 32);
	return (int64_t)msChacha20SimdXor(dst + dstOff, src + srcOff, (size_t)length, keyBytes, nonceBytes, &ctr);
#else
	(void)key; (void)nonce; (void)counter; (void)src; (void)srcOff; (void)dst; (void)dstOff; (void)length;
	return 0;
#endif
}

#endif /* MS_CRYPTO_CHACHA20SIMD_H */

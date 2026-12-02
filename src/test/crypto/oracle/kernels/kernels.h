#ifndef MS_CRYPTO_ORACLE_KERNELS_H
#define MS_CRYPTO_ORACLE_KERNELS_H

#include "runtime/crypto/pureHw.h"
#include "runtime/crypto/ctValidation.h"
#include "src/test/crypto/oracle/kernels/sha256HwKernel.h"
#include "src/test/crypto/oracle/kernels/sha512HwKernel.h"
#include "src/test/crypto/oracle/kernels/poly1305x64.h"
#include "src/test/crypto/oracle/kernels/aesHw.h"

static inline int64_t msOracleSha256Blocks(uint32_t *state, int64_t stateLen, const uint8_t *data, int64_t dataLen,
		int64_t off, int64_t blocks) {
	(void)stateLen; (void)dataLen;
#ifdef MS_SHA256_HW_KERNEL
	if (!(msPureCpuFeatures() & MS_CPU_SHA256)) return 0;
	return (int64_t)(msSha256HwKernel(state, data + off, (size_t)blocks * 64) / 64);
#else
	(void)state; (void)data; (void)off; (void)blocks;
	return 0;
#endif
}

static inline int64_t msOracleSha512Blocks(uint32_t *pairs, int64_t pairsLen, const uint8_t *data, int64_t dataLen,
		int64_t off, int64_t blocks) {
	(void)pairsLen; (void)dataLen;
#ifdef MS_SHA512_HW_KERNEL
	if (!(msPureCpuFeatures() & MS_CPU_SHA512)) return 0;
	uint64_t st[8];
	for (int i = 0; i < 8; i++) st[i] = ((uint64_t)pairs[2 * i] << 32) | pairs[2 * i + 1];
	const size_t done = msSha512HwKernel(st, data + off, (size_t)blocks * 128);
	for (int i = 0; i < 8; i++) {
		pairs[2 * i] = (uint32_t)(st[i] >> 32);
		pairs[2 * i + 1] = (uint32_t)st[i];
	}
	msPureHwWipe(st, sizeof(st));
	return (int64_t)(done / 128);
#else
	(void)pairs; (void)data; (void)off; (void)blocks;
	return 0;
#endif
}

static inline int32_t msOraclePoly1305Aead(uint8_t *tag, int64_t tagLen, const uint8_t *authKey, int64_t authKeyLen,
		const uint8_t *aad, int64_t aadLen, const uint8_t *text, int64_t textLen, int64_t off, int64_t length) {
	(void)tagLen; (void)authKeyLen; (void)textLen;
#ifdef MS_POLY1305_X64
	if (msCryptoPortableForced()) return 0;
	msPoly1305Aead(tag, authKey, aad, (size_t)aadLen, text + off, (size_t)length);
	return 1;
#else
	(void)tag; (void)authKey; (void)aad; (void)aadLen; (void)text; (void)off; (void)length;
	return 0;
#endif
}

/* The portable AES key schedule ends with the FIPS 197 round keys, two 64-bit words per 16-byte round key, then
 * the round count (std/crypto/pure/aes.ms putHwKeys). */
static inline const uint8_t *msOracleAesRoundKeys(const uint64_t *keys, int64_t keysLen, int *nr) {
	*nr = (int)keys[keysLen - 1];
	return (const uint8_t *)(keys + keysLen - 1 - 2 * (*nr + 1));
}

static inline int32_t msOracleAesAvailable(void) {
	return (msPureCpuFeatures() & MS_CPU_AES) != 0 && msAesHwAvailable();
}

static inline void msOracleAesGcmSeal(const uint64_t *keys, int64_t keysLen, const uint8_t *nonce, int64_t nonceLen,
		const uint8_t *aad, int64_t aadLen, const uint8_t *src, int64_t srcLen, int64_t srcAt, int64_t length,
		uint8_t *dst, int64_t dstLen, int64_t dstAt, uint8_t *tag, int64_t tagLen, int64_t tagAt) {
	(void)nonceLen; (void)srcLen; (void)dstLen; (void)tagLen;
	int nr;
	const uint8_t *rk = msOracleAesRoundKeys(keys, keysLen, &nr);
	msAesGcmHwRun(rk, nr, nonce, aad, (size_t)aadLen, src + srcAt, (size_t)length, dst + dstAt, tag + tagAt, 0);
}

static inline int32_t msOracleAesGcmOpen(const uint64_t *keys, int64_t keysLen, const uint8_t *nonce, int64_t nonceLen,
		const uint8_t *aad, int64_t aadLen, const uint8_t *src, int64_t srcLen, int64_t srcAt, int64_t length,
		const uint8_t *tag, int64_t tagLen, int64_t tagAt, uint8_t *dst, int64_t dstLen, int64_t dstAt) {
	(void)nonceLen; (void)srcLen; (void)dstLen; (void)tagLen;
	int nr;
	const uint8_t *rk = msOracleAesRoundKeys(keys, keysLen, &nr);
	return msAesGcmHwOpen(rk, nr, nonce, aad, (size_t)aadLen, src + srcAt, (size_t)length, tag + tagAt, dst + dstAt);
}

/* GCM open in one pass into a buffer the caller owns alone: the plain text lands in dst before the tag is checked,
 * and a mismatch zeroes dst[dstAt, +length) and returns 0. */
static inline int32_t msOracleAesGcmOpenFresh(const uint64_t *keys, int64_t keysLen, const uint8_t *nonce, int64_t nonceLen,
		const uint8_t *aad, int64_t aadLen, const uint8_t *src, int64_t srcLen, int64_t srcAt, int64_t length,
		const uint8_t *tag, int64_t tagLen, int64_t tagAt, uint8_t *dst, int64_t dstLen, int64_t dstAt) {
	(void)nonceLen; (void)srcLen; (void)dstLen; (void)tagLen;
	int nr;
	const uint8_t *rk = msOracleAesRoundKeys(keys, keysLen, &nr);
	uint8_t computed[16];
	msAesGcmHwRun(rk, nr, nonce, aad, (size_t)aadLen, src + srcAt, (size_t)length, dst + dstAt, computed, 1);
	uint8_t diff = 0;
	for (int i = 0; i < 16; i++) diff |= computed[i] ^ tag[tagAt + i];
	msPureHwWipe(computed, sizeof(computed));
	msDeclassify(&diff, sizeof(diff));
	if (diff != 0) {
		msPureHwWipe(dst + dstAt, (size_t)length);
		return 0;
	}
	return 1;
}

/* CBC encryption of src's whole blocks into dst, then of dst's last block in place: the caller has put the rest of
 * src and the padding there, so dst is one block longer than src's whole blocks. */
static inline void msOracleAesCbcEncrypt(const uint64_t *keys, int64_t keysLen, const uint8_t *iv, int64_t ivLen,
		const uint8_t *src, int64_t srcLen, uint8_t *dst, int64_t dstLen) {
	(void)ivLen; (void)srcLen;
	int nr;
	const uint8_t *rk = msOracleAesRoundKeys(keys, keysLen, &nr);
	size_t whole = (size_t)dstLen - 16;
	msAesCbcHwEncrypt(rk, nr, iv, src, whole, dst);
	msAesCbcHwEncrypt(rk, nr, whole ? dst + whole - 16 : iv, dst + whole, 16, dst + whole);
}

static inline void msOracleAesCbcDecrypt(const uint64_t *keys, int64_t keysLen, const uint8_t *iv, int64_t ivLen,
		const uint8_t *src, int64_t srcLen, uint8_t *dst, int64_t dstLen) {
	(void)ivLen; (void)dstLen;
	int nr;
	const uint8_t *rk = msOracleAesRoundKeys(keys, keysLen, &nr);
	msAesCbcHwDecrypt(rk, nr, iv, src, (size_t)srcLen, dst);
}

#endif

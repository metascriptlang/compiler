#ifndef MS_CRYPTO_ORACLE_KERNELS_H
#define MS_CRYPTO_ORACLE_KERNELS_H

#include "runtime/crypto/pureHw.h"
#include "src/test/crypto/oracle/kernels/sha256HwKernel.h"
#include "src/test/crypto/oracle/kernels/sha512HwKernel.h"
#include "src/test/crypto/oracle/kernels/poly1305x64.h"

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

#endif

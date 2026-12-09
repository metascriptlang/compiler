/*
 * What std/crypto/pure/hw.cms includes: cpuFeatures.h, and the wipe the C oracle kernels use.
 */

#ifndef MS_CRYPTO_PURE_HW_H
#define MS_CRYPTO_PURE_HW_H

#include <stdint.h>
#include <string.h>
#include "runtime/crypto/cpuFeatures.h"

static inline void msPureHwWipe(void *p, size_t n) {
	if (n == 0) return;
	memset(p, 0, n);
	__asm__ __volatile__("" : : "r"(p) : "memory");
}

#endif /* MS_CRYPTO_PURE_HW_H */

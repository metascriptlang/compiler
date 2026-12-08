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

static inline void msPureHwWipe(void *p, size_t n) {
	if (n == 0) return;
	memset(p, 0, n);
	__asm__ __volatile__("" : : "r"(p) : "memory");
}

#endif /* MS_CRYPTO_PURE_HW_H */

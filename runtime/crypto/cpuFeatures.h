/*
 * The crypto extensions this CPU has, read once per translation unit with the mechanisms the vendor files use:
 * cpuid on x86-64, getauxval(AT_HWCAP) on Linux aarch64, sysctl on Apple (SHA-256, AES and PMULL are part of every
 * Apple arm64 core; SHA-512 is hw.optional.armv8_2_sha512) and IsProcessorFeaturePresent on Windows on Arm.
 * A target without a mechanism reports no extension, so its callers keep their portable code.
 *
 * MS_CRYPTO_CPUCAP=~0x<hex> clears the named MS_CPU_* bits from what was detected, once at start-up, so a test or a
 * user can run a lower tier on a CPU that has a higher one (OpenSSL's OPENSSL_ia32cap, "~" form only: the mask never
 * enables a bit the CPU lacks). MS_CRYPTO_PORTABLE clears every bit. The bits are independent: ~AVX2 leaves VAES_AVX2.
 */

#ifndef MS_CRYPTO_CPU_FEATURES_H
#define MS_CRYPTO_CPU_FEATURES_H

#include <stdio.h>
#include <stdlib.h>

#define MS_CPU_SHA256 1
#define MS_CPU_SHA512 2
/* AES rounds plus the carry-less multiply GHASH uses: AES-NI + PCLMULQDQ (+ SSSE3, SSE4.1), or Arm AES + PMULL. */
#define MS_CPU_AES 4
/* AES-GCM on VAES + VPCLMULQDQ: over 512-bit registers (AVX512BW/VL, BMI2, the OS saving the opmask and zmm state,
 * and a core that keeps its clock under zmm), or over 256-bit ones (AVX2). */
#define MS_CPU_VAES_AVX512 8
#define MS_CPU_VAES_AVX2 16
/* AVX-512F on zmm the OS saves, on a core that keeps its clock under zmm. */
#define MS_CPU_AVX512 32
/* AVX-512 IFMA (52-bit multiply-add) on the same zmm conditions as MS_CPU_AVX512. */
#define MS_CPU_AVX512_IFMA 64
/* AVX2 on ymm the OS saves. */
#define MS_CPU_AVX2 128

#if defined(__x86_64__)
#define MS_CPU_AES_TARGET __attribute__((target("aes,pclmul,ssse3,sse4.1")))
#define MS_CPU_VAES_AVX2_TARGET __attribute__((target("aes,pclmul,ssse3,sse4.1,avx,avx2,vaes,vpclmulqdq")))
#define MS_CPU_VAES_AVX512_TARGET __attribute__((target("aes,pclmul,ssse3,sse4.1,avx,avx2,vaes,vpclmulqdq,avx512f,avx512bw,avx512vl,bmi2")))
#define MS_CPU_AVX512_TARGET __attribute__((target("avx,avx2,avx512f")))
#define MS_CPU_AVX512_IFMA_TARGET __attribute__((target("avx,avx2,avx512f,avx512ifma")))
#elif defined(__aarch64__)
#define MS_CPU_AES_TARGET __attribute__((target("+aes")))
#else
#define MS_CPU_AES_TARGET
#endif
#ifndef MS_CPU_VAES_AVX2_TARGET
#define MS_CPU_VAES_AVX2_TARGET
#define MS_CPU_VAES_AVX512_TARGET
#define MS_CPU_AVX512_TARGET
#define MS_CPU_AVX512_IFMA_TARGET
#endif

#if defined(__x86_64__) && (defined(__clang__) || defined(__GNUC__))
#include <cpuid.h>
/* Every XCR0 bit AVX-512 needs (SSE, AVX, opmask, ZMM_Hi256, Hi16_ZMM). macOS is refused: its kernel once corrupted
 * the opmask registers and sets these bits only after the first AVX-512 fault. */
static inline int msCpuOsSavesZmm(unsigned long long xcr0) {
#if defined(__APPLE__)
	(void)xcr0;
	return 0;
#else
	return (xcr0 & 0xe6) == 0xe6;
#endif
}
/* Intel cores through Ice Lake and Tiger Lake lower their clock for the whole core under zmm, slowing unrelated code. */
static inline int msCpuAvoidsZmm(int family, int model) {
	unsigned vendor, ebx, ecx, edx;
	if (!__get_cpuid(0, &vendor, &ebx, &ecx, &edx) || ebx != 0x756e6547 || edx != 0x49656e69 || ecx != 0x6c65746e) return 0;
	return family == 6 && (model == 85 || model == 106 || model == 108 || model == 125 || model == 126 || model == 140 || model == 141);
}
static inline int msCpuDetect(void) {
	unsigned eax, ebx, ecx, edx;
	int found = 0;
	if (!__get_cpuid(1, &eax, &ebx, &ecx, &edx)) return 0;
	const int ssse3 = (ecx >> 9) & 1, sse41 = (ecx >> 19) & 1, aes = (ecx >> 25) & 1, clmul = (ecx >> 1) & 1;
	if (ssse3 && sse41 && aes && clmul) found |= MS_CPU_AES;
	const int osxsave = (ecx >> 27) & 1, avx = (ecx >> 28) & 1;
	unsigned long long xcr0 = 0;
	if (osxsave) {
		unsigned lo, hi;
		__asm__ volatile("xgetbv" : "=a"(lo), "=d"(hi) : "c"(0));
		xcr0 = ((unsigned long long)hi << 32) | lo;
	}
	const int family = (eax >> 8) & 0xf, model = ((eax >> 4) & 0xf) | (((eax >> 16) & 0xf) << 4);
	if (!__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx)) return found;
	if (ssse3 && sse41 && ((ebx >> 29) & 1)) found |= MS_CPU_SHA256;
	const int avx2 = (ebx >> 5) & 1, bmi2 = (ebx >> 8) & 1, avx512f = (ebx >> 16) & 1, avx512bw = (ebx >> 30) & 1,
		avx512vl = (ebx >> 31) & 1, vaes = (ecx >> 9) & 1, vpclmulqdq = (ecx >> 10) & 1;
	if (avx && avx2 && (xcr0 & 6) == 6) found |= MS_CPU_AVX2;
	const int zmm = avx && avx2 && avx512f && msCpuOsSavesZmm(xcr0) && !msCpuAvoidsZmm(family, model);
	if (zmm) found |= MS_CPU_AVX512;
	if (zmm && ((ebx >> 21) & 1)) found |= MS_CPU_AVX512_IFMA;
	if (!(found & MS_CPU_AES) || !avx || !avx2 || !vaes || !vpclmulqdq || (xcr0 & 6) != 6) return found;
	found |= MS_CPU_VAES_AVX2;
	if (zmm && avx512bw && avx512vl && bmi2) found |= MS_CPU_VAES_AVX512;
	return found;
}
#elif defined(__aarch64__) && defined(__linux__)
#include <sys/auxv.h>
static inline int msCpuDetect(void) {
	const unsigned long hw = getauxval(AT_HWCAP);
	int found = 0;
	if (hw & (1UL << 6)) found |= MS_CPU_SHA256;           /* HWCAP_SHA2 */
	if (hw & (1UL << 21)) found |= MS_CPU_SHA512;          /* HWCAP_SHA512 */
	if ((hw & (1UL << 3)) && (hw & (1UL << 4))) found |= MS_CPU_AES; /* HWCAP_AES, HWCAP_PMULL */
	return found;
}
#elif defined(__aarch64__) && defined(__APPLE__)
#include <sys/types.h>
#include <sys/sysctl.h>
static inline int msCpuDetect(void) {
	int value = 0;
	size_t size = sizeof(value);
	int found = MS_CPU_SHA256 | MS_CPU_AES;
	if (sysctlbyname("hw.optional.armv8_2_sha512", &value, &size, NULL, 0) == 0 && value != 0) found |= MS_CPU_SHA512;
	return found;
}
#elif defined(_M_ARM64) || (defined(__aarch64__) && defined(_WIN32))
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
static inline int msCpuDetect(void) {
	return IsProcessorFeaturePresent(PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE) ? (MS_CPU_SHA256 | MS_CPU_AES) : 0;
}
#else
static inline int msCpuDetect(void) {
	return 0;
}
#endif

/* The bits MS_CRYPTO_CPUCAP clears: "~" and a hex number, nothing when unset. Any other value aborts, so a test that
 * meant to mask a tier never runs unmasked without saying so. */
static inline int msCpuCapMask(void) {
	const char *cap = getenv("MS_CRYPTO_CPUCAP");
	if (cap == NULL || cap[0] == '\0') return 0;
	char *end = NULL;
	const unsigned long mask = cap[0] == '~' ? strtoul(cap + 1, &end, 16) : 0;
	if (cap[0] != '~' || end == cap + 1 || *end != '\0' || mask > 0x7fffffffUL) {
		fprintf(stderr, "MS_CRYPTO_CPUCAP=%s: expected ~0x<hex> naming the MS_CPU_* bits to clear\n", cap);
		abort();
	}
	return (int)mask;
}

/* The extensions the CPU has less those MS_CRYPTO_CPUCAP clears, cached after the first call. */
static inline int msCpuFeatures(void) {
	static int cached = -1;
	int known = __atomic_load_n(&cached, __ATOMIC_RELAXED);
	if (known < 0) {
		known = msCpuDetect() & ~msCpuCapMask();
		__atomic_store_n(&cached, known, __ATOMIC_RELAXED);
	}
	return known;
}

/* True when MS_CRYPTO_PORTABLE is set to anything but "" or "0": the portable std/crypto modules then run their own
 * code on every CPU, so a test can cover it on a machine that has the extensions. */
static inline int msCryptoPortableForced(void) {
	static int cached = -1;
	int known = __atomic_load_n(&cached, __ATOMIC_RELAXED);
	if (known < 0) {
		const char *portable = getenv("MS_CRYPTO_PORTABLE");
		known = portable != NULL && portable[0] != '\0' && !(portable[0] == '0' && portable[1] == '\0');
		__atomic_store_n(&cached, known, __ATOMIC_RELAXED);
	}
	return known;
}

/* What the portable std/crypto modules may use: the CPU's extensions, or none when the portable code is forced. */
static inline int msPureCpuFeatures(void) {
	return msCryptoPortableForced() ? 0 : msCpuFeatures();
}

#endif /* MS_CRYPTO_CPU_FEATURES_H */

/**
 * Constant-time read of one entry from a table of affine points: every entry is loaded, compared with the wanted
 * index in vector lanes and masked into the result, so the memory touched and the instructions run do not depend
 * on the index. Entries are 8 (P-256) or 12 (P-384) 64-bit words; index 0 selects nothing (all zero), index j
 * selects entry j - 1. x86-64 takes AVX2 or SSE2, arm64 NEON; the caller keeps the portable loop as fallback.
 */

when (arm64 || amd64 || x86_64) {
	import { portableForced } from "../hw";
}

when (arm64) {
	@include("arm_neon.h");

	extern struct U32x4 from "uint32x4_t" {}

	extern function vld1q_u32(p: Readonly<Ptr<uint32>>): U32x4;
	extern function vst1q_u32(p: Ptr<uint32>, v: U32x4): void;
	extern function vdupq_n_u32(v: uint32): U32x4;
	extern function vceqq_u32(a: U32x4, b: U32x4): U32x4;
	extern function vandq_u32(a: U32x4, b: U32x4): U32x4;
	extern function vorrq_u32(a: U32x4, b: U32x4): U32x4;
	extern function vaddq_u32(a: U32x4, b: U32x4): U32x4;

	@checks(false)
	function select8(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32): void {
		const want = vdupq_n_u32(index);
		const one = vdupq_n_u32(1);
		let at = one;
		let a0 = vdupq_n_u32(0);
		let a1 = a0;
		let a2 = a0;
		let a3 = a0;
		let p = table as Readonly<Ptr<uint32>>;
		for (let j = 0; j < entries; j++) {
			const m = vceqq_u32(at, want);
			a0 = vorrq_u32(a0, vandq_u32(vld1q_u32(p), m));
			a1 = vorrq_u32(a1, vandq_u32(vld1q_u32(p + 4), m));
			a2 = vorrq_u32(a2, vandq_u32(vld1q_u32(p + 8), m));
			a3 = vorrq_u32(a3, vandq_u32(vld1q_u32(p + 12), m));
			at = vaddq_u32(at, one);
			p = p + 16;
		}
		const o = dst as Ptr<uint32>;
		vst1q_u32(o, a0);
		vst1q_u32(o + 4, a1);
		vst1q_u32(o + 8, a2);
		vst1q_u32(o + 12, a3);
	}

	@checks(false)
	function select12(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32): void {
		const want = vdupq_n_u32(index);
		const one = vdupq_n_u32(1);
		let at = one;
		let a0 = vdupq_n_u32(0);
		let a1 = a0;
		let a2 = a0;
		let a3 = a0;
		let a4 = a0;
		let a5 = a0;
		let p = table as Readonly<Ptr<uint32>>;
		for (let j = 0; j < entries; j++) {
			const m = vceqq_u32(at, want);
			a0 = vorrq_u32(a0, vandq_u32(vld1q_u32(p), m));
			a1 = vorrq_u32(a1, vandq_u32(vld1q_u32(p + 4), m));
			a2 = vorrq_u32(a2, vandq_u32(vld1q_u32(p + 8), m));
			a3 = vorrq_u32(a3, vandq_u32(vld1q_u32(p + 12), m));
			a4 = vorrq_u32(a4, vandq_u32(vld1q_u32(p + 16), m));
			a5 = vorrq_u32(a5, vandq_u32(vld1q_u32(p + 20), m));
			at = vaddq_u32(at, one);
			p = p + 24;
		}
		const o = dst as Ptr<uint32>;
		vst1q_u32(o, a0);
		vst1q_u32(o + 4, a1);
		vst1q_u32(o + 8, a2);
		vst1q_u32(o + 12, a3);
		vst1q_u32(o + 16, a4);
		vst1q_u32(o + 20, a5);
	}

	/** Entry `index` of `entries` entries of `words` words into `dst`; false when the portable code is forced. */
	export function selectAffine(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32, words: int32): boolean {
		if (portableForced()) return false;
		if (words == 8) select8(dst, table, index, entries);
		else if (words == 12) select12(dst, table, index, entries);
		else return false;
		return true;
	}
} else when (amd64 || x86_64) {
	@include("immintrin.h");

	import { pureCpuFeatures } from "../hw";

	extern struct M128 from "__m128i" {}
	extern struct M256 from "__m256i" {}

	extern function _mm_loadu_si128(p: Readonly<Ptr<M128>>): M128;
	extern function _mm_storeu_si128(p: Ptr<M128>, v: M128): void;
	extern function _mm_set1_epi32(v: uint32): M128;
	extern function _mm_setzero_si128(): M128;
	extern function _mm_cmpeq_epi32(a: M128, b: M128): M128;
	extern function _mm_and_si128(a: M128, b: M128): M128;
	extern function _mm_or_si128(a: M128, b: M128): M128;
	extern function _mm_add_epi32(a: M128, b: M128): M128;

	extern function _mm256_loadu_si256(p: Readonly<Ptr<M256>>): M256;
	extern function _mm256_storeu_si256(p: Ptr<M256>, v: M256): void;
	extern function _mm256_set1_epi32(v: uint32): M256;
	extern function _mm256_setzero_si256(): M256;
	extern function _mm256_cmpeq_epi32(a: M256, b: M256): M256;
	extern function _mm256_and_si256(a: M256, b: M256): M256;
	extern function _mm256_or_si256(a: M256, b: M256): M256;
	extern function _mm256_add_epi32(a: M256, b: M256): M256;

	const avx2Feature = 128;

	@checks(false)
	function sse8(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32): void {
		const want = _mm_set1_epi32(index);
		const one = _mm_set1_epi32(1);
		let at = one;
		let a0 = _mm_setzero_si128();
		let a1 = a0;
		let a2 = a0;
		let a3 = a0;
		let p = table as Readonly<Ptr<M128>>;
		for (let j = 0; j < entries; j++) {
			const m = _mm_cmpeq_epi32(at, want);
			a0 = _mm_or_si128(a0, _mm_and_si128(_mm_loadu_si128(p), m));
			a1 = _mm_or_si128(a1, _mm_and_si128(_mm_loadu_si128(p + 1), m));
			a2 = _mm_or_si128(a2, _mm_and_si128(_mm_loadu_si128(p + 2), m));
			a3 = _mm_or_si128(a3, _mm_and_si128(_mm_loadu_si128(p + 3), m));
			at = _mm_add_epi32(at, one);
			p = p + 4;
		}
		const o = dst as Ptr<M128>;
		_mm_storeu_si128(o, a0);
		_mm_storeu_si128(o + 1, a1);
		_mm_storeu_si128(o + 2, a2);
		_mm_storeu_si128(o + 3, a3);
	}

	@checks(false)
	function sse12(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32): void {
		const want = _mm_set1_epi32(index);
		const one = _mm_set1_epi32(1);
		let at = one;
		let a0 = _mm_setzero_si128();
		let a1 = a0;
		let a2 = a0;
		let a3 = a0;
		let a4 = a0;
		let a5 = a0;
		let p = table as Readonly<Ptr<M128>>;
		for (let j = 0; j < entries; j++) {
			const m = _mm_cmpeq_epi32(at, want);
			a0 = _mm_or_si128(a0, _mm_and_si128(_mm_loadu_si128(p), m));
			a1 = _mm_or_si128(a1, _mm_and_si128(_mm_loadu_si128(p + 1), m));
			a2 = _mm_or_si128(a2, _mm_and_si128(_mm_loadu_si128(p + 2), m));
			a3 = _mm_or_si128(a3, _mm_and_si128(_mm_loadu_si128(p + 3), m));
			a4 = _mm_or_si128(a4, _mm_and_si128(_mm_loadu_si128(p + 4), m));
			a5 = _mm_or_si128(a5, _mm_and_si128(_mm_loadu_si128(p + 5), m));
			at = _mm_add_epi32(at, one);
			p = p + 6;
		}
		const o = dst as Ptr<M128>;
		_mm_storeu_si128(o, a0);
		_mm_storeu_si128(o + 1, a1);
		_mm_storeu_si128(o + 2, a2);
		_mm_storeu_si128(o + 3, a3);
		_mm_storeu_si128(o + 4, a4);
		_mm_storeu_si128(o + 5, a5);
	}

	@checks(false)
	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"avx2\"))) $# $#$#")
	function avx8(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32): void {
		const want = _mm256_set1_epi32(index);
		const one = _mm256_set1_epi32(1);
		let at = one;
		let a0 = _mm256_setzero_si256();
		let a1 = a0;
		let p = table as Readonly<Ptr<M256>>;
		for (let j = 0; j < entries; j++) {
			const m = _mm256_cmpeq_epi32(at, want);
			a0 = _mm256_or_si256(a0, _mm256_and_si256(_mm256_loadu_si256(p), m));
			a1 = _mm256_or_si256(a1, _mm256_and_si256(_mm256_loadu_si256(p + 1), m));
			at = _mm256_add_epi32(at, one);
			p = p + 2;
		}
		const o = dst as Ptr<M256>;
		_mm256_storeu_si256(o, a0);
		_mm256_storeu_si256(o + 1, a1);
	}

	@checks(false)
	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"avx2\"))) $# $#$#")
	function avx12(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32): void {
		const want = _mm256_set1_epi32(index);
		const one = _mm256_set1_epi32(1);
		let at = one;
		let a0 = _mm256_setzero_si256();
		let a1 = a0;
		let a2 = a0;
		let p = table as Readonly<Ptr<M256>>;
		for (let j = 0; j < entries; j++) {
			const m = _mm256_cmpeq_epi32(at, want);
			a0 = _mm256_or_si256(a0, _mm256_and_si256(_mm256_loadu_si256(p), m));
			a1 = _mm256_or_si256(a1, _mm256_and_si256(_mm256_loadu_si256(p + 1), m));
			a2 = _mm256_or_si256(a2, _mm256_and_si256(_mm256_loadu_si256(p + 2), m));
			at = _mm256_add_epi32(at, one);
			p = p + 3;
		}
		const o = dst as Ptr<M256>;
		_mm256_storeu_si256(o, a0);
		_mm256_storeu_si256(o + 1, a1);
		_mm256_storeu_si256(o + 2, a2);
	}

	/** Entry `index` of `entries` entries of `words` words into `dst`; false when the portable code is forced. */
	export function selectAffine(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32, words: int32): boolean {
		if (portableForced()) return false;
		const avx2 = (pureCpuFeatures() & avx2Feature) != 0;
		if (words == 8) {
			if (avx2) avx8(dst, table, index, entries);
			else sse8(dst, table, index, entries);
		} else if (words == 12) {
			if (avx2) avx12(dst, table, index, entries);
			else sse12(dst, table, index, entries);
		} else return false;
		return true;
	}
} else {
	export function selectAffine(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, index: uint32, entries: int32, words: int32): boolean {
		return false;
	}
}

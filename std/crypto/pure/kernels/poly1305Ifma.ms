/**
 * Poly1305 blocks on AVX-512 IFMA: eight lanes of 44/44/42-bit limbs, lane j accumulating every eighth block from
 * block j, each pass multiplying every lane by r^8 with 52-bit multiply-adds before adding the next eight blocks, and
 * the last pass multiplying lane j by r^(8-j) before the lanes are summed back into the caller's limbs. The limbs and
 * the multiples s = 20 * r are those of std/crypto/pure/kernels/poly1305x64.ms.
 */


when (amd64 || x86_64) {
	import { pureCpuFeatures } from "../hw";
}

@include("runtime/crypto/cpuFeatures.h");

when (amd64 || x86_64) {
	@include("immintrin.h");

	extern struct Z from "__m512i" {}

	extern function _mm512_loadu_si512(p: Readonly<Ptr<Z>>): Z;
	extern function _mm512_set1_epi64(x: uint64): Z;
	extern function _mm512_set_epi64(e7: uint64, e6: uint64, e5: uint64, e4: uint64, e3: uint64, e2: uint64, e1: uint64, e0: uint64): Z;
	extern function _mm512_setzero_si512(): Z;
	extern function _mm512_add_epi64(a: Z, b: Z): Z;
	extern function _mm512_and_si512(a: Z, b: Z): Z;
	extern function _mm512_or_si512(a: Z, b: Z): Z;
	extern function _mm512_srli_epi64(a: Z, n: uint32): Z;
	extern function _mm512_slli_epi64(a: Z, n: uint32): Z;
	extern function _mm512_permutex2var_epi64(a: Z, idx: Z, b: Z): Z;
	extern function _mm512_madd52lo_epu64(acc: Z, a: Z, b: Z): Z;
	extern function _mm512_madd52hi_epu64(acc: Z, a: Z, b: Z): Z;
	extern function _mm512_reduce_add_epi64(a: Z): int64;

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function add(a: Z, b: Z): Z { return _mm512_add_epi64(a, b); }

	struct Lanes3 {
		l0: Z;
		l1: Z;
		l2: Z;
	}

	/** The product of the lanes h by r, partly reduced: limbs below 2^44, 2^44 and 2^42 plus a small carry. */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function mulReduce(h: Lanes3, r0: Z, r1: Z, r2: Z, s1: Z, s2: Z, mask44: Z, mask42: Z): Lanes3 {
		const zero = _mm512_setzero_si512();
		let d0lo = _mm512_madd52lo_epu64(zero, h.l2, s1);
		let d0hi = _mm512_madd52hi_epu64(zero, h.l2, s1);
		let d1lo = _mm512_madd52lo_epu64(zero, h.l2, s2);
		let d1hi = _mm512_madd52hi_epu64(zero, h.l2, s2);
		let d2lo = _mm512_madd52lo_epu64(zero, h.l2, r0);
		let d2hi = _mm512_madd52hi_epu64(zero, h.l2, r0);
		d0lo = _mm512_madd52lo_epu64(d0lo, h.l0, r0);
		d0hi = _mm512_madd52hi_epu64(d0hi, h.l0, r0);
		d1lo = _mm512_madd52lo_epu64(d1lo, h.l0, r1);
		d1hi = _mm512_madd52hi_epu64(d1hi, h.l0, r1);
		d2lo = _mm512_madd52lo_epu64(d2lo, h.l0, r2);
		d2hi = _mm512_madd52hi_epu64(d2hi, h.l0, r2);
		d0lo = _mm512_madd52lo_epu64(d0lo, h.l1, s2);
		d0hi = _mm512_madd52hi_epu64(d0hi, h.l1, s2);
		d1lo = _mm512_madd52lo_epu64(d1lo, h.l1, r0);
		d1hi = _mm512_madd52hi_epu64(d1hi, h.l1, r0);
		d2lo = _mm512_madd52lo_epu64(d2lo, h.l1, r1);
		d2hi = _mm512_madd52hi_epu64(d2hi, h.l1, r1);
		d0hi = add(_mm512_slli_epi64(d0hi, 8), _mm512_srli_epi64(d0lo, 44));
		let o0 = _mm512_and_si512(d0lo, mask44);
		d1lo = add(d1lo, d0hi);
		d1hi = add(_mm512_slli_epi64(d1hi, 8), _mm512_srli_epi64(d1lo, 44));
		let o1 = _mm512_and_si512(d1lo, mask44);
		d2lo = add(d2lo, d1hi);
		d2hi = add(_mm512_slli_epi64(d2hi, 10), _mm512_srli_epi64(d2lo, 42));
		const o2 = _mm512_and_si512(d2lo, mask42);
		o0 = add(add(o0, d2hi), _mm512_slli_epi64(d2hi, 2));
		o1 = add(o1, _mm512_srli_epi64(o0, 44));
		o0 = _mm512_and_si512(o0, mask44);
		return { l0: o0, l1: o1, l2: o2 };
	}

	/** Eight blocks from `m`, block j in lane j, split into limbs with the 2^128 bit set. */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function loadBlocks(m: Readonly<Ptr<uint8>>, mask44: Z, pad: Z): Lanes3 {
		const first = _mm512_loadu_si512(m as Readonly<Ptr<Z>>);
		const second = _mm512_loadu_si512((m + 64) as Readonly<Ptr<Z>>);
		const lo = _mm512_permutex2var_epi64(first, _mm512_set_epi64(14, 12, 10, 8, 6, 4, 2, 0), second);
		const hi = _mm512_permutex2var_epi64(first, _mm512_set_epi64(15, 13, 11, 9, 7, 5, 3, 1), second);
		return {
			l0: _mm512_and_si512(lo, mask44),
			l1: _mm512_and_si512(_mm512_or_si512(_mm512_srli_epi64(lo, 44), _mm512_slli_epi64(hi, 20)), mask44),
			l2: _mm512_or_si512(_mm512_srli_epi64(hi, 24), pad),
		};
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function addLanes(a: Lanes3, b: Lanes3): Lanes3 {
		return { l0: add(a.l0, b.l0), l1: add(a.l1, b.l1), l2: add(a.l2, b.l2) };
	}

	/** Lane j of limb `limb` of r^(8 - j), from powers laid out 5 words a power, r^(k+1) at word 5 * k. */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function descending(pw: Readonly<Ptr<uint64>>, limb: int32): Z {
		return _mm512_set_epi64(pw[limb], pw[5 + limb], pw[10 + limb], pw[15 + limb], pw[20 + limb], pw[25 + limb], pw[30 + limb], pw[35 + limb]);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	function ifmaBlocks(h: Ptr<uint64>, pw: Readonly<Ptr<uint64>>, mIn: Readonly<Ptr<uint8>>, groups: int64): void {
		const mask44 = _mm512_set1_epi64(0xfffffffffff);
		const mask42 = _mm512_set1_epi64(0x3ffffffffff);
		const pad = _mm512_set1_epi64((1 as uint64) << 40);
		const r0 = _mm512_set1_epi64(pw[35]);
		const r1 = _mm512_set1_epi64(pw[36]);
		const r2 = _mm512_set1_epi64(pw[37]);
		const s1 = _mm512_set1_epi64(pw[38]);
		const s2 = _mm512_set1_epi64(pw[39]);
		let m = mIn;
		let acc = loadBlocks(m, mask44, pad);
		acc = addLanes(acc, { l0: _mm512_set_epi64(0, 0, 0, 0, 0, 0, 0, h[0]), l1: _mm512_set_epi64(0, 0, 0, 0, 0, 0, 0, h[1]), l2: _mm512_set_epi64(0, 0, 0, 0, 0, 0, 0, h[2]) });
		m += 128;
		for (let g: int64 = 1; g < groups; g++) {
			acc = addLanes(mulReduce(acc, r0, r1, r2, s1, s2, mask44, mask42), loadBlocks(m, mask44, pad));
			m += 128;
		}
		const out = mulReduce(acc, descending(pw, 0), descending(pw, 1), descending(pw, 2), descending(pw, 3), descending(pw, 4), mask44, mask42);
		let h0 = _mm512_reduce_add_epi64(out.l0) as uint64;
		let h1 = _mm512_reduce_add_epi64(out.l1) as uint64;
		let h2 = _mm512_reduce_add_epi64(out.l2) as uint64;
		h1 += h0 >> 44;
		h0 &= 0xfffffffffff;
		h2 += h1 >> 44;
		h1 &= 0xfffffffffff;
		h0 += (h2 >> 42) * 5;
		h2 &= 0x3ffffffffff;
		h1 += h0 >> 44;
		h0 &= 0xfffffffffff;
		h[0] = h0;
		h[1] = h1;
		h[2] = h2;
	}
}

const ifmaFeature = 64;

/** True when Poly1305 runs its long inputs on AVX-512 IFMA. */
export function poly1305IfmaAvailable(): boolean {
	when (amd64 || x86_64) {
		return (pureCpuFeatures() & ifmaFeature) != 0;
	} else {
		return false;
	}
}

/**
 * Absorbs the leading whole groups of eight blocks of `m` into the limbs `h` with r^1..r^8 at `pw` (5 words a power:
 * r0, r1, r2, 20 * r1, 20 * r2), and returns the blocks taken; 0 below 16 blocks or without the tier.
 */
@checks(false)
export function poly1305IfmaBlocks(h: Ptr<uint64>, pw: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint8>>, blocks: int64): int64 {
	when (amd64 || x86_64) {
		if (blocks < 16 || !poly1305IfmaAvailable()) return 0;
		ifmaBlocks(h, pw, m, blocks >> 3);
		return (blocks >> 3) << 3;
	} else {
		return 0;
	}
}

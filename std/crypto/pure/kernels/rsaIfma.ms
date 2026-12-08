/**
 * Almost Montgomery multiplication of 1024-bit numbers on AVX-512 IFMA, after the reference's amm52x20 kernels: a
 * number is 20 digits of 52 bits in 64-bit words, R = 2^1040, and a result below 2 * m feeds the next multiplication
 * directly. The lowest digit of the running sum lives in a scalar, the rest in three zmm registers shifted down one
 * word per digit of b. The x2 form runs two independent moduli in one loop. Hosts without IFMA, other CPUs and
 * MS_CRYPTO_PORTABLE take the 64-bit limb code of ff.ms instead; `rsaIfmaAvailable` says which.
 */
import { wipeBytes } from "../secret";

when (amd64 || x86_64) {
	import { pureCpuFeatures } from "../hw";
}

@include("runtime/crypto/cpuFeatures.h");

export const rsaIfmaDigits = 20;

when (amd64 || x86_64) {
	@include("immintrin.h");
	@include("runtime/core/mulWide.h");

	extern struct Z from "__m512i" {}
	extern struct X from "__m128i" {}

	extern function mulAddHi64(hi: uint64, lo: uint64, a: uint64, b: uint64): uint64 from "msMulAddHi64";
	extern function _mm512_maskz_loadu_epi64(k: uint8, p: Readonly<Ptr<Z>>): Z;
	extern function _mm512_mask_storeu_epi64(p: Ptr<Z>, k: uint8, a: Z): void;
	extern function _mm512_set1_epi64(x: uint64): Z;
	extern function _mm512_setzero_si512(): Z;
	extern function _mm512_add_epi64(a: Z, b: Z): Z;
	extern function _mm512_and_si512(a: Z, b: Z): Z;
	extern function _mm512_srli_epi64(a: Z, n: uint32): Z;
	extern function _mm512_alignr_epi64(a: Z, b: Z, n: int32): Z;
	extern function _mm512_mask_set1_epi64(src: Z, k: uint8, x: uint64): Z;
	extern function _mm512_mask_blend_epi64(k: uint8, a: Z, b: Z): Z;
	extern function _mm512_mask_add_epi64(src: Z, k: uint8, a: Z, b: Z): Z;
	extern function _mm512_cmpgt_epu64_mask(a: Z, b: Z): uint8;
	extern function _mm512_cmpeq_epu64_mask(a: Z, b: Z): uint8;
	extern function _mm512_madd52lo_epu64(acc: Z, a: Z, b: Z): Z;
	extern function _mm512_madd52hi_epu64(acc: Z, a: Z, b: Z): Z;
	extern function _mm512_castsi512_si128(a: Z): X;
	extern function _mm_cvtsi128_si64(a: X): int64;

	const mask52: uint64 = 0xfffffffffffff;

	/** The running sum of one multiplication: digit 0 in `acc`, digits 1 to 19 in lanes 1 to 19 of r0, r1, r2. */
	struct Run {
		r0: Z;
		r1: Z;
		r2: Z;
		acc: uint64;
	}

	/** The operand vectors of one number: digits 0-7, 8-15 and 16-19 with the other lanes zero. */
	struct Num {
		d0: Z;
		d1: Z;
		d2: Z;
		low: uint64;
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function load(p: Readonly<Ptr<uint64>>): Num {
		return {
			d0: _mm512_maskz_loadu_epi64(0xff, p as Readonly<Ptr<Z>>),
			d1: _mm512_maskz_loadu_epi64(0xff, (p + 8) as Readonly<Ptr<Z>>),
			d2: _mm512_maskz_loadu_epi64(0x0f, (p + 16) as Readonly<Ptr<Z>>),
			low: p[0],
		};
	}

	/** One digit of b: the sum becomes (sum + a * bi + m * y) / 2^52 with y chosen to clear the low digit. */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function step(s: Run, a: Num, m: Num, bi: uint64, k0: uint64): Run {
		const bv = _mm512_set1_epi64(bi);
		let top = mulAddHi64(0, s.acc, a.low, bi);
		let acc = s.acc + a.low * bi;
		const y = (acc * k0) & mask52;
		top = mulAddHi64(top, acc, m.low, y);
		acc += m.low * y;
		acc = (acc >> 52) | (top << 12);
		const yv = _mm512_set1_epi64(y);
		let r0 = _mm512_madd52lo_epu64(_mm512_madd52lo_epu64(s.r0, a.d0, bv), m.d0, yv);
		let r1 = _mm512_madd52lo_epu64(_mm512_madd52lo_epu64(s.r1, a.d1, bv), m.d1, yv);
		let r2 = _mm512_madd52lo_epu64(_mm512_madd52lo_epu64(s.r2, a.d2, bv), m.d2, yv);
		r0 = _mm512_alignr_epi64(r1, r0, 1);
		r1 = _mm512_alignr_epi64(r2, r1, 1);
		r2 = _mm512_alignr_epi64(_mm512_setzero_si512(), r2, 1);
		acc += _mm_cvtsi128_si64(_mm512_castsi512_si128(r0)) as uint64;
		r0 = _mm512_madd52hi_epu64(_mm512_madd52hi_epu64(r0, a.d0, bv), m.d0, yv);
		r1 = _mm512_madd52hi_epu64(_mm512_madd52hi_epu64(r1, a.d1, bv), m.d1, yv);
		r2 = _mm512_madd52hi_epu64(_mm512_madd52hi_epu64(r2, a.d2, bv), m.d2, yv);
		return { r0, r1, r2, acc };
	}

	/**
	 * Digits below 2^52 from the running sum: the carries above bit 52 move up one lane, and a lane that then exceeds
	 * 52 bits or is exactly 2^52 - 1 passes or propagates its carry through one integer addition over all 20 lanes.
	 */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	@inline function finish(s: Run, dst: Ptr<uint64>): void {
		const mask = _mm512_set1_epi64(mask52);
		const zero = _mm512_setzero_si512();
		const r0 = _mm512_mask_set1_epi64(s.r0, 1, s.acc);
		const c0 = _mm512_srli_epi64(r0, 52);
		const c1 = _mm512_srli_epi64(s.r1, 52);
		const c2 = _mm512_srli_epi64(s.r2, 52);
		let t0 = _mm512_add_epi64(_mm512_and_si512(r0, mask), _mm512_alignr_epi64(c0, zero, 7));
		let t1 = _mm512_add_epi64(_mm512_and_si512(s.r1, mask), _mm512_alignr_epi64(c1, c0, 7));
		let t2 = _mm512_add_epi64(_mm512_and_si512(s.r2, mask), _mm512_alignr_epi64(c2, c1, 7));
		const gen = (_mm512_cmpgt_epu64_mask(t0, mask) as uint32) | ((_mm512_cmpgt_epu64_mask(t1, mask) as uint32) << 8) | ((_mm512_cmpgt_epu64_mask(t2, mask) as uint32) << 16);
		const prop = (_mm512_cmpeq_epu64_mask(t0, mask) as uint32) | ((_mm512_cmpeq_epu64_mask(t1, mask) as uint32) << 8) | ((_mm512_cmpeq_epu64_mask(t2, mask) as uint32) << 16);
		const carry = ((gen << 1) + prop) ^ prop;
		const one = _mm512_set1_epi64(1);
		t0 = _mm512_and_si512(_mm512_mask_add_epi64(t0, (carry & 0xff) as uint8, t0, one), mask);
		t1 = _mm512_and_si512(_mm512_mask_add_epi64(t1, ((carry >> 8) & 0xff) as uint8, t1, one), mask);
		t2 = _mm512_and_si512(_mm512_mask_add_epi64(t2, ((carry >> 16) & 0x0f) as uint8, t2, one), mask);
		const o0 = dst as Ptr<Z>;
		const o1 = (dst + 8) as Ptr<Z>;
		const o2 = (dst + 16) as Ptr<Z>;
		_mm512_mask_storeu_epi64(o0, 0xff, t0);
		_mm512_mask_storeu_epi64(o1, 0xff, t1);
		_mm512_mask_storeu_epi64(o2, 0x0f, t2);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	function amm1(res: Ptr<uint64>, a: Readonly<Ptr<uint64>>, b: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, k0: uint64): void {
		const an = load(a);
		const mn = load(m);
		const zero = _mm512_setzero_si512();
		let s: Run = { r0: zero, r1: zero, r2: zero, acc: 0 };
		for (let i = 0; i < 20; i++) s = step(s, an, mn, b[i], k0);
		finish(s, res);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	function amm2(res: Ptr<uint64>, a: Readonly<Ptr<uint64>>, b: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, k0: Readonly<Ptr<uint64>>): void {
		const an = load(a);
		const mn = load(m);
		const ap = load(a + 20);
		const mp = load(m + 20);
		const k0n = k0[0];
		const k0p = k0[1];
		const zero = _mm512_setzero_si512();
		let s: Run = { r0: zero, r1: zero, r2: zero, acc: 0 };
		let t: Run = { r0: zero, r1: zero, r2: zero, acc: 0 };
		for (let i = 0; i < 20; i++) {
			s = step(s, an, mn, b[i], k0n);
			t = step(t, ap, mp, b[20 + i], k0p);
		}
		finish(s, res);
		finish(t, res + 20);
	}

	/**
	 * Entry `i0` of the first half and entry `i1` of the second half of a table of 32 entries of 40 words, read with
	 * every entry scanned under an equality mask, so no address depends on a secret index.
	 */
	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AVX512_IFMA_TARGET $# $#$#")
	@checks(false)
	function gather(dst: Ptr<uint64>, table: Readonly<Ptr<uint64>>, i0: uint64, i1: uint64): void {
		const v0 = _mm512_set1_epi64(i0);
		const v1 = _mm512_set1_epi64(i1);
		const x2 = _mm512_mask_set1_epi64(v1, 0x0f, i0);
		let a0 = _mm512_setzero_si512();
		let a1 = a0;
		let a2 = a0;
		let a3 = a0;
		let a4 = a0;
		for (let k: uint64 = 0; k < 32; k++) {
			const kv = _mm512_set1_epi64(k);
			const e = table + ((k * 40) as int32);
			const t0 = _mm512_maskz_loadu_epi64(0xff, e as Readonly<Ptr<Z>>);
			const t1 = _mm512_maskz_loadu_epi64(0xff, (e + 8) as Readonly<Ptr<Z>>);
			const t2 = _mm512_maskz_loadu_epi64(0xff, (e + 16) as Readonly<Ptr<Z>>);
			const t3 = _mm512_maskz_loadu_epi64(0xff, (e + 24) as Readonly<Ptr<Z>>);
			const t4 = _mm512_maskz_loadu_epi64(0xff, (e + 32) as Readonly<Ptr<Z>>);
			const k0 = _mm512_cmpeq_epu64_mask(v0, kv);
			const k2 = _mm512_cmpeq_epu64_mask(x2, kv);
			const k1 = _mm512_cmpeq_epu64_mask(v1, kv);
			a0 = _mm512_mask_blend_epi64(k0, a0, t0);
			a1 = _mm512_mask_blend_epi64(k0, a1, t1);
			a2 = _mm512_mask_blend_epi64(k2, a2, t2);
			a3 = _mm512_mask_blend_epi64(k1, a3, t3);
			a4 = _mm512_mask_blend_epi64(k1, a4, t4);
		}
		const o0 = dst as Ptr<Z>;
		const o1 = (dst + 8) as Ptr<Z>;
		const o2 = (dst + 16) as Ptr<Z>;
		const o3 = (dst + 24) as Ptr<Z>;
		const o4 = (dst + 32) as Ptr<Z>;
		_mm512_mask_storeu_epi64(o0, 0xff, a0);
		_mm512_mask_storeu_epi64(o1, 0xff, a1);
		_mm512_mask_storeu_epi64(o2, 0xff, a2);
		_mm512_mask_storeu_epi64(o3, 0xff, a3);
		_mm512_mask_storeu_epi64(o4, 0xff, a4);
	}
}

const ifmaFeature = 64;

/** True when the multiplications below may run: x86-64 with AVX-512 IFMA and the portable code not forced. */
export function rsaIfmaAvailable(): boolean {
	when (amd64 || x86_64) {
		return (pureCpuFeatures() & ifmaFeature) != 0;
	} else {
		return false;
	}
}

/** -1 / m mod 2^64 for an odd low word m0. */
export function rsaIfmaK0(m0: uint64): uint64 {
	let y = m0;
	for (let i = 0; i < 5; i++) y = y * (2 - m0 * y);
	return 0 - y;
}

/** The digits of the `limbs` 64-bit little-endian words `w`: 20 words of 52 bits, bits above `limbs * 64` zero. */
@checks(false)
export function rsaIfmaToDigits(dst: Ptr<uint64>, w: Readonly<Ptr<uint64>>, limbs: int32): void {
	for (let k = 0; k < 20; k++) {
		const bit = 52 * k;
		const limb = bit >> 6;
		const shift = (bit & 63) as uint64;
		let v = (limb < limbs) ? (w[limb] >> shift) : 0;
		if (shift > 12 && limb + 1 < limbs) v |= w[limb + 1] << (64 - shift);
		dst[k] = v & 0xfffffffffffff;
	}
}

/**
 * The `limbs` 64-bit words of 20 digits below 2^52 `d`; digits above the words are dropped, so a multiplication
 * result, which is only below 2 * m, goes through `rsaIfmaReduceOnce` before it is cut to the width of m.
 */
@checks(false)
export function rsaIfmaFromDigits(dst: Ptr<uint64>, d: Readonly<Ptr<uint64>>, limbs: int32): void {
	for (let j = 0; j < limbs; j++) {
		const bit = 64 * j;
		const k = bit / 52;
		const shift = (bit - 52 * k) as uint64;
		let v = d[k] >> shift;
		if (k + 1 < 20) v |= d[k + 1] << (52 - shift);
		if (shift > 40 && k + 2 < 20) v |= d[k + 2] << (104 - shift);
		dst[j] = v;
	}
}

/** d - m when d >= m, else d, for digit arrays with d below 2 * m: a borrow chain over the 20 digits and a mask select. */
@checks(false)
export function rsaIfmaReduceOnce(d: Ptr<uint64>, m: Readonly<Ptr<uint64>>): void {
	let t: uint64[20] = [];
	let borrow: uint64 = 0;
	for (let k = 0; k < 20; k++) {
		const x = d[k] - m[k] - borrow;
		t[k] = x & 0xfffffffffffff;
		borrow = x >> 63;
	}
	const keepD = 0 - borrow;
	for (let k = 0; k < 20; k++) d[k] = (d[k] & keepD) | (t[k] & ~keepD);
	wipeBytes((t as Ptr<uint8>)[0..160]);
}

/**
 * res = a * b * 2^-1040 mod m, below 2 * m, for digit arrays below 2^52 whose product is below 2^1040 * m; k0 is
 * `rsaIfmaK0` of the low word of m. res may alias a or b. Call only when `rsaIfmaAvailable()`.
 */
@checks(false)
export function rsaIfmaAmm(res: Ptr<uint64>, a: Readonly<Ptr<uint64>>, b: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, k0: uint64): void {
	when (amd64 || x86_64) {
		if (!rsaIfmaAvailable()) throw new Error("rsaIfmaAmm: AVX-512 IFMA is not available");
		amm1(res, a, b, m, k0);
	} else {
		throw new Error("rsaIfmaAmm: AVX-512 IFMA is not available");
	}
}

/** Two `rsaIfmaAmm` over independent operands: res, a, b, m hold two numbers of 20 words each, k0 two constants. */
@checks(false)
export function rsaIfmaAmm2(res: Ptr<uint64>, a: Readonly<Ptr<uint64>>, b: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, k0: Readonly<Ptr<uint64>>): void {
	when (amd64 || x86_64) {
		if (!rsaIfmaAvailable()) throw new Error("rsaIfmaAmm2: AVX-512 IFMA is not available");
		amm2(res, a, b, m, k0);
	} else {
		throw new Error("rsaIfmaAmm2: AVX-512 IFMA is not available");
	}
}

const windowBits = 5;
const modulusBits = 1024;

// The `windowBits` bits of the 17 words `e` (the last one zero) from bit `bit`.
@checks(false)
function windowAt(e: Readonly<Ptr<uint64>>, bit: int32): uint64 {
	const chunk = bit >> 6;
	const shift = (bit & 63) as uint64;
	let v = e[chunk] >> shift;
	if (shift > 64 - windowBits) v ^= e[chunk + 1] << (64 - shift);
	return v & 31;
}

/**
 * Two 1024-bit modular exponentiations in one loop, after the reference's dual exponentiation: res = base^exp mod m
 * for each half, all values 2 x 16 little-endian 64-bit words, rr = 2^2048 mod m, k0 the `rsaIfmaK0` of each modulus.
 * The exponent is walked over all 1024 bits whatever its value, in windows of 5 read from a table of 32 powers by a
 * scan of every entry. The first window holds the top 4 bits. Call with `rsaIfmaAvailable()` true.
 */
@checks(false)
export function rsaIfmaModExp2(res: Ptr<uint64>, base: Readonly<Ptr<uint64>>, exp: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, rr: Readonly<Ptr<uint64>>, k0: Readonly<Ptr<uint64>>): void {
	when (amd64 || x86_64) {
		if (!rsaIfmaAvailable()) throw new Error("rsaIfmaModExp2: AVX-512 IFMA is not available");
		let md: uint64[40] = [];
		let y: uint64[40] = [];
		let x: uint64[40] = [];
		let rd: uint64[40] = [];
		let table: uint64[1280] = [];
		let expz: uint64[34] = [];
		let coeff: uint64[40] = [];
		const mp = md as Ptr<uint64>;
		const yp = y as Ptr<uint64>;
		const xp = x as Ptr<uint64>;
		const rp = rd as Ptr<uint64>;
		const tp = table as Ptr<uint64>;
		for (let h = 0; h < 2; h++) {
			rsaIfmaToDigits(mp + 20 * h, m + 16 * h, 16);
			rsaIfmaToDigits(rp + 20 * h, rr + 16 * h, 16);
			rsaIfmaToDigits(yp + 20 * h, base + 16 * h, 16);
			for (let j = 0; j < 16; j++) expz[17 * h + j] = exp[16 * h + j];
			coeff[20 * h + 1] = (1 as uint64) << 12;
		}
		// rr becomes 2^2080 = (2^1040)^2 mod m: amm(amm(rr, rr), 2^64) with the 52-bit R.
		amm2(rp, rp, rp, mp, k0);
		amm2(rp, rp, coeff as Ptr<uint64>, mp, k0);
		x[0] = 1;
		x[20] = 1;
		amm2(tp, xp, rp, mp, k0);
		amm2(tp + 40, yp, rp, mp, k0);
		for (let i = 1; i < 16; i++) {
			amm2(tp + 80 * i, tp + 40 * i, tp + 40 * i, mp, k0);
			amm2(tp + 80 * i + 40, tp + 80 * i, tp + 40, mp, k0);
		}
		let bit = modulusBits - modulusBits % windowBits;
		gather(yp, tp, windowAt(expz as Ptr<uint64>, bit), windowAt((expz as Ptr<uint64>) + 17, bit));
		for (bit -= windowBits; bit >= 0; bit -= windowBits) {
			gather(xp, tp, windowAt(expz as Ptr<uint64>, bit), windowAt((expz as Ptr<uint64>) + 17, bit));
			for (let s = 0; s < windowBits; s++) amm2(yp, yp, yp, mp, k0);
			amm2(yp, yp, xp, mp, k0);
		}
		for (let k = 0; k < 40; k++) x[k] = 0;
		x[0] = 1;
		x[20] = 1;
		amm2(yp, yp, xp, mp, k0);
		for (let h = 0; h < 2; h++) {
			rsaIfmaReduceOnce(yp + 20 * h, mp + 20 * h);
			rsaIfmaFromDigits(res + 16 * h, yp + 20 * h, 16);
		}
		wipeBytes((md as Ptr<uint8>)[0..320]);
		wipeBytes((y as Ptr<uint8>)[0..320]);
		wipeBytes((x as Ptr<uint8>)[0..320]);
		wipeBytes((rd as Ptr<uint8>)[0..320]);
		wipeBytes((coeff as Ptr<uint8>)[0..320]);
		wipeBytes((table as Ptr<uint8>)[0..10240]);
		wipeBytes((expz as Ptr<uint8>)[0..272]);
	} else {
		throw new Error("rsaIfmaModExp2: AVX-512 IFMA is not available");
	}
}

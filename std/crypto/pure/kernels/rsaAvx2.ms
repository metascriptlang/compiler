/**
 * Almost Montgomery multiplication of 1024-bit numbers on AVX2: a number is 36 digits of 29 bits in 64-bit words,
 * padded with four zero words to 40, and R = 2^1044. Digits may sit a few bits above 29 between multiplications
 * (they stay below 2^32, which is what a 32 x 32 bit vector multiply reads); `rsaAvx2FromDigits` carries them out.
 *
 * Four digits of b form one round. The digits of the running sum above the round's lowest four live in nine ymm
 * registers; the round adds a and m loaded one word lower for each digit of b, so the sum itself never moves inside
 * a round and moves down by a whole register at its end. The lowest four digits run on scalars. One register is
 * carried down to 29 bits per round, which bounds every lane below 2^64.
 */
import { rsaIfmaK0 } from "./rsaIfma";

import { valueBarrier64, wipeBytes } from "../secret";

when (amd64 || x86_64) {
	import { freshBarrier64 } from "../secret";
	import { pureCpuFeatures } from "../hw";
}

export const rsaAvx2Words = 40;
const digitBits = 29;
const digitMask: uint64 = 0x1fffffff;

when (amd64 || x86_64) {
	@include("immintrin.h");

	extern struct V from "__m256i" {}
	extern struct X from "__m128i" {}

	extern function _mm256_loadu_si256(p: Readonly<Ptr<V>>): V;
	extern function _mm256_storeu_si256(p: Ptr<V>, v: V): void;
	extern function _mm256_set1_epi64x(x: int64): V;
	extern function _mm256_setzero_si256(): V;
	extern function _mm256_add_epi64(a: V, b: V): V;
	extern function _mm256_and_si256(a: V, b: V): V;
	extern function _mm256_srli_epi64(a: V, n: int32): V;
	extern function _mm256_mul_epu32(a: V, b: V): V;
	extern function _mm256_permute4x64_epi64(a: V, imm: int32): V;
	extern function _mm256_blend_epi32(a: V, b: V, imm: int32): V;
	extern function _mm256_set1_epi32(x: uint32): V;
	extern function _mm256_cmpeq_epi32(a: V, b: V): V;
	extern function _mm256_or_si256(a: V, b: V): V;
	extern function _mm256_castsi256_si128(a: V): X;
	extern function _mm256_extracti128_si256(a: V, imm: int32): X;
	extern function _mm256_cvtepu32_epi64(a: X): V;

	/** Digits 4 to 39 of the running sum, relative to the round: register k holds digits 4k to 4k + 3. */
	struct Sum {
		v1: V;
		v2: V;
		v3: V;
		v4: V;
		v5: V;
		v6: V;
		v7: V;
		v8: V;
		v9: V;
	}

	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@checks(false)
	@inline function at(p: Readonly<Ptr<uint64>>, word: int32): V {
		return _mm256_loadu_si256((p + word) as Readonly<Ptr<V>>);
	}

	/** s + p * x for digit `lower` of the round: register k takes words 4k - lower to 4k - lower + 3 of p. */
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@checks(false)
	@inline function addRow(s: Sum, p: Readonly<Ptr<uint64>>, x: V, lower: int32): Sum {
		return {
			v1: _mm256_add_epi64(s.v1, _mm256_mul_epu32(at(p, 4 - lower), x)),
			v2: _mm256_add_epi64(s.v2, _mm256_mul_epu32(at(p, 8 - lower), x)),
			v3: _mm256_add_epi64(s.v3, _mm256_mul_epu32(at(p, 12 - lower), x)),
			v4: _mm256_add_epi64(s.v4, _mm256_mul_epu32(at(p, 16 - lower), x)),
			v5: _mm256_add_epi64(s.v5, _mm256_mul_epu32(at(p, 20 - lower), x)),
			v6: _mm256_add_epi64(s.v6, _mm256_mul_epu32(at(p, 24 - lower), x)),
			v7: _mm256_add_epi64(s.v7, _mm256_mul_epu32(at(p, 28 - lower), x)),
			v8: _mm256_add_epi64(s.v8, _mm256_mul_epu32(at(p, 32 - lower), x)),
			v9: lower == 0 ? s.v9 : _mm256_add_epi64(s.v9, _mm256_mul_epu32(at(p, 36 - lower), x)),
		};
	}

	/**
	 * Carries of every lane of `v` moved up one lane: lanes 1 to 3 take the carries of lanes 0 to 2 of `c`, lane 0 the
	 * carry of lane 3 of `below`, both already rotated up by one lane.
	 */
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@checks(false)
	@inline function carried(v: V, c: V, below: V, mask: V): V {
		return _mm256_add_epi64(_mm256_and_si256(v, mask), _mm256_blend_epi32(c, below, 0x03));
	}

	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@checks(false)
	@inline function carryOut(v: V): V {
		return _mm256_permute4x64_epi64(_mm256_srli_epi64(v, digitBits), 0x93);
	}

	/** One carry pass over registers r0 to r3: their top carry goes into lane 0 of `next`, returned in place of `next`. */
	struct Four {
		r0: V;
		r1: V;
		r2: V;
		r3: V;
		next: V;
	}

	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@checks(false)
	@inline function passFour(f: Four, mask: V, zero: V): Four {
		const c0 = carryOut(f.r0);
		const c1 = carryOut(f.r1);
		const c2 = carryOut(f.r2);
		const c3 = carryOut(f.r3);
		return {
			r0: carried(f.r0, c0, zero, mask),
			r1: carried(f.r1, c1, c0, mask),
			r2: carried(f.r2, c2, c1, mask),
			r3: carried(f.r3, c3, c2, mask),
			next: _mm256_add_epi64(f.next, _mm256_blend_epi32(zero, c3, 0x03)),
		};
	}

	/** One carry pass over registers r0 to r4; the carry out of the top lane is dropped, as the value is below 2^1044. */
	struct Five {
		r0: V;
		r1: V;
		r2: V;
		r3: V;
		r4: V;
	}

	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@checks(false)
	@inline function passFive(f: Five, mask: V, zero: V): Five {
		const c0 = carryOut(f.r0);
		const c1 = carryOut(f.r1);
		const c2 = carryOut(f.r2);
		const c3 = carryOut(f.r3);
		const c4 = carryOut(f.r4);
		return {
			r0: carried(f.r0, c0, zero, mask),
			r1: carried(f.r1, c1, c0, mask),
			r2: carried(f.r2, c2, c1, mask),
			r3: carried(f.r3, c3, c2, mask),
			r4: carried(f.r4, c4, c3, mask),
		};
	}

	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"avx2\"))) $# $#$#")
	@checks(false)
	function amm(res: Ptr<uint64>, a: Readonly<Ptr<uint64>>, b: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, k0: uint64): void {
		const mask = _mm256_set1_epi64x(digitMask as int64);
		const zero = _mm256_setzero_si256();
		const a0 = a[0];
		const a1 = a[1];
		const a2 = a[2];
		const a3 = a[3];
		const m0 = m[0];
		const m1 = m[1];
		const m2 = m[2];
		const m3 = m[3];
		let s: Sum = { v1: zero, v2: zero, v3: zero, v4: zero, v5: zero, v6: zero, v7: zero, v8: zero, v9: zero };
		let low: uint64[4] = [];
		const lowp = low as Ptr<uint64>;
		let r0: uint64 = 0;
		let v0 = zero;
		for (let round = 0; round < 9; round++) {
			// Register 3 is carried down to 29 bits once per round: its carries go up one lane, the top one into register 4.
			const c3 = carryOut(s.v3);
			s.v3 = _mm256_add_epi64(_mm256_and_si256(s.v3, mask), _mm256_blend_epi32(c3, zero, 0x03));
			s.v4 = _mm256_add_epi64(s.v4, _mm256_blend_epi32(zero, c3, 0x03));

			// The shifted rows of a and m are read from memory each round rather than kept in a copy of their own.
			const ar = freshBarrier64(a as uint64) as Readonly<Ptr<uint64>>;
			const mr = freshBarrier64(m as uint64) as Readonly<Ptr<uint64>>;
			const b0 = b[4 * round];
			r0 += a0 * b0;
			let r1 = lowp[1] + a1 * b0;
			let r2 = lowp[2] + a2 * b0;
			let r3 = lowp[3] + a3 * b0;
			let y = (r0 * k0) & digitMask;
			s = addRow(s, ar, _mm256_set1_epi64x(b0 as int64), 0);
			r0 += m0 * y;
			r1 += m1 * y;
			r2 += m2 * y;
			r3 += m3 * y;
			r1 += r0 >> digitBits;
			s = addRow(s, mr, _mm256_set1_epi64x(y as int64), 0);

			const b1 = b[4 * round + 1];
			r1 += a0 * b1;
			r2 += a1 * b1;
			r3 += a2 * b1;
			y = (r1 * k0) & digitMask;
			s = addRow(s, ar, _mm256_set1_epi64x(b1 as int64), 1);
			r1 += m0 * y;
			r2 += m1 * y;
			r3 += m2 * y;
			r2 += r1 >> digitBits;
			s = addRow(s, mr, _mm256_set1_epi64x(y as int64), 1);

			const b2 = b[4 * round + 2];
			r2 += a0 * b2;
			r3 += a1 * b2;
			y = (r2 * k0) & digitMask;
			s = addRow(s, ar, _mm256_set1_epi64x(b2 as int64), 2);
			r2 += m0 * y;
			r3 += m1 * y;
			r3 += r2 >> digitBits;
			s = addRow(s, mr, _mm256_set1_epi64x(y as int64), 2);

			const b3 = b[4 * round + 3];
			r3 += a0 * b3;
			y = (r3 * k0) & digitMask;
			s = addRow(s, ar, _mm256_set1_epi64x(b3 as int64), 3);
			r3 += m0 * y;
			s = addRow(s, mr, _mm256_set1_epi64x(y as int64), 3);

			// Digits 0 to 3 are now multiples of 2^29 whose carries sit in r3: the sum moves down one register.
			v0 = s.v1;
			s = { v1: s.v2, v2: s.v3, v3: s.v4, v4: s.v5, v5: s.v6, v6: s.v7, v7: s.v8, v8: s.v9, v9: zero };
			_mm256_storeu_si256(lowp as Ptr<V>, v0);
			r0 = (r3 >> digitBits) + lowp[0];
		}
		const top = r0 - lowp[0];
		v0 = _mm256_add_epi64(v0, _mm256_blend_epi32(zero, _mm256_set1_epi64x(top as int64), 0x03));
		let lo: Four = { r0: v0, r1: s.v1, r2: s.v2, r3: s.v3, next: s.v4 };
		lo = passFour(lo, mask, zero);
		lo = passFour(lo, mask, zero);
		let hi: Five = { r0: lo.next, r1: s.v5, r2: s.v6, r3: s.v7, r4: s.v8 };
		hi = passFive(hi, mask, zero);
		hi = passFive(hi, mask, zero);
		const out = res as Ptr<V>;
		_mm256_storeu_si256(out, lo.r0);
		_mm256_storeu_si256(out + 1, lo.r1);
		_mm256_storeu_si256(out + 2, lo.r2);
		_mm256_storeu_si256(out + 3, lo.r3);
		_mm256_storeu_si256(out + 4, hi.r0);
		_mm256_storeu_si256(out + 5, hi.r1);
		_mm256_storeu_si256(out + 6, hi.r2);
		_mm256_storeu_si256(out + 7, hi.r3);
		_mm256_storeu_si256(out + 8, hi.r4);
		_mm256_storeu_si256(out + 9, zero);
		wipeBytes((low as Ptr<uint8>)[0..32]);
	}
	/**
	 * Entry `index` of a table of 32 entries of 40 32-bit digits, widened to 40 words, read with every entry scanned
	 * under an equality mask, so no address depends on a secret index.
	 */
	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"avx2\"))) $# $#$#")
	@checks(false)
	function gather(dst: Ptr<uint64>, table: Readonly<Ptr<uint32>>, index: uint32): void {
		const want = _mm256_set1_epi32(index);
		const zero = _mm256_setzero_si256();
		let g0 = zero;
		let g1 = zero;
		let g2 = zero;
		let g3 = zero;
		let g4 = zero;
		for (let k: uint32 = 0; k < 32; k++) {
			const hit = _mm256_cmpeq_epi32(_mm256_set1_epi32(k), want);
			const e = (table + ((k * 40) as int32)) as Readonly<Ptr<V>>;
			g0 = _mm256_or_si256(g0, _mm256_and_si256(_mm256_loadu_si256(e), hit));
			g1 = _mm256_or_si256(g1, _mm256_and_si256(_mm256_loadu_si256(e + 1), hit));
			g2 = _mm256_or_si256(g2, _mm256_and_si256(_mm256_loadu_si256(e + 2), hit));
			g3 = _mm256_or_si256(g3, _mm256_and_si256(_mm256_loadu_si256(e + 3), hit));
			g4 = _mm256_or_si256(g4, _mm256_and_si256(_mm256_loadu_si256(e + 4), hit));
		}
		const out = dst as Ptr<V>;
		_mm256_storeu_si256(out, _mm256_cvtepu32_epi64(_mm256_castsi256_si128(g0)));
		_mm256_storeu_si256(out + 1, _mm256_cvtepu32_epi64(_mm256_extracti128_si256(g0, 1)));
		_mm256_storeu_si256(out + 2, _mm256_cvtepu32_epi64(_mm256_castsi256_si128(g1)));
		_mm256_storeu_si256(out + 3, _mm256_cvtepu32_epi64(_mm256_extracti128_si256(g1, 1)));
		_mm256_storeu_si256(out + 4, _mm256_cvtepu32_epi64(_mm256_castsi256_si128(g2)));
		_mm256_storeu_si256(out + 5, _mm256_cvtepu32_epi64(_mm256_extracti128_si256(g2, 1)));
		_mm256_storeu_si256(out + 6, _mm256_cvtepu32_epi64(_mm256_castsi256_si128(g3)));
		_mm256_storeu_si256(out + 7, _mm256_cvtepu32_epi64(_mm256_extracti128_si256(g3, 1)));
		_mm256_storeu_si256(out + 8, _mm256_cvtepu32_epi64(_mm256_castsi256_si128(g4)));
		_mm256_storeu_si256(out + 9, _mm256_cvtepu32_epi64(_mm256_extracti128_si256(g4, 1)));
	}
}

const avx2Feature = 128;

/** True when the multiplication below may run: x86-64 with AVX2 and the portable code not forced. */
export function rsaAvx2Available(): boolean {
	when (amd64 || x86_64) {
		return (pureCpuFeatures() & avx2Feature) != 0;
	} else {
		return false;
	}
}

/** -1 / m mod 2^64 for an odd low word m0; its low 29 bits are what the multiplication uses. */
export function rsaAvx2K0(m0: uint64): uint64 {
	return rsaIfmaK0(m0);
}

/** The 40 words of digits of the 16 64-bit little-endian words `w`: 36 digits of 29 bits, then four zero words. */
@checks(false)
export function rsaAvx2ToDigits(dst: Ptr<uint64>, w: Readonly<Ptr<uint64>>): void {
	for (let k = 0; k < 36; k++) {
		const bit = digitBits * k;
		const word = bit >> 6;
		const shift = (bit & 63) as uint64;
		let v = w[word] >> shift;
		if (shift > 64 - digitBits && word + 1 < 16) v |= w[word + 1] << (64 - shift);
		dst[k] = v & digitMask;
	}
	for (let k = 36; k < 40; k++) dst[k] = 0;
}

/**
 * The 16 64-bit words of 36 digits `d` that may exceed 29 bits: every digit is added at its bit position with the
 * carries, and bits at or above 2^1024 are dropped, so pass a value below 2^1024.
 */
@checks(false)
export function rsaAvx2FromDigits(dst: Ptr<uint64>, d: Readonly<Ptr<uint64>>): void {
	let lo: uint64 = 0;
	let hi: uint64 = 0;
	let k = 0;
	for (let i = 0; i < 16; i++) {
		while (k < 36 && digitBits * k < 64 * (i + 1)) {
			const shift = (digitBits * k - 64 * i) as uint64;
			const part = d[k] << shift;
			const over = shift == 0 ? (0 as uint64) : d[k] >> (64 - shift);
			const sum = lo + part;
			hi += over + (((lo & part) | ((lo | part) & ~sum)) >> 63);
			lo = sum;
			k++;
		}
		dst[i] = lo;
		lo = hi;
		hi = 0;
	}
}

/**
 * res = a * b * 2^-1044 mod m, below 2 * m for a and b below 2 * m, on 40-word digit arrays; k0 is `rsaAvx2K0` of the
 * low word of m. res may alias a or b. Call only when `rsaAvx2Available()`.
 */
@checks(false)
export function rsaAvx2Amm(res: Ptr<uint64>, a: Readonly<Ptr<uint64>>, b: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, k0: uint64): void {
	when (amd64 || x86_64) {
		if (!rsaAvx2Available()) throw new Error("rsaAvx2Amm: AVX2 is not available");
		amm(res, a, b, m, k0);
	} else {
		throw new Error("rsaAvx2Amm: AVX2 is not available");
	}
}

const windowBits = 5;
const modulusBits = 1024;

// The `windowBits` bits of the 17 words `e` (the last one zero) from bit `bit`.
@checks(false)
function windowAt(e: Readonly<Ptr<uint64>>, bit: int32): uint32 {
	const chunk = bit >> 6;
	const shift = (bit & 63) as uint64;
	let v = e[chunk] >> shift;
	if (shift > 64 - windowBits) v ^= e[chunk + 1] << (64 - shift);
	return (v & 31) as uint32;
}

/** Entry `index` of the table: the 36 digits of `d` cut to 32 bits, which holds every digit a multiplication returns. */
@checks(false)
function scatter(table: Ptr<uint32>, d: Readonly<Ptr<uint64>>, index: int32): void {
	for (let k = 0; k < 40; k++) table[40 * index + k] = d[k] as uint32;
}

/** x - m when x >= m, else x, over 16 words: a borrow chain and a mask select. */
@checks(false)
function reduceOnceWords(x: Ptr<uint64>, m: Readonly<Ptr<uint64>>): void {
	let t: uint64[16] = [];
	let borrow: uint64 = 0;
	for (let j = 0; j < 16; j++) {
		const xj = x[j];
		const mj = m[j];
		const d = xj - mj - borrow;
		borrow = ((~xj & mj) | (~(xj ^ mj) & d)) >> 63;
		t[j] = d;
	}
	const keepX = valueBarrier64(0 - borrow);
	for (let j = 0; j < 16; j++) x[j] = (x[j] & keepX) | (t[j] & ~keepX);
	wipeBytes((t as Ptr<uint8>)[0..128]);
}

/**
 * res = base^exp mod m for one 1024-bit modulus, all values 16 little-endian 64-bit words, rr = 2^2048 mod m, k0 the
 * `rsaAvx2K0` of m. The exponent is walked over all 1024 bits whatever its value, in windows of 5 read from a table of
 * 32 powers by a scan of every entry. The first window holds the top 4 bits. Call with `rsaAvx2Available()` true.
 */
@checks(false)
export function rsaAvx2ModExp(res: Ptr<uint64>, base: Readonly<Ptr<uint64>>, exp: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint64>>, rr: Readonly<Ptr<uint64>>, k0: uint64): void {
	when (amd64 || x86_64) {
		if (!rsaAvx2Available()) throw new Error("rsaAvx2ModExp: AVX2 is not available");
		let md: uint64[40] = [];
		let a: uint64[40] = [];
		let x: uint64[40] = [];
		let r2: uint64[40] = [];
		let c: uint64[40] = [];
		let table: uint32[1280] = [];
		let expz: uint64[17] = [];
		let norm: uint64[16] = [];
		const mp = md as Ptr<uint64>;
		const ap = a as Ptr<uint64>;
		const xp = x as Ptr<uint64>;
		const rp = r2 as Ptr<uint64>;
		const cp = c as Ptr<uint64>;
		const tp = table as Ptr<uint32>;
		const ep = expz as Ptr<uint64>;
		rsaAvx2ToDigits(mp, m);
		rsaAvx2ToDigits(ap, base);
		rsaAvx2ToDigits(rp, rr);
		for (let j = 0; j < 16; j++) expz[j] = exp[j];
		// rr becomes 2^2088 = (2^1044)^2 mod m: amm(amm(rr, rr), 2^80) with the 29-bit R.
		amm(rp, rp, rp, mp, k0);
		c[2] = (1 as uint64) << 22;
		amm(rp, rp, cp, mp, k0);
		c[2] = 0;
		c[0] = 1;
		amm(xp, rp, cp, mp, k0);
		scatter(tp, xp, 0);
		amm(ap, ap, rp, mp, k0);
		scatter(tp, ap, 1);
		for (let i = 0; i < 40; i++) x[i] = a[i];
		for (let i = 2; i < 32; i++) {
			amm(xp, xp, ap, mp, k0);
			scatter(tp, xp, i);
		}
		let bit = modulusBits - modulusBits % windowBits;
		gather(xp, tp, windowAt(ep, bit));
		for (bit -= windowBits; bit >= 0; bit -= windowBits) {
			for (let s = 0; s < windowBits; s++) amm(xp, xp, xp, mp, k0);
			gather(ap, tp, windowAt(ep, bit));
			amm(xp, xp, ap, mp, k0);
		}
		amm(xp, xp, cp, mp, k0);
		rsaAvx2FromDigits(norm as Ptr<uint64>, xp);
		reduceOnceWords(norm as Ptr<uint64>, m);
		for (let j = 0; j < 16; j++) res[j] = norm[j];
		wipeBytes((md as Ptr<uint8>)[0..320]);
		wipeBytes((a as Ptr<uint8>)[0..320]);
		wipeBytes((x as Ptr<uint8>)[0..320]);
		wipeBytes((r2 as Ptr<uint8>)[0..320]);
		wipeBytes((table as Ptr<uint8>)[0..5120]);
		wipeBytes((expz as Ptr<uint8>)[0..136]);
		wipeBytes((norm as Ptr<uint8>)[0..128]);
	} else {
		throw new Error("rsaAvx2ModExp: AVX2 is not available");
	}
}

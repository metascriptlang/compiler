/**
 * Arithmetic modulo an odd 256- or 384-bit modulus in the Montgomery domain: word-by-word Montgomery
 * multiplication with one final conditional subtraction, and add, sub, opp, select and nonzero as
 * fiat-crypto's word-by-word code computes them. The native backend runs on 64-bit little-endian limbs
 * (R = 2^(64 * limbs)), with 128-bit sums from runtime/core/mulWide.h; JavaScript runs on 32-bit limbs
 * (R = 2^(32 * words)), and both give the same R = 2^256 or 2^384, so a Montgomery-form value has the
 * same number on both. Every operation runs the same sequence for every value, except `pow`, which
 * branches on its exponent, so the exponent must be public.
 */

import { declassify } from "./secret";

when (c) {
	import { valueBarrier64 } from "./secret";
	@include("runtime/core/mulWide.h");
	extern function mulHi64(a: uint64, b: uint64): uint64 from "msMulHi64";
	/** Type-generic overflow builtins: `sum` is `x + y`; the result is 1 when the sum wrapped, else 0. */
	extern function addOverflow(x: uint64, y: uint64, out sum: uint64): uint64 from "__builtin_add_overflow";
	extern function subOverflow(x: uint64, y: uint64, out diff: uint64): uint64 from "__builtin_sub_overflow";

	/** 6 limbs hold a 384-bit value; a 256-bit modulus uses the low 4 and keeps the rest zero. */
	export type Limbs = uint64[6];
	type Limb = uint64;
	/** A limb count as a type: each kernel instantiates once per count, so its loops have a constant trip count. */
	type SmallLimbs = uint64[4];
	type LargeLimbs = uint64[6];
	/** Scratch for a product: twice the limbs of the largest modulus, and a word of carry beyond. */
	type Wide = uint64[14];
	const smallLimbs: SmallLimbs = [0, 0, 0, 0];
	const largeLimbs: LargeLimbs = [0, 0, 0, 0, 0, 0];
	const limbBits = 64;
	const limbByteShift = 3;

	function emptyLimbs(): Limbs {
		return [0, 0, 0, 0, 0, 0];
	}

	function emptyWide(): Wide {
		return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
	}

	function limbCount(md: Readonly<Modulus>): int32 {
		return md.words >> 1;
	}

	function maskOf(flag: uint32): Limb {
		return (0 as uint64) - valueBarrier64(flag as uint64);
	}

	/** The plain limbs of a number given as 32-bit words, least significant first. */
	export function limbs(w: Readonly<uint32[12]>): Limbs {
		let out = zeroLimbs();
		for (let i = 0; i < 6; i++) out[i] = (w[2 * i] as uint64) | ((w[2 * i + 1] as uint64) << 32);
		return out;
	}

	/** The limbs as 64-bit words, whatever the backend's limb width. */
	export function words64(a: Limbs): uint64[6] {
		return a;
	}

	function nonzeroBit(acc: Limb): uint32 {
		return ((acc | ((0 as uint64) - acc)) >> 63) as uint32;
	}

	/** `x + y + carry` for a carry of 0 or 1; `carryOut` is that sum's carry. Clang folds a chain of these into add-with-carry. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function addCarry64(x: uint64, y: uint64, carry: uint64, out carryOut: uint64): uint64 {
		let sum: uint64 = 0;
		const first = addOverflow(x, y, sum);
		const second = addOverflow(sum, carry, sum);
		carryOut = first | second;
		return sum;
	}

	/** `x - y - borrow` for a borrow of 0 or 1; `borrowOut` is that difference's borrow. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function subBorrow64(x: uint64, y: uint64, borrow: uint64, out borrowOut: uint64): uint64 {
		let diff: uint64 = 0;
		const first = subOverflow(x, y, diff);
		const second = subOverflow(diff, borrow, diff);
		borrowOut = first | second;
		return diff;
	}

	/** 1 when `a` is below m, otherwise 0. */
	@inline
	function belowWords<W>(md: Readonly<Modulus>, a: Limbs, words: W): uint32 {
		const n = words.length;
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) subBorrow64(a[i], md.m[i], borrow, borrow);
		return borrow as uint32;
	}

	/** `t` minus m when that does not borrow past `top`, the bit above the low limbs; `t` is below 2m. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function subtractOnceBy<W>(m: Readonly<Limbs>, t: Limbs, top: uint64, words: W): Limbs {
		const n = words.length;
		let d = zeroLimbs();
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) d[i] = subBorrow64(t[i], m[i], borrow, borrow);
		return selectWords((((top - borrow) >> 63)) as uint32, d, t, words);
	}

	@inline
	function subtractOnce<W>(md: Readonly<Modulus>, t: Limbs, top: uint64, words: W): Limbs {
		return subtractOnceBy(md.m, t, top, words);
	}

	/**
	 * `t[at ..]` plus `x[from ..] * y`, the product's limb j landing on `t[at + j]`; returns the word above
	 * `t[at + n - 1]`. The products sum in one carry chain and then add into `t` in a second, each a run of
	 * add-with-carry instructions.
	 */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function macWords<W>(ref t: Wide, at: int32, x: Readonly<Limbs>, from: int32, y: uint64, words: W): uint64 {
		const n = words.length;
		let s = emptyLimbs();
		let high: uint64 = 0;
		let carry: uint64 = 0;
		for (let j = from; j < n; j++) {
			s[j] = addCarry64(x[j] * y, high, carry, carry);
			high = mulHi64(x[j], y);
		}
		const top = high + carry;
		carry = 0;
		for (let j = from; j < n; j++) t[at + j] = addCarry64(t[at + j], s[j], carry, carry);
		return top + carry;
	}

	/**
	 * Round `i` of the Montgomery product: the row `a * bi` and then the row of `m` that clears `t[i]`, both added at
	 * `t[i ..]`; the result so far is `t[i + 1 ..]`.
	 */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function mulRound<W>(ref t: Wide, m: Readonly<Limbs>, mPrime: uint64, a: Limbs, bi: uint64, i: int32, words: W): void {
		const n = words.length;
		let carry: uint64 = 0;
		t[i + n] = addCarry64(t[i + n], macWords(t, i, a, 0, bi, words), 0, carry);
		t[i + n + 1] = carry;
		t[i + n] = addCarry64(t[i + n], macWords(t, i, m, 0, t[i] * mPrime, words), 0, carry);
		t[i + n + 1] += carry;
	}

	/** Word-by-word Montgomery product. The rounds are written out because clang leaves a loop of rows rolled. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function mulBy<W>(m: Readonly<Limbs>, mPrime: uint64, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let t = emptyWide();
		mulRound(t, m, mPrime, a, b[0], 0, words);
		mulRound(t, m, mPrime, a, b[1], 1, words);
		mulRound(t, m, mPrime, a, b[2], 2, words);
		mulRound(t, m, mPrime, a, b[3], 3, words);
		if (n > 4) {
			mulRound(t, m, mPrime, a, b[4], 4, words);
			mulRound(t, m, mPrime, a, b[5], 5, words);
		}
		let low = zeroLimbs();
		for (let i = 0; i < n; i++) low[i] = t[n + i];
		return subtractOnceBy(m, low, t[2 * n], words);
	}

	/** The off-diagonal products of row `i` of a square, added at `t[2 * i + 1 ..]`; the word above lands on `t[i + n]`. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function crossRow<W>(ref t: Wide, a: Limbs, i: int32, words: W): void {
		const n = words.length;
		if (i + 1 < n) t[i + n] = macWords(t, i, a, i + 1, a[i], words);
	}

	/** Reduction round `i` of a double-width value: add the multiple of `m` that clears `t[i]`; `carry` carries between rounds. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function reduceRow<W>(ref t: Wide, m: Readonly<Limbs>, mPrime: uint64, i: int32, carry: uint64, words: W): uint64 {
		const n = words.length;
		let out: uint64 = 0;
		const top = macWords(t, i, m, 0, t[i] * mPrime, words);
		t[i + n] = addCarry64(t[i + n], top, carry, out);
		return out;
	}

	/** Limbs `2 * i` and `2 * i + 1` of the square: the off-diagonal sum doubled, plus `a[i]` squared. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function doubleAndSquare<W>(ref t: Wide, a: Limbs, i: int32, ref doubling: uint64, ref diagonal: uint64, words: W): void {
		const n = words.length;
		if (i < n) {
			const low = addCarry64(t[2 * i], t[2 * i], doubling, doubling);
			const high = addCarry64(t[2 * i + 1], t[2 * i + 1], doubling, doubling);
			t[2 * i] = addCarry64(low, a[i] * a[i], diagonal, diagonal);
			t[2 * i + 1] = addCarry64(high, mulHi64(a[i], a[i]), diagonal, diagonal);
		}
	}

	/**
	 * Montgomery square: the off-diagonal products once, doubled, plus the diagonal squares, then the
	 * reduction of the double-width result one limb at a time.
	 */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function squareBy<W>(m: Readonly<Limbs>, mPrime: uint64, a: Limbs, words: W): Limbs {
		const n = words.length;
		let t = emptyWide();
		crossRow(t, a, 0, words);
		crossRow(t, a, 1, words);
		crossRow(t, a, 2, words);
		crossRow(t, a, 3, words);
		crossRow(t, a, 4, words);
		let doubling: uint64 = 0;
		let diagonal: uint64 = 0;
		doubleAndSquare(t, a, 0, doubling, diagonal, words);
		doubleAndSquare(t, a, 1, doubling, diagonal, words);
		doubleAndSquare(t, a, 2, doubling, diagonal, words);
		doubleAndSquare(t, a, 3, doubling, diagonal, words);
		doubleAndSquare(t, a, 4, doubling, diagonal, words);
		doubleAndSquare(t, a, 5, doubling, diagonal, words);
		let carry: uint64 = 0;
		carry = reduceRow(t, m, mPrime, 0, 0, words);
		carry = reduceRow(t, m, mPrime, 1, carry, words);
		carry = reduceRow(t, m, mPrime, 2, carry, words);
		carry = reduceRow(t, m, mPrime, 3, carry, words);
		if (n > 4) {
			carry = reduceRow(t, m, mPrime, 4, carry, words);
			carry = reduceRow(t, m, mPrime, 5, carry, words);
		}
		let low = zeroLimbs();
		for (let i = 0; i < n; i++) low[i] = t[n + i];
		return subtractOnceBy(m, low, carry, words);
	}

	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function addBy<W>(m: Readonly<Limbs>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let s = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) s[i] = addCarry64(a[i], b[i], carry, carry);
		return subtractOnceBy(m, s, carry, words);
	}

	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function subBy<W>(m: Readonly<Limbs>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let d = zeroLimbs();
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) d[i] = subBorrow64(a[i], b[i], borrow, borrow);
		const mask = (0 as uint64) - valueBarrier64(borrow);
		let out = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) out[i] = addCarry64(d[i], m[i] & mask, carry, carry);
		return out;
	}

	/** `a / 2` modulo m, for an odd m: an odd `a` first takes m, so the sum is even; the carry out becomes the top bit. */
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline
	function halfBy<W>(m: Readonly<Limbs>, a: Limbs, words: W): Limbs {
		const n = words.length;
		const mask = (0 as uint64) - valueBarrier64(a[0] & 1);
		let t = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) t[i] = addCarry64(a[i], m[i] & mask, carry, carry);
		let out = zeroLimbs();
		for (let i = 0; i < n - 1; i++) out[i] = (t[i] >> 1) | (t[i + 1] << 63);
		out[n - 1] = (t[n - 1] >> 1) | (carry << 63);
		return out;
	}

	@inline
	function mulWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		return mulBy(md.m, md.mPrime, a, b, words);
	}

	@inline
	function squareWords<W>(md: Readonly<Modulus>, a: Limbs, words: W): Limbs {
		return squareBy(md.m, md.mPrime, a, words);
	}

	@inline
	function addWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		return addBy(md.m, a, b, words);
	}

	@inline
	function subWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		return subBy(md.m, a, b, words);
	}

	@inline
	function halfWords<W>(md: Readonly<Modulus>, a: Limbs, words: W): Limbs {
		return halfBy(md.m, a, words);
	}

	/** Whether the modulus is the P-256 field prime, whose limbs are literals below. */
	function isP256(md: Readonly<Modulus>): boolean {
		return md.p256;
	}

	function p256Limbs(m: Limbs): boolean {
		return m[0] == p256M0 && m[1] == p256M1 && m[2] == 0 && m[3] == p256M3 && m[4] == 0 && m[5] == 0;
	}

	const p256M0: uint64 = 0xffffffffffffffff;
	const p256M1: uint64 = 0xffffffff;
	const p256M3: uint64 = 0xffffffff00000001;

	/** The P-256 prime as literal limbs, so its zero limb and -p^-1 = 1 fold away in the kernels. */
	@inline
	function p256Prime(): Limbs {
		return [p256M0, p256M1, 0, p256M3, 0, 0];
	}

	function mulP256(a: Limbs, b: Limbs): Limbs {
		return mulBy(p256Prime(), 1, a, b, smallLimbs);
	}

	function squareP256(a: Limbs): Limbs {
		return squareBy(p256Prime(), 1, a, smallLimbs);
	}

	function addP256(a: Limbs, b: Limbs): Limbs {
		return addBy(p256Prime(), a, b, smallLimbs);
	}

	function subP256(a: Limbs, b: Limbs): Limbs {
		return subBy(p256Prime(), a, b, smallLimbs);
	}

	function halfP256(a: Limbs): Limbs {
		return halfBy(p256Prime(), a, smallLimbs);
	}
} else {
	import { valueBarrier } from "./secret";

	/** 12 limbs hold a 384-bit value; a 256-bit modulus uses the low 8 and keeps the rest zero. */
	export type Limbs = uint32[12];
	type Limb = uint32;
	/**
	 * A limb count as a type: each kernel instantiates once per count, so its loops have a constant trip
	 * count even where clang does not inline it (arm64 left an int count's loops rolled, 2-2.6x slower).
	 */
	type SmallLimbs = uint32[8];
	type LargeLimbs = uint32[12];
	const smallLimbs: SmallLimbs = [0, 0, 0, 0, 0, 0, 0, 0];
	const largeLimbs: LargeLimbs = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
	const limbBits = 32;
	const limbByteShift = 2;

	function emptyLimbs(): Limbs {
		return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
	}

	function limbCount(md: Readonly<Modulus>): int32 {
		return md.words;
	}

	function isP256(md: Readonly<Modulus>): boolean {
		return false;
	}

	function p256Limbs(m: Limbs): boolean {
		return false;
	}

	function mulP256(a: Limbs, b: Limbs): Limbs {
		throw new Error("montgomery: the P-256 kernels are native only");
	}

	function squareP256(a: Limbs): Limbs {
		throw new Error("montgomery: the P-256 kernels are native only");
	}

	function addP256(a: Limbs, b: Limbs): Limbs {
		throw new Error("montgomery: the P-256 kernels are native only");
	}

	function subP256(a: Limbs, b: Limbs): Limbs {
		throw new Error("montgomery: the P-256 kernels are native only");
	}

	function halfP256(a: Limbs): Limbs {
		throw new Error("montgomery: the P-256 kernels are native only");
	}

	function maskOf(flag: uint32): Limb {
		return (0 as uint32) - valueBarrier(flag);
	}

	export function limbs(w: Readonly<uint32[12]>): Limbs {
		let out = zeroLimbs();
		for (let i = 0; i < 12; i++) out[i] = w[i];
		return out;
	}

	export function words64(a: Limbs): uint64[6] {
		let out: uint64[6] = [0, 0, 0, 0, 0, 0];
		for (let i = 0; i < 6; i++) out[i] = (a[2 * i] as uint64) | ((a[2 * i + 1] as uint64) << 32);
		return out;
	}

	function nonzeroBit(acc: Limb): uint32 {
		return (((acc as uint64) + 0xffffffff) >> 32) as uint32;
	}

	/** 1 when `a` is below m, otherwise 0. */
	@inline
	function belowWords<W>(md: Readonly<Modulus>, a: Limbs, words: W): uint32 {
		const n = words.length;
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const x = (a[i] as uint64) - (md.m[i] as uint64) - borrow;
			borrow = x >> 63;
		}
		return borrow as uint32;
	}

	/** `t` minus m when that does not borrow past `top`, the bit above the low limbs; `t` is below 2m. */
	@inline
	function subtractOnce<W>(md: Readonly<Modulus>, t: Limbs, top: uint32, words: W): Limbs {
		const n = words.length;
		let d = zeroLimbs();
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const x = (t[i] as uint64) - (md.m[i] as uint64) - borrow;
			d[i] = x as uint32;
			borrow = x >> 63;
		}
		return selectWords((((top as uint64) - borrow) >> 63) as uint32, d, t, words);
	}

	@inline
	function mulWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let t: uint32[14] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		for (let i = 0; i < n; i++) {
			const bi = b[i] as uint64;
			let carry: uint64 = 0;
			for (let j = 0; j < n; j++) {
				const x = (t[j] as uint64) + (a[j] as uint64) * bi + carry;
				t[j] = x as uint32;
				carry = x >> 32;
			}
			const high = (t[n] as uint64) + carry;
			t[n] = high as uint32;
			t[n + 1] = (high >> 32) as uint32;
			const q = (t[0] * md.mPrime) as uint64;
			let x = (t[0] as uint64) + q * (md.m[0] as uint64);
			carry = x >> 32;
			for (let j = 1; j < n; j++) {
				x = (t[j] as uint64) + q * (md.m[j] as uint64) + carry;
				t[j - 1] = x as uint32;
				carry = x >> 32;
			}
			x = (t[n] as uint64) + carry;
			t[n - 1] = x as uint32;
			t[n] = t[n + 1] + ((x >> 32) as uint32);
		}
		let low = zeroLimbs();
		for (let i = 0; i < n; i++) low[i] = t[i];
		return subtractOnce(md, low, t[n], words);
	}

	@inline
	function squareWords<W>(md: Readonly<Modulus>, a: Limbs, words: W): Limbs {
		return mulWords(md, a, a, words);
	}

	@inline
	function addWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let s = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const x = (a[i] as uint64) + (b[i] as uint64) + carry;
			s[i] = x as uint32;
			carry = x >> 32;
		}
		return subtractOnce(md, s, carry as uint32, words);
	}

	@inline
	function subWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let d = zeroLimbs();
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const x = (a[i] as uint64) - (b[i] as uint64) - borrow;
			d[i] = x as uint32;
			borrow = x >> 63;
		}
		const mask = (0 as uint32) - valueBarrier(borrow as uint32);
		let out = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const x = (d[i] as uint64) + ((md.m[i] & mask) as uint64) + carry;
			out[i] = x as uint32;
			carry = x >> 32;
		}
		return out;
	}

	@inline
	function halfWords<W>(md: Readonly<Modulus>, a: Limbs, words: W): Limbs {
		const n = words.length;
		const mask = (0 as uint32) - valueBarrier(a[0] & 1);
		let t = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const x = (a[i] as uint64) + ((md.m[i] & mask) as uint64) + carry;
			t[i] = x as uint32;
			carry = x >> 32;
		}
		let out = zeroLimbs();
		for (let i = 0; i < n - 1; i++) out[i] = ((((t[i] as uint64) >> 1) | ((t[i + 1] as uint64) << 31)) & 0xffffffff) as uint32;
		out[n - 1] = ((((t[n - 1] as uint64) >> 1) | (carry << 31)) & 0xffffffff) as uint32;
		return out;
	}
}

export struct Modulus {
	/** The size in 32-bit words, 8 or 12, on every backend. */
	words: int32;
	m: Limbs;
	/** Whether m is the P-256 field prime and the native backend takes its straight-line kernels. */
	p256: boolean;
	/** -m^-1 mod 2^limbBits. */
	mPrime: Limb;
	/** R^2 mod m: multiplying by it enters the Montgomery domain. */
	r2: Limbs;
	/** R mod m, the Montgomery form of 1. */
	one: Limbs;
	/** m - 2, the inversion exponent. */
	invExp: Limbs;
}

export struct CurveMath {
	field: Modulus;
	order: Modulus;
	/** The curve's b, Montgomery form. */
	b: Limbs;
	/** The base point, Montgomery form. */
	gx: Limbs;
	gy: Limbs;
	/** (p + 1) / 4: both primes are 3 mod 4. */
	sqrtExp: Limbs;
	/** (p - 1) / 2, the Legendre exponent. */
	squareExp: Limbs;
}

export function zeroLimbs(): Limbs {
	return emptyLimbs();
}

/** The modulus whose numbers are given as 32-bit words, least significant first; m must be odd. */
export function modulus(
	words: int32,
	m: Readonly<uint32[12]>,
	r2: Readonly<uint32[12]>,
	one: Readonly<uint32[12]>,
	invExp: Readonly<uint32[12]>,
): Modulus {
	const m0 = limbs(m)[0];
	let inv = m0;
	for (let i = 0; i < 6; i++) inv *= (2 as Limb) - m0 * inv;
	return {
		words, m: limbs(m), p256: p256Limbs(limbs(m)), mPrime: (0 as Limb) - inv, r2: limbs(r2), one: limbs(one), invExp: limbs(invExp),
	};
}

/** `a` when `flag` is 0, `b` when it is 1, without a branch. */
export function select(md: Readonly<Modulus>, flag: uint32, a: Limbs, b: Limbs): Limbs {
	return md.words == 8 ? selectWords(flag, a, b, smallLimbs) : selectWords(flag, a, b, largeLimbs);
}

@inline
function selectWords<W>(flag: uint32, a: Limbs, b: Limbs, words: W): Limbs {
	const n = words.length;
	const mask = maskOf(flag);
	let out = zeroLimbs();
	for (let i = 0; i < n; i++) out[i] = (a[i] & ~mask) | (b[i] & mask);
	return out;
}

/** 0 for zero, 1 otherwise. */
export function nonzero(md: Readonly<Modulus>, a: Limbs): uint32 {
	let acc: Limb = 0;
	for (let i = 0; i < limbCount(md); i++) acc |= a[i];
	return nonzeroBit(acc);
}

export function mul(md: Readonly<Modulus>, a: Limbs, b: Limbs): Limbs {
	if (isP256(md)) return mulP256(a, b);
	return md.words == 8 ? mulWords(md, a, b, smallLimbs) : mulWords(md, a, b, largeLimbs);
}

export function square(md: Readonly<Modulus>, a: Limbs): Limbs {
	if (isP256(md)) return squareP256(a);
	return md.words == 8 ? squareWords(md, a, smallLimbs) : squareWords(md, a, largeLimbs);
}

export function add(md: Readonly<Modulus>, a: Limbs, b: Limbs): Limbs {
	if (isP256(md)) return addP256(a, b);
	return md.words == 8 ? addWords(md, a, b, smallLimbs) : addWords(md, a, b, largeLimbs);
}

export function sub(md: Readonly<Modulus>, a: Limbs, b: Limbs): Limbs {
	if (isP256(md)) return subP256(a, b);
	return md.words == 8 ? subWords(md, a, b, smallLimbs) : subWords(md, a, b, largeLimbs);
}

/** `a / 2`: the number whose double is `a`. */
export function half(md: Readonly<Modulus>, a: Limbs): Limbs {
	if (isP256(md)) return halfP256(a);
	return md.words == 8 ? halfWords(md, a, smallLimbs) : halfWords(md, a, largeLimbs);
}

export function opp(md: Readonly<Modulus>, a: Limbs): Limbs {
	return sub(md, zeroLimbs(), a);
}

export function equal(md: Readonly<Modulus>, a: Limbs, b: Limbs): boolean {
	return nonzero(md, sub(md, a, b)) == 0;
}

export function toMontgomery(md: Readonly<Modulus>, a: Limbs): Limbs {
	return mul(md, a, md.r2);
}

export function fromMontgomery(md: Readonly<Modulus>, a: Limbs): Limbs {
	let unit = zeroLimbs();
	unit[0] = 1;
	return mul(md, a, unit);
}

/** a^e for a public exponent `e` (plain limbs), four bits at a time from the top. */
export function pow(md: Readonly<Modulus>, a: Limbs, e: Limbs): Limbs {
	const table: Limbs[] = [md.one, a];
	for (let i = 2; i < 16; i++) table.push(mul(md, table[i - 1], a));
	let r: Limbs = md.one;
	for (let i = limbCount(md) - 1; i >= 0; i--) {
		for (let shift = limbBits - 4; shift >= 0; shift -= 4) {
			r = square(md, square(md, square(md, square(md, r))));
			const nibble = ((e[i] >> (shift as Limb)) & 15) as int32;
			if (nibble != 0) r = mul(md, r, table[nibble]);
		}
	}
	return r;
}

/** a^-1, and 0 for 0. */
export function invert(md: Readonly<Modulus>, a: Limbs): Limbs {
	return pow(md, a, md.invExp);
}

function load(md: Readonly<Modulus>, bytes: Readonly<uint8[]>, from: int32): Limbs {
	if ((md.words != 8 && md.words != 12) || from < 0 ||
		from > bytes.length || 4 * md.words > bytes.length - from) {
		throw new Error("montgomery.load: invalid span");
	}
	let out = zeroLimbs();
	const size = 4 * md.words;
	const inLimb = (1 << limbByteShift) - 1;
	for (let i = 0; i < size; i++) {
		const at = size - 1 - i;
		out[at >> limbByteShift] |= (bytes[from + i] as Limb) << (((at & inLimb) * 8) as Limb);
	}
	return out;
}

/** Big-endian bytes, `4 * words` of them, as plain limbs; null when the value is not below m. */
export function fromBytes(md: Readonly<Modulus>, bytes: Readonly<uint8[]>, from: int32): Limbs | null {
	const out = load(md, bytes, from);
	const below = md.words == 8 ? belowWords(md, out, smallLimbs) : belowWords(md, out, largeLimbs);
	return declassify(below) == 1 ? out : null;
}

/** Big-endian bytes, `4 * words` of them, reduced by one subtraction, so exact when m > 2^(32 * words - 1). */
export function reduceBytes(md: Readonly<Modulus>, bytes: Readonly<uint8[]>, from: int32): Limbs {
	const t = load(md, bytes, from);
	return md.words == 8 ? subtractOnce(md, t, 0, smallLimbs) : subtractOnce(md, t, 0, largeLimbs);
}

/** Plain limbs as `4 * words` big-endian bytes. */
export function toBytes(md: Readonly<Modulus>, a: Limbs): uint8[] {
	const size = 4 * md.words;
	const inLimb = (1 << limbByteShift) - 1;
	const out = new Array<uint8>(size);
	for (let i = 0; i < size; i++) {
		const at = size - 1 - i;
		out[i] = (a[at >> limbByteShift] >> (((at & inLimb) * 8) as Limb)) as uint8;
	}
	return out;
}

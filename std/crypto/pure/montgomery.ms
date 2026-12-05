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
	/** The high word of the 128-bit `hi:lo + a * b`; its low word is `lo + a * b`. */
	extern function mulAddHi64(hi: uint64, lo: uint64, a: uint64, b: uint64): uint64 from "msMulAddHi64";

	/** 6 limbs hold a 384-bit value; a 256-bit modulus uses the low 4 and keeps the rest zero. */
	export type Limbs = uint64[6];
	type Limb = uint64;
	/** A limb count as a type: each kernel instantiates once per count, so its loops have a constant trip count. */
	type SmallLimbs = uint64[4];
	type LargeLimbs = uint64[6];
	const smallLimbs: SmallLimbs = [0, 0, 0, 0];
	const largeLimbs: LargeLimbs = [0, 0, 0, 0, 0, 0];
	const limbBits = 64;
	const limbByteShift = 3;

	function emptyLimbs(): Limbs {
		return [0, 0, 0, 0, 0, 0];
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

	/** The borrow out of `x - y - borrow`, for a borrow of 0 or 1; `diff` is that difference. */
	function borrowOut(x: uint64, y: uint64, diff: uint64): uint64 {
		return ((~x & y) | (~(x ^ y) & diff)) >> 63;
	}

	/** The carry out of `x + y + carry`, for a carry of 0 or 1; `sum` is that sum. */
	function carryOut(x: uint64, y: uint64, sum: uint64): uint64 {
		return ((x & y) | ((x | y) & ~sum)) >> 63;
	}

	/** 1 when `a` is below m, otherwise 0. */
	@inline
	function belowWords<W>(md: Readonly<Modulus>, a: Limbs, words: W): uint32 {
		const n = words.length;
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const diff = a[i] - md.m[i] - borrow;
			borrow = borrowOut(a[i], md.m[i], diff);
		}
		return borrow as uint32;
	}

	/** `t` minus m when that does not borrow past `top`, the bit above the low limbs; `t` is below 2m. */
	@inline
	function subtractOnce<W>(md: Readonly<Modulus>, t: Limbs, top: uint64, words: W): Limbs {
		const n = words.length;
		let d = zeroLimbs();
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const diff = t[i] - md.m[i] - borrow;
			borrow = borrowOut(t[i], md.m[i], diff);
			d[i] = diff;
		}
		return selectWords((((top - borrow) >> 63)) as uint32, d, t, words);
	}

	@inline
	function mulWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let t: uint64[8] = [0, 0, 0, 0, 0, 0, 0, 0];
		for (let i = 0; i < n; i++) {
			const bi = b[i];
			let carry: uint64 = 0;
			for (let j = 0; j < n; j++) {
				const lo = t[j] + a[j] * bi;
				const hi = mulAddHi64(mulAddHi64(0, t[j], a[j], bi), lo, 1, carry);
				t[j] = lo + carry;
				carry = hi;
			}
			const high = t[n] + carry;
			t[n + 1] = carryOut(t[n], carry, high);
			t[n] = high;
			const q = t[0] * md.mPrime;
			carry = mulAddHi64(0, t[0], q, md.m[0]);
			for (let j = 1; j < n; j++) {
				const lo = t[j] + q * md.m[j];
				const hi = mulAddHi64(mulAddHi64(0, t[j], q, md.m[j]), lo, 1, carry);
				t[j - 1] = lo + carry;
				carry = hi;
			}
			const sum = t[n] + carry;
			t[n - 1] = sum;
			t[n] = t[n + 1] + carryOut(t[n], carry, sum);
		}
		let low = zeroLimbs();
		for (let i = 0; i < n; i++) low[i] = t[i];
		return subtractOnce(md, low, t[n], words);
	}

	@inline
	function addWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let s = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const sum = a[i] + b[i] + carry;
			carry = carryOut(a[i], b[i], sum);
			s[i] = sum;
		}
		return subtractOnce(md, s, carry, words);
	}

	@inline
	function subWords<W>(md: Readonly<Modulus>, a: Limbs, b: Limbs, words: W): Limbs {
		const n = words.length;
		let d = zeroLimbs();
		let borrow: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const diff = a[i] - b[i] - borrow;
			borrow = borrowOut(a[i], b[i], diff);
			d[i] = diff;
		}
		const mask = (0 as uint64) - valueBarrier64(borrow);
		let out = zeroLimbs();
		let carry: uint64 = 0;
		for (let i = 0; i < n; i++) {
			const addend = md.m[i] & mask;
			const sum = d[i] + addend + carry;
			carry = carryOut(d[i], addend, sum);
			out[i] = sum;
		}
		return out;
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

	/** The carry out of `x + y + carry`, one 128-bit sum at a time, for a carry of 0 or 1. */
	@inline
	function carry3(x: uint64, y: uint64, c: uint64): uint64 {
		return mulAddHi64(mulAddHi64(0, x, 1, y), x + y, 1, c);
	}

	@inline
	function borrow3(x: uint64, y: uint64, borrow: uint64): uint64 {
		return 1 - carry3(x, ~y, 1 - borrow);
	}

	/** Five limbs of a running Montgomery product, kept in registers. */
	struct P256Row {
		t0: uint64;
		t1: uint64;
		t2: uint64;
		t3: uint64;
		t4: uint64;
	}

	/**
	 * One word of the product: r + ai * b, then divided by 2^64 modulo p. The prime's limbs are literals and
	 * -p^-1 is 1, so the quotient digit is the low limb itself and the zero limb of p costs nothing.
	 */
	@inline
	function p256Row(ai: uint64, b: Readonly<Limbs>, r: P256Row): P256Row {
		const l0 = r.t0 + ai * b[0];
		let c = mulAddHi64(0, r.t0, ai, b[0]);
		const l1 = r.t1 + ai * b[1];
		const s1 = l1 + c;
		c = mulAddHi64(mulAddHi64(0, r.t1, ai, b[1]), l1, 1, c);
		const l2 = r.t2 + ai * b[2];
		const s2 = l2 + c;
		c = mulAddHi64(mulAddHi64(0, r.t2, ai, b[2]), l2, 1, c);
		const l3 = r.t3 + ai * b[3];
		const s3 = l3 + c;
		c = mulAddHi64(mulAddHi64(0, r.t3, ai, b[3]), l3, 1, c);
		const s4 = r.t4 + c;
		const s5 = carryOut(r.t4, c, s4);
		const q = l0;
		let k = mulAddHi64(0, l0, q, p256M0);
		const m1 = s1 + q * p256M1;
		const u0 = m1 + k;
		k = mulAddHi64(mulAddHi64(0, s1, q, p256M1), m1, 1, k);
		const u1 = s2 + k;
		k = carryOut(s2, k, u1);
		const m3 = s3 + q * p256M3;
		const u2 = m3 + k;
		k = mulAddHi64(mulAddHi64(0, s3, q, p256M3), m3, 1, k);
		const u3 = s4 + k;
		k = carryOut(s4, k, u3);
		return { t0: u0, t1: u1, t2: u2, t3: u3, t4: s5 + k };
	}

	/** `r` minus p when that does not borrow past the fifth limb, copied out in one pass. */
	@inline
	function p256Finish(r: P256Row): Limbs {
		const d0 = r.t0 - p256M0;
		let borrow = borrowOut(r.t0, p256M0, d0);
		const d1 = r.t1 - p256M1 - borrow;
		borrow = borrowOut(r.t1, p256M1, d1);
		const d2 = r.t2 - borrow;
		borrow = borrowOut(r.t2, 0, d2);
		const d3 = r.t3 - p256M3 - borrow;
		borrow = borrowOut(r.t3, p256M3, d3);
		const mask = (0 as uint64) - valueBarrier64((r.t4 - borrow) >> 63);
		return [
			(d0 & ~mask) | (r.t0 & mask), (d1 & ~mask) | (r.t1 & mask),
			(d2 & ~mask) | (r.t2 & mask), (d3 & ~mask) | (r.t3 & mask), 0, 0,
		];
	}

	function mulP256(a: Readonly<Limbs>, b: Readonly<Limbs>): Limbs {
		let r: P256Row = { t0: 0, t1: 0, t2: 0, t3: 0, t4: 0 };
		r = p256Row(a[0], b, r);
		r = p256Row(a[1], b, r);
		r = p256Row(a[2], b, r);
		r = p256Row(a[3], b, r);
		return p256Finish(r);
	}

	function addP256(a: Readonly<Limbs>, b: Readonly<Limbs>): Limbs {
		const s0 = a[0] + b[0];
		let c = carryOut(a[0], b[0], s0);
		const s1 = a[1] + b[1] + c;
		c = carryOut(a[1], b[1], s1);
		const s2 = a[2] + b[2] + c;
		c = carryOut(a[2], b[2], s2);
		const s3 = a[3] + b[3] + c;
		c = carryOut(a[3], b[3], s3);
		return p256Finish({ t0: s0, t1: s1, t2: s2, t3: s3, t4: c });
	}

	function subP256(a: Readonly<Limbs>, b: Readonly<Limbs>): Limbs {
		const d0 = a[0] - b[0];
		let borrow = borrow3(a[0], b[0], 0);
		const d1 = a[1] - b[1] - borrow;
		borrow = borrow3(a[1], b[1], borrow);
		const d2 = a[2] - b[2] - borrow;
		borrow = borrow3(a[2], b[2], borrow);
		const d3 = a[3] - b[3] - borrow;
		borrow = borrow3(a[3], b[3], borrow);
		const mask = (0 as uint64) - valueBarrier64(borrow);
		const o0 = d0 + (p256M0 & mask);
		let c = mulAddHi64(0, d0, 1, p256M0 & mask);
		const o1 = d1 + (p256M1 & mask) + c;
		c = carry3(d1, p256M1 & mask, c);
		const o2 = d2 + c;
		c = mulAddHi64(0, d2, 1, c);
		const o3 = d3 + (p256M3 & mask) + c;
		return [o0, o1, o2, o3, 0, 0];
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

	function addP256(a: Limbs, b: Limbs): Limbs {
		throw new Error("montgomery: the P-256 kernels are native only");
	}

	function subP256(a: Limbs, b: Limbs): Limbs {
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
	return mul(md, a, a);
}

export function add(md: Readonly<Modulus>, a: Limbs, b: Limbs): Limbs {
	if (isP256(md)) return addP256(a, b);
	return md.words == 8 ? addWords(md, a, b, smallLimbs) : addWords(md, a, b, largeLimbs);
}

export function sub(md: Readonly<Modulus>, a: Limbs, b: Limbs): Limbs {
	if (isP256(md)) return subP256(a, b);
	return md.words == 8 ? subWords(md, a, b, smallLimbs) : subWords(md, a, b, largeLimbs);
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

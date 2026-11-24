/**
 * GF(2^255 - 19) in five 51-bit limbs, after Go's crypto/internal/edwards25519/field (fe.go and fe_generic.go,
 * go1.22.2, BSD-3-Clause, see LICENSE.go): a limb product is a low and a high 64-bit word, the reduction by 19 is
 * folded into the multiplication, and one carry pass follows it. The high word comes from runtime/core/mulWide.h on C.
 *
 * Every exported element is tight, its limbs below 2^52, except the results of feAddLoose and feSubLoose, below 2^53,
 * which are valid only as operands of feMul, feSqr and feMul121666.
 */
import { valueBarrier64 } from "./secret";

when (c) {
	@include("runtime/core/mulWide.h");
	extern function mulHi64(a: uint64, b: uint64): uint64 from "msMulHi64";
} else {
	function mulHi64(a: uint64, b: uint64): uint64 {
		const aLo = a & 0xffffffff;
		const aHi = a >> 32;
		const bLo = b & 0xffffffff;
		const bHi = b >> 32;
		const mid1 = aHi * bLo + ((aLo * bLo) >> 32);
		const mid2 = aLo * bHi + (mid1 & 0xffffffff);
		return aHi * bHi + (mid1 >> 32) + (mid2 >> 32);
	}
}

export type Fe = uint64[5];

const mask51: uint64 = 0x7ffffffffffff;

export const feZero: Fe = [0, 0, 0, 0, 0];
export const feOne: Fe = [1, 0, 0, 0, 0];
/** The curve constant d = -121665/121666. */
export const feEdwardsD: Fe = [929955233495203, 466365720129213, 1662059464998953, 2033849074728123, 1442794654840575];
/** 2d. */
export const feEdwardsD2: Fe = [1859910466990425, 932731440258426, 1072319116312658, 1815898335770999, 633789495995903];
/** A square root of -1. */
export const feSqrtMinusOne: Fe = [1718705420411056, 234908883556509, 2233514472574048, 2117202627021982, 765476049583133];

/** The carry out of `a + b`, which wrapped to `sum`, without a comparison the compiler could branch on. */
@inline
function carryOf(a: uint64, b: uint64, sum: uint64): uint64 {
	return ((a & b) | ((a | b) & ~sum)) >> 63;
}

/** Brings every limb below 2^52; the carry out of the top limb comes back into the lowest times 19. */
function carry(v: Fe): Fe {
	return [
		(v[0] & mask51) + (v[4] >> 51) * 19,
		(v[1] & mask51) + (v[0] >> 51),
		(v[2] & mask51) + (v[1] >> 51),
		(v[3] & mask51) + (v[2] >> 51),
		(v[4] & mask51) + (v[3] >> 51),
	];
}

/** The one representative below P, each limb below 2^51. */
function reduce(a: Fe): Fe {
	const v = carry(a);
	let c = (v[0] + 19) >> 51;
	c = (v[1] + c) >> 51;
	c = (v[2] + c) >> 51;
	c = (v[3] + c) >> 51;
	c = (v[4] + c) >> 51;
	const l0 = v[0] + 19 * c;
	const l1 = v[1] + (l0 >> 51);
	const l2 = v[2] + (l1 >> 51);
	const l3 = v[3] + (l2 >> 51);
	const l4 = v[4] + (l3 >> 51);
	return [l0 & mask51, l1 & mask51, l2 & mask51, l3 & mask51, l4 & mask51];
}

function load64(bytes: Readonly<uint8[]>, at: int32): uint64 {
	let word: uint64 = 0;
	for (let i = 0; i < 8; i++) word = word | ((bytes[at + i] as uint64) << ((8 * i) as uint64));
	return word;
}

/** The 32 bytes at `from`, little-endian, bit 255 ignored; a value at or above P is accepted and reduced. */
export function feFromBytes(bytes: Readonly<uint8[]>, from: int32): Fe {
	return [
		load64(bytes, from) & mask51,
		(load64(bytes, from + 6) >> 3) & mask51,
		(load64(bytes, from + 12) >> 6) & mask51,
		(load64(bytes, from + 19) >> 1) & mask51,
		(load64(bytes, from + 24) >> 12) & mask51,
	];
}

/** The canonical little-endian encoding, below P. */
export function feToBytes(a: Fe): uint8[] {
	const t = reduce(a);
	const out = new Array<uint8>(32);
	for (let limb = 0; limb < 5; limb++) {
		const bit = 51 * limb;
		const word = t[limb] << ((bit & 7) as uint64);
		const at = bit >> 3;
		for (let i = 0; i < 8 && at + i < 32; i++) {
			out[at + i] = out[at + i] | (((word >> ((8 * i) as uint64)) & 0xff) as uint8);
		}
	}
	return out;
}

export function feAdd(a: Fe, b: Fe): Fe {
	return carry(feAddLoose(a, b));
}

export function feSub(a: Fe, b: Fe): Fe {
	return carry(feSubLoose(a, b));
}

/** a + b left loose: valid only as an operand of feMul, feSqr or feMul121666. */
export function feAddLoose(a: Fe, b: Fe): Fe {
	return [a[0] + b[0], a[1] + b[1], a[2] + b[2], a[3] + b[3], a[4] + b[4]];
}

/** a - b left loose, as a + 2P - b so no limb goes below zero: valid only as an operand of feMul, feSqr or feMul121666. */
export function feSubLoose(a: Fe, b: Fe): Fe {
	return [
		(a[0] + 0xfffffffffffda) - b[0],
		(a[1] + 0xffffffffffffe) - b[1],
		(a[2] + 0xffffffffffffe) - b[2],
		(a[3] + 0xffffffffffffe) - b[3],
		(a[4] + 0xffffffffffffe) - b[4],
	];
}

export function feNeg(a: Fe): Fe {
	return feSub(feZero, a);
}

export function feMul(a: Fe, b: Fe): Fe {
	const a0 = a[0];
	const a1 = a[1];
	const a2 = a[2];
	const a3 = a[3];
	const a4 = a[4];
	const b0 = b[0];
	const b1 = b[1];
	const b2 = b[2];
	const b3 = b[3];
	const b4 = b[4];
	const a1x19 = a1 * 19;
	const a2x19 = a2 * 19;
	const a3x19 = a3 * 19;
	const a4x19 = a4 * 19;
	let lo0 = a0 * b0;
	let hi0 = mulHi64(a0, b0);
	const p01 = a1x19 * b4;
	const s01 = lo0 + p01;
	hi0 = hi0 + mulHi64(a1x19, b4) + carryOf(lo0, p01, s01);
	lo0 = s01;
	const p02 = a2x19 * b3;
	const s02 = lo0 + p02;
	hi0 = hi0 + mulHi64(a2x19, b3) + carryOf(lo0, p02, s02);
	lo0 = s02;
	const p03 = a3x19 * b2;
	const s03 = lo0 + p03;
	hi0 = hi0 + mulHi64(a3x19, b2) + carryOf(lo0, p03, s03);
	lo0 = s03;
	const p04 = a4x19 * b1;
	const s04 = lo0 + p04;
	hi0 = hi0 + mulHi64(a4x19, b1) + carryOf(lo0, p04, s04);
	lo0 = s04;
	let lo1 = a0 * b1;
	let hi1 = mulHi64(a0, b1);
	const p11 = a1 * b0;
	const s11 = lo1 + p11;
	hi1 = hi1 + mulHi64(a1, b0) + carryOf(lo1, p11, s11);
	lo1 = s11;
	const p12 = a2x19 * b4;
	const s12 = lo1 + p12;
	hi1 = hi1 + mulHi64(a2x19, b4) + carryOf(lo1, p12, s12);
	lo1 = s12;
	const p13 = a3x19 * b3;
	const s13 = lo1 + p13;
	hi1 = hi1 + mulHi64(a3x19, b3) + carryOf(lo1, p13, s13);
	lo1 = s13;
	const p14 = a4x19 * b2;
	const s14 = lo1 + p14;
	hi1 = hi1 + mulHi64(a4x19, b2) + carryOf(lo1, p14, s14);
	lo1 = s14;
	let lo2 = a0 * b2;
	let hi2 = mulHi64(a0, b2);
	const p21 = a1 * b1;
	const s21 = lo2 + p21;
	hi2 = hi2 + mulHi64(a1, b1) + carryOf(lo2, p21, s21);
	lo2 = s21;
	const p22 = a2 * b0;
	const s22 = lo2 + p22;
	hi2 = hi2 + mulHi64(a2, b0) + carryOf(lo2, p22, s22);
	lo2 = s22;
	const p23 = a3x19 * b4;
	const s23 = lo2 + p23;
	hi2 = hi2 + mulHi64(a3x19, b4) + carryOf(lo2, p23, s23);
	lo2 = s23;
	const p24 = a4x19 * b3;
	const s24 = lo2 + p24;
	hi2 = hi2 + mulHi64(a4x19, b3) + carryOf(lo2, p24, s24);
	lo2 = s24;
	let lo3 = a0 * b3;
	let hi3 = mulHi64(a0, b3);
	const p31 = a1 * b2;
	const s31 = lo3 + p31;
	hi3 = hi3 + mulHi64(a1, b2) + carryOf(lo3, p31, s31);
	lo3 = s31;
	const p32 = a2 * b1;
	const s32 = lo3 + p32;
	hi3 = hi3 + mulHi64(a2, b1) + carryOf(lo3, p32, s32);
	lo3 = s32;
	const p33 = a3 * b0;
	const s33 = lo3 + p33;
	hi3 = hi3 + mulHi64(a3, b0) + carryOf(lo3, p33, s33);
	lo3 = s33;
	const p34 = a4x19 * b4;
	const s34 = lo3 + p34;
	hi3 = hi3 + mulHi64(a4x19, b4) + carryOf(lo3, p34, s34);
	lo3 = s34;
	let lo4 = a0 * b4;
	let hi4 = mulHi64(a0, b4);
	const p41 = a1 * b3;
	const s41 = lo4 + p41;
	hi4 = hi4 + mulHi64(a1, b3) + carryOf(lo4, p41, s41);
	lo4 = s41;
	const p42 = a2 * b2;
	const s42 = lo4 + p42;
	hi4 = hi4 + mulHi64(a2, b2) + carryOf(lo4, p42, s42);
	lo4 = s42;
	const p43 = a3 * b1;
	const s43 = lo4 + p43;
	hi4 = hi4 + mulHi64(a3, b1) + carryOf(lo4, p43, s43);
	lo4 = s43;
	const p44 = a4 * b0;
	const s44 = lo4 + p44;
	hi4 = hi4 + mulHi64(a4, b0) + carryOf(lo4, p44, s44);
	lo4 = s44;
	const c0 = (hi0 << 13) | (lo0 >> 51);
	const c1 = (hi1 << 13) | (lo1 >> 51);
	const c2 = (hi2 << 13) | (lo2 >> 51);
	const c3 = (hi3 << 13) | (lo3 >> 51);
	const c4 = (hi4 << 13) | (lo4 >> 51);
	return carry([(lo0 & mask51) + c4 * 19, (lo1 & mask51) + c0, (lo2 & mask51) + c1, (lo3 & mask51) + c2, (lo4 & mask51) + c3]);
}

export function feSqr(a: Fe): Fe {
	const l0 = a[0];
	const l1 = a[1];
	const l2 = a[2];
	const l3 = a[3];
	const l4 = a[4];
	const l0x2 = l0 * 2;
	const l1x2 = l1 * 2;
	const l1x38 = l1 * 38;
	const l2x38 = l2 * 38;
	const l3x38 = l3 * 38;
	const l3x19 = l3 * 19;
	const l4x19 = l4 * 19;
	let lo0 = l0 * l0;
	let hi0 = mulHi64(l0, l0);
	const p01 = l1x38 * l4;
	const s01 = lo0 + p01;
	hi0 = hi0 + mulHi64(l1x38, l4) + carryOf(lo0, p01, s01);
	lo0 = s01;
	const p02 = l2x38 * l3;
	const s02 = lo0 + p02;
	hi0 = hi0 + mulHi64(l2x38, l3) + carryOf(lo0, p02, s02);
	lo0 = s02;
	let lo1 = l0x2 * l1;
	let hi1 = mulHi64(l0x2, l1);
	const p11 = l2x38 * l4;
	const s11 = lo1 + p11;
	hi1 = hi1 + mulHi64(l2x38, l4) + carryOf(lo1, p11, s11);
	lo1 = s11;
	const p12 = l3x19 * l3;
	const s12 = lo1 + p12;
	hi1 = hi1 + mulHi64(l3x19, l3) + carryOf(lo1, p12, s12);
	lo1 = s12;
	let lo2 = l0x2 * l2;
	let hi2 = mulHi64(l0x2, l2);
	const p21 = l1 * l1;
	const s21 = lo2 + p21;
	hi2 = hi2 + mulHi64(l1, l1) + carryOf(lo2, p21, s21);
	lo2 = s21;
	const p22 = l3x38 * l4;
	const s22 = lo2 + p22;
	hi2 = hi2 + mulHi64(l3x38, l4) + carryOf(lo2, p22, s22);
	lo2 = s22;
	let lo3 = l0x2 * l3;
	let hi3 = mulHi64(l0x2, l3);
	const p31 = l1x2 * l2;
	const s31 = lo3 + p31;
	hi3 = hi3 + mulHi64(l1x2, l2) + carryOf(lo3, p31, s31);
	lo3 = s31;
	const p32 = l4x19 * l4;
	const s32 = lo3 + p32;
	hi3 = hi3 + mulHi64(l4x19, l4) + carryOf(lo3, p32, s32);
	lo3 = s32;
	let lo4 = l0x2 * l4;
	let hi4 = mulHi64(l0x2, l4);
	const p41 = l1x2 * l3;
	const s41 = lo4 + p41;
	hi4 = hi4 + mulHi64(l1x2, l3) + carryOf(lo4, p41, s41);
	lo4 = s41;
	const p42 = l2 * l2;
	const s42 = lo4 + p42;
	hi4 = hi4 + mulHi64(l2, l2) + carryOf(lo4, p42, s42);
	lo4 = s42;
	const c0 = (hi0 << 13) | (lo0 >> 51);
	const c1 = (hi1 << 13) | (lo1 >> 51);
	const c2 = (hi2 << 13) | (lo2 >> 51);
	const c3 = (hi3 << 13) | (lo3 >> 51);
	const c4 = (hi4 << 13) | (lo4 >> 51);
	return carry([(lo0 & mask51) + c4 * 19, (lo1 & mask51) + c0, (lo2 & mask51) + c1, (lo3 & mask51) + c2, (lo4 & mask51) + c3]);
}

export function feMul121666(a: Fe): Fe {
	const k: uint64 = 121666;
	const lo0 = a[0] * k;
	const lo1 = a[1] * k;
	const lo2 = a[2] * k;
	const lo3 = a[3] * k;
	const lo4 = a[4] * k;
	const hi0 = (mulHi64(a[0], k) << 13) | (lo0 >> 51);
	const hi1 = (mulHi64(a[1], k) << 13) | (lo1 >> 51);
	const hi2 = (mulHi64(a[2], k) << 13) | (lo2 >> 51);
	const hi3 = (mulHi64(a[3], k) << 13) | (lo3 >> 51);
	const hi4 = (mulHi64(a[4], k) << 13) | (lo4 >> 51);
	return [(lo0 & mask51) + 19 * hi4, (lo1 & mask51) + hi0, (lo2 & mask51) + hi1, (lo3 & mask51) + hi2, (lo4 & mask51) + hi3];
}

export function feSqrK(a: Fe, count: int32): Fe {
	let r = a;
	for (let i = 0; i < count; i++) r = feSqr(r);
	return r;
}

/** x^(2^252 - 3), the shared exponent of the inverse and of the square root. */
export function fePow2252m3(x: Fe): Fe {
	const b2 = feMul(feSqr(x), x);
	const b4 = feMul(feSqrK(b2, 2), b2);
	const b5 = feMul(feSqrK(b4, 1), x);
	const b10 = feMul(feSqrK(b5, 5), b5);
	const b20 = feMul(feSqrK(b10, 10), b10);
	const b40 = feMul(feSqrK(b20, 20), b20);
	const b80 = feMul(feSqrK(b40, 40), b40);
	const b160 = feMul(feSqrK(b80, 80), b80);
	const b240 = feMul(feSqrK(b160, 80), b80);
	const b250 = feMul(feSqrK(b240, 10), b10);
	return feMul(feSqrK(b250, 2), x);
}

/** x^(P - 2) = (x^(2^252 - 3))^8 * x^3, zero for zero; the operation sequence never depends on x. */
export function feInv(x: Fe): Fe {
	return feMul(feSqrK(fePow2252m3(x), 3), feMul(feSqr(x), x));
}

export function feIsZero(a: Fe): boolean {
	const s = feToBytes(a);
	let bits = 0;
	for (let i = 0; i < 32; i++) bits = bits | (s[i] as int32);
	return bits == 0;
}

export function feEqual(a: Fe, b: Fe): boolean {
	return feIsZero(feSub(a, b));
}

/** The low bit of the canonical encoding, the sign Ed25519 stores in bit 255. */
export function feIsNegative(a: Fe): boolean {
	return ((feToBytes(a)[0] as int32) & 1) == 1;
}

/** All ones when `bit` is 1 and zero when it is 0, behind the value barrier. */
function maskOf(bit: uint32): uint64 {
	const zero: uint64 = 0;
	return valueBarrier64(zero - (bit as uint64));
}

/** b when bit is 1, a when it is 0, without a branch on bit. */
export function feCMov(a: Fe, b: Fe, bit: uint32): Fe {
	const mask = maskOf(bit);
	let out: Fe = a;
	for (let i = 0; i < 5; i++) out[i] = a[i] ^ (mask & (a[i] ^ b[i]));
	return out;
}

/** An affine point in ref10's niels form: y + x, y - x and 2dxy. */
export struct Niels {
	yPlusX: Fe;
	yMinusX: Fe;
	xy2d: Fe;
}

/**
 * Entry `magnitude - 1` of row `row` of a ref10 base table (three elements per entry, eight entries
 * per row), negated when `negative` is 1 and the identity for magnitude 0. It reads all eight
 * entries and moves limbs under masks, as ref10's select and ge_precomp_cmov do.
 */
export function feSelectNiels(table: Readonly<Fe[]>, row: int32, magnitude: int32, negative: uint32): Niels {
	let t: Niels = { yPlusX: feOne, yMinusX: feOne, xy2d: feZero };
	for (let j = 1; j <= 8; j++) {
		const mask = maskOf(((((magnitude ^ j) - 1) >> 31) & 1) as uint32);
		const at = 3 * (row * 8 + j - 1);
		for (let i = 0; i < 5; i++) t.yPlusX[i] = t.yPlusX[i] ^ (mask & (t.yPlusX[i] ^ table[at][i]));
		for (let i = 0; i < 5; i++) t.yMinusX[i] = t.yMinusX[i] ^ (mask & (t.yMinusX[i] ^ table[at + 1][i]));
		for (let i = 0; i < 5; i++) t.xy2d[i] = t.xy2d[i] ^ (mask & (t.xy2d[i] ^ table[at + 2][i]));
	}
	const flip = maskOf(negative);
	const minusXy = feNeg(t.xy2d);
	for (let i = 0; i < 5; i++) {
		const swap = flip & (t.yPlusX[i] ^ t.yMinusX[i]);
		t.yPlusX[i] = t.yPlusX[i] ^ swap;
		t.yMinusX[i] = t.yMinusX[i] ^ swap;
		t.xy2d[i] = t.xy2d[i] ^ (flip & (t.xy2d[i] ^ minusXy[i]));
	}
	return t;
}

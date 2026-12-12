/**
 * The groups of P-256 and P-384 over ./montgomery: projective points with the complete
 * addition and doubling formulas for a = -3 (Renes, Costello and Batina 2015, algorithms 4 and 6),
 * a constant-time fixed-window multiplication for secret scalars and a variable-time double-base
 * multiplication for public ones, as Zig's std.crypto.pcurves does. Scalars are big-endian bytes.
 * On the native backend a multiple of the base point adds one entry of a per-window table of affine
 * multiples per signed digit and doubles nothing, as BoringSSL's P-256 does: 7-bit digits for P-256,
 * 4-bit for P-384, which has no table in the reference.
 * A multiple of a variable point (ECDH, and the public term of a verification) runs in Jacobian
 * coordinates on the reference's cheaper formulas: a signed 5-bit window with a constant-time table
 * read for a secret scalar, a width-4 wNAF for a public one.
 */

import {
	Limbs, Modulus, CurveMath, zeroLimbs, select, nonzero, mul, square, add, sub, opp, half, equal,
	invert, pow, fromBytes, toBytes, toMontgomery, fromMontgomery,
} from "./montgomery";
import { declassify, wipeBytes } from "./secret";
import { p256Math, p384Math } from "./pcurveMath";

export { CurveMath } from "./montgomery";
export { p256Math, p384Math } from "./pcurveMath";

when (c) {
	import { valueBarrier64 } from "./secret";
	import { p256Windows, p384Windows } from "./pcurveBaseTable";
	import { selectAffine } from "./kernels/tableSelect";
}

export struct Point {
	x: Limbs;
	y: Limbs;
	z: Limbs;
}

export function identity(cm: Readonly<CurveMath>): Point {
	return { x: zeroLimbs(), y: cm.field.one, z: zeroLimbs() };
}

export function basePoint(cm: Readonly<CurveMath>): Point {
	return { x: cm.gx, y: cm.gy, z: cm.field.one };
}

/** The identity: z is zero, or the affine encodings (0, 0) and (0, 1). Every caller reveals the answer (a null result), so it is declassified. */
export function isIdentity(cm: Readonly<CurveMath>, p: Point): boolean {
	const f = cm.field;
	const zeroX = nonzero(f, p.x) ^ 1;
	const zeroOrOneY = (nonzero(f, p.y) ^ 1) | (nonzero(f, sub(f, p.y, f.one)) ^ 1);
	return declassify((nonzero(f, p.z) ^ 1) | (zeroX & zeroOrOneY)) == 1;
}

export function neg(cm: Readonly<CurveMath>, p: Point): Point {
	return { x: p.x, y: opp(cm.field, p.y), z: p.z };
}

function selectPoint(cm: Readonly<CurveMath>, flag: uint32, a: Point, b: Point): Point {
	const f = cm.field;
	return { x: select(f, flag, a.x, b.x), y: select(f, flag, a.y, b.y), z: select(f, flag, a.z, b.z) };
}

export function dbl(cm: Readonly<CurveMath>, p: Point): Point {
	const f = cm.field;
	let t0 = square(f, p.x);
	const t1 = square(f, p.y);
	let t2 = square(f, p.z);
	let t3 = mul(f, p.x, p.y);
	t3 = add(f, t3, t3);
	let z3 = mul(f, p.x, p.z);
	z3 = add(f, z3, z3);
	let y3 = mul(f, cm.b, t2);
	y3 = sub(f, y3, z3);
	let x3 = add(f, y3, y3);
	y3 = add(f, x3, y3);
	x3 = sub(f, t1, y3);
	y3 = add(f, t1, y3);
	y3 = mul(f, x3, y3);
	x3 = mul(f, x3, t3);
	t3 = add(f, t2, t2);
	t2 = add(f, t2, t3);
	z3 = mul(f, cm.b, z3);
	z3 = sub(f, z3, t2);
	z3 = sub(f, z3, t0);
	t3 = add(f, z3, z3);
	z3 = add(f, z3, t3);
	t3 = add(f, t0, t0);
	t0 = add(f, t3, t0);
	t0 = sub(f, t0, t2);
	t0 = mul(f, t0, z3);
	y3 = add(f, y3, t0);
	t0 = mul(f, p.y, p.z);
	t0 = add(f, t0, t0);
	z3 = mul(f, t0, z3);
	x3 = sub(f, x3, z3);
	z3 = mul(f, t0, t1);
	z3 = add(f, z3, z3);
	z3 = add(f, z3, z3);
	return { x: x3, y: y3, z: z3 };
}

export function addPoints(cm: Readonly<CurveMath>, p: Point, q: Point): Point {
	const f = cm.field;
	let t0 = mul(f, p.x, q.x);
	let t1 = mul(f, p.y, q.y);
	let t2 = mul(f, p.z, q.z);
	let t3 = add(f, p.x, p.y);
	let t4 = add(f, q.x, q.y);
	t3 = mul(f, t3, t4);
	t4 = add(f, t0, t1);
	t3 = sub(f, t3, t4);
	t4 = add(f, p.y, p.z);
	let x3 = add(f, q.y, q.z);
	t4 = mul(f, t4, x3);
	x3 = add(f, t1, t2);
	t4 = sub(f, t4, x3);
	x3 = add(f, p.x, p.z);
	let y3 = add(f, q.x, q.z);
	x3 = mul(f, x3, y3);
	y3 = add(f, t0, t2);
	y3 = sub(f, x3, y3);
	let z3 = mul(f, cm.b, t2);
	x3 = sub(f, y3, z3);
	z3 = add(f, x3, x3);
	x3 = add(f, x3, z3);
	z3 = sub(f, t1, x3);
	x3 = add(f, t1, x3);
	y3 = mul(f, cm.b, y3);
	t1 = add(f, t2, t2);
	t2 = add(f, t1, t2);
	y3 = sub(f, y3, t2);
	y3 = sub(f, y3, t0);
	t1 = add(f, y3, y3);
	y3 = add(f, t1, y3);
	t1 = add(f, t0, t0);
	t0 = add(f, t1, t0);
	t0 = sub(f, t0, t2);
	t1 = mul(f, t4, y3);
	t2 = mul(f, t0, y3);
	y3 = mul(f, x3, z3);
	y3 = add(f, y3, t2);
	x3 = mul(f, t3, x3);
	x3 = sub(f, x3, t1);
	z3 = mul(f, t4, z3);
	t1 = mul(f, t3, t0);
	z3 = add(f, z3, t1);
	return { x: x3, y: y3, z: z3 };
}

/** An affine point, Montgomery form; the all-zero point stands for the identity. */
export struct Affine {
	x: Limbs;
	y: Limbs;
}

function dbl4(cm: Readonly<CurveMath>, p: Point): Point {
	return dbl(cm, dbl(cm, dbl(cm, dbl(cm, p))));
}

/** Multiples 0·p to count·p; the entries past `count` stay the identity. */
export function precompute(cm: Readonly<CurveMath>, p: Point, count: int32): Point[16] {
	const o = identity(cm);
	let pc: Point[16] = [o, o, o, o, o, o, o, o, o, o, o, o, o, o, o, o];
	pc[1] = p;
	for (let i = 2; i <= count; i++) {
		pc[i] = i % 2 == 0 ? dbl(cm, pc[i / 2]) : addPoints(cm, pc[i - 1], p);
	}
	return pc;
}

/** pc[slot] read by touching every entry, so the memory access does not depend on the slot. */
function pcSelect(cm: Readonly<CurveMath>, pc: Readonly<Point[16]>, slot: uint32): Point {
	let t = identity(cm);
	for (let i = 1; i < 16; i++) {
		const hit = (((slot ^ (i as uint32)) - 1) >> 31) as uint32;
		t = selectPoint(cm, hit, t, pc[i]);
	}
	return t;
}

/** The fixed 4-bit window over a secret scalar: one constant-time table read and one addition per window, zero windows included. */
function mulTable(cm: Readonly<CurveMath>, pc: Readonly<Point[16]>, k: Readonly<uint8[]>): Point | null {
	let q = identity(cm);
	for (let pos = 8 * k.length - 4; pos >= 0; pos -= 4) {
		const byte = k[k.length - 1 - (pos >> 3)] as uint32;
		q = addPoints(cm, q, pcSelect(cm, pc, (byte >> ((pos & 7) as uint32)) & 15));
		if (pos > 0) q = dbl4(cm, q);
	}
	return isIdentity(cm, q) ? null : q;
}

when (js) {
	/** The base-point multiples 0·G to 15·G, computed where JavaScript carries no table. */
	function baseMultiples(cm: Readonly<CurveMath>): Point[16] {
		return precompute(cm, basePoint(cm), 15);
	}
}

/** The width of the signed digits of the base table: the reference's 7 for P-256, 4 for P-384. */
export function baseWindowBits(cm: Readonly<CurveMath>): int32 {
	return cm.field.words == 8 ? 7 : 4;
}

when (c) {
	/** Entry `slot` (0 to `entries`) of the window whose entries start at `first`, read by touching every entry; slot 0 reads as the all-zero identity. */
	@inline
	function windowSelect(table: Readonly<uint64[]>, first: int32, slot: uint32, entries: int32, n: int32): Affine {
		let x = zeroLimbs();
		let y = zeroLimbs();
		@noInit let got: uint64[12];
		if (selectAffine(got as Ptr<uint64>, ((table as Readonly<Span<uint64>>) as Readonly<Ptr<uint64>>) + first * 2 * n, slot, entries, 2 * n)) {
			for (let w = 0; w < n; w++) {
				x[w] = got[w];
				y[w] = got[n + w];
			}
			return { x, y };
		}
		for (let j = 0; j < entries; j++) {
			const hit = (((slot ^ ((j + 1) as uint32)) - 1) >> 31) as uint32;
			const mask = (0 as uint64) - valueBarrier64(hit as uint64);
			const at = (first + j) * 2 * n;
			for (let w = 0; w < n; w++) {
				x[w] |= table[at + w] & mask;
				y[w] |= table[at + n + w] & mask;
			}
		}
		return { x, y };
	}

	/**
	 * k·G as the sum over windows of d_i·2^(bits·i)·G with signed digits recoded from bits + 1 bits of `k` per
	 * window: one constant-time table read, one conditional negation and one mixed addition per window. For
	 * a scalar below the group order the running sum never equals a window's entry, the one case that
	 * addition does not handle.
	 */
	function mulWindows(cm: Readonly<CurveMath>, table: Readonly<uint64[]>, k: Readonly<uint8[]>): Jacobian {
		const f = cm.field;
		const bits = baseWindowBits(cm);
		const entries = 1 << (bits - 1);
		const windows = 8 * k.length / bits + 1;
		if (table.length != windows * entries * f.words) throw new Error("mulWindows: the scalar does not match the table");
		let r = jacobianIdentity(cm);
		for (let i = 0; i < windows; i++) {
			const w = boothWindow(k, i, bits);
			const negative = (w >> (bits as uint32)) & 1;
			const magnitude = boothMagnitude(w, bits);
			const entry = f.words == 8 ? windowSelect(table, entries * i, magnitude, 64, 4) : windowSelect(table, entries * i, magnitude, 8, 6);
			r = jaddAffine(cm, r, { x: entry.x, y: select(f, negative, entry.y, opp(f, entry.y)) });
		}
		return r;
	}
}

/** k·G for a secret scalar `k`, in constant time. */
export function mulBase(cm: Readonly<CurveMath>, k: Readonly<uint8[]>): Point | null {
	when (js) {
		return mulTable(cm, baseMultiples(cm), k);
	} else {
		return fromJacobian(cm, mulWindows(cm, cm.field.words == 12 ? p384Windows : p256Windows, k));
	}
}

/** A point in Jacobian coordinates, (x / z^2, y / z^3), Montgomery form; z = 0 is the identity whatever x and y hold. */
export struct Jacobian {
	x: Limbs;
	y: Limbs;
	z: Limbs;
}

function jacobianIdentity(cm: Readonly<CurveMath>): Jacobian {
	return { x: zeroLimbs(), y: cm.field.one, z: zeroLimbs() };
}

/** The projective point (x : y : z) is the Jacobian (x·z : y·z^2 : z). */
export function toJacobian(cm: Readonly<CurveMath>, p: Point): Jacobian {
	const f = cm.field;
	return { x: mul(f, p.x, p.z), y: mul(f, p.y, square(f, p.z)), z: p.z };
}

/** The Jacobian (x : y : z) is the projective point (x·z : y : z^3); null for the identity, which every caller reveals. */
export function fromJacobian(cm: Readonly<CurveMath>, p: Jacobian): Point | null {
	const f = cm.field;
	if (declassify(nonzero(f, p.z) ^ 1) == 1) return null;
	return { x: mul(f, p.x, p.z), y: p.y, z: mul(f, square(f, p.z), p.z) };
}

/** 2p for a = -3, in the reference's operation order; the identity doubles to a point with z = 0. */
export function jdbl(cm: Readonly<CurveMath>, p: Jacobian): Jacobian {
	const f = cm.field;
	let s = add(f, p.y, p.y);
	let zsqr = square(f, p.z);
	s = square(f, s);
	let z3 = mul(f, p.z, p.y);
	z3 = add(f, z3, z3);
	let m = add(f, p.x, zsqr);
	zsqr = sub(f, p.x, zsqr);
	let y3 = square(f, s);
	y3 = half(f, y3);
	m = mul(f, m, zsqr);
	m = add(f, add(f, m, m), m);
	s = mul(f, s, p.x);
	const twiceS = add(f, s, s);
	let x3 = square(f, m);
	x3 = sub(f, x3, twiceS);
	s = sub(f, s, x3);
	s = mul(f, s, m);
	y3 = sub(f, s, y3);
	return { x: x3, y: y3, z: z3 };
}

/**
 * p + q, in the reference's operation order and with its exceptional cases: an identity operand returns the
 * other by a constant-time select, p = -q gives z = 0 without a case, and p = q takes the doubling by a branch
 * on a declassified flag. That branch is reached only when two multiples of one point agree, which a scalar
 * below the group order cannot make happen inside a windowed multiplication, so it does not depend on a secret.
 */
export function jadd(cm: Readonly<CurveMath>, p: Jacobian, q: Jacobian): Jacobian {
	const f = cm.field;
	const pInfinity = nonzero(f, p.z) ^ 1;
	const qInfinity = nonzero(f, q.z) ^ 1;
	const z2sqr = square(f, q.z);
	const z1sqr = square(f, p.z);
	let s1 = mul(f, z2sqr, q.z);
	let s2 = mul(f, z1sqr, p.z);
	s1 = mul(f, s1, p.y);
	s2 = mul(f, s2, q.y);
	const r = sub(f, s2, s1);
	const u1 = mul(f, z2sqr, p.x);
	const u2 = mul(f, z1sqr, q.x);
	const h = sub(f, u2, u1);
	const doubling = (nonzero(f, h) ^ 1) & (nonzero(f, r) ^ 1) & (pInfinity ^ 1) & (qInfinity ^ 1);
	if (declassify(doubling) == 1) return jdbl(cm, p);
	const rsqr = square(f, r);
	let z3 = mul(f, h, p.z);
	const hsqr = square(f, h);
	z3 = mul(f, z3, q.z);
	const hcub = mul(f, hsqr, h);
	const v = mul(f, u1, hsqr);
	let x3 = sub(f, rsqr, add(f, v, v));
	x3 = sub(f, x3, hcub);
	let y3 = sub(f, v, x3);
	s1 = mul(f, s1, hcub);
	y3 = mul(f, y3, r);
	y3 = sub(f, y3, s1);
	return selectJacobian(cm, qInfinity, selectJacobian(cm, pInfinity, { x: x3, y: y3, z: z3 }, q), p);
}

/** `a` when `flag` is 0, `b` when it is 1. */
function selectJacobian(cm: Readonly<CurveMath>, flag: uint32, a: Jacobian, b: Jacobian): Jacobian {
	const f = cm.field;
	return { x: select(f, flag, a.x, b.x), y: select(f, flag, a.y, b.y), z: select(f, flag, a.z, b.z) };
}

/**
 * p + q for an affine q, in the reference's operation order: an identity p gives q and the all-zero q is the
 * identity, both by constant-time selects. p = q is not handled: the caller adds multiples of one point whose
 * scalars cannot agree.
 */
export function jaddAffine(cm: Readonly<CurveMath>, p: Jacobian, q: Affine): Jacobian {
	const f = cm.field;
	const pInfinity = nonzero(f, p.z) ^ 1;
	const qInfinity = (nonzero(f, q.x) | nonzero(f, q.y)) ^ 1;
	const z1sqr = square(f, p.z);
	const u2 = mul(f, z1sqr, q.x);
	const h = sub(f, u2, p.x);
	let s2 = mul(f, z1sqr, p.z);
	let z3 = mul(f, h, p.z);
	s2 = mul(f, s2, q.y);
	const r = sub(f, s2, p.y);
	const hsqr = square(f, h);
	const rsqr = square(f, r);
	const hcub = mul(f, hsqr, h);
	const v = mul(f, p.x, hsqr);
	let x3 = sub(f, rsqr, add(f, v, v));
	x3 = sub(f, x3, hcub);
	let y3 = sub(f, v, x3);
	s2 = mul(f, hcub, p.y);
	y3 = mul(f, y3, r);
	y3 = sub(f, y3, s2);
	const sum: Jacobian = { x: x3, y: y3, z: z3 };
	return selectJacobian(cm, qInfinity, selectJacobian(cm, pInfinity, sum, { x: q.x, y: q.y, z: f.one }), p);
}

/** The `bits + 1` bits of `k` from bit bits·i - 1 up, the reference's window value; bits outside the scalar read 0. */
function boothWindow(k: Readonly<uint8[]>, i: int32, bits: int32): uint32 {
	let w: uint32 = 0;
	for (let j = 0; j <= bits; j++) w |= scalarBit(k, bits * i - 1 + j) << (j as uint32);
	return w;
}

/** The magnitude of the signed digit of window value `w`, the reference's booth recoding; the sign is bit `bits` of `w`. */
function boothMagnitude(w: uint32, bits: int32): uint32 {
	const negative = (w >> (bits as uint32)) & 1;
	const mask = (((1 << (bits + 1)) - 1) as uint32) & ((0 as uint32) - negative);
	const d = w ^ mask;
	return (d >> 1) + (d & 1);
}

function scalarBit(k: Readonly<uint8[]>, j: int32): uint32 {
	if (j < 0 || j >= 8 * k.length) return 0;
	return ((k[k.length - 1 - (j >> 3)] as uint32) >> ((j & 7) as uint32)) & 1;
}

/** 1·p to 16·p in a table whose entry j holds (j + 1)·p: eight doublings and seven additions. */
function multiples(cm: Readonly<CurveMath>, p: Jacobian): Jacobian[16] {
	let t: Jacobian[16] = [p, p, p, p, p, p, p, p, p, p, p, p, p, p, p, p];
	for (let j = 2; j <= 16; j++) t[j - 1] = j % 2 == 0 ? jdbl(cm, t[j / 2 - 1]) : jadd(cm, t[j - 2], p);
	return t;
}

when (c) {
	/** Entry `digit` (1 to 16) of `t`, or the all-zero identity for 0: every entry is read and masked into the result, limb by limb. */
	@inline
	function selectEntries(t: Readonly<Jacobian[16]>, digit: uint32, n: int32): Jacobian {
		let x = zeroLimbs();
		let y = zeroLimbs();
		let z = zeroLimbs();
		for (let j = 0; j < 16; j++) {
			const hit = (((digit ^ ((j + 1) as uint32)) - 1) >> 31) as uint32;
			const mask = (0 as uint64) - valueBarrier64(hit as uint64);
			for (let w = 0; w < n; w++) {
				x[w] |= t[j].x[w] & mask;
				y[w] |= t[j].y[w] & mask;
				z[w] |= t[j].z[w] & mask;
			}
		}
		return { x, y, z };
	}

	function tableSelect(cm: Readonly<CurveMath>, t: Readonly<Jacobian[16]>, digit: uint32): Jacobian {
		return cm.field.words == 8 ? selectEntries(t, digit, 4) : selectEntries(t, digit, 6);
	}
} else {
	/** Entry `digit` (1 to 16) of `t`, or the all-zero identity for 0, read by touching every entry. */
	function tableSelect(cm: Readonly<CurveMath>, t: Readonly<Jacobian[16]>, digit: uint32): Jacobian {
		const f = cm.field;
		let x = zeroLimbs();
		let y = zeroLimbs();
		let z = zeroLimbs();
		for (let j = 0; j < 16; j++) {
			const hit = (((digit ^ ((j + 1) as uint32)) - 1) >> 31) as uint32;
			x = select(f, hit, x, t[j].x);
			y = select(f, hit, y, t[j].y);
			z = select(f, hit, z, t[j].z);
		}
		return { x, y, z };
	}
}

/**
 * k·p for a secret scalar: signed 5-bit windows, each recoded from six bits of `k`, a constant-time read of
 * the table of 1·p to 16·p and a conditional negation per window, five doublings between windows.
 */
function mulWindowed(cm: Readonly<CurveMath>, p: Jacobian, k: Readonly<uint8[]>): Jacobian {
	const f = cm.field;
	const t = multiples(cm, p);
	const windows = (8 * k.length + 4) / 5;
	let r = jacobianIdentity(cm);
	for (let i = windows - 1; i >= 0; i--) {
		const w = boothWindow(k, i, 5);
		const negative = (w >> 5) & 1;
		const h = tableSelect(cm, t, boothMagnitude(w, 5));
		const picked: Jacobian = { x: h.x, y: select(f, negative, h.y, opp(f, h.y)), z: h.z };
		if (i == windows - 1) {
			r = picked;
		} else {
			r = jdbl(cm, jdbl(cm, jdbl(cm, jdbl(cm, jdbl(cm, r)))));
			r = jadd(cm, r, picked);
		}
	}
	return r;
}

/** k·p for a secret scalar `k`, in constant time; null when the result is the identity. */
export function mulSecret(cm: Readonly<CurveMath>, p: Point, k: Readonly<uint8[]>): Point | null {
	if (isIdentity(cm, p)) return null;
	return fromJacobian(cm, mulWindowed(cm, toJacobian(cm, p), k));
}

/** The width-4 wNAF of a big-endian scalar, least significant digit first: odd digits in (-16, 16), 8·length + 1 of them. */
function wnaf(k: Readonly<uint8[]>): int32[] {
	const bits = 8 * k.length;
	const e = new Array<int32>(bits + 1);
	let window = 0;
	for (let j = 0; j < 5; j++) window |= (scalarBit(k, j) as int32) << j;
	for (let j = 0; j <= bits; j++) {
		let digit = 0;
		if ((window & 1) == 1) {
			if ((window & 16) != 0) {
				digit = window - 32;
				if (j + 5 >= bits) digit = window & 15;
			} else {
				digit = window;
			}
			window -= digit;
		}
		e[j] = digit;
		window = (window >> 1) + 16 * (scalarBit(k, j + 5) as int32);
	}
	return e;
}

/** k·p for a public scalar, in variable time: a width-4 wNAF over the odd multiples 1·p to 15·p. */
function mulWnaf(cm: Readonly<CurveMath>, p: Jacobian, k: Readonly<uint8[]>): Jacobian {
	const f = cm.field;
	let t: Jacobian[8] = [p, p, p, p, p, p, p, p];
	const twice = jdbl(cm, p);
	for (let i = 1; i < 8; i++) t[i] = jadd(cm, t[i - 1], twice);
	const e = wnaf(k);
	let r = jacobianIdentity(cm);
	let started = false;
	for (let i = e.length - 1; i >= 0; i--) {
		if (started) r = jdbl(cm, r);
		const digit = e[i];
		if (digit == 0) continue;
		const entry = t[(digit < 0 ? -digit : digit) >> 1];
		const next: Jacobian = { x: entry.x, y: digit < 0 ? opp(f, entry.y) : entry.y, z: entry.z };
		r = started ? jadd(cm, r, next) : next;
		started = true;
	}
	return r;
}

/** a·G for a public scalar, in variable time: a mixed addition of one table entry per non-zero signed digit, no doubling. */
function mulBasePublic(cm: Readonly<CurveMath>, a: Readonly<uint8[]>): Jacobian {
	when (js) {
		return mulWnaf(cm, toJacobian(cm, basePoint(cm)), a);
	} else {
		const f = cm.field;
		const n = f.words >> 1;
		const bits = baseWindowBits(cm);
		const entries = 1 << (bits - 1);
		const windows = 8 * a.length / bits + 1;
		const table = f.words == 12 ? p384Windows : p256Windows;
		if (table.length != windows * entries * f.words) throw new Error("mulBasePublic: the scalar does not match the table");
		let r = jacobianIdentity(cm);
		for (let i = 0; i < windows; i++) {
			const w = boothWindow(a, i, bits);
			const magnitude = boothMagnitude(w, bits) as int32;
			if (magnitude == 0) continue;
			const at = (entries * i + magnitude - 1) * f.words;
			let x = zeroLimbs();
			let y = zeroLimbs();
			for (let j = 0; j < n; j++) {
				x[j] = table[at + j];
				y[j] = table[at + n + j];
			}
			r = jaddAffine(cm, r, { x, y: ((w >> (bits as uint32)) & 1) == 1 ? opp(f, y) : y });
		}
		return r;
	}
}

/** a·G + b·q for public scalars, in variable time; null when `q` or the result is the identity. */
export function mulDoubleBasePublic(
	cm: Readonly<CurveMath>,
	a: Readonly<uint8[]>,
	q: Point,
	b: Readonly<uint8[]>,
): Point | null {
	if (isIdentity(cm, q)) return null;
	return fromJacobian(cm, jadd(cm, mulBasePublic(cm, a), mulWnaf(cm, toJacobian(cm, q), b)));
}

/**
 * Whether the x coordinate of a·G + b·q is congruent to `r` modulo the group order, for public scalars and `r`
 * in [1, n) as big-endian bytes, without inverting z: x = r·z² is compared in the field, then x = (r + n)·z²
 * when r + n is below p. False for the identity and for an identity `q`.
 */
export function doubleBaseXMatches(cm: Readonly<CurveMath>, a: Readonly<uint8[]>, q: Point, b: Readonly<uint8[]>, r: Readonly<uint8[]>): boolean {
	if (isIdentity(cm, q)) return false;
	const f = cm.field;
	const p = jadd(cm, mulBasePublic(cm, a), mulWnaf(cm, toJacobian(cm, q), b));
	if (declassify(nonzero(f, p.z)) == 0) return false;
	const z2 = square(f, p.z);
	const x = fromMontgomery(f, p.x);
	if (equal(f, mul(f, fromBytes(f, r, 0) as Limbs, z2), x)) return true;
	const n = toBytes(cm.order, cm.order.m);
	const sum = new Array<uint8>(r.length);
	let carry = 0;
	for (let i = r.length - 1; i >= 0; i--) {
		const t = (r[i] as int32) + (n[i] as int32) + carry;
		sum[i] = (t & 255) as uint8;
		carry = t >> 8;
	}
	if (carry != 0) return false;
	const rn = fromBytes(f, sum, 0);
	return rn != null && equal(f, mul(f, rn as Limbs, z2), x);
}

function squareTimes(md: Readonly<Modulus>, a: Limbs, times: int32): Limbs {
	let r = a;
	for (let i = 0; i < times; i++) r = square(md, r);
	return r;
}

/**
 * The inverse modulo the group order of a Montgomery-form `a`, 0 for 0, in constant time. P-256 takes the
 * reference's addition chain for n - 2 (a table of 14 small powers, 2^32 - 1, then 27 steps of squarings and
 * one multiplication), 12 squarings and 13 multiplications fewer than `invert`; P-384 takes `invert`.
 */
export function invertOrder(cm: Readonly<CurveMath>, a: Limbs): Limbs {
	const o = cm.order;
	if (o.words != 8) return invert(o, a);
	const x10 = square(o, a);
	const x11 = mul(o, a, x10);
	const x101 = mul(o, x11, x10);
	const x111 = mul(o, x101, x10);
	const x1010 = square(o, x101);
	const x1111 = mul(o, x1010, x101);
	const x10101 = mul(o, square(o, x1010), a);
	const x101010 = square(o, x10101);
	const x101111 = mul(o, x101010, x101);
	const x6 = mul(o, x101010, x10101);
	const x8 = mul(o, squareTimes(o, x6, 2), x11);
	const x16 = mul(o, squareTimes(o, x8, 8), x8);
	const x32 = mul(o, squareTimes(o, x16, 16), x16);
	const table: Limbs[14] = [a, x10, x11, x101, x111, x1010, x1111, x10101, x101010, x101111, x6, x8, x16, x32];
	const squarings: Readonly<int32[]> = [32, 6, 5, 4, 5, 5, 4, 3, 3, 5, 9, 6, 2, 5, 6, 5, 4, 5, 5, 3, 10, 2, 5, 5, 3, 7, 6];
	const powers: Readonly<int32[]> = [13, 9, 4, 2, 6, 7, 3, 3, 3, 4, 9, 6, 0, 0, 6, 4, 4, 4, 3, 2, 9, 2, 2, 2, 0, 7, 6];
	let r = mul(o, squareTimes(o, x32, 64), x32);
	for (let i = 0; i < squarings.length; i++) r = mul(o, squareTimes(o, r, squarings[i]), table[powers[i]]);
	return r;
}

/** The affine coordinates as plain big-endian bytes, x then y; null for the identity. */
export function affineBytes(cm: Readonly<CurveMath>, p: Point): uint8[][] | null {
	if (isIdentity(cm, p)) return null;
	const f = cm.field;
	const zinv = invert(f, p.z);
	return [
		toBytes(f, fromMontgomery(f, mul(f, p.x, zinv))),
		toBytes(f, fromMontgomery(f, mul(f, p.y, zinv))),
	];
}

/** x^3 - 3x + b. */
function curveRight(cm: Readonly<CurveMath>, x: Limbs): Limbs {
	const f = cm.field;
	const x3 = mul(f, square(f, x), x);
	return add(f, sub(f, sub(f, sub(f, x3, x), x), x), cm.b);
}

export function decodePoint(cm: Readonly<CurveMath>, s: Readonly<uint8[]>): Point | null {
	const f = cm.field;
	const size = 4 * f.words;
	if (s.length == 1 + size && (s[0] == 2 || s[0] == 3)) {
		const xs = fromBytes(f, s, 1);
		if (xs == null) return null;
		const x = toMontgomery(f, xs);
		const root = sqrt(cm, curveRight(cm, x));
		if (root == null) return null;
		const flip = ((fromMontgomery(f, root)[0] & 1) as uint32) ^ ((s[0] & 1) as uint32);
		const y = select(f, flip, root, opp(f, root));
		return { x, y, z: f.one };
	}
	if (s.length != 1 + 2 * size || s[0] != 4) return null;
	const xs = fromBytes(f, s, 1);
	const ys = fromBytes(f, s, 1 + size);
	if (xs == null || ys == null) return null;
	const x = toMontgomery(f, xs);
	const y = toMontgomery(f, ys);
	if (!equal(f, square(f, y), curveRight(cm, x))) return null;
	return { x, y, z: f.one };
}

export function encodePoint(cm: Readonly<CurveMath>, p: Point): uint8[] | null {
	const xy = affineBytes(cm, p);
	if (xy == null) return null;
	const encoded: uint8[] = [4, ...xy[0], ...xy[1]];
	wipeBytes(xy[0]);
	wipeBytes(xy[1]);
	return encoded;
}

/** A square root of `a` (Montgomery form), or null when `a` is not a square. */
export function sqrt(cm: Readonly<CurveMath>, a: Limbs): Limbs | null {
	const f = cm.field;
	const root = pow(f, a, cm.sqrtExp);
	return equal(f, square(f, root), a) ? root : null;
}

export function isSquare(cm: Readonly<CurveMath>, a: Limbs): boolean {
	return equal(cm.field, pow(cm.field, a, cm.squareExp), cm.field.one);
}

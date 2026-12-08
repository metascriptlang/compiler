import { Limbs, Modulus, mul, square, add, sub, fromBytes } from "std/crypto/pure/montgomery";
import { Curve, ecPublicPoint, ecdsaSignRaw, ecdsaVerifyRaw, ecdhShared } from "std/crypto/pure/weierstrass";
import { p256 } from "std/crypto/pure/p256";
import { p384 } from "std/crypto/pure/p384";
import { hashOf } from "std/crypto/pure/hash";
import { kindSha256 } from "std/crypto/pure/state";
import { randomOctets } from "std/crypto/pure/random";

const rounds = 7;
let sink: number = 0;

function median(xs: number[]): number {
	const s = xs.slice(0).sort((a, b) => a - b);
	return s[s.length >> 1];
}

/** Nanoseconds per call of `f`: the median of rounds of at least 50 ms each. */
function nsPer(f: (n: int32) => void, calls: int32): number {
	f(calls >> 3);
	const out: number[] = [];
	for (let r = 0; r < rounds; r++) {
		let n = calls;
		let t = performance.now();
		f(n);
		let dt = performance.now() - t;
		while (dt < 50) {
			n = n * 2;
			t = performance.now();
			f(n);
			dt = performance.now() - t;
		}
		out.push(dt * 1e6 / n);
	}
	return median(out);
}

function sample(md: Readonly<Modulus>): Limbs {
	const bytes = randomOctets(4 * md.words);
	bytes[0] = 0;
	return fromBytes(md, bytes, 0) as Limbs;
}

struct Operands {
	md: Readonly<Modulus>;
	a: Limbs;
	b: Limbs;
	c: Limbs;
	d: Limbs;
	g: Limbs;
}

function operands(md: Readonly<Modulus>): Operands {
	return { md, a: sample(md), b: sample(md), c: sample(md), d: sample(md), g: sample(md) };
}

function mulDependent(o: Operands, n: int32): void {
	let x = o.a;
	for (let i = 0; i < n; i++) x = mul(o.md, x, o.b);
	sink += x[0] as number;
}
function squareDependent(o: Operands, n: int32): void {
	let x = o.a;
	for (let i = 0; i < n; i++) x = square(o.md, x);
	sink += x[0] as number;
}
function addDependent(o: Operands, n: int32): void {
	let x = o.a;
	for (let i = 0; i < n; i++) x = add(o.md, x, o.b);
	sink += x[0] as number;
}
function subDependent(o: Operands, n: int32): void {
	let x = o.a;
	for (let i = 0; i < n; i++) x = sub(o.md, x, o.b);
	sink += x[0] as number;
}
function mulIndependent(o: Operands, n: int32): void {
	let w = o.a;
	let x = o.b;
	let y = o.c;
	let z = o.d;
	for (let i = 0; i < n; i++) {
		w = mul(o.md, w, o.g);
		x = mul(o.md, x, o.g);
		y = mul(o.md, y, o.g);
		z = mul(o.md, z, o.g);
	}
	sink += (w[0] + x[0] + y[0] + z[0]) as number;
}
function squareIndependent(o: Operands, n: int32): void {
	let w = o.a;
	let x = o.b;
	let y = o.c;
	let z = o.d;
	for (let i = 0; i < n; i++) {
		w = square(o.md, w);
		x = square(o.md, x);
		y = square(o.md, y);
		z = square(o.md, z);
	}
	sink += (w[0] + x[0] + y[0] + z[0]) as number;
}
function addIndependent(o: Operands, n: int32): void {
	let w = o.a;
	let x = o.b;
	let y = o.c;
	let z = o.d;
	for (let i = 0; i < n; i++) {
		w = add(o.md, w, o.g);
		x = add(o.md, x, o.g);
		y = add(o.md, y, o.g);
		z = add(o.md, z, o.g);
	}
	sink += (w[0] + x[0] + y[0] + z[0]) as number;
}
function subIndependent(o: Operands, n: int32): void {
	let w = o.a;
	let x = o.b;
	let y = o.c;
	let z = o.d;
	for (let i = 0; i < n; i++) {
		w = sub(o.md, w, o.g);
		x = sub(o.md, x, o.g);
		y = sub(o.md, y, o.g);
		z = sub(o.md, z, o.g);
	}
	sink += (w[0] + x[0] + y[0] + z[0]) as number;
}

function fieldRow(label: string, md: Readonly<Modulus>): void {
	const o = operands(md);
	const dep = (f: (o: Operands, n: int32) => void, calls: int32) => nsPer((n: int32) => f(o, n), calls);
	const pair = (name: string, one: (o: Operands, n: int32) => void, four: (o: Operands, n: int32) => void, calls: int32) =>
		`${name} ${dep(one, calls).toFixed(1)}/${(dep(four, calls) / 4).toFixed(1)}`;
	console.log(`${label} ns/op (dependent/independent): ${pair("mul", mulDependent, mulIndependent, 20000)}  ${pair("sq", squareDependent, squareIndependent, 20000)}  ${pair("add", addDependent, addIndependent, 50000)}  ${pair("sub", subDependent, subIndependent, 50000)}`);
}

function totals(curve: Readonly<Curve>, label: string, verifyOnly: boolean): void {
	const d = randomOctets(curve.size);
	d[0] = 0x11;
	const other = randomOctets(curve.size);
	other[0] = 0x22;
	const digest = hashOf(kindSha256, "sample".asBytes().slice(0));
	const pub = ecPublicPoint(curve, d) as uint8[];
	const sig = ecdsaSignRaw(curve, kindSha256, d, digest) as uint8[];
	const otherPoint = ecPublicPoint(curve, other) as uint8[];
	const verify = nsPer((n: int32) => { for (let i = 0; i < n; i++) sink += ecdsaVerifyRaw(curve, pub, digest, sig) ? 1 : 0; }, 8) / 1000;
	let text = `${label} us/op: verify ${verify.toFixed(2)}`;
	if (!verifyOnly) {
		const sign = nsPer((n: int32) => { for (let i = 0; i < n; i++) sink += (ecdsaSignRaw(curve, kindSha256, d, digest) as uint8[]).length; }, 8) / 1000;
		const ecdh = nsPer((n: int32) => { for (let i = 0; i < n; i++) sink += (ecdhShared(curve, d, otherPoint) as uint8[]).length; }, 8) / 1000;
		text += `  sign ${sign.toFixed(2)}  ecdh ${ecdh.toFixed(2)}`;
	}
	console.log(text);
}

fieldRow("P-256 field", p256.math.field);
fieldRow("P-384 field", p384.math.field);
fieldRow("P-256 order", p256.math.order);
fieldRow("P-384 order", p384.math.order);
totals(p256, "P-256", false);
totals(p384, "P-384", false);
console.log(`sink ${sink}`);

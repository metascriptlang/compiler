// The group level of the P-256 and P-384 code: ns per point formula and us per scalar multiplication, one process.
// The per-operation rows are pcurveFieldBench.ms.

import { Point, CurveMath, Affine, basePoint, dbl, addPoints, mulSecret, mulBase, mulDoubleBasePublic, toJacobian, jdbl, jadd, jaddAffine, p256Math, p384Math } from "std/crypto/pure/pcurve";
import { randomOctets } from "std/crypto/pure/random";

let sink: number = 0;

function median(xs: number[]): number {
	const s = xs.slice(0).sort((a, b) => a - b);
	return s[s.length >> 1];
}

/** Nanoseconds per iteration: the median of 7 rounds of at least 40 ms each. */
function nsPer(f: (n: int32) => void, first: int32): number {
	f(first);
	const out: number[] = [];
	for (let r = 0; r < 7; r++) {
		let n = first;
		let t = performance.now();
		f(n);
		let dt = performance.now() - t;
		while (dt < 40) {
			n = n * 2;
			t = performance.now();
			f(n);
			dt = performance.now() - t;
		}
		out.push(dt * 1e6 / n);
	}
	return median(out);
}

function scalar(size: int32): uint8[] {
	const s = randomOctets(size);
	s[0] = 0x7f;
	return s;
}

function run(label: string, cm: Readonly<CurveMath>): void {
	const size = (4 * cm.field.words) as int32;
	const p = mulSecret(cm, basePoint(cm), scalar(size)) as Point;
	const q = mulSecret(cm, basePoint(cm), scalar(size)) as Point;
	const jp = toJacobian(cm, p);
	const jq = toJacobian(cm, q);
	const affine: Affine = { x: cm.gx, y: cm.gy };
	const complete = (n: int32) => { let r = p; for (let i = 0; i < n; i++) r = dbl(cm, r); sink += r.x[0] as number; };
	const completeAdd = (n: int32) => { let r = p; for (let i = 0; i < n; i++) r = addPoints(cm, r, q); sink += r.x[0] as number; };
	const jacobianDouble = (n: int32) => { let r = jp; for (let i = 0; i < n; i++) r = jdbl(cm, r); sink += r.x[0] as number; };
	const jacobianAdd = (n: int32) => { let r = jp; for (let i = 0; i < n; i++) r = jadd(cm, r, jq); sink += r.x[0] as number; };
	const jacobianMixed = (n: int32) => { let r = jp; for (let i = 0; i < n; i++) r = jaddAffine(cm, r, affine); sink += r.x[0] as number; };
	console.log(`${label} ns/formula: complete dbl ${nsPer(complete, 1000).toFixed(0)} add ${nsPer(completeAdd, 1000).toFixed(0)}  Jacobian dbl ${nsPer(jacobianDouble, 1000).toFixed(0)} add ${nsPer(jacobianAdd, 1000).toFixed(0)} mixed ${nsPer(jacobianMixed, 1000).toFixed(0)}`);
	const k1 = scalar(size);
	const k2 = scalar(size);
	const secret = nsPer((n: int32) => { for (let i = 0; i < n; i++) sink += (mulSecret(cm, q, k1) as Point).x[0] as number; }, 8) / 1000;
	const base = nsPer((n: int32) => { for (let i = 0; i < n; i++) sink += (mulBase(cm, k1) as Point).x[0] as number; }, 8) / 1000;
	const double = nsPer((n: int32) => { for (let i = 0; i < n; i++) sink += (mulDoubleBasePublic(cm, k1, q, k2) as Point).x[0] as number; }, 8) / 1000;
	console.log(`${label} us/multiplication: secret ${secret.toFixed(1)}  base ${base.toFixed(1)}  double-base public ${double.toFixed(1)}`);
}

run("P-256", p256Math);
run("P-384", p384Math);
console.log(`sink ${sink}`);

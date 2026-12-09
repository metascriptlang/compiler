import {
	Limbs, Modulus, zeroLimbs, mul, add, sub, opp, invert, equal, fromBytes, toBytes,
	toMontgomery, fromMontgomery, reduceBytes,
} from "./montgomery";
import {
	CurveMath, Point, Jacobian, Affine, basePoint, identity, isIdentity, dbl, addPoints, neg, mulSecret, mulBase, mulDoubleBasePublic,
	doubleBaseXMatches, invertOrder, affineBytes, decodePoint, toJacobian, fromJacobian, jdbl, jadd, jaddAffine, baseWindowBits, encodePoint, sqrt, isSquare, p256Math, p384Math,
} from "./pcurve";
import { encodeHex } from "../../core/encoding";
when (js) {
	import { bigPublicPoint, bigEcdhShared } from "./bigCurve";
	import { bigFromBytes, bigToBytes } from "./bigint";
}

// Expected values: Python integers on the SEC 2 constants (a and b below are
// the repeated 0123456789abcdef and fedcba9876543210 words).

function plain(md: Readonly<Modulus>, hex: string): Limbs {
	const limbs = fromBytes(md, hex.decodeHex(), 0);
	if (limbs == null) throw new Error(`not below the modulus: ${hex}`);
	return limbs;
}

function mont(md: Readonly<Modulus>, hex: string): Limbs {
	return toMontgomery(md, plain(md, hex));
}

function hexOf(md: Readonly<Modulus>, a: Limbs): string {
	return encodeHex(toBytes(md, fromMontgomery(md, a)));
}

function pointHex(cm: Readonly<CurveMath>, p: Point): string {
	const bytes = encodePoint(cm, p);
	return bytes == null ? "identity" : encodeHex(bytes as uint8[]);
}

const a256 = "0123456789abcdef".repeat(4);
const b256 = "fedcba9876543210".repeat(4);
const a384 = "0123456789abcdef".repeat(6);
const b384 = "fedcba9876543210".repeat(6);

test "field and scalar products, sums and differences match known values" {
	const fp = p256Math.field;
	const fn = p256Math.order;
	assert hexOf(fp, mul(fp, mont(fp, a256), mont(fp, b256))) == "75e0fb4dfbe38a54f2f1809043cd2b48a801bd52c02492164d2810a05c7a8411";
	assert hexOf(fn, mul(fn, mont(fn, a256), mont(fn, b256))) == "8533a1d491863c17e969adb91a2e056e9cbee1672e03cce3bf9bbd9f3d39f048";
	assert hexOf(fp, add(fp, mont(fp, a256), mont(fp, b256))) == "00000000fffffffeffffffffffffffffffffffff000000000000000000000000";
	assert hexOf(fp, sub(fp, mont(fp, a256), mont(fp, b256))) == "02468ace13579bdf02468acf13579bde02468ad013579bde02468acf13579bde";
	assert hexOf(fp, sub(fp, mont(fp, b256), mont(fp, a256))) == "fdb97530eca86421fdb97530eca86421fdb97530eca86421fdb97530eca86421";
	const gp = p384Math.field;
	const gn = p384Math.order;
	assert hexOf(gp, mul(gp, mont(gp, a384), mont(gp, b384))) == "aec1f2b7679bcb63d21ac547fa752f95f69591d93d0a5f0b9958df7f54a2afd11d208a579be16fc8b6a6b8f5d4c26731";
	assert hexOf(gn, mul(gn, mont(gn, a384), mont(gn, b384))) == "0df01bc78fb415533a6da720d04fc378d84a2c8c314dd2c0750759d904b1e99ae953dc7f612cb7241024edc65c4cdd71";
	assert hexOf(gp, add(gp, mont(gp, a384), mont(gp, b384))) == "000000000000000000000000000000000000000000000000000000000000000100000000ffffffffffffffff00000000";
	assert hexOf(gp, sub(gp, mont(gp, a384), mont(gp, b384))) == "02468acf13579bde02468acf13579bde02468acf13579bde02468acf13579bdd02468ace13579bde02468ad013579bde";
}

test "the inverse multiplies back to one in both fields and both scalar rings" {
	for (const md of [p256Math.field, p256Math.order]) {
		const x = mont(md, a256);
		assert equal(md, mul(md, x, invert(md, x)), md.one);
	}
	for (const md of [p384Math.field, p384Math.order]) {
		const x = mont(md, a384);
		assert equal(md, mul(md, x, invert(md, x)), md.one);
	}
	assert hexOf(p256Math.field, invert(p256Math.field, mont(p256Math.field, a256))) == "de81eb370af1f92cc7b6d08f0a124a1ec6de1a033b9b93de117b5254f0490691";
	assert hexOf(p256Math.order, invert(p256Math.order, mont(p256Math.order, a256))) == "1359162ede91207ccaea1de94afc63c1db5a967c1e6e21f91ef9f077f20a46b6";
	assert hexOf(p384Math.field, invert(p384Math.field, mont(p384Math.field, a384))) == "083ba7221f8540bce4baa0d81a28cd3a9cd5fda67bd6eacf37bcee804c2e7a83953328d6fdb7499c7a3679d32aec85a7";
	assert hexOf(p384Math.order, invert(p384Math.order, mont(p384Math.order, a384))) == "46ae825365df7a1d62825d81fa487fc38308db2cd6f56ceb22e631917f150eb006e8baeef59facc741d22ac15aad230b";
}

test "the Montgomery form round-trips, a value not below the modulus is refused, and the m' constants invert the low limb" {
	const fp = p256Math.field;
	assert encodeHex(toBytes(fp, fromMontgomery(fp, mont(fp, a256)))) == a256;
	assert encodeHex(toBytes(p384Math.order, fromMontgomery(p384Math.order, mont(p384Math.order, b384)))) == b384;
	assert fromBytes(fp, toBytes(fp, fp.m), 0) == null;
	assert fromBytes(p384Math.order, toBytes(p384Math.order, p384Math.order.m), 0) == null;
	for (const md of [p256Math.field, p256Math.order, p384Math.field, p384Math.order]) {
		assert md.m[0] * md.mPrime + 1 == 0;
	}
}

test "a square has a root whose square is it, and minus a square has none" {
	for (const cm of [p256Math, p384Math]) {
		const f = cm.field;
		const x = mont(f, cm.field.words == 8 ? a256 : a384);
		const xx = mul(f, x, x);
		const root = sqrt(cm, xx);
		assert root != null;
		assert equal(f, mul(f, root as Limbs, root as Limbs), xx);
		assert isSquare(cm, xx);
		assert sqrt(cm, opp(f, xx)) == null;
		assert !isSquare(cm, opp(f, xx));
	}
}

test "2G matches the known point by doubling, by complete addition and by scalar multiplication" {
	const two256 = "02".padStart(64, "0").decodeHex();
	const g256 = basePoint(p256Math);
	const want256 = "047cf27b188d034f7e8a52380304b51ac3c08969e277f21b35a60b48fc4766997807775510db8ed040293d9ac69f7430dbba7dade63ce982299e04b79d227873d1";
	assert pointHex(p256Math, dbl(p256Math, g256)) == want256;
	assert pointHex(p256Math, addPoints(p256Math, g256, g256)) == want256;
	assert pointHex(p256Math, mulSecret(p256Math, g256, two256) as Point) == want256;
	const two384 = "02".padStart(96, "0").decodeHex();
	const g384 = basePoint(p384Math);
	const want384 = "0408d999057ba3d2d969260045c55b97f089025959a6f434d651d207d19fb96e9e4fe0e86ebe0e64f85b96a9c75295df618e80f1fa5b1b3cedb7bfe8dffd6dba74b275d875bc6cc43e904e505f256ab4255ffd43e94d39e22d61501e700a940e80";
	assert pointHex(p384Math, dbl(p384Math, g384)) == want384;
	assert pointHex(p384Math, mulSecret(p384Math, g384, two384) as Point) == want384;
	assert pointHex(p256Math, mulBase(p256Math, two256) as Point) == want256;
	assert pointHex(p384Math, mulBase(p384Math, two384) as Point) == want384;
}

test "the generator times the group order is the identity, and times n - 1 is minus the generator" {
	for (const cm of [p256Math, p384Math]) {
		const n = toBytes(cm.order, cm.order.m);
		const g = basePoint(cm);
		assert mulSecret(cm, g, n) == null;
		assert mulBase(cm, n) == null;
		const nMinusOne = n.slice(0);
		nMinusOne[n.length - 1] = (nMinusOne[n.length - 1] - 1) as uint8;
		const minusG = mulSecret(cm, g, nMinusOne);
		assert minusG != null;
		assert pointHex(cm, minusG as Point) == pointHex(cm, neg(cm, g));
		const one = new Array<uint8>(n.length);
		one[n.length - 1] = 1;
		assert mulDoubleBasePublic(cm, nMinusOne, g, one) == null;
		assert pointHex(cm, mulDoubleBasePublic(cm, one, g, one) as Point) == pointHex(cm, dbl(cm, g));
	}
}

function samePoint(cm: Readonly<CurveMath>, p: Point, q: Point): boolean {
	const f = cm.field;
	return equal(f, mul(f, p.x, q.z), mul(f, q.x, p.z)) && equal(f, mul(f, p.y, q.z), mul(f, q.y, p.z));
}

/** `v · 2^shift` as `size` big-endian bytes; null when it does not fit. */
function shifted(size: int32, v: int32, shift: int32): uint8[] | null {
	const out = new Array<uint8>(size);
	for (let bit = 0; bit < 31; bit++) {
		if (((v >> bit) & 1) == 0) continue;
		const at = shift + bit;
		if (at >= 8 * size) return null;
		out[size - 1 - (at >> 3)] = ((out[size - 1 - (at >> 3)] as int32) | (1 << (at & 7))) as uint8;
	}
	return out;
}

test "every entry of the native base table is j·2^(b·i)·G: the scalar j·2^(b·i) reads entry j of window i, and the largest j reads its negation and then window i + 1" {
	when (c) {
		for (const cm of [p256Math, p384Math]) {
			const size = 4 * cm.field.words;
			const bits = baseWindowBits(cm);
			let base = basePoint(cm);
			for (let i = 0; bits * i < 8 * size; i++) {
				let want = base;
				for (let j = 1; j <= 1 << (bits - 1); j++) {
					const k = shifted(size, j, bits * i);
					if (k != null) {
						const got = mulBase(cm, k as uint8[]);
						assert got != null;
						assert samePoint(cm, got as Point, want), `${size} window ${i} entry ${j}`;
					}
					want = addPoints(cm, want, base);
				}
				for (let j = 0; j < bits; j++) base = dbl(cm, base);
			}
		}
	}
}

test "the JS base table reads d·64^w·G for digits 1, 2, 31, 32 and 33, the last as -31 with a carry into window w + 1" {
	when (js) {
		for (const cm of [p256Math, p384Math]) {
			const size = 4 * cm.field.words;
			const n = bigFromBytes(toBytes(cm.order, cm.order.m));
			const g = bigPublicPoint(size, bigToBytes(1n, size)) as uint8[];
			for (let w = 0; 6 * w < 8 * size; w++) {
				for (const d of [1, 2, 31, 32, 33]) {
					const k = BigInt(d) << BigInt(6 * w);
					if (k >= n) continue;
					const scalar = bigToBytes(k, size);
					const viaTable = bigPublicPoint(size, scalar) as uint8[];
					assert encodeHex(viaTable.slice(1, 1 + size)) == encodeHex(bigEcdhShared(size, scalar, g) as uint8[]);
				}
			}
			const last = bigToBytes(n - 1n, size);
			assert encodeHex(bigPublicPoint(size, last) as uint8[]) == pointHex(cm, neg(cm, basePoint(cm)));
		}
	}
}

/** k·p by binary double-and-add on the complete formulas, the oracle of the Jacobian multiplications below. */
function ladder(cm: Readonly<CurveMath>, p: Point, k: Readonly<uint8[]>): Point {
	let r = identity(cm);
	for (let i = 0; i < k.length; i++) {
		for (let bit = 7; bit >= 0; bit--) {
			r = dbl(cm, r);
			if ((((k[i] as int32) >> bit) & 1) == 1) r = addPoints(cm, r, p);
		}
	}
	return r;
}

/** Whether `got` is the point `want`, the identity being null. */
function agrees(cm: Readonly<CurveMath>, got: Point | null, want: Point): boolean {
	if (isIdentity(cm, want)) return got == null;
	return got != null && samePoint(cm, got as Point, want);
}

function subtractSmall(n: Readonly<uint8[]>, v: int32): uint8[] {
	const out = n.slice(0);
	let borrow = v;
	for (let i = out.length - 1; i >= 0 && borrow > 0; i--) {
		const d = out[i] - borrow;
		out[i] = (d & 255) as uint8;
		borrow = d < 0 ? 1 : 0;
	}
	return out;
}

function smallScalar(size: int32, v: int32): uint8[] {
	const out = new Array<uint8>(size);
	out[size - 1] = (v & 255) as uint8;
	out[size - 2] = ((v >> 8) & 255) as uint8;
	return out;
}

let seed: uint32 = 0x2545f491;

function nextByte(): uint8 {
	seed ^= seed << 13;
	seed ^= seed >> 17;
	seed ^= seed << 5;
	return (seed >> 11) as uint8;
}

/** Scalars below the group order whose signed windows hit 0, 1, 15, 16, the largest digit and a carry out of the top window, and 12 random ones. */
function edgeScalars(cm: Readonly<CurveMath>): uint8[][] {
	const size = 4 * cm.field.words;
	const n = toBytes(cm.order, cm.order.m);
	const out: uint8[][] = [];
	for (const v of [0, 1, 2, 3, 15, 16, 17, 31, 32, 33, 63, 64, 65, 1023, 1024, 1025]) out.push(smallScalar(size, v));
	for (const v of [1, 2, 15, 16, 17, 31, 32, 33, 63]) out.push(subtractSmall(n, v));
	for (const pattern of [[0x84, 0x21, 0x08, 0x42, 0x10], [0x10], [0xf0], [0x0f], [0x88], [0x55], [0xaa], [0x7f], [0x80, 0, 0, 0, 0]]) {
		const k = new Array<uint8>(size);
		for (let i = 0; i < size; i++) k[i] = pattern[i % pattern.length] as uint8;
		out.push(k);
	}
	for (let i = 0; i < 12; i++) {
		const k = new Array<uint8>(size);
		for (let j = 0; j < size; j++) k[j] = nextByte();
		k[0] = (k[0] & 0x7f) as uint8;
		out.push(k);
	}
	return out;
}

test "k·G of the base comb equals the ladder for every signed digit 0 to 2^(b-1) and its negation in four windows, and for edge and random scalars" {
	for (const cm of [p256Math, p384Math]) {
		const size = 4 * cm.field.words;
		const bits = baseWindowBits(cm);
		const g = basePoint(cm);
		let scalars = edgeScalars(cm);
		for (const window of [0, 1, 8 * size / bits / 2, 8 * size / bits - 1]) {
			for (let d = 0; d <= 1 << (bits - 1); d++) {
				const plus = shifted(size, d, bits * window);
				if (plus != null) scalars.push(plus as uint8[]);
				const minus = shifted(size, (1 << bits) - d, bits * window);
				if (minus != null) scalars.push(minus as uint8[]);
			}
		}
		const n = toBytes(cm.order, cm.order.m);
		for (const k of scalars) {
			if (!below(k, n)) continue;
			assert agrees(cm, mulBase(cm, k), ladder(cm, g, k)), `${size} ${encodeHex(k)}`;
		}
	}
}

/** Whether the big-endian `a` is below `b`. */
function below(a: Readonly<uint8[]>, b: Readonly<uint8[]>): boolean {
	for (let i = 0; i < a.length; i++) {
		if (a[i] != b[i]) return a[i] < b[i];
	}
	return false;
}

test "k·p of a secret scalar equals the double-and-add ladder, for points of small and random order of multiple and edge scalars" {
	for (const cm of [p256Math, p384Math]) {
		const size = 4 * cm.field.words;
		const g = basePoint(cm);
		let points: Point[] = [g, neg(cm, g), dbl(cm, g), addPoints(cm, dbl(cm, g), g)];
		for (let j = 4; j <= 20; j++) points.push(ladder(cm, g, smallScalar(size, j)));
		points.push(ladder(cm, g, edgeScalars(cm)[40]));
		const scalars = edgeScalars(cm);
		for (let pi = 0; pi < points.length; pi++) {
			for (let si = 0; si < scalars.length; si += pi < 4 ? 1 : 5) {
				assert agrees(cm, mulSecret(cm, points[pi], scalars[si]), ladder(cm, points[pi], scalars[si])), `${cm.field.words} point ${pi} scalar ${si}`;
			}
		}
	}
}

test "a·G + b·q of public scalars equals the sum of two ladders, including a = 0, b = 0, q = G and q = -G" {
	for (const cm of [p256Math, p384Math]) {
		const size = 4 * cm.field.words;
		const g = basePoint(cm);
		const q = ladder(cm, g, edgeScalars(cm)[44]);
		const scalars = edgeScalars(cm);
		for (const point of [q, g, neg(cm, g)]) {
			for (let i = 0; i < scalars.length; i += 3) {
				for (let j = 0; j < scalars.length; j += 7) {
					const want = addPoints(cm, ladder(cm, g, scalars[i]), ladder(cm, point, scalars[j]));
					assert agrees(cm, mulDoubleBasePublic(cm, scalars[i], point, scalars[j]), want), `${size} ${i} ${j}`;
				}
			}
		}
		assert mulDoubleBasePublic(cm, smallScalar(size, 0), g, smallScalar(size, 0)) == null;
	}
}

test "the final addition of a verification meets p = q (q = g with equal scalars, q = c·g with a = c·b) and p = -q (q = -g with equal scalars)" {
	for (const cm of [p256Math, p384Math]) {
		const size = 4 * cm.field.words;
		const g = basePoint(cm);
		const o = cm.order;
		for (const b of edgeScalars(cm)) {
			assert agrees(cm, mulDoubleBasePublic(cm, b, g, b), ladder(cm, g, mulOrder(o, b, 2)));
			assert mulDoubleBasePublic(cm, b, neg(cm, g), b) == null;
			const seven = ladder(cm, g, smallScalar(size, 7));
			assert agrees(cm, mulDoubleBasePublic(cm, mulOrder(o, b, 7), seven, b), ladder(cm, g, mulOrder(o, b, 14)));
		}
	}
}

test "the x comparison of a double-base sum accepts r = x mod n, accepts r = x - n for a point with x in [n, p), and refuses a wrong r, r = n - 1 and an identity sum" {
	for (const cm of [p256Math, p384Math]) {
		const size = 4 * cm.field.words;
		const o = cm.order;
		const g = basePoint(cm);
		const one = smallScalar(size, 1);
		const zero = smallScalar(size, 0);
		const n = toBytes(o, o.m);
		const q = ladder(cm, g, edgeScalars(cm)[44]);
		const scalars = edgeScalars(cm);
		const aG: Map<int32, Point> = new Map();
		const bQ: Map<int32, Point> = new Map();
		for (let i = 1; i < scalars.length; i += 4) aG.set(i, ladder(cm, g, scalars[i]));
		for (let j = 1; j < scalars.length; j += 5) bQ.set(j, ladder(cm, q, scalars[j]));
		for (let i = 1; i < scalars.length; i += 4) {
			for (let j = 1; j < scalars.length; j += 5) {
				const sum = addPoints(cm, aG.get(i) as Point, bQ.get(j) as Point);
				const xy = isIdentity(cm, sum) ? null : affineBytes(cm, sum);
				if (xy == null) continue;
				const r = toBytes(o, reduceBytes(o, xy[0], 0));
				assert doubleBaseXMatches(cm, scalars[i], q, scalars[j], r), `${size} ${i} ${j}`;
				const wrong = r.slice(0);
				wrong[size - 1] = (wrong[size - 1] ^ 2) as uint8;
				assert !doubleBaseXMatches(cm, scalars[i], q, scalars[j], wrong), `${size} ${i} ${j} wrong`;
				assert !doubleBaseXMatches(cm, scalars[i], q, scalars[j], subtractSmall(n, 1)), `${size} ${i} ${j} n - 1`;
			}
		}
		let found = 0;
		for (let t = 1; t < 64 && found < 3; t++) {
			const x = n.slice(0);
			let carry = t;
			for (let i = size - 1; i >= 0 && carry > 0; i--) {
				const v = (x[i] as int32) + carry;
				x[i] = (v & 255) as uint8;
				carry = v >> 8;
			}
			const compressed: uint8[] = [2];
			const point = decodePoint(cm, compressed.concat(x));
			if (point == null) continue;
			found++;
			assert doubleBaseXMatches(cm, zero, point as Point, one, smallScalar(size, t)), `${size} x = n + ${t}`;
			assert !doubleBaseXMatches(cm, zero, point as Point, one, smallScalar(size, t + 1)), `${size} x = n + ${t}, r + 1`;
			assert !doubleBaseXMatches(cm, zero, point as Point, one, subtractSmall(n, 1)), `${size} x = n + ${t}, n - 1`;
		}
		assert found > 0;
		assert !doubleBaseXMatches(cm, one, neg(cm, g), one, one);
		assert !doubleBaseXMatches(cm, one, identity(cm), one, one);
	}
}

test "the order inversion equals the exponentiation by n - 2 for 0, 1, n - 1, edge and random scalars, and multiplies back to one" {
	for (const cm of [p256Math, p384Math]) {
		const size = 4 * cm.field.words;
		const o = cm.order;
		const scalars = edgeScalars(cm);
		for (let i = 0; i < 24; i++) {
			const k = new Array<uint8>(size);
			for (let j = 1; j < size; j++) k[j] = nextByte();
			scalars.push(k);
		}
		for (const k of scalars) {
			const v = fromBytes(o, k, 0);
			if (v == null) continue;
			const a = toMontgomery(o, v as Limbs);
			const got = invertOrder(cm, a);
			assert equal(o, got, invert(o, a)), `${size} ${encodeHex(k)}`;
			if (equal(o, a, zeroLimbs())) continue;
			assert equal(o, mul(o, a, got), o.one), `${size} ${encodeHex(k)} times its inverse`;
		}
	}
}

/** b·c modulo the group order, as big-endian bytes. */
function mulOrder(o: Readonly<Modulus>, b: Readonly<uint8[]>, c: int32): uint8[] {
	const x = toMontgomery(o, fromBytes(o, b, 0) as Limbs);
	const y = toMontgomery(o, fromBytes(o, smallScalar(b.length, c), 0) as Limbs);
	return toBytes(o, fromMontgomery(o, mul(o, x, y)));
}

test "the Jacobian formulas meet every exceptional case: p + p, p + -p, the identity on either side, and the mixed forms" {
	for (const cm of [p256Math, p384Math]) {
		const f = cm.field;
		const g = basePoint(cm);
		const p = toJacobian(cm, ladder(cm, g, edgeScalars(cm)[44]));
		const proj = fromJacobian(cm, p) as Point;
		const minus: Jacobian = { x: p.x, y: opp(f, p.y), z: p.z };
		assert agrees(cm, fromJacobian(cm, jdbl(cm, p)), dbl(cm, proj));
		assert agrees(cm, fromJacobian(cm, jadd(cm, p, p)), dbl(cm, proj));
		assert fromJacobian(cm, jadd(cm, p, minus)) == null;
		assert agrees(cm, fromJacobian(cm, jadd(cm, p, jdbl(cm, p))), addPoints(cm, proj, dbl(cm, proj)));
		assert fromJacobian(cm, jdbl(cm, toJacobian(cm, identity(cm)))) == null;
		const inf = toJacobian(cm, identity(cm));
		assert agrees(cm, fromJacobian(cm, jadd(cm, inf, p)), proj);
		assert agrees(cm, fromJacobian(cm, jadd(cm, p, inf)), proj);
		assert fromJacobian(cm, jadd(cm, inf, inf)) == null;
		const two = toJacobian(cm, dbl(cm, g));
		const a: Affine = { x: cm.gx, y: cm.gy };
		assert agrees(cm, fromJacobian(cm, jaddAffine(cm, two, a)), addPoints(cm, dbl(cm, g), g));
		assert agrees(cm, fromJacobian(cm, jaddAffine(cm, p, a)), addPoints(cm, proj, g));
		assert agrees(cm, fromJacobian(cm, jaddAffine(cm, inf, a)), g);
		assert agrees(cm, fromJacobian(cm, jaddAffine(cm, p, { x: zeroLimbs(), y: zeroLimbs() })), proj);
		assert fromJacobian(cm, jaddAffine(cm, toJacobian(cm, g), { x: cm.gx, y: opp(f, cm.gy) })) == null;
	}
}

import {
	Limbs, Modulus, mul, square, add, sub, opp, half, invert, equal, nonzero, select, fromBytes, reduceBytes, toBytes,
	toMontgomery, fromMontgomery,
} from "std/crypto/pure/montgomery";
import { p256Math, p384Math } from "std/crypto/pure/pcurve";

// The reference below is the 32-bit word-by-word Montgomery field these backends ran on before the native
// backend moved to 64-bit limbs; the new field must agree with it on every value, in every domain.

type Words = uint32[12];

struct RefModulus {
	words: int32;
	mPrime: uint32;
	m: Words;
	r2: Words;
	one: Words;
	invExp: Words;
}

const p256Field: RefModulus = {
	words: 8,
	mPrime: 0x00000001,
	m: [
		0xffffffff, 0xffffffff, 0xffffffff, 0x00000000, 0x00000000, 0x00000000,
		0x00000001, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	r2: [
		0x00000003, 0x00000000, 0xffffffff, 0xfffffffb, 0xfffffffe, 0xffffffff,
		0xfffffffd, 0x00000004, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	one: [
		0x00000001, 0x00000000, 0x00000000, 0xffffffff, 0xffffffff, 0xffffffff,
		0xfffffffe, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	invExp: [
		0xfffffffd, 0xffffffff, 0xffffffff, 0x00000000, 0x00000000, 0x00000000,
		0x00000001, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
};

const p256Order: RefModulus = {
	words: 8,
	mPrime: 0xee00bc4f,
	m: [
		0xfc632551, 0xf3b9cac2, 0xa7179e84, 0xbce6faad, 0xffffffff, 0xffffffff,
		0x00000000, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	r2: [
		0xbe79eea2, 0x83244c95, 0x49bd6fa6, 0x4699799c, 0x2b6bec59, 0x2845b239,
		0xf3d95620, 0x66e12d94, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	one: [
		0x039cdaaf, 0x0c46353d, 0x58e8617b, 0x43190552, 0x00000000, 0x00000000,
		0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	invExp: [
		0xfc63254f, 0xf3b9cac2, 0xa7179e84, 0xbce6faad, 0xffffffff, 0xffffffff,
		0x00000000, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
};

const p384Field: RefModulus = {
	words: 12,
	mPrime: 0x00000001,
	m: [
		0xffffffff, 0x00000000, 0x00000000, 0xffffffff, 0xfffffffe, 0xffffffff,
		0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
	],
	r2: [
		0x00000001, 0xfffffffe, 0x00000000, 0x00000002, 0x00000000, 0xfffffffe,
		0x00000000, 0x00000002, 0x00000001, 0x00000000, 0x00000000, 0x00000000,
	],
	one: [
		0x00000001, 0xffffffff, 0xffffffff, 0x00000000, 0x00000001, 0x00000000,
		0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	invExp: [
		0xfffffffd, 0x00000000, 0x00000000, 0xffffffff, 0xfffffffe, 0xffffffff,
		0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
	],
};

const p384Order: RefModulus = {
	words: 12,
	mPrime: 0xe88fdc45,
	m: [
		0xccc52973, 0xecec196a, 0x48b0a77a, 0x581a0db2, 0xf4372ddf, 0xc7634d81,
		0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
	],
	r2: [
		0x19b409a9, 0x2d319b24, 0xdf1aa419, 0xff3d81e5, 0xfcb82947, 0xbc3e483a,
		0x4aab1cc5, 0xd40d4917, 0x28266895, 0x3fb05b7a, 0x2b39bf21, 0x0c84ee01,
	],
	one: [
		0x333ad68d, 0x1313e695, 0xb74f5885, 0xa7e5f24d, 0x0bc8d220, 0x389cb27e,
		0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	invExp: [
		0xccc52971, 0xecec196a, 0x48b0a77a, 0x581a0db2, 0xf4372ddf, 0xc7634d81,
		0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
	],
};

function zero(): Words {
	return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
}

function refLoad(md: Readonly<RefModulus>, bytes: Readonly<uint8[]>): Words {
	let out = zero();
	const size = 4 * md.words;
	for (let i = 0; i < size; i++) {
		const at = size - 1 - i;
		out[at >> 2] |= (bytes[i] as uint32) << (((at & 3) * 8) as uint32);
	}
	return out;
}

function refBytes(md: Readonly<RefModulus>, a: Readonly<Words>): uint8[] {
	const size = 4 * md.words;
	const out = new Array<uint8>(size);
	for (let i = 0; i < size; i++) {
		const at = size - 1 - i;
		out[i] = (a[at >> 2] >> (((at & 3) * 8) as uint32)) as uint8;
	}
	return out;
}

function refBelow(md: Readonly<RefModulus>, a: Readonly<Words>): boolean {
	let borrow: uint64 = 0;
	for (let i = 0; i < md.words; i++) {
		const x = (a[i] as uint64) - (md.m[i] as uint64) - borrow;
		borrow = x >> 63;
	}
	return borrow == 1;
}

function refSelect(flag: uint32, a: Readonly<Words>, b: Readonly<Words>, n: int32): Words {
	const mask = (0 as uint32) - flag;
	let out = zero();
	for (let i = 0; i < n; i++) out[i] = (a[i] & ~mask) | (b[i] & mask);
	return out;
}

function refSubtractOnce(md: Readonly<RefModulus>, t: Readonly<Words>, top: uint32): Words {
	let d = zero();
	let borrow: uint64 = 0;
	for (let i = 0; i < md.words; i++) {
		const x = (t[i] as uint64) - (md.m[i] as uint64) - borrow;
		d[i] = x as uint32;
		borrow = x >> 63;
	}
	return refSelect((((top as uint64) - borrow) >> 63) as uint32, d, t, md.words);
}

function refMul(md: Readonly<RefModulus>, a: Readonly<Words>, b: Readonly<Words>): Words {
	const n = md.words;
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
	let low = zero();
	for (let i = 0; i < n; i++) low[i] = t[i];
	return refSubtractOnce(md, low, t[n]);
}

function refAdd(md: Readonly<RefModulus>, a: Readonly<Words>, b: Readonly<Words>): Words {
	let s = zero();
	let carry: uint64 = 0;
	for (let i = 0; i < md.words; i++) {
		const x = (a[i] as uint64) + (b[i] as uint64) + carry;
		s[i] = x as uint32;
		carry = x >> 32;
	}
	return refSubtractOnce(md, s, carry as uint32);
}

function refSub(md: Readonly<RefModulus>, a: Readonly<Words>, b: Readonly<Words>): Words {
	let d = zero();
	let borrow: uint64 = 0;
	for (let i = 0; i < md.words; i++) {
		const x = (a[i] as uint64) - (b[i] as uint64) - borrow;
		d[i] = x as uint32;
		borrow = x >> 63;
	}
	const mask = (0 as uint32) - (borrow as uint32);
	let out = zero();
	let carry: uint64 = 0;
	for (let i = 0; i < md.words; i++) {
		const x = (d[i] as uint64) + ((md.m[i] & mask) as uint64) + carry;
		out[i] = x as uint32;
		carry = x >> 32;
	}
	return out;
}

function refInvert(md: Readonly<RefModulus>, a: Readonly<Words>): Words {
	const table: Words[] = [md.one, a];
	for (let i = 2; i < 16; i++) table.push(refMul(md, table[i - 1], a));
	let r: Words = md.one;
	for (let i = md.words - 1; i >= 0; i--) {
		for (let shift = 28; shift >= 0; shift -= 4) {
			r = refMul(md, r, r);
			r = refMul(md, r, r);
			r = refMul(md, r, r);
			r = refMul(md, r, r);
			const nibble = ((md.invExp[i] >> (shift as uint32)) & 15) as int32;
			if (nibble != 0) r = refMul(md, r, table[nibble]);
		}
	}
	return r;
}

struct Pair {
	name: string;
	ref: Readonly<RefModulus>;
	md: Readonly<Modulus>;
}

const pairs: Pair[] = [
	{ name: "p256 field", ref: p256Field, md: p256Math.field },
	{ name: "p256 order", ref: p256Order, md: p256Math.order },
	{ name: "p384 field", ref: p384Field, md: p384Math.field },
	{ name: "p384 order", ref: p384Order, md: p384Math.order },
];

let seed: uint32 = 0x2545f491;

function nextByte(): uint8 {
	seed ^= seed << 13;
	seed ^= seed >> 17;
	seed ^= seed << 5;
	return (seed >> 11) as uint8;
}

/** Values below the modulus: the edge patterns and 40 pseudo-random ones, as plain big-endian bytes. */
function samples(p: Readonly<Pair>): uint8[][] {
	const size = 4 * p.ref.words;
	const out: uint8[][] = [];
	const patterns: uint8[][] = [];
	const filled = (from: int32, to: int32, byte: uint8): uint8[] => {
		const v = new Array<uint8>(size);
		for (let i = from; i < to; i++) v[i] = byte;
		return v;
	};
	patterns.push(filled(0, 0, 0));
	const one = filled(0, 0, 0);
	one[size - 1] = 1;
	patterns.push(one);
	const two = filled(0, 0, 0);
	two[size - 1] = 2;
	patterns.push(two);
	patterns.push(refBytes(p.ref, refSub(p.ref, zero(), p.ref.one)));
	patterns.push(refBytes(p.ref, p.ref.r2));
	patterns.push(refBytes(p.ref, p.ref.one));
	patterns.push(refBytes(p.ref, refSub(p.ref, p.ref.m, p.ref.one)));
	patterns.push(refBytes(p.ref, refSub(p.ref, p.ref.m, [2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])));
	for (let start = 0; start + 4 <= size; start += 4) patterns.push(filled(size - start - 4, size - start, 0xff));
	for (let start = 0; start + 8 <= size; start += 8) patterns.push(filled(size - start - 8, size - start, 0xff));
	for (let top = 4; top <= size; top += 4) patterns.push(filled(size - top, size, 0xff));
	patterns.push(filled(0, size, 0xff));
	patterns.push(filled(0, size / 2, 0xff));
	for (let i = 0; i < 40; i++) {
		const v = new Array<uint8>(size);
		for (let j = 0; j < size; j++) v[j] = nextByte();
		patterns.push(v);
	}
	for (const bytes of patterns) {
		if (refBelow(p.ref, refLoad(p.ref, bytes))) {
			out.push(bytes);
		} else {
			out.push(refBytes(p.ref, refSubtractOnce(p.ref, refLoad(p.ref, bytes), 0)));
		}
	}
	return out;
}

/** Whether `half(x)` is below the modulus and, added to itself by the reference, gives back x. */
function halvesBack(p: Readonly<Pair>, x: Limbs, bytes: Readonly<uint8[]>): boolean {
	const hBytes = toBytes(p.md, half(p.md, x));
	if (fromBytes(p.md, hBytes, 0) == null) return false;
	const rh = refLoad(p.ref, hBytes);
	return refBytes(p.ref, refAdd(p.ref, rh, rh)).encodeHex() == bytes.encodeHex();
}

test "the field agrees with the 32-bit reference on every operation and edge value" {
	for (const p of pairs) {
		const values = samples(p);
		const n = values.length;
		for (let i = 0; i < n; i++) {
			const ra = refLoad(p.ref, values[i]);
			const a = fromBytes(p.md, values[i], 0);
			assert a != null, `${p.name}: fromBytes refused sample ${i}`;
			const x = a as Limbs;
			assert toBytes(p.md, x).encodeHex() == refBytes(p.ref, ra).encodeHex(), `${p.name}: round trip ${i}`;
			assert toBytes(p.md, toMontgomery(p.md, x)).encodeHex() == refBytes(p.ref, refMul(p.ref, ra, p.ref.r2)).encodeHex(), `${p.name}: toMontgomery ${i}`;
			assert toBytes(p.md, fromMontgomery(p.md, x)).encodeHex() == refBytes(p.ref, refMul(p.ref, ra, [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])).encodeHex(), `${p.name}: fromMontgomery ${i}`;
			assert toBytes(p.md, square(p.md, x)).encodeHex() == refBytes(p.ref, refMul(p.ref, ra, ra)).encodeHex(), `${p.name}: square ${i}`;
			assert toBytes(p.md, opp(p.md, x)).encodeHex() == refBytes(p.ref, refSub(p.ref, zero(), ra)).encodeHex(), `${p.name}: opp ${i}`;
			assert halvesBack(p, x, values[i]), `${p.name}: half ${i}`;
			assert nonzero(p.md, x) == (values[i].some((v: uint8) => v != 0) ? 1 as uint32 : 0 as uint32), `${p.name}: nonzero ${i}`;
			for (let j = 0; j < n; j += (i + j) % 3 == 0 ? 1 : 2) {
				const rb = refLoad(p.ref, values[j]);
				const y = fromBytes(p.md, values[j], 0) as Limbs;
				assert toBytes(p.md, mul(p.md, x, y)).encodeHex() == refBytes(p.ref, refMul(p.ref, ra, rb)).encodeHex(), `${p.name}: mul ${i} ${j}`;
				assert toBytes(p.md, add(p.md, x, y)).encodeHex() == refBytes(p.ref, refAdd(p.ref, ra, rb)).encodeHex(), `${p.name}: add ${i} ${j}`;
				assert toBytes(p.md, sub(p.md, x, y)).encodeHex() == refBytes(p.ref, refSub(p.ref, ra, rb)).encodeHex(), `${p.name}: sub ${i} ${j}`;
				assert equal(p.md, x, y) == (values[i].encodeHex() == values[j].encodeHex()), `${p.name}: equal ${i} ${j}`;
				assert toBytes(p.md, select(p.md, 0, x, y)).encodeHex() == values[i].encodeHex(), `${p.name}: select 0 ${i} ${j}`;
				assert toBytes(p.md, select(p.md, 1, x, y)).encodeHex() == values[j].encodeHex(), `${p.name}: select 1 ${i} ${j}`;
			}
		}
	}
}

/** Values within a few units of 0, of m, of m / 2 and of each power of two limb boundary, and 120 random ones. */
function carryEdgeSamples(p: Readonly<Pair>): uint8[][] {
	const out: uint8[][] = [];
	const size = 4 * p.ref.words;
	const add = (w: Readonly<Words>) => { out.push(refBytes(p.ref, w)); };
	for (let k = 0; k < 8; k++) {
		const small: Words = [k as uint32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		add(small);
		add(refSub(p.ref, p.ref.m, [(k + 1) as uint32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]));
		let half = zero();
		for (let i = 0; i < p.ref.words; i++) half[i] = (p.ref.m[i] >> 1) | (i + 1 < p.ref.words ? (p.ref.m[i + 1] << 31) : 0);
		add(refAdd(p.ref, half, small));
		add(refSub(p.ref, half, small));
	}
	for (let limb = 0; limb + 2 <= p.ref.words; limb += 2) {
		let below = zero();
		let at = zero();
		for (let i = 0; i < limb; i++) below[i] = 0xffffffff;
		for (let i = limb; i < p.ref.words; i++) at[i] = (0x80000000 | (i & 1)) as uint32;
		add(refSubtractOnce(p.ref, below, 0));
		add(refSubtractOnce(p.ref, at, 0));
	}
	for (let i = 0; i < 120; i++) {
		const v = new Array<uint8>(size);
		for (let j = 0; j < size; j++) v[j] = nextByte();
		out.push(refBytes(p.ref, refSubtractOnce(p.ref, refLoad(p.ref, v), 0)));
	}
	return out;
}

test "mul, square, add and sub agree with the 32-bit reference on values at the carry edges and random pairs" {
	for (const p of pairs) {
		const values = carryEdgeSamples(p);
		for (let i = 0; i < values.length; i++) {
			const ra = refLoad(p.ref, values[i]);
			const x = fromBytes(p.md, values[i], 0) as Limbs;
			assert toBytes(p.md, square(p.md, x)).encodeHex() == refBytes(p.ref, refMul(p.ref, ra, ra)).encodeHex(), `${p.name}: square edge ${i}`;
			assert toBytes(p.md, square(p.md, x)).encodeHex() == toBytes(p.md, mul(p.md, x, x)).encodeHex(), `${p.name}: square is mul by itself ${i}`;
			assert halvesBack(p, x, values[i]), `${p.name}: half edge ${i}`;
			for (let j = 0; j < values.length; j += 1 + ((i + j) % 4)) {
				const rb = refLoad(p.ref, values[j]);
				const y = fromBytes(p.md, values[j], 0) as Limbs;
				assert toBytes(p.md, mul(p.md, x, y)).encodeHex() == refBytes(p.ref, refMul(p.ref, ra, rb)).encodeHex(), `${p.name}: mul edge ${i} ${j}`;
				assert toBytes(p.md, add(p.md, x, y)).encodeHex() == refBytes(p.ref, refAdd(p.ref, ra, rb)).encodeHex(), `${p.name}: add edge ${i} ${j}`;
				assert toBytes(p.md, sub(p.md, x, y)).encodeHex() == refBytes(p.ref, refSub(p.ref, ra, rb)).encodeHex(), `${p.name}: sub edge ${i} ${j}`;
			}
		}
	}
}

test "the inverse agrees with the 32-bit reference, and the inverse of zero is zero" {
	for (const p of pairs) {
		const values = samples(p);
		for (let i = 0; i < values.length; i += 3) {
			const ra = refLoad(p.ref, values[i]);
			const x = fromBytes(p.md, values[i], 0) as Limbs;
			assert toBytes(p.md, invert(p.md, x)).encodeHex() == refBytes(p.ref, refInvert(p.ref, ra)).encodeHex(), `${p.name}: invert ${i}`;
		}
	}
}

test "values at or above the modulus are refused in every encoding the reference refuses" {
	for (const p of pairs) {
		const size = 4 * p.ref.words;
		const cases: uint8[][] = [refBytes(p.ref, p.ref.m)];
		const above = refBytes(p.ref, p.ref.m);
		for (let i = size - 1; i >= 0; i--) {
			above[i] = (above[i] + 1) as uint8;
			if (above[i] != 0) break;
		}
		cases.push(above);
		const ones = new Array<uint8>(size);
		for (let i = 0; i < size; i++) ones[i] = 0xff;
		cases.push(ones);
		const high = refBytes(p.ref, p.ref.m);
		high[0] = 0xff;
		cases.push(high);
		for (let i = 0; i < cases.length; i++) {
			assert !refBelow(p.ref, refLoad(p.ref, cases[i])), `${p.name}: case ${i} is not above the modulus`;
			assert fromBytes(p.md, cases[i], 0) == null, `${p.name}: fromBytes accepted case ${i}`;
		}
		const below = refBytes(p.ref, refSub(p.ref, p.ref.m, p.ref.one));
		assert fromBytes(p.md, below, 0) != null, `${p.name}: fromBytes refused m - 1`;
		assert toBytes(p.md, reduceBytes(p.md, cases[0], 0)).encodeHex() == "00".repeat(size), `${p.name}: reduce m`;
	}
}

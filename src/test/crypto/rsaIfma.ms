import { Modulus, modulusFromBytes, uintFromBytes, uintToMinimalBytes, limbsFor, reduce, mul, pow } from "std/crypto/pure/ff";
import { bigFromBytes, bigToBytes, modPow } from "std/crypto/pure/bigint";
import { rsaIfmaAvailable, rsaIfmaK0, rsaIfmaToDigits, rsaIfmaFromDigits, rsaIfmaAmm, rsaIfmaAmm2, rsaIfmaReduceOnce, rsaIfmaModExp2 } from "std/crypto/pure/kernels/rsaIfma";

// The AVX-512 IFMA multiply on 20 digits of 52 bits returns a * b * 2^-1040 mod m, below 2 * m. Every result is
// compared with `std/crypto/pure/ff` and with `std/crypto/pure/bigint`, which share no code with the kernel. Hosts
// without IFMA (and MS_CRYPTO_PORTABLE) run only the digit conversions.

const limbs = 17;
const reductionBits = 1040;

function filled(size: int32, seed: int32): uint8[] {
	const bytes = new Array<uint8>(size);
	let s: uint32 = seed as uint32;
	for (let i = 0; i < size; i++) {
		s = s * 1103515245 + 12345;
		bytes[i] = ((s >> 16) & 255) as uint8;
	}
	return bytes;
}

function oddOf(seed: int32): uint8[] {
	const bytes = filled(128, seed);
	bytes[0] = (bytes[0] | 0x80) as uint8;
	bytes[127] = (bytes[127] | 1) as uint8;
	return bytes;
}

function onesOf(size: int32): uint8[] {
	const bytes = new Array<uint8>(size);
	for (let i = 0; i < size; i++) bytes[i] = 0xff;
	return bytes;
}

function moduli(): uint8[][] {
	const sparse = new Array<uint8>(128);
	sparse[0] = 0x80;
	sparse[127] = 1;
	return [oddOf(1), oddOf(2), onesOf(128), sparse];
}

function modulusOf(bytes: Readonly<uint8[]>): Modulus {
	const m = modulusFromBytes(bytes);
	if (m == null) throw new Error("rsaIfma: odd modulus rejected");
	return m;
}

/** The 17 little-endian 64-bit words of a value below 2^1088. */
function wordsOf(v: bigint): uint64[17] {
	const bytes = bigToBytes(v, limbs * 8);
	let w: uint64[17] = [];
	for (let j = 0; j < limbs; j++) {
		let x: uint64 = 0;
		for (let b = 0; b < 8; b++) x |= (bytes[limbs * 8 - 1 - 8 * j - b] as uint64) << ((8 * b) as uint64);
		w[j] = x;
	}
	return w;
}

function valueOf(w: uint64[17]): bigint {
	const bytes = new Array<uint8>(limbs * 8);
	for (let j = 0; j < limbs; j++) {
		for (let b = 0; b < 8; b++) bytes[limbs * 8 - 1 - 8 * j - b] = ((w[j] >> ((8 * b) as uint64)) & 255) as uint8;
	}
	return bigFromBytes(bytes);
}

function digitsOf(v: bigint): uint64[20] {
	let w = wordsOf(v);
	let d: uint64[20] = [];
	rsaIfmaToDigits(d as Ptr<uint64>, w as Ptr<uint64>, limbs);
	return d;
}

function fromDigits(d: uint64[20]): bigint {
	let w: uint64[17] = [];
	rsaIfmaFromDigits(w as Ptr<uint64>, d as Ptr<uint64>, limbs);
	return valueOf(w);
}

function ffElement(m: Modulus, v: bigint): uint32[] {
	const x = uintFromBytes(bigToBytes(v, 136), limbsFor(1088));
	if (x == null) throw new Error("rsaIfma: operand rejected");
	return reduce(m, x);
}

function ffValue(x: Readonly<uint32[]>): bigint {
	return bigFromBytes(uintToMinimalBytes(x));
}

test "digit conversion round-trips and every digit is below 2^52" {
	const patterns: bigint[] = [0n, 1n, (1n << 1040n) - 1n, (1n << 1024n) - 1n, bigFromBytes(oddOf(5)), bigFromBytes(filled(130, 6))];
	for (const v of patterns) {
		const d = digitsOf(v);
		for (let k = 0; k < 20; k++) assert d[k] < (1 as uint64) << 52, "digit " + k.toString();
		assert fromDigits(d) == v, "round trip";
	}
	const ones = digitsOf((1n << 1040n) - 1n);
	for (let k = 0; k < 20; k++) assert ones[k] == 0xfffffffffffff;
}

test "k0 is -1 / m mod 2^64" {
	for (const m0 of [1 as uint64, 3, 0xffffffffffffffff, 0x123456789abcdef1, 0x8000000000000001]) assert m0 * rsaIfmaK0(m0) == 0xffffffffffffffff;
}

function operandPairs(n: bigint): bigint[][] {
	const r = (1n << 1040n) - 1n;
	const big1 = bigFromBytes(filled(128, 41)) % n;
	const big2 = bigFromBytes(filled(128, 42)) % n;
	return [
		[0n, 0n], [0n, big1], [1n, 1n], [1n, big1], [n - 1n, n - 1n], [n - 1n, big2], [big1, big2], [big2, big2],
		[big1 + n, big2 + n], [2n * n - 1n, 2n * n - 1n], [n, n - 1n], [r, big1], [big2, r], [r, 1n], [r, n - 1n],
		[bigFromBytes(filled(128, 43)) % n, 2n * n - 1n],
	];
}

test "amm52x20 equals the Montgomery product at 2^-1040 for edge and random operands" {
	if (!rsaIfmaAvailable()) return;
	const factor = 1n << 1040n;
	let high = 0;
	for (const mb of moduli()) {
		const m = modulusOf(mb);
		const n = bigFromBytes(mb);
		let md = digitsOf(n);
		const k0 = rsaIfmaK0(wordsOf(n)[0]);
		const rff = ffElement(m, factor);
		for (const pair of operandPairs(n)) {
			let ad = digitsOf(pair[0]);
			let bd = digitsOf(pair[1]);
			let res: uint64[20] = [];
			rsaIfmaAmm(res as Ptr<uint64>, ad as Ptr<uint64>, bd as Ptr<uint64>, md as Ptr<uint64>, k0);
			for (let k = 0; k < 20; k++) assert res[k] < (1 as uint64) << 52, "digit below 2^52";
			const r = fromDigits(res);
			assert r < 2n * n, "result below 2m";
			assert (r * factor) % n == (pair[0] * pair[1]) % n, "against bigint";
			const want = mul(m, ffElement(m, pair[0]), ffElement(m, pair[1]));
			assert ffValue(mul(m, ffElement(m, r), rff)) == ffValue(want), "against ff";
			if (r >= n) high += 1;
			rsaIfmaReduceOnce(res as Ptr<uint64>, md as Ptr<uint64>);
			const reduced = fromDigits(res);
			assert reduced < n, "reduced below m";
			assert reduced == r % n, "reduce once keeps the residue";
			assert ffValue(mul(m, ffElement(m, reduced), rff)) == ffValue(want), "reduced against ff";
		}
	}
	assert high > 0, "no operand pair drove a result into [m, 2m)";
}

test "amm52x20 is a squaring and chains as almost Montgomery form" {
	if (!rsaIfmaAvailable()) return;
	const factor = 1n << 1040n;
	for (const mb of moduli()) {
		const n = bigFromBytes(mb);
		let md = digitsOf(n);
		const k0 = rsaIfmaK0(wordsOf(n)[0]);
		const rr = (factor * factor) % n;
		let x = digitsOf(bigFromBytes(filled(128, 51)) % n);
		let want = bigFromBytes(filled(128, 51)) % n;
		let xr: uint64[20] = [];
		let rrd = digitsOf(rr);
		rsaIfmaAmm(xr as Ptr<uint64>, x as Ptr<uint64>, rrd as Ptr<uint64>, md as Ptr<uint64>, k0);
		for (let i = 0; i < 40; i++) {
			rsaIfmaAmm(xr as Ptr<uint64>, xr as Ptr<uint64>, xr as Ptr<uint64>, md as Ptr<uint64>, k0);
			want = (want * want) % n;
		}
		let one = digitsOf(1n);
		rsaIfmaAmm(xr as Ptr<uint64>, xr as Ptr<uint64>, one as Ptr<uint64>, md as Ptr<uint64>, k0);
		assert fromDigits(xr) % n == want, "40 squarings";
	}
}

test "amm52x20 x2 equals two x1 results and the oracle" {
	if (!rsaIfmaAvailable()) return;
	const factor = 1n << 1040n;
	const list = moduli();
	for (let i = 0; i < list.length; i++) {
		const ma = bigFromBytes(list[i]);
		const mb = bigFromBytes(list[(i + 1) % list.length]);
		const pa = operandPairs(ma);
		const pb = operandPairs(mb);
		let m: uint64[40] = [];
		let k0: uint64[2] = [];
		let da = digitsOf(ma);
		let db = digitsOf(mb);
		for (let k = 0; k < 20; k++) {
			m[k] = da[k];
			m[20 + k] = db[k];
		}
		k0[0] = rsaIfmaK0(wordsOf(ma)[0]);
		k0[1] = rsaIfmaK0(wordsOf(mb)[0]);
		for (let j = 0; j < pa.length; j++) {
			let a: uint64[40] = [];
			let b: uint64[40] = [];
			let x = digitsOf(pa[j][0]);
			let y = digitsOf(pa[j][1]);
			let z = digitsOf(pb[(j + 3) % pb.length][0]);
			let w = digitsOf(pb[(j + 3) % pb.length][1]);
			for (let k = 0; k < 20; k++) {
				a[k] = x[k];
				b[k] = y[k];
				a[20 + k] = z[k];
				b[20 + k] = w[k];
			}
			let res: uint64[40] = [];
			rsaIfmaAmm2(res as Ptr<uint64>, a as Ptr<uint64>, b as Ptr<uint64>, m as Ptr<uint64>, k0 as Ptr<uint64>);
			let one: uint64[20] = [];
			let two: uint64[20] = [];
			rsaIfmaAmm(one as Ptr<uint64>, x as Ptr<uint64>, y as Ptr<uint64>, da as Ptr<uint64>, k0[0]);
			rsaIfmaAmm(two as Ptr<uint64>, z as Ptr<uint64>, w as Ptr<uint64>, db as Ptr<uint64>, k0[1]);
			for (let k = 0; k < 20; k++) {
				assert res[k] == one[k], "x2 first half equals x1";
				assert res[20 + k] == two[k], "x2 second half equals x1";
			}
			const r1 = fromDigits(one);
			const r2 = fromDigits(two);
			assert (r1 * factor) % ma == (pa[j][0] * pa[j][1]) % ma, "x2 first half against bigint";
			assert (r2 * factor) % mb == (pb[(j + 3) % pb.length][0] * pb[(j + 3) % pb.length][1]) % mb, "x2 second half against bigint";
		}
	}
}

test "reduce once subtracts m exactly when the value is at least m" {
	for (const mb of moduli()) {
		const n = bigFromBytes(mb);
		let md = digitsOf(n);
		for (const v of [0n, 1n, n - 1n, n, n + 1n, 2n * n - 1n, bigFromBytes(filled(128, 61)) % n + n]) {
			let d = digitsOf(v);
			rsaIfmaReduceOnce(d as Ptr<uint64>, md as Ptr<uint64>);
			assert fromDigits(d) == (v >= n ? v - n : v), "reduce once";
		}
	}
}

function exponents(): uint8[][] {
	const leadingZeros = filled(128, 71);
	for (let i = 0; i < 5; i++) leadingZeros[i] = 0;
	const topBit = new Array<uint8>(128);
	topBit[0] = 0x80;
	const one = new Array<uint8>(128);
	one[127] = 1;
	const three = new Array<uint8>(128);
	three[127] = 3;
	const oneWord = new Array<uint8>(128);
	oneWord[120] = 0x12;
	oneWord[127] = 0x34;
	return [filled(128, 73), leadingZeros, onesOf(128), one, three, topBit, oneWord, filled(128, 74)];
}

/** The 2 x 16 words of two values below 2^1024. */
function pairWords(a: bigint, b: bigint): uint64[32] {
	let wa = wordsOf(a);
	let wb = wordsOf(b);
	let w: uint64[32] = [];
	for (let j = 0; j < 16; j++) {
		w[j] = wa[j];
		w[16 + j] = wb[j];
	}
	return w;
}

function expWords(a: Readonly<uint8[]>, b: Readonly<uint8[]>): uint64[32] {
	return pairWords(bigFromBytes(a), bigFromBytes(b));
}

test "the x2 exponentiation equals ff pow and bigint modPow for any exponent, leading zero bytes and all ones included" {
	if (!rsaIfmaAvailable()) return;
	const list = moduli();
	const exps = exponents();
	let checked = 0;
	for (let i = 0; i < list.length; i++) {
		const ma = modulusOf(list[i]);
		const mb = modulusOf(list[(i + 1) % list.length]);
		const na = bigFromBytes(list[i]);
		const nb = bigFromBytes(list[(i + 1) % list.length]);
		const m = pairWords(na, nb);
		let rr: uint64[32] = [];
		for (let j = 0; j < 16; j++) {
			rr[j] = ma.wrr[j];
			rr[16 + j] = mb.wrr[j];
		}
		let k0: uint64[2] = [rsaIfmaK0(ma.w[0]), rsaIfmaK0(mb.w[0])];
		const bases = [bigFromBytes(filled(128, 81)) % na, 0n, 1n, na - 1n, 2n];
		for (let j = 0; j < exps.length; j++) {
			const ea = exps[j];
			const eb = exps[(j + 3) % exps.length];
			for (const x of bases) {
				const y = x % nb;
				const base = pairWords(x, y);
				const exp = expWords(ea, eb);
				let res: uint64[32] = [];
				rsaIfmaModExp2(res as Ptr<uint64>, base as Ptr<uint64>, exp as Ptr<uint64>, m as Ptr<uint64>, rr as Ptr<uint64>, k0 as Ptr<uint64>);
				let ra: uint64[17] = [];
				let rb: uint64[17] = [];
				for (let k = 0; k < 16; k++) {
					ra[k] = res[k];
					rb[k] = res[16 + k];
				}
				const gotA = valueOf(ra);
				const gotB = valueOf(rb);
				const wantA = pow(ma, ffElement(ma, x), ea);
				const wantB = pow(mb, ffElement(mb, y), eb);
				if (wantA == null || wantB == null) throw new Error("ff pow refused a non-zero exponent");
				assert gotA == ffValue(wantA), "first half against ff";
				assert gotB == ffValue(wantB), "second half against ff";
				if (i == 0 && j < 3) {
					assert gotA == modPow(x, bigFromBytes(ea), na), "first half against bigint";
					assert gotB == modPow(y, bigFromBytes(eb), nb), "second half against bigint";
				}
				assert gotA < na && gotB < nb, "reduced below the moduli";
				checked += 1;
			}
		}
	}
	assert checked == list.length * exps.length * 5;
}

test "the x2 exponentiation of the zero exponent is one" {
	if (!rsaIfmaAvailable()) return;
	const mb = oddOf(9);
	const n = bigFromBytes(mb);
	const m = pairWords(n, n);
	const mod = modulusOf(mb);
	let rr: uint64[32] = [];
	for (let j = 0; j < 16; j++) {
		rr[j] = mod.wrr[j];
		rr[16 + j] = mod.wrr[j];
	}
	let k0: uint64[2] = [rsaIfmaK0(mod.w[0]), rsaIfmaK0(mod.w[0])];
	const base = pairWords(n - 2n, 5n);
	const exp = pairWords(0n, 0n);
	let res: uint64[32] = [];
	rsaIfmaModExp2(res as Ptr<uint64>, base as Ptr<uint64>, exp as Ptr<uint64>, m as Ptr<uint64>, rr as Ptr<uint64>, k0 as Ptr<uint64>);
	assert res[0] == 1 && res[16] == 1;
	for (let j = 1; j < 16; j++) assert res[j] == 0 && res[16 + j] == 0;
}

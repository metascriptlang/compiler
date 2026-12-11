import { Modulus, modulusFromBytes, uintFromBytes, uintToMinimalBytes, limbsFor, reduce, mul, pow } from "std/crypto/pure/ff";
import { bigFromBytes, bigToBytes, modPow } from "std/crypto/pure/bigint";
import { rsaAvx2Available, rsaAvx2K0, rsaAvx2ToDigits, rsaAvx2FromDigits, rsaAvx2Amm, rsaAvx2ModExp } from "std/crypto/pure/kernels/rsaAvx2";

// The AVX2 multiply on 36 digits of 29 bits returns a * b * 2^-1044 mod m, below 2 * m. Every result is compared with
// `std/crypto/pure/ff` and with `std/crypto/pure/bigint`, which share no code with the kernel. Hosts without AVX2 (and
// MS_CRYPTO_PORTABLE) run only the digit conversions.

const reductionBits = 1044n;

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
	if (m == null) throw new Error("rsaAvx2: odd modulus rejected");
	return m;
}

/** The 16 little-endian 64-bit words of a value below 2^1024. */
function wordsOf(v: bigint): uint64[16] {
	const bytes = bigToBytes(v, 128);
	let w: uint64[16] = [];
	for (let j = 0; j < 16; j++) {
		let x: uint64 = 0;
		for (let b = 0; b < 8; b++) x |= (bytes[127 - 8 * j - b] as uint64) << ((8 * b) as uint64);
		w[j] = x;
	}
	return w;
}

function valueOfWords(w: uint64[16]): bigint {
	const bytes = new Array<uint8>(128);
	for (let j = 0; j < 16; j++) {
		for (let b = 0; b < 8; b++) bytes[127 - 8 * j - b] = ((w[j] >> ((8 * b) as uint64)) & 255) as uint8;
	}
	return bigFromBytes(bytes);
}

/** The 40 digit words of any value below 2^1044, by bigint shifts: the oracle of the conversions. */
function digitsOf(v: bigint): uint64[40] {
	let d: uint64[40] = [];
	let x = v;
	for (let k = 0; k < 36; k++) {
		d[k] = (x & 0x1fffffffn) as uint64;
		x >>= 29n;
	}
	if (x != 0n) throw new Error("rsaAvx2: value above 2^1044");
	return d;
}

/** The value of 36 digits of any width, by bigint arithmetic. */
function valueOfDigits(d: uint64[40]): bigint {
	let v = 0n;
	for (let k = 35; k >= 0; k--) v = (v << 29n) + (d[k] as bigint);
	return v;
}

function ffElement(m: Modulus, v: bigint): uint32[] {
	const x = uintFromBytes(bigToBytes(v, 136), limbsFor(1088));
	if (x == null) throw new Error("rsaAvx2: operand rejected");
	return reduce(m, x);
}

function ffValue(x: Readonly<uint32[]>): bigint {
	return bigFromBytes(uintToMinimalBytes(x));
}

test "digit conversion matches bigint and round-trips, and every digit is below 2^29" {
	const patterns: bigint[] = [0n, 1n, (1n << 1024n) - 1n, bigFromBytes(oddOf(5)), bigFromBytes(filled(128, 6))];
	for (const v of patterns) {
		let w = wordsOf(v);
		let d: uint64[40] = [];
		rsaAvx2ToDigits(d as Ptr<uint64>, w as Ptr<uint64>);
		const want = digitsOf(v);
		for (let k = 0; k < 40; k++) assert d[k] == want[k], "digit " + k.toString();
		let back: uint64[16] = [];
		rsaAvx2FromDigits(back as Ptr<uint64>, d as Ptr<uint64>);
		assert valueOfWords(back) == v, "round trip";
	}
}

test "digits above 29 bits are carried out by the conversion to words" {
	const v = bigFromBytes(filled(127, 7));
	let d = digitsOf(v);
	// Move 2^29 * 5 out of digit 3 into digit 2 and all of digit 20 into digit 19: same value, wide digits.
	if (d[3] >= 5) {
		d[3] -= 5;
		d[2] += (5 as uint64) << 29;
	}
	d[19] += d[20] << 29;
	d[20] = 0;
	assert valueOfDigits(d) == v, "the oracle sees the same value";
	let back: uint64[16] = [];
	rsaAvx2FromDigits(back as Ptr<uint64>, d as Ptr<uint64>);
	assert valueOfWords(back) == v, "wide digits";
}

test "k0 is -1 / m mod 2^64" {
	for (const m0 of [1 as uint64, 3, 0xffffffffffffffff, 0x123456789abcdef1, 0x8000000000000001]) assert m0 * rsaAvx2K0(m0) == 0xffffffffffffffff;
}

function operandPairs(n: bigint): bigint[][] {
	const big1 = bigFromBytes(filled(128, 41)) % n;
	const big2 = bigFromBytes(filled(128, 42)) % n;
	return [
		[0n, 0n], [0n, big1], [1n, 1n], [1n, big1], [n - 1n, n - 1n], [n - 1n, big2], [big1, big2], [big2, big2],
		[big1 + n, big2 + n], [2n * n - 1n, 2n * n - 1n], [n, n - 1n], [bigFromBytes(filled(128, 43)) % n, 2n * n - 1n],
	];
}

test "the AVX2 multiply equals the Montgomery product at 2^-1044 for edge and random operands" {
	if (!rsaAvx2Available()) return;
	const factor = 1n << reductionBits;
	let high = 0;
	for (const mb of moduli()) {
		const m = modulusOf(mb);
		const n = bigFromBytes(mb);
		let md = digitsOf(n);
		const k0 = rsaAvx2K0(wordsOf(n)[0]);
		const rff = ffElement(m, factor);
		for (const pair of operandPairs(n)) {
			let ad = digitsOf(pair[0]);
			let bd = digitsOf(pair[1]);
			let res: uint64[40] = [];
			rsaAvx2Amm(res as Ptr<uint64>, ad as Ptr<uint64>, bd as Ptr<uint64>, md as Ptr<uint64>, k0);
			for (let k = 0; k < 36; k++) assert res[k] < (1 as uint64) << 32, "digit below 2^32";
			for (let k = 36; k < 40; k++) assert res[k] == 0, "padding stays zero";
			const r = valueOfDigits(res);
			assert r < 2n * n, "result below 2m";
			assert (r * factor) % n == (pair[0] * pair[1]) % n, "against bigint";
			const want = mul(m, ffElement(m, pair[0]), ffElement(m, pair[1]));
			assert ffValue(mul(m, ffElement(m, r % n), rff)) == ffValue(want), "against ff";
			if (r >= n) high += 1;
		}
	}
	assert high > 0, "no operand pair drove a result into [m, 2m)";
}

test "the AVX2 multiply chains on its own unnormalized output and aliases its operands" {
	if (!rsaAvx2Available()) return;
	const factor = 1n << reductionBits;
	for (const mb of moduli()) {
		const n = bigFromBytes(mb);
		let md = digitsOf(n);
		const k0 = rsaAvx2K0(wordsOf(n)[0]);
		const start = bigFromBytes(filled(128, 51)) % n;
		let x = digitsOf(start);
		let rrd = digitsOf((factor * factor) % n);
		rsaAvx2Amm(x as Ptr<uint64>, x as Ptr<uint64>, rrd as Ptr<uint64>, md as Ptr<uint64>, k0);
		let want = start;
		let other = digitsOf((bigFromBytes(filled(128, 52)) % n * factor) % n);
		const otherValue = bigFromBytes(filled(128, 52)) % n;
		for (let i = 0; i < 60; i++) {
			if (i % 3 == 2) {
				rsaAvx2Amm(x as Ptr<uint64>, other as Ptr<uint64>, x as Ptr<uint64>, md as Ptr<uint64>, k0);
				want = (want * otherValue) % n;
			} else {
				rsaAvx2Amm(x as Ptr<uint64>, x as Ptr<uint64>, x as Ptr<uint64>, md as Ptr<uint64>, k0);
				want = (want * want) % n;
			}
			for (let k = 0; k < 36; k++) assert x[k] < (1 as uint64) << 32, "chained digit below 2^32";
			assert valueOfDigits(x) < 2n * n, "chained result below 2m";
		}
		let one = digitsOf(1n);
		rsaAvx2Amm(x as Ptr<uint64>, x as Ptr<uint64>, one as Ptr<uint64>, md as Ptr<uint64>, k0);
		assert valueOfDigits(x) % n == want, "60 chained multiplications";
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

test "the exponentiation equals ff pow and bigint modPow for any exponent, leading zero bytes and all ones included" {
	if (!rsaAvx2Available()) return;
	const list = moduli();
	const exps = exponents();
	let checked = 0;
	for (let i = 0; i < list.length; i++) {
		const mod = modulusOf(list[i]);
		const n = bigFromBytes(list[i]);
		let m = wordsOf(n);
		let rr: uint64[16] = [];
		for (let j = 0; j < 16; j++) rr[j] = mod.wrr[j];
		const k0 = rsaAvx2K0(mod.w[0]);
		const bases = [bigFromBytes(filled(128, 81)) % n, 0n, 1n, n - 1n, 2n];
		for (let j = 0; j < exps.length; j++) {
			for (const x of bases) {
				let base = wordsOf(x);
				let exp = wordsOf(bigFromBytes(exps[j]));
				let res: uint64[16] = [];
				rsaAvx2ModExp(res as Ptr<uint64>, base as Ptr<uint64>, exp as Ptr<uint64>, m as Ptr<uint64>, rr as Ptr<uint64>, k0);
				const got = valueOfWords(res);
				const want = pow(mod, ffElement(mod, x), exps[j]);
				if (want == null) throw new Error("ff pow refused a non-zero exponent");
				assert got == ffValue(want), "against ff";
				if (j < 3) assert got == modPow(x, bigFromBytes(exps[j]), n), "against bigint";
				assert got < n, "reduced below the modulus";
				checked += 1;
			}
		}
	}
	assert checked == 4 * 8 * 5;
}

test "the exponentiation of the zero exponent is one" {
	if (!rsaAvx2Available()) return;
	const mb = oddOf(9);
	const n = bigFromBytes(mb);
	const mod = modulusOf(mb);
	let m = wordsOf(n);
	let rr: uint64[16] = [];
	for (let j = 0; j < 16; j++) rr[j] = mod.wrr[j];
	let base = wordsOf(n - 2n);
	let exp = wordsOf(0n);
	let res: uint64[16] = [];
	rsaAvx2ModExp(res as Ptr<uint64>, base as Ptr<uint64>, exp as Ptr<uint64>, m as Ptr<uint64>, rr as Ptr<uint64>, rsaAvx2K0(mod.w[0]));
	assert res[0] == 1;
	for (let j = 1; j < 16; j++) assert res[j] == 0;
}

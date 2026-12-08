import {
	Modulus, modulusFromBytes, feFromBytes, uintFromBytes, uintToMinimalBytes, limbsFor,
	pow, powPublic, mul, sq, reduce, uintGcdModinvOdd,
} from "std/crypto/pure/ff";
import { bigFromBytes, bigToBytes, gcd, modInverse, modPow } from "std/crypto/pure/bigint";

// Moduli of 1024, 1536, 2048, 3072 and 4096 bits take the fixed-width kernels; 192, 256, 1088 and 2112 bits take
// the generic ones. Every result is compared with `std/crypto/pure/bigint`, which shares no code with `ff`.
const widths: int32[] = [192, 256, 1024, 1088, 1536, 2048, 2112, 3072, 4096];

function filled(size: int32, seed: int32): uint8[] {
	const bytes = new Array<uint8>(size);
	let s: uint32 = seed as uint32;
	for (let i = 0; i < size; i++) {
		s = s * 1103515245 + 12345;
		bytes[i] = ((s >> 16) & 255) as uint8;
	}
	return bytes;
}

function oddOf(bits: int32, seed: int32): uint8[] {
	const bytes = filled(bits / 8, seed);
	bytes[0] = (bytes[0] | 0xc0) as uint8;
	bytes[bytes.length - 1] = (bytes[bytes.length - 1] | 1) as uint8;
	return bytes;
}

function below(size: int32, seed: int32): uint8[] {
	const bytes = filled(size, seed);
	bytes[0] = 0x3f;
	return bytes;
}

function value(x: Readonly<uint32[]>): bigint {
	return bigFromBytes(uintToMinimalBytes(x));
}

function modulusOf(bits: int32, seed: int32): Modulus {
	const m = modulusFromBytes(oddOf(bits, seed));
	if (m == null) throw new Error("ffWideLimbs: odd modulus rejected");
	return m;
}

function element(m: Modulus, bytes: Readonly<uint8[]>): uint32[] {
	const fe = feFromBytes(m, bytes);
	if (fe == null) throw new Error("ffWideLimbs: element not below its modulus");
	return fe;
}

test "mul, sq and reduce match the big-integer oracle at every width" {
	for (const bits of widths) {
		const m = modulusOf(bits, bits);
		const n = bigFromBytes(oddOf(bits, bits));
		const x = element(m, below(bits / 8, bits + 1));
		const y = element(m, below(bits / 8, bits + 2));
		const bx = value(x);
		const by = value(y);
		assert value(mul(m, x, y)) == (bx * by) % n, "mul at " + bits.toString();
		assert value(sq(m, x)) == (bx * bx) % n, "sq at " + bits.toString();
		assert value(mul(m, x, x)) == (bx * bx) % n, "mul(x, x) at " + bits.toString();
		const long = uintFromBytes(filled(bits / 4 + 5, bits + 3), limbsFor(bits * 2 + 40));
		if (long == null) throw new Error("ffWideLimbs: reduce input rejected");
		assert value(reduce(m, long)) == value(long) % n, "reduce at " + bits.toString();
		const short = uintFromBytes(filled(bits / 16, bits + 4), limbsFor(bits / 2));
		if (short == null) throw new Error("ffWideLimbs: short input rejected");
		assert value(reduce(m, short)) == value(short) % n, "reduce short at " + bits.toString();
	}
}

test "pow and powPublic match the big-integer oracle at every width" {
	for (const bits of widths) {
		const m = modulusOf(bits, bits + 10);
		const n = bigFromBytes(oddOf(bits, bits + 10));
		const x = element(m, below(bits / 8, bits + 11));
		const bx = value(x);
		const exponents: uint8[][] = [oddOf(64, bits + 12), oddOf(96, bits + 13), filled(5, bits + 14), [1, 0, 1], [3], [0, 0, 7]];
		for (const exponent of exponents) {
			const want = modPow(bx, bigFromBytes(exponent), n);
			const secret = pow(m, x, exponent);
			const open = powPublic(m, x, exponent);
			assert secret != null && open != null;
			assert value(secret) == want, "pow at " + bits.toString() + " with " + exponent.length.toString() + " bytes";
			assert value(open) == want, "powPublic at " + bits.toString() + " with " + exponent.length.toString() + " bytes";
		}
		const zero: uint8[] = [0, 0];
		assert pow(m, x, zero) == null;
		assert powPublic(m, x, zero) == null;
	}
}

test "the odd gcd and modular inverse match the big-integer oracle at every width" {
	for (const bits of widths) {
		for (const seed of [20, 21]) {
			const m = modulusOf(bits, bits + seed);
			const n = bigFromBytes(oddOf(bits, bits + seed));
			const a = element(m, below(bits / 8, bits + seed + 5));
			const found = uintGcdModinvOdd(a, m.v);
			const ba = value(a);
			const g = gcd(ba, n);
			assert value(found.gcd) == g, "gcd at " + bits.toString();
			if (g == 1n) {
				assert value(found.inverse) == modInverse(ba, n), "inverse at " + bits.toString();
			}
		}
		const m = modulusOf(bits, bits + 30);
		const n = bigFromBytes(oddOf(bits, bits + 30));
		const small = uintFromBytes([0, 0, 0, 0, 0, 0, 1, 0, 1], limbsFor(72));
		if (small == null) throw new Error("ffWideLimbs: small input rejected");
		const found = uintGcdModinvOdd(small, m.v);
		assert value(found.gcd) == gcd(65537n, n), "gcd of 65537 at " + bits.toString();
		if (gcd(65537n, n) == 1n) {
			assert value(found.inverse) == modInverse(65537n, n), "inverse of 65537 at " + bits.toString();
		}
	}
}

test "an all-ones modulus and operands next to it match the big-integer oracle at every width" {
	for (const bits of widths) {
		const ones = new Array<uint8>(bits / 8);
		for (let i = 0; i < ones.length; i++) ones[i] = 0xff;
		const m = modulusFromBytes(ones);
		if (m == null) throw new Error("ffWideLimbs: all-ones modulus rejected");
		const n = bigFromBytes(ones);
		for (const last of [0xfe, 0xfd, 0x01, 0x00]) {
			const bytes = ones.slice();
			bytes[bytes.length - 1] = last as uint8;
			const x = element(m, bytes);
			const bx = value(x);
			assert value(mul(m, x, x)) == (bx * bx) % n, "mul at " + bits.toString();
			assert value(sq(m, x)) == (bx * bx) % n, "sq at " + bits.toString();
			const exponent: uint8[] = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfd];
			const secret = pow(m, x, exponent);
			const open = powPublic(m, x, exponent);
			assert secret != null && open != null;
			const want = modPow(bx, bigFromBytes(exponent), n);
			assert value(secret) == want, "pow at " + bits.toString();
			assert value(open) == want, "powPublic at " + bits.toString();
			const found = uintGcdModinvOdd(x, m.v);
			assert value(found.gcd) == gcd(bx, n), "gcd at " + bits.toString();
			if (gcd(bx, n) == 1n) assert value(found.inverse) == modInverse(bx, n), "inverse at " + bits.toString();
		}
	}
}

test "products of the values at the edges of the carry chains match the big-integer oracle at every width" {
	for (const bits of widths) {
		const top = 1n << BigInt(bits);
		const moduli: bigint[] = [top - 1n, top - (1n << 64n) + 1n, top - (1n << BigInt(bits - 1)) + 1n, (top - 1n) ^ (1n << 64n)];
		for (const n of moduli) {
			const m = modulusFromBytes(bigToBytes(n, bits / 8));
			if (m == null) throw new Error("ffWideLimbs: edge modulus rejected");
			const alternating = ((top - 1n) / 0xffffn) * 0x00ffn;
			const edges: bigint[] = [0n, 1n, 2n, n - 1n, n - 2n, n >> 1n, 1n << 64n, (1n << 64n) - 1n, alternating % n];
			for (const bx of edges) {
				const x = element(m, bigToBytes(bx, bits / 8));
				assert value(sq(m, x)) == (bx * bx) % n, "sq at " + bits.toString();
				for (const by of edges) {
					const y = element(m, bigToBytes(by, bits / 8));
					assert value(mul(m, x, y)) == (bx * by) % n, "mul at " + bits.toString();
				}
			}
		}
	}
}

/**
 * The RSA private operation runs dp and dq unblinded, so the exponentiation must walk the width of the prime, never the
 * length of the exponent's own bytes: a dp with leading zero bytes takes as many windows as a full-width one, and a dp
 * whose value is wider than its prime is refused.
 */
import { pemDecode } from "std/crypto/pure/pem";
import { rsaPrivateFromPkcs8 } from "std/crypto/pure/rsa";
import { RsaPrivateData } from "std/crypto/pure/rsaKey";
import { rsaPrivateOperation } from "std/crypto/pure/rsaArith";
import { keyAPkcs8 } from "std/crypto/pure/rsaFixtures";

function keyOf(): RsaPrivateData {
	const block = pemDecode(keyAPkcs8);
	if (block == null) throw new Error("the key PEM does not decode");
	const key = rsaPrivateFromPkcs8(block.der);
	if (key == null) throw new Error("the key does not parse");
	return key;
}

function refused(key: RsaPrivateData, input: Readonly<uint8[]>): boolean {
	try {
		rsaPrivateOperation(key, input);
	} catch (e) {
		return (e as Error).message == "rsa: a CRT exponent is wider than its prime";
	}
	return false;
}

when (c) {
	import { uintCompare } from "std/crypto/pure/ff";
	import { rsaPaddedExponent } from "std/crypto/pure/rsaArith";
}

test "the exponent is padded to the word width of its prime whatever its own length" {
	when (c) {
		const key = keyOf();
		const mp = key.pModulus;
		if (mp == null) throw new Error("no prime modulus");
		const width = mp.w.length * 8;
		const short: uint8[] = [1, 2, 3];
		const zeroLed: uint8[] = [0, 0, 0, 0, 0, ...key.dp.slice(5)];
		const zero: uint8[] = [0];
		for (const d of [key.dp, short, zeroLed, zero, []]) {
			const padded = rsaPaddedExponent(d, mp);
			assert padded.length == width, "padded width";
			const lead = width - d.length;
			for (let i = 0; i < lead; i++) assert padded[i] == 0;
			for (let i = 0; i < d.length; i++) assert padded[lead + i] == d[i];
		}
		const zeroWider: uint8[] = [0, 0, ...key.dp];
		const padded = rsaPaddedExponent(zeroWider, mp);
		assert padded.length == width, "a wider encoding of a value that fits is padded to the width";
		for (let i = 0; i < width; i++) assert padded[i] == (i < width - key.dp.length ? 0 : key.dp[i - (width - key.dp.length)]);
		const tooWide = new Array<uint8>(width + 2);
		tooWide[width + 1] = 5;
		tooWide[1] = 1;
		let refusedWide = false;
		try {
			rsaPaddedExponent(tooWide, mp);
		} catch (e) {
			refusedWide = (e as Error).message == "rsa: a CRT exponent is wider than its prime";
		}
		assert refusedWide, "a value wider than the prime is refused";
	}
}

test "padding the exponent does not change what the exponentiation returns" {
	when (c) {
		const key = keyOf();
		const mp = key.pModulus;
		const n = key.nModulus;
		if (mp == null || n == null) throw new Error("no modulus");
		const x = mp.reduce(n.feFromBytes(key.n.map((b, i) => (i == 0 ? 0 : (b ^ 0x5a) as uint8))) as uint32[]);
		for (const d of [[1, 2, 3] as uint8[], [0x80, 0, 1] as uint8[], key.dp.slice(3)]) {
			const plain = mp.pow(x, d);
			const padded = mp.pow(x, rsaPaddedExponent(d, mp));
			if (plain == null || padded == null) throw new Error("pow refused");
			assert uintCompare(plain, padded) == 0;
		}
	}
}

function inputOf(key: RsaPrivateData): uint8[] {
	const input = new Array<uint8>(key.n.length);
	for (let i = 1; i < input.length; i++) input[i] = (i * 7) as uint8;
	return input;
}

test "a private operation inverts the public one when dp carries leading zero bytes in its encoding" {
	const key = keyOf();
	const input = inputOf(key);
	const want = rsaPrivateOperation(key, input);
	key.dp = [0, 0, 0, ...key.dp];
	const got = rsaPrivateOperation(key, input);
	if (want == null || got == null) throw new Error("private operation refused");
	assert got.length == want.length;
	for (let i = 0; i < got.length; i++) assert got[i] == want[i];
}

test "a private operation refuses a dp or dq whose value is wider than its prime" {
	const input = inputOf(keyOf());
	const widerDp = keyOf();
	widerDp.dp = [1, 0, 0, 0, 0, 0, 0, 0, 0, ...widerDp.dp];
	assert refused(widerDp, input), "dp wider than p";
	const widerDq = keyOf();
	widerDq.dq = [1, 0, 0, 0, 0, 0, 0, 0, 0, ...widerDq.dq];
	assert refused(widerDq, input), "dq wider than q";
}

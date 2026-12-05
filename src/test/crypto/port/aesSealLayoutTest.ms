import { AesKey, sealSync } from "std/crypto/pure/aesNative";
import { gcmSealWithNonce } from "std/crypto/pure/aes";
import { CryptoError } from "std/crypto/errors";

function must<T>(sink result: Result<T, CryptoError>): T {
	if (!result.ok) throw new Error(result.error.message);
	return result.value;
}

let rngState: uint64 = 0x9e3779b97f4a7c15;

function nextByte(): uint8 {
	rngState ^= rngState << 13;
	rngState ^= rngState >> 7;
	rngState ^= rngState << 17;
	return ((rngState >> 24) & 255) as uint8;
}

function randomBytes(count: int32): uint8[] {
	const out = new Array<uint8>(count);
	for (let i = 0; i < count; i++) out[i] = nextByte();
	return out;
}

function sameBytes(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i++) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

test "an AES-GCM sealSync blob is its own nonce then the seal under that nonce" {
	for (const keyLength of [16, 32] as int32[]) {
		const key = must(AesKey.import(randomBytes(keyLength)));
		for (const length of [0, 1, 15, 16, 17, 63, 64, 65, 200, 1500, 16384] as int32[]) {
			const plain = randomBytes(length);
			const aad = randomBytes(length & 31);
			const blob = must(sealSync(key, plain, aad)).slice(0);
			assert blob.length == length + 28, `size ${length}`;
			const expected = gcmSealWithNonce(key._schedule, blob.slice(0, 12), plain, aad);
			assert sameBytes(blob, expected), `layout ${keyLength} ${length}`;
			assert sameBytes(plain, plain.slice(0));
		}
	}
}

test "an AES-GCM sealSync draws a fresh non-zero nonce each call" {
	const key = must(AesKey.import(randomBytes(32)));
	const seen: string[] = [];
	for (let i = 0; i < 32; i++) {
		const blob = must(sealSync(key, "x")).slice(0);
		let any: uint8 = 0;
		for (let b = 0; b < 12; b++) any |= blob[b];
		assert any != 0;
		const id = `${blob[0]}.${blob[1]}.${blob[2]}.${blob[3]}.${blob[4]}.${blob[5]}.${blob[6]}.${blob[7]}`;
		for (const earlier of seen) assert earlier != id;
		seen.push(id);
	}
}

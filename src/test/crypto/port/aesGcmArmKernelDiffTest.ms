import { expandKey } from "std/crypto/pure/aes";
import { portableForced } from "std/crypto/pure/hw";
import { aesGcmHwOpen, aesGcmHwOpenFresh, aesGcmHwSeal } from "std/crypto/pure/kernels/aesHw";
import { aesGcmArmAvailable, aesGcmArmOpen, aesGcmArmOpenFresh, aesGcmArmSeal } from "std/crypto/pure/kernels/aesGcmArm";

let rngState: uint64 = 0x7f4a7c159e3779b9;

function nextByte(): uint8 {
	rngState ^= rngState << 13;
	rngState ^= rngState >> 7;
	rngState ^= rngState << 17;
	return (rngState >> 24) as uint8;
}

function randomBytes(count: int32): uint8[] {
	const out = new Array<uint8>(count);
	for (let i = 0; i < count; i++) out[i] = nextByte();
	return out;
}

function sameBytes(a: Readonly<uint8[]>, b: Readonly<uint8[]>): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i++) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

function expect(ok: boolean, what: string): void {
	if (!ok) throw new Error(what);
}

const runs = aesGcmArmAvailable();
const KEY_SIZES: int32[] = [16, 24, 32];
const AAD_SIZES: int32[] = [0, 1, 13, 16, 17, 31, 32, 63, 64, 65, 127, 128, 129, 255, 256, 257, 600];

function gcmCase(keySize: int32, aadSize: int32, length: int32, offset: int32): void {
	const keys = expandKey(randomBytes(keySize));
	const nonce = randomBytes(12);
	const aad = randomBytes(aadSize);
	const src = randomBytes(offset + length);
	const where = `key ${keySize} aad ${aadSize} length ${length} offset ${offset}`;

	const oldOut = randomBytes(offset + length + 3);
	const armOut = oldOut.slice(0);
	const oldTag = randomBytes(20);
	const armTag = oldTag.slice(0);
	aesGcmHwSeal(keys, nonce, aad, src, offset, length, oldOut, offset + 1, oldTag, 2);
	aesGcmArmSeal(keys, nonce, aad, src, offset, length, armOut, offset + 1, armTag, 2);
	expect(sameBytes(oldOut, armOut), `seal text ${where}`);
	expect(sameBytes(oldTag, armTag), `seal tag ${where}`);

	const tag = oldTag.slice(2, 18);
	const text = oldOut.slice(offset + 1, offset + 1 + length);
	const oldBack = randomBytes(length + 5);
	const armBack = oldBack.slice(0);
	expect(aesGcmHwOpen(keys, nonce, aad, text, 0, length, tag, 0, oldBack, 3), `old open ${where}`);
	expect(aesGcmArmOpen(keys, nonce, aad, text, 0, length, tag, 0, armBack, 3), `arm open ${where}`);
	expect(sameBytes(oldBack, armBack), `open text ${where}`);
	expect(sameBytes(armBack.slice(3, 3 + length), src.slice(offset)), `open round trip ${where}`);

	const oldFresh = randomBytes(length + 5);
	const armFresh = oldFresh.slice(0);
	expect(aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, tag, 0, oldFresh, 1), `old fresh ${where}`);
	expect(aesGcmArmOpenFresh(keys, nonce, aad, text, 0, length, tag, 0, armFresh, 1), `arm fresh ${where}`);
	expect(sameBytes(oldFresh, armFresh), `fresh text ${where}`);

	const bad = tag.slice(0);
	bad[(length + aadSize) & 15] ^= 0x40;
	const oldDenied = randomBytes(length + 5);
	const armDenied = oldDenied.slice(0);
	expect(!aesGcmHwOpen(keys, nonce, aad, text, 0, length, bad, 0, oldDenied, 3), `old tampered tag ${where}`);
	expect(!aesGcmArmOpen(keys, nonce, aad, text, 0, length, bad, 0, armDenied, 3), `arm tampered tag ${where}`);
	expect(sameBytes(oldDenied, armDenied), `tampered open leaves dst ${where}`);
	const oldWiped = randomBytes(length + 5);
	const armWiped = oldWiped.slice(0);
	expect(!aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, bad, 0, oldWiped, 1), `old fresh tampered ${where}`);
	expect(!aesGcmArmOpenFresh(keys, nonce, aad, text, 0, length, bad, 0, armWiped, 1), `arm fresh tampered ${where}`);
	expect(sameBytes(oldWiped, armWiped), `tampered fresh dst ${where}`);
}

function inPlaceCase(keySize: int32, length: int32): void {
	const keys = expandKey(randomBytes(keySize));
	const nonce = randomBytes(12);
	const none = new Array<uint8>(0);
	const plain = randomBytes(length);
	const expected = plain.slice(0);
	const expectedTag = new Array<uint8>(16);
	aesGcmHwSeal(keys, nonce, none, expected, 0, length, expected, 0, expectedTag, 0);
	const buffer = plain.slice(0);
	const tag = new Array<uint8>(16);
	aesGcmArmSeal(keys, nonce, none, buffer, 0, length, buffer, 0, tag, 0);
	expect(sameBytes(buffer, expected) && sameBytes(tag, expectedTag), `in-place seal key ${keySize} length ${length}`);
	expect(aesGcmArmOpen(keys, nonce, none, buffer, 0, length, tag, 0, buffer, 0), `in-place open key ${keySize} length ${length}`);
	expect(sameBytes(buffer, plain), `in-place round trip key ${keySize} length ${length}`);
}

test "the arm kernel runs on this CPU when the CPU has AES and PMULL, and MS_CRYPTO_PORTABLE turns it off" {
	when (arm64) {
		assert runs != portableForced();
	}
}

test "gcm matches the 128-bit kernel at every length up to 300" {
	if (!runs) return;
	for (let length = 0; length <= 300; length++) {
		gcmCase(KEY_SIZES[length % 3], AAD_SIZES[length % 17], length, length % 5);
	}
}

test "gcm matches the 128-bit kernel across key sizes and associated data at group edges" {
	if (!runs) return;
	for (const length of [0, 1, 15, 16, 17, 127, 128, 129, 143, 144, 255, 256, 257, 271, 272, 383, 384, 385, 1023, 1024, 1025]) {
		for (const keySize of KEY_SIZES) {
			for (const aadSize of AAD_SIZES) gcmCase(keySize, aadSize, length, 0);
		}
	}
}

test "gcm matches the 128-bit kernel on long texts" {
	if (!runs) return;
	for (const length of [4096, 16384, 16384 + 7, 65536 + 13, 1048576]) gcmCase(KEY_SIZES[length % 3], 20, length, 3);
}

test "gcm seals and opens in place" {
	if (!runs) return;
	for (const length of [0, 33, 256, 1000, 4099]) {
		for (const keySize of KEY_SIZES) inPlaceCase(keySize, length);
	}
}

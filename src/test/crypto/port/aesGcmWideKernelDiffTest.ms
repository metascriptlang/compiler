import { expandKey } from "std/crypto/pure/aes";
import { aesGcmHwOpen, aesGcmHwOpenFresh, aesGcmHwSeal } from "std/crypto/pure/kernels/aesHw";
import { aesGcmWideAvailable, aesGcmWideOpen, aesGcmWideOpenFresh, aesGcmWideSeal } from "std/crypto/pure/kernels/aesGcmWide";

let rngState: uint64 = 0x2545f4914f6cdd1d;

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

const KEY_SIZES: int32[] = [16, 24, 32];
const AAD_SIZES: int32[] = [0, 1, 13, 16, 17, 63, 64, 65, 255, 256, 257, 600];

function gcmCase(keySize: int32, aadSize: int32, length: int32, offset: int32): void {
	const keys = expandKey(randomBytes(keySize));
	const nonce = randomBytes(12);
	const aad = randomBytes(aadSize);
	const src = randomBytes(offset + length);
	const where = `key ${keySize} aad ${aadSize} length ${length} offset ${offset}`;

	const oldOut = randomBytes(offset + length + 3);
	const wideOut = oldOut.slice(0);
	const oldTag = randomBytes(20);
	const wideTag = oldTag.slice(0);
	aesGcmHwSeal(keys, nonce, aad, src, offset, length, oldOut, offset + 1, oldTag, 2);
	aesGcmWideSeal(keys, nonce, aad, src, offset, length, wideOut, offset + 1, wideTag, 2);
	expect(sameBytes(oldOut, wideOut), `seal text ${where}`);
	expect(sameBytes(oldTag, wideTag), `seal tag ${where}`);

	const tag = oldTag.slice(2, 18);
	const text = oldOut.slice(offset + 1, offset + 1 + length);
	const oldBack = randomBytes(length + 5);
	const wideBack = oldBack.slice(0);
	expect(aesGcmHwOpen(keys, nonce, aad, text, 0, length, tag, 0, oldBack, 3), `128-bit open ${where}`);
	expect(aesGcmWideOpen(keys, nonce, aad, text, 0, length, tag, 0, wideBack, 3), `wide open ${where}`);
	expect(sameBytes(oldBack, wideBack), `open text ${where}`);
	expect(sameBytes(wideBack.slice(3, 3 + length), src.slice(offset)), `open round trip ${where}`);

	const oldFresh = randomBytes(length + 5);
	const wideFresh = oldFresh.slice(0);
	expect(aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, tag, 0, oldFresh, 1), `128-bit fresh ${where}`);
	expect(aesGcmWideOpenFresh(keys, nonce, aad, text, 0, length, tag, 0, wideFresh, 1), `wide fresh ${where}`);
	expect(sameBytes(oldFresh, wideFresh), `fresh text ${where}`);

	const bad = tag.slice(0);
	bad[(length + aadSize) & 15] ^= 0x40;
	const oldDenied = randomBytes(length + 5);
	const wideDenied = oldDenied.slice(0);
	expect(!aesGcmHwOpen(keys, nonce, aad, text, 0, length, bad, 0, oldDenied, 3), `128-bit tampered tag ${where}`);
	expect(!aesGcmWideOpen(keys, nonce, aad, text, 0, length, bad, 0, wideDenied, 3), `wide tampered tag ${where}`);
	expect(sameBytes(oldDenied, wideDenied), `tampered open leaves dst ${where}`);
	const oldWiped = randomBytes(length + 5);
	const wideWiped = oldWiped.slice(0);
	expect(!aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, bad, 0, oldWiped, 1), `128-bit fresh tampered ${where}`);
	expect(!aesGcmWideOpenFresh(keys, nonce, aad, text, 0, length, bad, 0, wideWiped, 1), `wide fresh tampered ${where}`);
	expect(sameBytes(oldWiped, wideWiped), `tampered fresh dst ${where}`);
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
	aesGcmWideSeal(keys, nonce, none, buffer, 0, length, buffer, 0, tag, 0);
	expect(sameBytes(buffer, expected) && sameBytes(tag, expectedTag), `in-place seal key ${keySize} length ${length}`);
	expect(aesGcmWideOpen(keys, nonce, none, buffer, 0, length, tag, 0, buffer, 0), `in-place open key ${keySize} length ${length}`);
	expect(sameBytes(buffer, plain), `in-place round trip key ${keySize} length ${length}`);
}

test "the wide kernel runs on this CPU" {
	assert aesGcmWideAvailable();
}

test "gcm matches the 128-bit kernel at every length up to 1100" {
	for (let length = 0; length <= 1100; length++) {
		gcmCase(KEY_SIZES[length % 3], AAD_SIZES[length % 12], length, length % 5);
	}
}

test "gcm matches the 128-bit kernel across key sizes and associated data at vector edges" {
	for (const length of [0, 1, 15, 16, 17, 63, 64, 65, 255, 256, 257, 511, 512, 513]) {
		for (const keySize of KEY_SIZES) {
			for (const aadSize of AAD_SIZES) gcmCase(keySize, aadSize, length, 0);
		}
	}
}

test "gcm matches the 128-bit kernel on long texts" {
	for (const length of [4096, 16384 + 7, 65536 + 13, 1048576]) gcmCase(KEY_SIZES[length % 3], 20, length, 3);
}

test "gcm seals and opens in place" {
	for (const length of [0, 33, 256, 1000, 4099]) {
		for (const keySize of KEY_SIZES) inPlaceCase(keySize, length);
	}
}

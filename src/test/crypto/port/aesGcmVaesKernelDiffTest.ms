import { expandKey } from "std/crypto/pure/aes";
import { aesGcmHwOpen, aesGcmHwOpenFresh, aesGcmHwSeal } from "std/crypto/pure/kernels/aesHw";
import { aesGcm512Available, aesGcm512Open, aesGcm512OpenFresh, aesGcm512Seal } from "std/crypto/pure/kernels/aesGcm512";
import { aesGcm256Available, aesGcm256Open, aesGcm256OpenFresh, aesGcm256Seal } from "std/crypto/pure/kernels/aesGcm256";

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

function wideSeal(wide512: boolean, keys: Readonly<Span<uint64>>, nonce: Readonly<Span<uint8>>, aad: Readonly<Span<uint8>>, src: Readonly<Span<uint8>>, srcAt: int64, length: int64, dst: Span<uint8>, dstAt: int64, tag: Span<uint8>, tagAt: int64): void {
	if (wide512) aesGcm512Seal(keys, nonce, aad, src, srcAt, length, dst, dstAt, tag, tagAt);
	else aesGcm256Seal(keys, nonce, aad, src, srcAt, length, dst, dstAt, tag, tagAt);
}

function wideOpen(wide512: boolean, keys: Readonly<Span<uint64>>, nonce: Readonly<Span<uint8>>, aad: Readonly<Span<uint8>>, src: Readonly<Span<uint8>>, srcAt: int64, length: int64, tag: Readonly<Span<uint8>>, tagAt: int64, dst: Span<uint8>, dstAt: int64): boolean {
	return wide512 ? aesGcm512Open(keys, nonce, aad, src, srcAt, length, tag, tagAt, dst, dstAt) : aesGcm256Open(keys, nonce, aad, src, srcAt, length, tag, tagAt, dst, dstAt);
}

function wideOpenFresh(wide512: boolean, keys: Readonly<Span<uint64>>, nonce: Readonly<Span<uint8>>, aad: Readonly<Span<uint8>>, src: Readonly<Span<uint8>>, srcAt: int64, length: int64, tag: Readonly<Span<uint8>>, tagAt: int64, dst: Span<uint8>, dstAt: int64): boolean {
	return wide512 ? aesGcm512OpenFresh(keys, nonce, aad, src, srcAt, length, tag, tagAt, dst, dstAt) : aesGcm256OpenFresh(keys, nonce, aad, src, srcAt, length, tag, tagAt, dst, dstAt);
}

const WIDTHS: boolean[] = [];
if (aesGcm512Available()) WIDTHS.push(true);
if (aesGcm256Available()) WIDTHS.push(false);

test "the 512-bit kernel is offered only where the 256-bit one is, and neither off x86" {
	assert !aesGcm512Available() || aesGcm256Available();
	when (arm64) {
		assert WIDTHS.length == 0;
	}
}

const KEY_SIZES: int32[] = [16, 24, 32];
const AAD_SIZES: int32[] = [0, 1, 13, 16, 17, 31, 32, 63, 64, 65, 127, 128, 255, 256, 257, 600];

function gcmCase(wide512: boolean, keySize: int32, aadSize: int32, length: int32, offset: int32): void {
	const keys = expandKey(randomBytes(keySize));
	const nonce = randomBytes(12);
	const aad = randomBytes(aadSize);
	const src = randomBytes(offset + length);
	const where = `${wide512 ? 512 : 256}-bit key ${keySize} aad ${aadSize} length ${length} offset ${offset}`;

	const oldOut = randomBytes(offset + length + 3);
	const wideOut = oldOut.slice(0);
	const oldTag = randomBytes(20);
	const wideTag = oldTag.slice(0);
	aesGcmHwSeal(keys, nonce, aad, src, offset, length, oldOut, offset + 1, oldTag, 2);
	wideSeal(wide512, keys, nonce, aad, src, offset, length, wideOut, offset + 1, wideTag, 2);
	expect(sameBytes(oldOut, wideOut), `seal text ${where}`);
	expect(sameBytes(oldTag, wideTag), `seal tag ${where}`);

	const tag = oldTag.slice(2, 18);
	const text = oldOut.slice(offset + 1, offset + 1 + length);
	const oldBack = randomBytes(length + 5);
	const wideBack = oldBack.slice(0);
	expect(aesGcmHwOpen(keys, nonce, aad, text, 0, length, tag, 0, oldBack, 3), `128-bit open ${where}`);
	expect(wideOpen(wide512, keys, nonce, aad, text, 0, length, tag, 0, wideBack, 3), `wide open ${where}`);
	expect(sameBytes(oldBack, wideBack), `open text ${where}`);
	expect(sameBytes(wideBack.slice(3, 3 + length), src.slice(offset)), `open round trip ${where}`);

	const oldFresh = randomBytes(length + 5);
	const wideFresh = oldFresh.slice(0);
	expect(aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, tag, 0, oldFresh, 1), `128-bit fresh ${where}`);
	expect(wideOpenFresh(wide512, keys, nonce, aad, text, 0, length, tag, 0, wideFresh, 1), `wide fresh ${where}`);
	expect(sameBytes(oldFresh, wideFresh), `fresh text ${where}`);

	const bad = tag.slice(0);
	bad[(length + aadSize) & 15] ^= 0x40;
	const oldDenied = randomBytes(length + 5);
	const wideDenied = oldDenied.slice(0);
	expect(!aesGcmHwOpen(keys, nonce, aad, text, 0, length, bad, 0, oldDenied, 3), `128-bit tampered tag ${where}`);
	expect(!wideOpen(wide512, keys, nonce, aad, text, 0, length, bad, 0, wideDenied, 3), `wide tampered tag ${where}`);
	expect(sameBytes(oldDenied, wideDenied), `tampered open leaves dst ${where}`);
	const oldWiped = randomBytes(length + 5);
	const wideWiped = oldWiped.slice(0);
	expect(!aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, bad, 0, oldWiped, 1), `128-bit fresh tampered ${where}`);
	expect(!wideOpenFresh(wide512, keys, nonce, aad, text, 0, length, bad, 0, wideWiped, 1), `wide fresh tampered ${where}`);
	expect(sameBytes(oldWiped, wideWiped), `tampered fresh dst ${where}`);
}

function inPlaceCase(wide512: boolean, keySize: int32, length: int32): void {
	const keys = expandKey(randomBytes(keySize));
	const nonce = randomBytes(12);
	const none = new Array<uint8>(0);
	const plain = randomBytes(length);
	const expected = plain.slice(0);
	const expectedTag = new Array<uint8>(16);
	aesGcmHwSeal(keys, nonce, none, expected, 0, length, expected, 0, expectedTag, 0);
	const buffer = plain.slice(0);
	const tag = new Array<uint8>(16);
	wideSeal(wide512, keys, nonce, none, buffer, 0, length, buffer, 0, tag, 0);
	expect(sameBytes(buffer, expected) && sameBytes(tag, expectedTag), `in-place seal key ${keySize} length ${length}`);
	expect(wideOpen(wide512, keys, nonce, none, buffer, 0, length, tag, 0, buffer, 0), `in-place open key ${keySize} length ${length}`);
	expect(sameBytes(buffer, plain), `in-place round trip key ${keySize} length ${length}`);
}

test "gcm matches the 128-bit kernel at every length up to 1100" {
	for (const wide512 of WIDTHS) {
		for (let length = 0; length <= 1100; length++) {
			gcmCase(wide512, KEY_SIZES[length % 3], AAD_SIZES[length % 16], length, length % 5);
		}
	}
}

test "gcm matches the 128-bit kernel across key sizes and associated data at vector edges" {
	for (const wide512 of WIDTHS) {
		for (const length of [0, 1, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 511, 512, 513]) {
			for (const keySize of KEY_SIZES) {
				for (const aadSize of AAD_SIZES) gcmCase(wide512, keySize, aadSize, length, 0);
			}
		}
	}
}

test "gcm matches the 128-bit kernel on long texts" {
	for (const wide512 of WIDTHS) {
		for (const length of [4096, 16384 + 7, 65536 + 13, 1048576]) gcmCase(wide512, KEY_SIZES[length % 3], 20, length, 3);
	}
}

test "gcm seals and opens in place" {
	for (const wide512 of WIDTHS) {
		for (const length of [0, 33, 256, 1000, 4099]) {
			for (const keySize of KEY_SIZES) inPlaceCase(wide512, keySize, length);
		}
	}
}

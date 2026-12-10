import { expandKey } from "std/crypto/pure/aes";
import { portableForced } from "std/crypto/pure/hw";
import { aesCbcHwDecrypt, aesCbcHwEncrypt, aesGcmHwOpen, aesGcmHwOpenFresh, aesGcmHwSeal, aesHwAvailable } from "std/crypto/pure/kernels/aesHw";
import { aesCbcOracleDecrypt, aesCbcOracleEncrypt, aesGcmOracleOpen, aesGcmOracleOpenFresh, aesGcmOracleSeal } from "../oracle/kernels";

let rngState: uint64 = 0x9e3779b97f4a7c15;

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
const AAD_SIZES: int32[] = [0, 1, 13, 16, 17, 20, 127, 128, 129, 300];

function gcmCase(keySize: int32, aadSize: int32, length: int32, offset: int32): void {
	const keys = expandKey(randomBytes(keySize));
	const nonce = randomBytes(12);
	const aad = randomBytes(aadSize);
	const src = randomBytes(offset + length);
	const where = `key ${keySize} aad ${aadSize} length ${length} offset ${offset}`;

	const cOut = randomBytes(offset + length + 3);
	const msOut = cOut.slice(0);
	const cTag = randomBytes(20);
	const msTag = cTag.slice(0);
	aesGcmOracleSeal(keys, nonce, aad, src, offset, length, cOut, offset + 1, cTag, 2);
	aesGcmHwSeal(keys, nonce, aad, src, offset, length, msOut, offset + 1, msTag, 2);
	expect(sameBytes(cOut, msOut), `seal text ${where}`);
	expect(sameBytes(cTag, msTag), `seal tag ${where}`);

	const tag = cTag.slice(2, 18);
	const text = cOut.slice(offset + 1, offset + 1 + length);
	const cBack = randomBytes(length + 5);
	const msBack = cBack.slice(0);
	expect(aesGcmOracleOpen(keys, nonce, aad, text, 0, length, tag, 0, cBack, 3), `C open ${where}`);
	expect(aesGcmHwOpen(keys, nonce, aad, text, 0, length, tag, 0, msBack, 3), `ms open ${where}`);
	expect(sameBytes(cBack, msBack), `open text ${where}`);
	expect(sameBytes(cBack.slice(3, 3 + length), src.slice(offset)), `open round trip ${where}`);

	const cFresh = randomBytes(length + 5);
	const msFresh = cFresh.slice(0);
	expect(aesGcmOracleOpenFresh(keys, nonce, aad, text, 0, length, tag, 0, cFresh, 1), `C fresh ${where}`);
	expect(aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, tag, 0, msFresh, 1), `ms fresh ${where}`);
	expect(sameBytes(cFresh, msFresh), `fresh text ${where}`);

	const bad = tag.slice(0);
	bad[(length + aadSize) & 15] ^= 0x40;
	const cDenied = randomBytes(length + 5);
	const msDenied = cDenied.slice(0);
	expect(!aesGcmOracleOpen(keys, nonce, aad, text, 0, length, bad, 0, cDenied, 3), `C tampered tag ${where}`);
	expect(!aesGcmHwOpen(keys, nonce, aad, text, 0, length, bad, 0, msDenied, 3), `ms tampered tag ${where}`);
	expect(sameBytes(cDenied, msDenied), `tampered open leaves dst ${where}`);
	const cWiped = randomBytes(length + 5);
	const msWiped = cWiped.slice(0);
	expect(!aesGcmOracleOpenFresh(keys, nonce, aad, text, 0, length, bad, 0, cWiped, 1), `C fresh tampered ${where}`);
	expect(!aesGcmHwOpenFresh(keys, nonce, aad, text, 0, length, bad, 0, msWiped, 1), `ms fresh tampered ${where}`);
	expect(sameBytes(cWiped, msWiped), `tampered fresh dst ${where}`);
}

function cbcCase(keySize: int32, length: int32): void {
	const keys = expandKey(randomBytes(keySize));
	const iv = randomBytes(16);
	const src = randomBytes(length);
	const last = randomBytes(16);
	const where = `key ${keySize} length ${length}`;

	const cOut = new Array<uint8>(length + 16);
	for (let i = 0; i < 16; i++) cOut[length + i] = last[i];
	const msOut = cOut.slice(0);
	aesCbcOracleEncrypt(keys, iv, src, cOut);
	aesCbcHwEncrypt(keys, iv, src, msOut);
	expect(sameBytes(cOut, msOut), `cbc encrypt ${where}`);

	const cPlain = new Array<uint8>(length);
	const msPlain = new Array<uint8>(length);
	aesCbcOracleDecrypt(keys, iv, src, cPlain);
	aesCbcHwDecrypt(keys, iv, src, msPlain);
	expect(sameBytes(cPlain, msPlain), `cbc decrypt ${where}`);
}

test "the kernel runs on this CPU, and MS_CRYPTO_PORTABLE turns it off" {
	assert aesHwAvailable() != portableForced();
}

test "gcm matches the C kernel at every length up to 512" {
	for (let length = 0; length <= 512; length++) {
		gcmCase(KEY_SIZES[length % 3], AAD_SIZES[length % 10], length, length % 5);
	}
}

test "gcm matches the C kernel across key sizes and associated data at block edges" {
	for (const length of [0, 1, 15, 16, 17, 127, 128, 129, 255, 256, 257]) {
		for (const keySize of KEY_SIZES) {
			for (const aadSize of AAD_SIZES) gcmCase(keySize, aadSize, length, 0);
		}
	}
}

test "gcm matches the C kernel on long texts" {
	for (const length of [1000, 4096, 16384 + 7, 65536 + 13, 1048576]) gcmCase(KEY_SIZES[length % 3], 20, length, 3);
}

test "cbc matches the C kernel at every block count up to 512 bytes" {
	for (let length = 0; length <= 512; length += 16) cbcCase(KEY_SIZES[(length / 16) % 3], length);
}

test "cbc matches the C kernel on long texts" {
	for (const length of [4096, 16384, 65536, 1048576]) cbcCase(KEY_SIZES[(length / 4096) % 3], length);
}

import { portableForced } from "std/crypto/pure/hw";
import { chachaSimdForceSse2, chachaSimdXor } from "std/crypto/pure/kernels/chacha20Simd";
import { chachaSimdOracleXor } from "../oracle/chacha20";

@include("src/test/crypto/oracle/ciphers/chacha20Simd.h");

extern function msOracleChachaForceSse2(on: int32): void;

let rngState: uint64 = 0x1234567890abcdef;

function nextWord(): uint64 {
	rngState ^= rngState >> 12;
	rngState ^= rngState << 25;
	rngState ^= rngState >> 27;
	return rngState * 0x2545f4914f6cdd1d;
}

function randomBytes(n: int32): uint8[] {
	const bytes = new Array<uint8>(n);
	for (let i: int32 = 0; i < n; i++) bytes[i] = (nextWord() >> 56) as uint8;
	return bytes;
}

function randomWords(n: int32): uint32[] {
	const words = new Array<uint32>(n);
	for (let i: int32 = 0; i < n; i++) words[i] = (nextWord() >> 32) as uint32;
	return words;
}

function sameBytes(a: uint8[], b: uint8[]): boolean {
	if (a.length != b.length) return false;
	for (let i: int32 = 0; i < a.length; i++) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

let workDone: int64 = 0;

function agrees(length: int32, srcOff: int32, dstOff: int32, counter: uint32, key: uint32[], nonce: uint32[]): boolean {
	const src = randomBytes(srcOff + length + 3);
	const srcCopy = [...src];
	const dstC = new Array<uint8>(dstOff + length + 3);
	const dstM = new Array<uint8>(dstOff + length + 3);
	const untouched = new Array<uint8>(dstOff + length + 3);
	for (let i: int32 = 0; i < dstC.length; i++) {
		dstC[i] = 0xa5;
		dstM[i] = 0xa5;
		untouched[i] = 0xa5;
	}
	const doneC = chachaSimdOracleXor(key, nonce, counter, src, srcOff, dstC, dstOff, length);
	const doneM = chachaSimdXor(key, nonce, counter, src, srcOff, dstM, dstOff, length);
	workDone += doneM;
	if (portableForced()) return doneM == 0 && sameBytes(dstM, untouched) && sameBytes(src, srcCopy);
	return doneC == doneM && sameBytes(dstC, dstM) && sameBytes(src, srcCopy);
}

function agreesInPlace(length: int32, off: int32, counter: uint32, key: uint32[], nonce: uint32[]): boolean {
	const bufC = randomBytes(off + length + 3);
	const bufM = [...bufC];
	const original = [...bufC];
	const doneC = chachaSimdOracleXor(key, nonce, counter, bufC, off, bufC, off, length);
	const doneM = chachaSimdXor(key, nonce, counter, bufM, off, bufM, off, length);
	workDone += doneM;
	if (portableForced()) return doneM == 0 && sameBytes(bufM, original);
	return doneC == doneM && sameBytes(bufC, bufM);
}

test "every length 0 to 1024 matches the C kernel byte for byte" {
	workDone = 0;
	for (let length: int32 = 0; length <= 1024; length++) {
		const key = randomWords(8);
		const nonce = randomWords(3);
		const counter = (nextWord() >> 32) as uint32;
		assert agrees(length, 0, 0, counter, key, nonce), `length ${length}`;
	}
	assert portableForced() || workDone > 0;
}

test "unaligned source and destination offsets match the C kernel" {
	for (let length: int32 = 0; length <= 1024; length += 7) {
		const key = randomWords(8);
		const nonce = randomWords(3);
		const counter = (nextWord() >> 32) as uint32;
		const srcOff = (nextWord() >> 58) as int32;
		const dstOff = (nextWord() >> 58) as int32;
		assert agrees(length, srcOff, dstOff, counter, key, nonce), `length ${length} src ${srcOff} dst ${dstOff}`;
	}
}

test "in place over one buffer matches the C kernel" {
	for (let length: int32 = 0; length <= 1024; length += 5) {
		const key = randomWords(8);
		const nonce = randomWords(3);
		const counter = (nextWord() >> 32) as uint32;
		const off = (nextWord() >> 59) as int32;
		assert agreesInPlace(length, off, counter, key, nonce), `length ${length} off ${off}`;
	}
}

test "counters near the 32-bit wrap match the C kernel" {
	for (let length: int32 = 0; length <= 1024; length += 3) {
		for (let back: uint32 = 0; back < 24; back += 1) {
			const key = randomWords(8);
			const nonce = randomWords(3);
			const counter = 0xffffffff - back;
			assert agrees(length, 0, 0, counter, key, nonce), `length ${length} counter ${counter}`;
		}
	}
}

test "the first nonce word above the counter carries through the wrap decision" {
	for (const first of [0, 1, 0xffffffff]) {
		for (let length: int32 = 256; length <= 1280; length += 64) {
			const key = randomWords(8);
			const nonce = randomWords(3);
			nonce[0] = first as uint32;
			assert agrees(length, 0, 0, 0xfffffff5, key, nonce), `length ${length} first ${first}`;
			assert agrees(length, 0, 0, 0, key, nonce), `length ${length} first ${first}`;
		}
	}
}

test "long messages match the C kernel" {
	const lengths: int32[] = [4096, 65536 + 7, 100000, 1048576, 1048576 + 511];
	for (const length of lengths) {
		const key = randomWords(8);
		const nonce = randomWords(3);
		assert agrees(length, 1, 3, (nextWord() >> 32) as uint32, key, nonce), `length ${length}`;
		assert agrees(length, 0, 0, 0xffffffff - 100, key, nonce), `length ${length} wrap`;
		assert agreesInPlace(length, 5, 7, key, nonce), `length ${length} in place`;
	}
}

test "the 4-block path alone matches the C kernel's 4-block path on every length to 2048 and across the wrap" {
	chachaSimdForceSse2(true);
	msOracleChachaForceSse2(1);
	for (let length: int32 = 0; length <= 2048; length += 1) {
		const key = randomWords(8);
		const nonce = randomWords(3);
		assert agrees(length, 0, 0, (nextWord() >> 32) as uint32, key, nonce), `length ${length}`;
		assert agrees(length, 3, 5, 0xfffffffd, key, nonce), `length ${length} wrap`;
	}
	assert agrees(1048576 + 255, 1, 3, 7, randomWords(8), randomWords(3));
	assert agreesInPlace(65536 + 3, 5, 9, randomWords(8), randomWords(3));
	chachaSimdForceSse2(false);
	msOracleChachaForceSse2(0);
	assert portableForced() || workDone > 0;
}

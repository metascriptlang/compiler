import { poly1305HwAead } from "std/crypto/pure/kernels/poly1305x64";
import { poly1305OracleAead } from "../oracle/kernels";

let seed: uint64 = 0x9e3779b97f4a7c15;

function nextByte(): uint8 {
	seed ^= seed >> 12;
	seed ^= seed << 25;
	seed ^= seed >> 27;
	return ((seed * 0x2545f4914f6cdd1d) >> 56) as uint8;
}

function randomBytes(count: int32): uint8[] {
	const bytes: uint8[] = [];
	for (let i = 0; i < count; i++) bytes.push(nextByte());
	return bytes;
}

function filled(count: int32, value: uint8): uint8[] {
	const bytes: uint8[] = [];
	for (let i = 0; i < count; i++) bytes.push(value);
	return bytes;
}

function keyOf(r: uint8, s: uint8): uint8[] {
	const key: uint8[] = [];
	for (let i = 0; i < 16; i++) key.push(r);
	for (let i = 0; i < 16; i++) key.push(s);
	return key;
}

function sameAsC(key: uint8[], aad: uint8[], text: uint8[], off: int32, length: int32): boolean {
	const tagMs = filled(16, 0xaa);
	const tagC = filled(16, 0xaa);
	const okMs = poly1305HwAead(tagMs, key, aad, text, off, length);
	const okC = poly1305OracleAead(tagC, key, aad, text, off, length);
	if (okMs != okC) return false;
	for (let i = 0; i < 16; i++) if (tagMs[i] != tagC[i]) return false;
	return true;
}

test "every aad and text length to 512 matches the C kernel" {
	const aad = randomBytes(512);
	const text = randomBytes(512);
	for (let n = 0; n <= 512; n++) {
		const key = randomBytes(32);
		assert sameAsC(key, aad.slice(0, n), text.slice(0, 512 - n), 0, 512 - n);
		assert sameAsC(key, aad.slice(0, n), text.slice(0, n), 0, n);
		assert sameAsC(key, [], text.slice(0, n), 0, n);
		assert sameAsC(key, aad.slice(0, n), [], 0, 0);
	}
}

test "every text length to 2100 past the vector thresholds matches the C kernel" {
	const aad = randomBytes(37);
	const text = randomBytes(2100);
	for (let n = 0; n <= 2100; n++) {
		const key = randomBytes(32);
		assert sameAsC(key, aad, text, 0, n);
		assert sameAsC(key, aad, text, 3, Math.min(n, 2097) as int32);
	}
}

test "clamp-edge keys over random and all-0xFF texts match the C kernel" {
	const rs: uint8[] = [0x00, 0xff, 0x0f, 0xf0, 0xfc, 0x03, 0x80, 0x7f];
	const ss: uint8[] = [0x00, 0xff, 0x01];
	const randomText = randomBytes(1600);
	const ones = filled(1600, 0xff);
	const aad = randomBytes(16);
	for (const r of rs) {
		for (const s of ss) {
			const key = keyOf(r, s);
			for (let n = 0; n <= 1600; n += 1) {
				assert sameAsC(key, aad, ones, 0, n);
				if (n % 5 == 0) assert sameAsC(key, [], randomText, 0, n);
			}
		}
	}
	for (let i = 0; i < 64; i++) {
		const key = randomBytes(32);
		for (let j = 0; j < 16; j++) key[j] = (key[j] | 0xf0) as uint8;
		assert sameAsC(key, ones, ones, 0, 1600);
	}
}

test "large texts to one MiB match the C kernel" {
	const big = randomBytes(1048576);
	const ones = filled(1048576, 0xff);
	const lengths: int32[] = [4095, 4096, 4097, 65535, 65536, 65537, 262144, 1048575, 1048576];
	for (const n of lengths) {
		const key = randomBytes(32);
		assert sameAsC(key, randomBytes(13), big, 0, n);
		assert sameAsC(key, big.slice(0, n), ones, 0, n);
		assert sameAsC(keyOf(0xff, 0xff), [], ones, 0, n);
	}
}

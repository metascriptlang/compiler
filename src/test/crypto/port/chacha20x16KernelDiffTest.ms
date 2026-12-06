import { chacha512Available, chacha512Xor } from "std/crypto/pure/kernels/chacha20x16";

let rngState: uint64 = 0x853c49e6748fea9b;

function nextWord(): uint32 {
	rngState ^= rngState << 13;
	rngState ^= rngState >> 7;
	rngState ^= rngState << 17;
	return (rngState >> 16) as uint32;
}

function randomBytes(count: int32): uint8[] {
	const out = new Array<uint8>(count);
	for (let i = 0; i < count; i++) out[i] = (nextWord() & 255) as uint8;
	return out;
}

function randomWords(count: int32): uint32[] {
	const out = new Array<uint32>(count);
	for (let i = 0; i < count; i++) out[i] = nextWord();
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

function rotl(x: uint32, n: uint32): uint32 {
	return (x << n) | (x >> (32 - n));
}

/** RFC 8439 section 2.3: one block of key stream, serialized little-endian. */
function referenceBlock(key: Readonly<uint32[]>, nonce: Readonly<uint32[]>, counter: uint32): uint8[] {
	const init: uint32[] = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574, key[0], key[1], key[2], key[3], key[4], key[5], key[6], key[7], counter, nonce[0], nonce[1], nonce[2]];
	const x = init.slice(0);
	const q = (a: int32, b: int32, c: int32, d: int32): void => {
		x[a] = x[a] + x[b];
		x[d] = rotl(x[d] ^ x[a], 16);
		x[c] = x[c] + x[d];
		x[b] = rotl(x[b] ^ x[c], 12);
		x[a] = x[a] + x[b];
		x[d] = rotl(x[d] ^ x[a], 8);
		x[c] = x[c] + x[d];
		x[b] = rotl(x[b] ^ x[c], 7);
	};
	for (let r = 0; r < 10; r++) {
		q(0, 4, 8, 12);
		q(1, 5, 9, 13);
		q(2, 6, 10, 14);
		q(3, 7, 11, 15);
		q(0, 5, 10, 15);
		q(1, 6, 11, 12);
		q(2, 7, 8, 13);
		q(3, 4, 9, 14);
	}
	const out = new Array<uint8>(64);
	for (let i = 0; i < 16; i++) {
		const w = x[i] + init[i];
		for (let b = 0; b < 4; b++) out[4 * i + b] = ((w >> ((8 * b) as uint32)) & 255) as uint8;
	}
	return out;
}

function chunksAllowed(counter: uint32, length: int32): int64 {
	let chunks: int64 = (length >> 10) as int64;
	const room: int64 = (4294967296 - (counter as int64)) >> 4;
	return chunks < room ? chunks : room;
}

function xorCase(length: int32, counter: uint32, srcOff: int32, dstOff: int32): void {
	const key = randomWords(8);
	const nonce = randomWords(3);
	const src = randomBytes(srcOff + length);
	const where = `length ${length} counter ${counter} offsets ${srcOff}/${dstOff}`;
	const wide = randomBytes(dstOff + length + 3);
	const untouched = wide.slice(0);
	const done = chacha512Xor(key, nonce, counter, src, srcOff, wide, dstOff, length);
	expect(done == chunksAllowed(counter, length) * 1024, `bytes done ${done} ${where}`);
	expect(sameBytes(wide.slice(0, dstOff), untouched.slice(0, dstOff)) && sameBytes(wide.slice(dstOff + (done as int32)), untouched.slice(dstOff + (done as int32))), `bytes outside the chunks ${where}`);
	const expected = untouched.slice(0);
	for (let b = 0; (b * 64) < done; b++) {
		const stream = referenceBlock(key, nonce, counter + (b as uint32));
		for (let i = 0; i < 64; i++) expected[dstOff + 64 * b + i] = src[srcOff + 64 * b + i] ^ stream[i];
	}
	expect(sameBytes(wide, expected), `key stream ${where}`);
}

const runs = chacha512Available();

test "the 512-bit kernel reports the same availability twice" {
	assert chacha512Available() == runs;
}

test "the reference block gives the RFC 8439 section 2.3.2 vector" {
	const key: uint32[] = [0x03020100, 0x07060504, 0x0b0a0908, 0x0f0e0d0c, 0x13121110, 0x17161514, 0x1b1a1918, 0x1f1e1d1c];
	const nonce: uint32[] = [0x09000000, 0x4a000000, 0x00000000];
	const head: uint8[] = [0x10, 0xf1, 0xe7, 0xe4, 0xd1, 0x3b, 0x59, 0x15, 0x50, 0x0f, 0xdd, 0x1f, 0xa3, 0x20, 0x71, 0xc4];
	assert sameBytes(referenceBlock(key, nonce, 1).slice(0, 16), head);
}

test "chacha20 matches the reference over whole and partial 1024-byte chunks" {
	if (!runs) return;
	for (const length of [0, 64, 1023, 1024, 1025, 2047, 2048, 3072 + 64, 16384, 65536 + 17]) {
		for (let off = 0; off < 4; off++) xorCase(length, nextWord(), off, (off * 3) & 3);
	}
}

test "chacha20 leaves a chunk whose lane counters would wrap to the caller" {
	if (!runs) return;
	for (const counter of [0xffffffef as uint32, 0xfffffff0 as uint32, 0xffffffdf as uint32, 0xffffffff as uint32, 0xffffffe0 as uint32]) {
		xorCase(4096, counter, 1, 2);
	}
}

test "chacha20 matches the reference from counter 0 and 1" {
	if (!runs) return;
	xorCase(8192, 0, 0, 0);
	xorCase(8192, 1, 0, 0);
}

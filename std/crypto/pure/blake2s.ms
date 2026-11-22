import { Buffer } from "std/core/buffer";
import { wipeBytes, wipeWords } from "./secret";
import { InputBytes, OutputBytes } from "./bytes";

const iv: uint32[8] = [
	0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
];

// The message word order of rounds 0..9.
const sigma: uint8[160] = [
	0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
	14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3,
	11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4,
	7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8,
	9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13,
	2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9,
	12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11,
	13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10,
	6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5,
	10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0,
];

when (!js) {
	type PendingBlock = uint8[64];

	function zeroBlock(): PendingBlock {
		return [0];
	}
} else {
	type PendingBlock = Buffer;

	function zeroBlock(): PendingBlock {
		return Buffer.alloc(64);
	}
}

/** The running state of one BLAKE2s hash, with fixed typed storage so no call allocates a table. */
export class Blake2sState {
	h: uint32[8];
	v: uint32[16];
	m: uint32[16];
	block: PendingBlock;
	outputSize: int32;
	filled: int32;
	lengthLow: uint32;
	lengthHigh: uint32;
	finished: boolean;
}

/** A hash of `outputSize` bytes (1..32), keyed when `key` is not empty (1..32 bytes); the caller checks both. */
export function newBlake2s(outputSize: int32, key: InputBytes): Blake2sState {
	const s: Blake2sState = {
		h: [0, 0, 0, 0, 0, 0, 0, 0],
		v: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
		m: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
		block: zeroBlock(),
		outputSize,
		filled: 0,
		lengthLow: 0,
		lengthHigh: 0,
		finished: false,
	};
	for (let i = 0; i < 8; i++) s.h[i] = iv[i];
	s.h[0] = s.h[0] ^ ((outputSize | ((key.length as int32) << 8) | (1 << 16) | (1 << 24)) as uint32);
	if (key.length > 0) {
		for (let i = 0; i < 64; i++) s.block[i] = i < key.length ? key[i] : 0;
		s.filled = 64;
		s.lengthLow = 64;
	}
	return s;
}

function addLength(s: Blake2sState, count: int32): void {
	const low = s.lengthLow + (count as uint32);
	if (low < (count as uint32)) s.lengthHigh = s.lengthHigh + 1;
	s.lengthLow = low;
}

/** One quarter-round on the working vector, with message words `x` and `y` read from `m`. */
function mix(s: Blake2sState, a: int32, b: int32, c: int32, d: int32, x: int32, y: int32): void {
	let va = s.v[a & 15];
	let vb = s.v[b & 15];
	let vc = s.v[c & 15];
	let vd = s.v[d & 15];
	va = va + vb + s.m[x & 15];
	vd = vd ^ va;
	vd = (vd >> 16) | (vd << 16);
	vc = vc + vd;
	vb = vb ^ vc;
	vb = (vb >> 12) | (vb << 20);
	va = va + vb + s.m[y & 15];
	vd = vd ^ va;
	vd = (vd >> 8) | (vd << 24);
	vc = vc + vd;
	vb = vb ^ vc;
	vb = (vb >> 7) | (vb << 25);
	s.v[a & 15] = va;
	s.v[b & 15] = vb;
	s.v[c & 15] = vc;
	s.v[d & 15] = vd;
}

function compress(s: Blake2sState, data: InputBytes, off: int32, isLast: boolean): void {
	if (off < 0 || off + 64 > data.length) throw new Error("internal: blake2s compress outside the input");
	for (let i = 0; i < 16; i++) {
		const at = off + 4 * i;
		s.m[i] = (data[at] as uint32) | ((data[at + 1] as uint32) << 8) | ((data[at + 2] as uint32) << 16) | ((data[at + 3] as uint32) << 24);
	}
	for (let i = 0; i < 8; i++) {
		s.v[i] = s.h[i];
		s.v[8 + i] = iv[i];
	}
	s.v[12] = s.v[12] ^ s.lengthLow;
	s.v[13] = s.v[13] ^ s.lengthHigh;
	if (isLast) s.v[14] = ~s.v[14];
	for (let r = 0; r < 10; r++) {
		mix(s, 0, 4, 8, 12, sigma[16 * r], sigma[16 * r + 1]);
		mix(s, 1, 5, 9, 13, sigma[16 * r + 2], sigma[16 * r + 3]);
		mix(s, 2, 6, 10, 14, sigma[16 * r + 4], sigma[16 * r + 5]);
		mix(s, 3, 7, 11, 15, sigma[16 * r + 6], sigma[16 * r + 7]);
		mix(s, 0, 5, 10, 15, sigma[16 * r + 8], sigma[16 * r + 9]);
		mix(s, 1, 6, 11, 12, sigma[16 * r + 10], sigma[16 * r + 11]);
		mix(s, 2, 7, 8, 13, sigma[16 * r + 12], sigma[16 * r + 13]);
		mix(s, 3, 4, 9, 14, sigma[16 * r + 14], sigma[16 * r + 15]);
	}
	for (let i = 0; i < 8; i++) s.h[i] = s.h[i] ^ s.v[i] ^ s.v[i + 8];
}

export function updateBlake2s(s: Blake2sState, data: InputBytes, off: int32, length: int32): void {
	if (s.finished) throw new Error("hash already finished");
	if (off < 0 || length < 0 || off + length > data.length) throw new Error(`updateBlake2s: range ${off}+${length} outside ${data.length} bytes`);
	let at = off;
	const end = off + length;
	while (at < end) {
		if (s.filled == 64) {
			compress(s, s.block, 0, false);
			s.filled = 0;
		}
		if (s.filled == 0) {
			while (end - at > 64) {
				addLength(s, 64);
				compress(s, data, at, false);
				at += 64;
			}
		}
		const room = 64 - s.filled;
		const take = end - at < room ? end - at : room;
		for (let i = 0; i < take; i++) s.block[s.filled + i] = data[at + i];
		s.filled += take;
		addLength(s, take);
		at += take;
	}
}

/** Pads, compresses the last block and writes the digest to `out` at `outOff`; the state is finished afterwards. */
export function finishBlake2sInto(s: Blake2sState, out: OutputBytes, outOff: int32): void {
	if (s.finished) throw new Error("hash already finished");
	for (let i = s.filled; i < 64; i++) s.block[i] = 0;
	compress(s, s.block, 0, true);
	for (let i = 0; i < s.outputSize; i++) out[outOff + i] = ((s.h[i >> 2] >> (((i & 3) * 8) as uint32)) & 255) as uint8;
	wipeBlake2s(s);
}

/** Zeroes the chaining words, the working vector, the message words and the pending block and marks the state finished, as a digest leaves it. */
export function wipeBlake2s(s: Blake2sState): void {
	s.finished = true;
	wipeBytes(s.block);
	wipeWords(s.h);
	wipeWords(s.v);
	wipeWords(s.m);
}

export function finishBlake2s(s: Blake2sState): uint8[] {
	const out = new Array<uint8>(s.outputSize);
	finishBlake2sInto(s, out, 0);
	return out;
}

export function blake2sOf(outputSize: int32, key: InputBytes, data: InputBytes): uint8[] {
	const s = newBlake2s(outputSize, key);
	updateBlake2s(s, data, 0, data.length as int32);
	return finishBlake2s(s);
}

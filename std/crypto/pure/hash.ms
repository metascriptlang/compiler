import { HashState, HashBytes, newHashState, wipeHashState, hashOutputSize, kindSha256, kindSha224, kindSha512, kindSha384, kindSha1, kindMd5 } from "./state";
import { sha2Iv } from "./sha2";
import { initSha1 } from "./sha1";
import { initMd5 } from "./md5";
import { encodeHex } from "../../core/encoding";

when (!js) {
	import { pureCpuFeatures } from "./hw";
	import { sha256HwBlocks, sha512HwBlocks } from "./kernels/shaHw";
	import { compress256Words, compress512Words } from "./sha2";
	import { compressSha1Words } from "./sha1";
	import { compressMd5Words } from "./md5";
	import { stateWords } from "./state";
	import { wipeBytes, wipeWords } from "./secret";
} else {
	import { compress256, compress512 } from "./sha2";
	import { compressSha1 } from "./sha1";
	import { compressMd5 } from "./md5";
}

/** The kind number of a hash name, or -1 when the portable code has no such hash. */
export function hashKind(algorithm: string): int32 {
	if (algorithm == "sha256") return kindSha256;
	if (algorithm == "sha224") return kindSha224;
	if (algorithm == "sha512") return kindSha512;
	if (algorithm == "sha384") return kindSha384;
	if (algorithm == "sha1") return kindSha1;
	if (algorithm == "md5") return kindMd5;
	return -1;
}

/** The initial chaining words of a hash kind into `state`. */
function initWords(kind: int32, state: Span<uint32>): void {
	if (kind == kindSha1) initSha1(state);
	else if (kind == kindMd5) initMd5(state);
	else sha2Iv(kind, state);
}

export function resetHash(h: HashState): void {
	initWords(h.kind, h.state);
	h.filled = 0;
	h.length = 0;
	h.finished = false;
}

export function newHash(kind: int32): HashState {
	const h = newHashState(kind);
	resetHash(h);
	return h;
}

export function copyHash(from: Readonly<HashState>, to: HashState): void {
	for (let i = 0; i < 16; i++) to.state[i] = from.state[i];
	const source: Readonly<Span<uint8>> = from.block;
	const target: Span<uint8> = to.block;
	for (let i = 0; i < from.filled; i++) target[i] = source[i];
	to.filled = from.filled;
	to.length = from.length;
	to.finished = from.finished;
}

when (!js) {
	/**
	 * Compresses `blocks` whole blocks of `data` from `off` into the chaining words `state`, on the CPU's SHA
	 * extension when it has one.
	 */
	function compressWords(kind: int32, state: Span<uint32>, data: HashBytes, off: int32, blocks: int32): void {
		if (blocks == 0) return;
		const wide = kind == kindSha512 || kind == kindSha384;
		let done = 0;
		if (kind == kindSha256 || kind == kindSha224) done = sha256HwBlocks(state, data, off, blocks) as int32;
		else if (wide) done = sha512HwBlocks(state, data, off, blocks) as int32;
		const size = wide ? 128 : 64;
		for (let i = done; i < blocks; i++) {
			const at = off + i * size;
			if (kind == kindSha256 || kind == kindSha224) compress256Words(state, data, at);
			else if (wide) compress512Words(state, data, at);
			else if (kind == kindSha1) compressSha1Words(state, data, at);
			else compressMd5Words(state, data, at);
		}
	}

	function compressRun(h: HashState, data: HashBytes, off: int32, blocks: int32): void {
		compressWords(h.kind, h.state, data, off, blocks);
	}
} else {
	function compressRun(h: HashState, data: HashBytes, off: int32, blocks: int32): void {
		for (let i = 0; i < blocks; i++) {
			const at = off + i * h.blockSize;
			if (h.kind == kindSha256 || h.kind == kindSha224) compress256(h, data, at);
			else if (h.kind == kindSha512 || h.kind == kindSha384) compress512(h, data, at);
			else if (h.kind == kindSha1) compressSha1(h, data, at);
			else compressMd5(h, data, at);
		}
	}
}

export function updateHash(h: HashState, data: HashBytes): void {
	if (h.finished) throw new Error("hash already finished");
	const size = h.blockSize;
	const end = data.length as int32;
	let at = 0;
	let filled = h.filled;
	h.length += end;
	if (filled > 0) {
		const take = end < size - filled ? end : size - filled;
		const block: Span<uint8> = h.block;
		for (let i = 0; i < take; i++) block[filled + i] = data[i];
		filled += take;
		at = take;
		if (filled < size) {
			h.filled = filled;
			return;
		}
		compressRun(h, h.block, 0, 1);
		filled = 0;
	}
	if (at + size <= end) {
		const blocks = ((end - at) / size) as int32;
		compressRun(h, data, at, blocks);
		at += blocks * size;
	}
	const pending: Span<uint8> = h.block;
	while (at < end) {
		pending[filled] = data[at];
		filled += 1;
		at += 1;
	}
	h.filled = filled;
}

/** The length in bits of a message of `length` bytes in the eight bytes of `block` from `at`, little-endian for MD5 and big-endian for the others. */
function writeBitLength(block: Span<uint8>, at: int32, length: number, md5: boolean): void {
	let high: uint32 = 0;
	let low: uint32 = 0;
	when (js) {
		high = Math.floor(length / 536870912) as uint32;
		low = ((length % 536870912) * 8) as uint32;
	} else {
		const bytes = length as uint64;
		high = (bytes >> 29) as uint32;
		low = (bytes << 3) as uint32;
	}
	if (at < 0 || at + 8 > block.length) unreachable("hash: the length outside its block");
	const first = md5 ? low : high;
	const second = md5 ? high : low;
	if (md5) {
		block[at] = (first & 255) as uint8;
		block[at + 1] = ((first >> 8) & 255) as uint8;
		block[at + 2] = ((first >> 16) & 255) as uint8;
		block[at + 3] = (first >> 24) as uint8;
		block[at + 4] = (second & 255) as uint8;
		block[at + 5] = ((second >> 8) & 255) as uint8;
		block[at + 6] = ((second >> 16) & 255) as uint8;
		block[at + 7] = (second >> 24) as uint8;
	} else {
		block[at] = (first >> 24) as uint8;
		block[at + 1] = ((first >> 16) & 255) as uint8;
		block[at + 2] = ((first >> 8) & 255) as uint8;
		block[at + 3] = (first & 255) as uint8;
		block[at + 4] = (second >> 24) as uint8;
		block[at + 5] = ((second >> 16) & 255) as uint8;
		block[at + 6] = ((second >> 8) & 255) as uint8;
		block[at + 7] = (second & 255) as uint8;
	}
}

when (!js) {
	/**
	 * Pads the last `filled` bytes of a message of `length` bytes in `block`: 0x80, zeros, then the
	 * length in bits in the last eight bytes. The blocks to compress.
	 */
	function padInto(block: Span<uint8>, filled: int32, size: int32, length: number, md5: boolean, zeroed: boolean): int32 {
		const lengthBytes = size == 128 ? 16 : 8;
		const blocks = ((filled + lengthBytes) / size) as int32 + 1;
		const end = blocks * size;
		if (filled < 0 || end > block.length) unreachable("hash: padding outside the pending block");
		const tail: Span<uint8> = block[filled..block.length];
		tail[0] = 0x80;
		if (!zeroed) {
			for (let i = 1; i < tail.length; i++) tail[i] = 0;
		}
		writeBitLength(block, end - 8, length, md5);
		return blocks;
	}

	function compressPadded(h: HashState, md5: boolean): void {
		const blocks = padInto(h.block, h.filled, h.blockSize, h.length, md5, false);
		compressRun(h, h.block, 0, blocks);
	}
} else {
	/** Pads and compresses the pending block, and a second one when the length does not fit behind the 0x80. */
	function compressPadded(h: HashState, md5: boolean): void {
		const size = h.blockSize;
		const block: Span<uint8> = h.block;
		let filled = h.filled;
		block[filled] = 0x80;
		filled += 1;
		if (filled + (size == 128 ? 16 : 8) > size) {
			for (let i = filled; i < size; i++) block[i] = 0;
			compressRun(h, block, 0, 1);
			filled = 0;
		}
		for (let i = filled; i < size - 8; i++) block[i] = 0;
		writeBitLength(block, size - 8, h.length, md5);
		compressRun(h, block, 0, 1);
	}
}

/** The first `words` chaining words as digest bytes: little-endian words for MD5, big-endian for the others. */
export function writeDigest(state: Readonly<Span<uint32>>, out: Span<uint8>, words: int32, md5: boolean): void {
	for (let w = 0; w < words; w++) {
		const at = 4 * w;
		if (w >= state.length || at < 0 || at + 4 > out.length) unreachable("hash: digest outside its output");
		const word = state[w];
		if (md5) {
			out[at] = (word & 255) as uint8;
			out[at + 1] = ((word >> 8) & 255) as uint8;
			out[at + 2] = ((word >> 16) & 255) as uint8;
			out[at + 3] = (word >> 24) as uint8;
		} else {
			out[at] = (word >> 24) as uint8;
			out[at + 1] = ((word >> 16) & 255) as uint8;
			out[at + 2] = ((word >> 8) & 255) as uint8;
			out[at + 3] = (word & 255) as uint8;
		}
	}
}

/**
 * Lays out in `work`'s pending block the padding of a message of `size` bytes that follows the one block
 * `keyed` absorbed, so `hashDigestAfter` rewrites only the message bytes on each call.
 */
export function primeShort(keyed: Readonly<HashState>, work: HashState, size: int32): void {
	const blockSize = work.blockSize;
	if (keyed.filled != 0 || keyed.length != blockSize || size + (blockSize == 128 ? 17 : 9) > blockSize) {
		throw new Error("internal: primeShort needs a state of one whole block and a message that pads into one more");
	}
	const block: Span<uint8> = work.block;
	block[size] = 0x80;
	for (let i = size + 1; i < blockSize - 8; i++) block[i] = 0;
	writeBitLength(block, blockSize - 8, keyed.length + size, keyed.kind == kindMd5);
	work.filled = 0;
	work.finished = false;
}

/** Replaces the digest `work`'s chaining words hold by the digest of that digest as the message after `keyed`'s block, which `primeShort` padded. */
export function hashDigestAfter(keyed: Readonly<HashState>, work: HashState): void {
	const block: Span<uint8> = work.block;
	writeDigest(work.state, block, work.outputSize >> 2, work.kind == kindMd5);
	for (let i = 0; i < 16; i++) work.state[i] = keyed.state[i];
	compressRun(work, block, 0, 1);
}

/** Pads, compresses the last block(s) and writes the digest to `out`; the state is finished afterwards. */
export function finishHashInto(h: HashState, out: Span<uint8>): void {
	if (h.finished) throw new Error("hash already finished");
	if (out.length < h.outputSize) {
		throw new Error("hash: output is shorter than the digest");
	}
	const md5 = h.kind == kindMd5;
	compressPadded(h, md5);
	h.filled = 0;
	h.finished = true;
	writeDigest(h.state, out, h.outputSize >> 2, md5);
}

export function finishHash(h: HashState): uint8[] {
	const out = new Array<uint8>(h.outputSize);
	finishHashInto(h, out);
	wipeHashState(h);
	return out;
}

// A one-shot digest on C keeps its chaining words and last blocks on the stack, so the only
// allocation is the digest. SHA-2 on the CPU's extension calls the kernel directly, which
// measured 7-10 ns faster at 64 B on arm64 than the shared path; with room for three blocks,
// the shared path compresses the last whole block of the input with the padding.
when (!js) {
	/** Copies `tail` to the start of `block`, eight bytes under one guard and then the last few one by one. */
	function copyTail(block: Span<uint8>, tail: HashBytes): void {
		for (let i = 0; i + 8 <= tail.length; i += 8) {
			if (i + 8 > block.length) unreachable("hash: a tail longer than its block");
			block[i] = tail[i];
			block[i + 1] = tail[i + 1];
			block[i + 2] = tail[i + 2];
			block[i + 3] = tail[i + 3];
			block[i + 4] = tail[i + 4];
			block[i + 5] = tail[i + 5];
			block[i + 6] = tail[i + 6];
			block[i + 7] = tail[i + 7];
		}
		const done = tail.length - (tail.length % 8);
		const lastOut: Span<uint8> = block[done..block.length];
		const last: HashBytes = tail[done..tail.length];
		for (let i = 0; i < last.length; i++) {
			if (i >= lastOut.length) unreachable("hash: a tail longer than its block");
			lastOut[i] = last[i];
		}
	}

	function digestWith(kind: int32, data: HashBytes, state: Span<uint32>, block: Span<uint8>, out: Span<uint8>): void {
		const md5 = kind == kindMd5;
		const size = kind == kindSha512 || kind == kindSha384 ? 128 : 64;
		initWords(kind, state);
		const length = data.length as int32;
		let direct = (length / size) as int32;
		if (direct > 0 && block.length >= 3 * size) direct -= 1;
		compressWords(kind, state, data, 0, direct);
		const rest = length - direct * size;
		copyTail(block, data[direct * size..length]);
		const blocks = padInto(block, rest, size, length as number, md5, true);
		compressWords(kind, state, block, 0, blocks);
		writeDigest(state, out, hashOutputSize(kind) >> 2, md5);
		wipeWords(state[0..stateWords(kind)]);
		wipeBytes(block[0..blocks * size]);
	}

	function sha2HwOneShot(kind: int32, data: HashBytes, out: Span<uint8>): boolean {
		const wide = kind == kindSha512 || kind == kindSha384;
		if ((pureCpuFeatures() & (wide ? 2 : 1)) == 0) return false;
		const size = wide ? 128 : 64;
		let state: uint32[16] = [0];
		let block: uint8[256] = [0];
		sha2Iv(kind, state);
		const length = data.length as int32;
		const full = (length / size) as int32;
		if (full > 0) {
			if (wide) sha512HwBlocks(state, data, 0, full);
			else sha256HwBlocks(state, data, 0, full);
		}
		const rest = length - full * size;
		copyTail(block, data[full * size..length]);
		const blocks = padInto(block, rest, size, length as number, false, true);
		if (wide) sha512HwBlocks(state, block, 0, blocks);
		else sha256HwBlocks(state, block, 0, blocks);
		writeDigest(state, out, hashOutputSize(kind) >> 2, false);
		wipeWords(state[0..(wide ? 16 : 8)]);
		wipeBytes(block[0..blocks * size]);
		return true;
	}

	function oneShot(kind: int32, data: HashBytes, out: Span<uint8>): void {
		if (kind != kindSha1 && kind != kindMd5 && sha2HwOneShot(kind, data, out)) return;
		if (kind == kindSha512 || kind == kindSha384) {
			let state: uint32[16] = [0];
			let block: uint8[256] = [0];
			digestWith(kind, data, state, block, out);
			return;
		}
		let state: uint32[8] = [0];
		let block: uint8[192] = [0];
		digestWith(kind, data, state, block, out);
	}

	/** HMAC of `data` under `key` into `out`, with the pads, both states and the inner digest on the stack. */
	export function hmacStackInto(kind: int32, key: HashBytes, data: HashBytes, out: Span<uint8>): void {
		const md5 = kind == kindMd5;
		const size = kind == kindSha512 || kind == kindSha384 ? 128 : 64;
		const digestSize = hashOutputSize(kind);
		if (out.length < digestSize) throw new Error("hash: output is shorter than the digest");
		let pad: uint8[128] = [0];
		let block: uint8[256] = [0];
		let state: uint32[16] = [0];
		let innerDigest: uint8[64] = [0];
		if (key.length > size) {
			oneShot(kind, key, innerDigest);
			for (let i = 0; i < 64; i++) pad[i] = i < digestSize ? innerDigest[i] : 0;
		} else {
			for (let i = 0; i < 128; i++) pad[i] = i < key.length ? key[i] : 0;
		}
		for (let i = 0; i < 128; i++) pad[i] = pad[i] ^ 0x36;
		initWords(kind, state);
		compressWords(kind, state, pad, 0, 1);
		const length = data.length as int32;
		const direct = (length / size) as int32;
		compressWords(kind, state, data, 0, direct);
		const rest = length - direct * size;
		copyTail(block, data[direct * size..length]);
		const innerBlocks = padInto(block, rest, size, (size + length) as number, md5, true);
		compressWords(kind, state, block, 0, innerBlocks);
		writeDigest(state, innerDigest, digestSize >> 2, md5);
		for (let i = 0; i < 128; i++) pad[i] = pad[i] ^ (0x36 ^ 0x5c);
		initWords(kind, state);
		compressWords(kind, state, pad, 0, 1);
		for (let i = 0; i < 64; i++) block[i] = innerDigest[i];
		const outerBlocks = padInto(block, digestSize, size, (size + digestSize) as number, md5, false);
		compressWords(kind, state, block, 0, outerBlocks);
		writeDigest(state, out, digestSize >> 2, md5);
		wipeWords(state);
		wipeBytes(pad);
		wipeBytes(block);
		wipeBytes(innerDigest);
	}
}

/** Writes the digest of `data` to `out`, which holds at least the digest's size. */
export function hashInto(kind: int32, data: HashBytes, out: Span<uint8>): void {
	when (!js) {
		oneShot(kind, data, out);
	} else {
		const h = newHash(kind);
		updateHash(h, data);
		finishHashInto(h, out);
		wipeHashState(h);
	}
}

export function hashOf(kind: int32, data: HashBytes): uint8[] {
	const out = new Array<uint8>(hashOutputSize(kind));
	hashInto(kind, data, out);
	return out;
}

function hex(kind: int32, text: string): string {
	return hashOf(kind, text.asBytes().slice(0)).encodeHex();
}

const longText = "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu";

test "sha256 vectors" {
	assert hex(kindSha256, "") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
	assert hex(kindSha256, "abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
	assert hex(kindSha256, "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1";
}

test "sha224 vectors" {
	assert hex(kindSha224, "abc") == "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7";
}

test "sha512 vectors" {
	assert hex(kindSha512, "") == "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e";
	assert hex(kindSha512, "abc") == "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f";
	assert hex(kindSha512, longText) == "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909";
}

test "sha384 vectors" {
	assert hex(kindSha384, "abc") == "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7";
	assert hex(kindSha384, longText) == "09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039";
}

test "sha1 vectors" {
	assert hex(kindSha1, "") == "da39a3ee5e6b4b0d3255bfef95601890afd80709";
	assert hex(kindSha1, "abc") == "a9993e364706816aba3e25717850c26c9cd0d89d";
	assert hex(kindSha1, "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") == "84983e441c3bd26ebaae4aa1f95129e5e54670f1";
}

test "md5 vectors" {
	assert hex(kindMd5, "") == "d41d8cd98f00b204e9800998ecf8427e";
	assert hex(kindMd5, "abc") == "900150983cd24fb0d6963f7d28e17f72";
	assert hex(kindMd5, "12345678901234567890123456789012345678901234567890123456789012345678901234567890") == "57edf4a22be3c955ac49da2e2107b67a";
}

test "a million a fed in uneven chunks gives the NIST sha256" {
	const h = newHash(kindSha256);
	const big = new Array<uint8>(1000);
	for (let i = 0; i < 1000; i++) big[i] = 97;
	const odd = new Array<uint8>(7);
	for (let i = 0; i < 7; i++) odd[i] = 97;
	for (let i = 0; i < 500; i++) updateHash(h, big);
	for (let i = 0; i < 71428; i++) updateHash(h, odd);
	for (let i = 0; i < 4; i++) updateHash(h, odd.slice(0, 1));
	assert finishHash(h).encodeHex() == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0";
}

test "the bit length of a message past 2^29 bytes splits into its high and low words in either byte order" {
	const block: uint8[] = [0, 0, 0, 0, 0, 0, 0, 0];
	writeBitLength(block, 0, 4294967301, false);
	assert block[0] == 0 && block[3] == 8 && block[4] == 0 && block[7] == 40;
	writeBitLength(block, 0, 536870913, true);
	assert block[0] == 8 && block[3] == 0 && block[4] == 1 && block[7] == 0;
}

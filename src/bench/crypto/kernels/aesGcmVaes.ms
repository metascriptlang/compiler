// The 512 and 256-bit AES-GCM kernels against the 128-bit one in one process, one row per key size and length.
//
//   msc run --release src/bench/crypto/kernels/aesGcmVaes.ms
//
// Each round times the 512-bit seal, the 256-bit seal and the 128-bit seal over a call count sized on the 128-bit call
// to take at least ROUND_MS; a row prints the median ns per call of each, each wide kernel's median over the 128-bit
// one (below 1 is faster), and each wide kernel's best GB/s, the unit `openssl speed` reports in.

import { expandKey } from "std/crypto/pure/aes";
import { aesGcmHwSeal } from "std/crypto/pure/kernels/aesHw";
import { aesGcm512Available, aesGcm512Seal } from "std/crypto/pure/kernels/aesGcm512";
import { aesGcm256Available, aesGcm256Seal } from "std/crypto/pure/kernels/aesGcm256";

const ROUND_MS = 60.0;
const ROUNDS = 9;

function patterned(size: int32): uint8[] {
	const out = new Array<uint8>(size);
	for (let i = 0; i < size; i++) out[i] = ((i * 31 + 7) & 0xff) as uint8;
	return out;
}

function elapsedMs(kernel: int32, calls: int32, keys: Readonly<Span<uint64>>, nonce: uint8[], aad: uint8[], input: uint8[], size: int32, out: uint8[], tag: uint8[]): number {
	const start = performance.now();
	if (kernel == 512) {
		for (let i = 0; i < calls; i++) aesGcm512Seal(keys, nonce, aad, input, 0, size, out, 0, tag, 0);
	} else if (kernel == 256) {
		for (let i = 0; i < calls; i++) aesGcm256Seal(keys, nonce, aad, input, 0, size, out, 0, tag, 0);
	} else {
		for (let i = 0; i < calls; i++) aesGcmHwSeal(keys, nonce, aad, input, 0, size, out, 0, tag, 0);
	}
	return performance.now() - start;
}

function median(values: number[]): number {
	const sorted = values.slice(0);
	sorted.sort((a, b) => a - b);
	return sorted[(sorted.length / 2) as int32];
}

function best(values: number[]): number {
	let low = values[0];
	for (const v of values) low = v < low ? v : low;
	return low;
}

function fixed(value: number): string {
	return (Math.round(value * 1000.0) / 1000.0).toString();
}

if (!aesGcm512Available() || !aesGcm256Available()) throw new Error("this CPU lacks a VAES tier");

const nonce = patterned(12);
const aad = patterned(13);

function sameAs(expected: uint8[], actual: uint8[], what: string): void {
	for (let i = 0; i < expected.length; i++) {
		if (expected[i] != actual[i]) throw new Error(`${what} differs at ${i}`);
	}
}

for (const keySize of [16, 32]) {
	const keys = expandKey(patterned(keySize));
	for (const size of [64, 1024, 16384, 1048576]) {
		const plain = patterned(size);
		const out = new Array<uint8>(size);
		const tag = new Array<uint8>(16);
		const oldOut = new Array<uint8>(size);
		const oldTag = new Array<uint8>(16);
		aesGcmHwSeal(keys, nonce, aad, plain, 0, size, oldOut, 0, oldTag, 0);
		for (const kernel of [512, 256]) {
			elapsedMs(kernel, 1, keys, nonce, aad, plain, size, out, tag);
			sameAs(oldOut, out, `${kernel}-bit text`);
			sameAs(oldTag, tag, `${kernel}-bit tag`);
		}
		let calls = 1;
		while (elapsedMs(128, calls, keys, nonce, aad, plain, size, out, tag) < ROUND_MS) calls = calls * 4;
		const ns512: number[] = [];
		const ns256: number[] = [];
		const ns128: number[] = [];
		for (let r = 0; r < ROUNDS; r++) {
			ns512.push((elapsedMs(512, calls, keys, nonce, aad, plain, size, out, tag) * 1000000.0) / calls);
			ns256.push((elapsedMs(256, calls, keys, nonce, aad, plain, size, out, tag) * 1000000.0) / calls);
			ns128.push((elapsedMs(128, calls, keys, nonce, aad, plain, size, out, tag) * 1000000.0) / calls);
		}
		const m512 = median(ns512);
		const m256 = median(ns256);
		const m128 = median(ns128);
		console.log(`gcm seal aes-${keySize * 8} ${size} B: 512 ${fixed(m512)} ns, 256 ${fixed(m256)} ns, 128 ${fixed(m128)} ns, 512/128 ${fixed(m512 / m128)}, 256/128 ${fixed(m256 / m128)}, 512 ${fixed(size / best(ns512))} GB/s, 256 ${fixed(size / best(ns256))} GB/s`);
	}
}

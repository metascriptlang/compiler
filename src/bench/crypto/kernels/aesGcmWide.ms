// The 512-bit AES-GCM kernel against the 128-bit one in one process, one row per key size and length.
//
//   msc run --release src/bench/crypto/kernels/aesGcmWide.ms
//
// Each round times the wide seal and then the 128-bit seal over a call count sized on the 128-bit call to take at least
// ROUND_MS; a row prints the median ns per call of both, wide / 128-bit (below 1 is the wide kernel faster), the ratio of
// the best rounds, and the wide kernel's best GB/s, the unit `openssl speed` reports in.

import { expandKey } from "std/crypto/pure/aes";
import { aesGcmHwSeal } from "std/crypto/pure/kernels/aesHw";
import { aesGcmWideAvailable, aesGcmWideSeal } from "std/crypto/pure/kernels/aesGcmWide";

const ROUND_MS = 60.0;
const ROUNDS = 9;

function patterned(size: int32): uint8[] {
	const out = new Array<uint8>(size);
	for (let i = 0; i < size; i++) out[i] = ((i * 31 + 7) & 0xff) as uint8;
	return out;
}

function elapsedMs(wide: boolean, calls: int32, keys: Readonly<Span<uint64>>, nonce: uint8[], aad: uint8[], input: uint8[], size: int32, out: uint8[], tag: uint8[]): number {
	const start = performance.now();
	if (wide) {
		for (let i = 0; i < calls; i++) aesGcmWideSeal(keys, nonce, aad, input, 0, size, out, 0, tag, 0);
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

if (!aesGcmWideAvailable()) throw new Error("this CPU has no 512-bit VAES tier");

const nonce = patterned(12);
const aad = patterned(13);

for (const keySize of [16, 32]) {
	const keys = expandKey(patterned(keySize));
	for (const size of [64, 1024, 16384, 1048576]) {
		const plain = patterned(size);
		const wideOut = new Array<uint8>(size);
		const oldOut = new Array<uint8>(size);
		const wideTag = new Array<uint8>(16);
		const oldTag = new Array<uint8>(16);
		aesGcmWideSeal(keys, nonce, aad, plain, 0, size, wideOut, 0, wideTag, 0);
		aesGcmHwSeal(keys, nonce, aad, plain, 0, size, oldOut, 0, oldTag, 0);
		for (let i = 0; i < size; i++) {
			if (wideOut[i] != oldOut[i]) throw new Error(`text differs at ${i}`);
		}
		for (let i = 0; i < 16; i++) {
			if (wideTag[i] != oldTag[i]) throw new Error(`tag differs at ${i}`);
		}
		let calls = 1;
		while (elapsedMs(false, calls, keys, nonce, aad, plain, size, oldOut, oldTag) < ROUND_MS) calls = calls * 4;
		const wideNs: number[] = [];
		const oldNs: number[] = [];
		for (let r = 0; r < ROUNDS; r++) {
			wideNs.push((elapsedMs(true, calls, keys, nonce, aad, plain, size, wideOut, wideTag) * 1000000.0) / calls);
			oldNs.push((elapsedMs(false, calls, keys, nonce, aad, plain, size, oldOut, oldTag) * 1000000.0) / calls);
		}
		const w = median(wideNs);
		const o = median(oldNs);
		console.log(`gcm seal aes-${keySize * 8} ${size} B: wide ${fixed(w)} ns, 128-bit ${fixed(o)} ns, wide/128 ${fixed(w / o)}, best ${fixed(best(wideNs) / best(oldNs))}, wide ${fixed(size / best(wideNs))} GB/s`);
	}
}

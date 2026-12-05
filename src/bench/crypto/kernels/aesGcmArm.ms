// The arm64 8-block AES-GCM kernel against the 128-bit one in one process, one row per key size, length and direction.
//
//   msc run --release src/bench/crypto/kernels/aesGcmArm.ms
//
// Each round times the new kernel and the old one over a call count sized on the old call to take at least ROUND_MS; a
// row prints the median ns per call of each, the new over the old (below 1 is faster) and each one's best GB/s, the
// unit `openssl speed` reports in.

import { expandKey } from "std/crypto/pure/aes";
import { aesGcmHwOpenFresh, aesGcmHwSeal } from "std/crypto/pure/kernels/aesHw";
import { aesGcmArmAvailable, aesGcmArmOpenFresh, aesGcmArmSeal } from "std/crypto/pure/kernels/aesGcmArm";

const ROUND_MS = 60.0;
const ROUNDS = 9;

function patterned(size: int32): uint8[] {
	const out = new Array<uint8>(size);
	for (let i = 0; i < size; i++) out[i] = ((i * 31 + 7) & 0xff) as uint8;
	return out;
}

function elapsedMs(arm: boolean, open: boolean, calls: int32, keys: Readonly<Span<uint64>>, nonce: uint8[], aad: uint8[], input: uint8[], size: int32, out: uint8[], tag: uint8[]): number {
	const start = performance.now();
	if (open) {
		for (let i = 0; i < calls; i++) {
			const ok = arm ? aesGcmArmOpenFresh(keys, nonce, aad, input, 0, size, tag, 0, out, 0) : aesGcmHwOpenFresh(keys, nonce, aad, input, 0, size, tag, 0, out, 0);
			if (!ok) throw new Error("open refused");
		}
	} else if (arm) {
		for (let i = 0; i < calls; i++) aesGcmArmSeal(keys, nonce, aad, input, 0, size, out, 0, tag, 0);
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

if (!aesGcmArmAvailable()) throw new Error("this CPU lacks the arm64 AES and PMULL extensions");

const nonce = patterned(12);
const aad = patterned(13);

for (const keySize of [16, 32]) {
	const keys = expandKey(patterned(keySize));
	for (const size of [64, 1024, 16384, 1048576]) {
		const plain = patterned(size);
		const sealed = new Array<uint8>(size);
		const tag = new Array<uint8>(16);
		const armSealed = new Array<uint8>(size);
		const armTag = new Array<uint8>(16);
		aesGcmHwSeal(keys, nonce, aad, plain, 0, size, sealed, 0, tag, 0);
		aesGcmArmSeal(keys, nonce, aad, plain, 0, size, armSealed, 0, armTag, 0);
		for (let i = 0; i < size; i++) if (sealed[i] != armSealed[i]) throw new Error(`text differs at ${i}`);
		for (let i = 0; i < 16; i++) if (tag[i] != armTag[i]) throw new Error(`tag differs at ${i}`);
		for (const open of [false, true]) {
			const out = new Array<uint8>(size);
			const useTag = open ? tag : new Array<uint8>(16);
			const input = open ? sealed : plain;
			let calls = 1;
			while (elapsedMs(false, open, calls, keys, nonce, aad, input, size, out, useTag) < ROUND_MS) calls = calls * 4;
			const armNs: number[] = [];
			const oldNs: number[] = [];
			for (let r = 0; r < ROUNDS; r++) {
				armNs.push((elapsedMs(true, open, calls, keys, nonce, aad, input, size, out, useTag) * 1000000.0) / calls);
				oldNs.push((elapsedMs(false, open, calls, keys, nonce, aad, input, size, out, useTag) * 1000000.0) / calls);
			}
			const mArm = median(armNs);
			const mOld = median(oldNs);
			console.log(`gcm ${open ? "open" : "seal"} aes-${keySize * 8} ${size} B: new ${fixed(mArm)} ns, old ${fixed(mOld)} ns, new/old ${fixed(mArm / mOld)}, new ${fixed(size / best(armNs))} GB/s, old ${fixed(size / best(oldNs))} GB/s`);
		}
	}
}

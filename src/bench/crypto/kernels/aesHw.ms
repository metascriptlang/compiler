// The MetaScript AES kernel against the C kernel in one process, one row per operation and size.
//
//   msc run --release src/bench/crypto/kernels/aesHw.ms
//
// Each round times the .ms call and then the C call, each looped for at least ROUND_MS; a row prints the median ns per
// call of both over ROUNDS rounds and ms / c (below 1 is the .ms kernel faster).

import { expandKey } from "std/crypto/pure/aes";
import { aesHwAvailable, aesGcmHwSeal, aesCbcHwDecrypt } from "std/crypto/pure/hw";
import { aesGcmHwSealMs, aesCbcHwDecryptMs } from "std/crypto/pure/kernels/aesHw";

const ROUND_MS = 60.0;
const ROUNDS = 5;

function patterned(size: int32): uint8[] {
	const out = new Array<uint8>(size);
	for (let i = 0; i < size; i++) out[i] = ((i * 31 + 7) & 0xff) as uint8;
	return out;
}

function nsPerCall(op: () => void): number {
	let calls = 1;
	while (true) {
		const start = performance.now();
		for (let i = 0; i < calls; i++) op();
		const elapsed = performance.now() - start;
		if (elapsed >= ROUND_MS) return (elapsed * 1000000.0) / calls;
		calls = calls * 4;
	}
}

function median(values: number[]): number {
	const sorted = values.slice(0);
	sorted.sort((a, b) => a - b);
	return sorted[(sorted.length / 2) as int32];
}

function fixed(value: number): string {
	return (Math.round(value * 1000.0) / 1000.0).toString();
}

function row(name: string, ms: () => void, c: () => void): void {
	const msNs: number[] = [];
	const cNs: number[] = [];
	for (let r = 0; r < ROUNDS; r++) {
		msNs.push(nsPerCall(ms));
		cNs.push(nsPerCall(c));
	}
	const m = median(msNs);
	const k = median(cNs);
	console.log(`${name}: ms ${fixed(m)} ns, c ${fixed(k)} ns, ms/c ${fixed(m / k)}`);
}

if (!aesHwAvailable()) throw new Error("this CPU has no AES extensions");

const nonce = patterned(12);
const aad = patterned(13);
const iv = patterned(16);

for (const keySize of [16, 32]) {
	const keys = expandKey(patterned(keySize));
	for (const size of keySize == 16 ? [64, 1024, 16384, 1048576] : [16384]) {
		const plain = patterned(size);
		const msOut = new Array<uint8>(size);
		const cOut = new Array<uint8>(size);
		const msTag = new Array<uint8>(16);
		const cTag = new Array<uint8>(16);
		aesGcmHwSealMs(keys, nonce, aad, plain, 0, size, msOut, 0, msTag, 0);
		aesGcmHwSeal(keys, nonce, aad, plain, 0, size, cOut, 0, cTag, 0);
		for (let i = 0; i < size; i++) {
			if (msOut[i] != cOut[i]) throw new Error(`gcm text differs at ${i}`);
		}
		for (let i = 0; i < 16; i++) {
			if (msTag[i] != cTag[i]) throw new Error(`gcm tag differs at ${i}`);
		}
		row(`gcm seal aes-${keySize * 8} ${size} B`,
			() => { aesGcmHwSealMs(keys, nonce, aad, plain, 0, size, msOut, 0, msTag, 0); },
			() => { aesGcmHwSeal(keys, nonce, aad, plain, 0, size, cOut, 0, cTag, 0); });
	}
}

const keys128 = expandKey(patterned(16));
const cipher = patterned(16384);
const msPlain = new Array<uint8>(16384);
const cPlain = new Array<uint8>(16384);
aesCbcHwDecryptMs(keys128, iv, cipher, msPlain);
aesCbcHwDecrypt(keys128, iv, cipher, cPlain);
for (let i = 0; i < 16384; i++) {
	if (msPlain[i] != cPlain[i]) throw new Error(`cbc text differs at ${i}`);
}
row("cbc decrypt aes-128 16384 B", () => { aesCbcHwDecryptMs(keys128, iv, cipher, msPlain); }, () => { aesCbcHwDecrypt(keys128, iv, cipher, cPlain); });

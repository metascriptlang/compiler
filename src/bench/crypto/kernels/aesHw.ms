// The MetaScript AES kernel against the C kernel in one process, one row per operation and size.
//
//   msc run --release src/bench/crypto/kernels/aesHw.ms
//
// The call count is sized on the C call to take at least ROUND_MS; each round times the .ms loop and then the C loop; a row prints the median ns per
// call of both over ROUNDS rounds and ms / c (below 1 is the .ms kernel faster), then the ratio of the best rounds, which a loaded host disturbs least. Both kernels write the same output buffer, because
// where the output sits against the input moves an x86 row by half (about 1150 or 1750 ns for CBC decrypt) on either kernel.

import { expandKey } from "std/crypto/pure/aes";
import { aesCbcHwDecrypt, aesGcmHwSeal, aesHwAvailable } from "std/crypto/pure/kernels/aesHw";
import { aesCbcOracleDecrypt, aesGcmOracleSeal } from "../../../test/crypto/oracle/kernels";

const ROUND_MS = 60.0;
const ROUNDS = 9;

function patterned(size: int32): uint8[] {
	const out = new Array<uint8>(size);
	for (let i = 0; i < size; i++) out[i] = ((i * 31 + 7) & 0xff) as uint8;
	return out;
}

function elapsedMs(gcm: boolean, useMs: boolean, calls: int32, keys: Readonly<Span<uint64>>, nonce: uint8[], aad: uint8[], input: uint8[], size: int32, out: uint8[], tag: uint8[]): number {
	const start = performance.now();
	if (gcm) {
		if (useMs) {
			for (let i = 0; i < calls; i++) aesGcmHwSeal(keys, nonce, aad, input, 0, size, out, 0, tag, 0);
		} else {
			for (let i = 0; i < calls; i++) aesGcmOracleSeal(keys, nonce, aad, input, 0, size, out, 0, tag, 0);
		}
	} else if (useMs) {
		for (let i = 0; i < calls; i++) aesCbcHwDecrypt(keys, nonce, input, out);
	} else {
		for (let i = 0; i < calls; i++) aesCbcOracleDecrypt(keys, nonce, input, out);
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

function row(name: string, gcm: boolean, keys: Readonly<Span<uint64>>, nonce: uint8[], aad: uint8[], input: uint8[], size: int32, out: uint8[], tag: uint8[]): void {
	let calls = 1;
	while (elapsedMs(gcm, false, calls, keys, nonce, aad, input, size, out, tag) < ROUND_MS) calls = calls * 4;
	const msNs: number[] = [];
	const cNs: number[] = [];
	for (let r = 0; r < ROUNDS; r++) {
		msNs.push((elapsedMs(gcm, true, calls, keys, nonce, aad, input, size, out, tag) * 1000000.0) / calls);
		cNs.push((elapsedMs(gcm, false, calls, keys, nonce, aad, input, size, out, tag) * 1000000.0) / calls);
	}
	const m = median(msNs);
	const k = median(cNs);
	console.log(`${name}: ms ${fixed(m)} ns, c ${fixed(k)} ns, ms/c ${fixed(m / k)}, best ms/c ${fixed(best(msNs) / best(cNs))}`);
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
		aesGcmHwSeal(keys, nonce, aad, plain, 0, size, msOut, 0, msTag, 0);
		aesGcmOracleSeal(keys, nonce, aad, plain, 0, size, cOut, 0, cTag, 0);
		for (let i = 0; i < size; i++) {
			if (msOut[i] != cOut[i]) throw new Error(`gcm text differs at ${i}`);
		}
		for (let i = 0; i < 16; i++) {
			if (msTag[i] != cTag[i]) throw new Error(`gcm tag differs at ${i}`);
		}
		row(`gcm seal aes-${keySize * 8} ${size} B`, true, keys, nonce, aad, plain, size, msOut, msTag);
	}
}

const keys128 = expandKey(patterned(16));
const cipher = patterned(16384);
const msPlain = new Array<uint8>(16384);
const cPlain = new Array<uint8>(16384);
aesCbcHwDecrypt(keys128, iv, cipher, msPlain);
aesCbcOracleDecrypt(keys128, iv, cipher, cPlain);
for (let i = 0; i < 16384; i++) {
	if (msPlain[i] != cPlain[i]) throw new Error(`cbc text differs at ${i}`);
}
row("cbc decrypt aes-128 16384 B", false, keys128, iv, aad, cipher, 16384, msPlain, msPlain);

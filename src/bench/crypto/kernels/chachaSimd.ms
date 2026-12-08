// ChaCha20 vector kernel, MetaScript against the C oracle in one process, interleaved, median ns per call.
//   msc run --release src/bench/crypto/kernels/chachaSimd.ms
// Run one binary at a time: a parallel job moves every number.

import { chachaSimdForceSse2, chachaSimdXor } from "std/crypto/pure/kernels/chacha20Simd";
import { chachaSimdOracleXor } from "../../../test/crypto/oracle/chacha20";

@include("src/test/crypto/oracle/ciphers/chacha20Simd.h");

extern function msOracleChachaForceSse2(on: int32): void;

const MIN_ROUND_MS = 150.0;
const ROUNDS = 9;

const key: uint32[] = [1, 2, 3, 4, 5, 6, 7, 8];
const nonce: uint32[] = [9, 10, 11];
let sink: int64 = 0;

function timeOnce(useMs: boolean, calls: int32, src: Readonly<Span<uint8>>, dst: Span<uint8>, size: int32): number {
	const start = performance.now();
	if (useMs) {
		for (let i = 0; i < calls; i++) sink += chachaSimdXor(key, nonce, 1, src, 0, dst, 0, size);
	} else {
		for (let i = 0; i < calls; i++) sink += chachaSimdOracleXor(key, nonce, 1, src, 0, dst, 0, size);
	}
	return performance.now() - start;
}

function calibrate(useMs: boolean, src: Readonly<Span<uint8>>, dst: Span<uint8>, size: int32): int32 {
	let calls: int32 = 1;
	while (true) {
		const elapsed = timeOnce(useMs, calls, src, dst, size);
		if (elapsed >= MIN_ROUND_MS) return calls;
		calls = (elapsed < 1.0 ? calls * 16.0 : Math.ceil(calls * (MIN_ROUND_MS * 1.2 / elapsed))) as int32;
	}
}

function median(values: number[]): number {
	values.sort((a, b) => a - b);
	return values[values.length >> 1];
}

function fixed(value: number, digits: number): string {
	const scale = Math.pow(10, digits);
	return (Math.round(value * scale) / scale).toString();
}

function row(size: int32): void {
	const src = new Array<uint8>(size);
	for (let i: int32 = 0; i < size; i++) src[i] = ((i * 31 + 7) & 255) as uint8;
	const dstC = new Array<uint8>(size);
	const dstM = new Array<uint8>(size);
	const doneC = chachaSimdOracleXor(key, nonce, 1, src, 0, dstC, 0, size);
	const doneM = chachaSimdXor(key, nonce, 1, src, 0, dstM, 0, size);
	if (doneC != doneM) throw new Error(`bytes done differ at ${size}: C ${doneC} ms ${doneM}`);
	for (let i: int32 = 0; i < size; i++) {
		if (dstC[i] != dstM[i]) throw new Error(`output differs at ${size} byte ${i}`);
	}
	// The same buffers for both sides, then swapped: a store/load pair 4 KiB apart slows whichever kernel meets it.
	timed("shared", size, doneM, src, dstM, dstM);
	timed("swapped", size, doneM, src, dstC, dstM);
}

function timed(label: string, size: int32, done: int64, src: Readonly<Span<uint8>>, dstMs: Span<uint8>, dstC: Span<uint8>): void {
	const callsMs = calibrate(true, src, dstMs, size);
	const callsC = calibrate(false, src, dstC, size);
	const msNs: number[] = [];
	const cNs: number[] = [];
	for (let r = 0; r < ROUNDS; r++) {
		msNs.push(timeOnce(true, callsMs, src, dstMs, size) * 1000000.0 / callsMs);
		cNs.push(timeOnce(false, callsC, src, dstC, size) * 1000000.0 / callsC);
	}
	const m = median(msNs);
	const c = median(cNs);
	console.log(`${size} B ${label} done ${done}  ms-ns ${fixed(m, 1)}  c-ns ${fixed(c, 1)}  ms-MBs ${fixed((done as float64) * 1000.0 / m, 0)}  c-MBs ${fixed((done as float64) * 1000.0 / c, 0)}  ratio ${fixed(m / c, 3)}`);
}

console.log("avx2 where the CPU has it");
row(256);
row(1024);
row(16384);
row(1048576);
console.log("4-block path forced on both");
chachaSimdForceSse2(true);
msOracleChachaForceSse2(1);
row(1024);
row(16384);
row(1048576);
console.log(`sink ${sink}`);

// SHA-256 and SHA-512 hardware kernels, MetaScript against C in one process, interleaved, median ns per block.
//   msc run --release src/bench/crypto/kernels/shaHw.ms
// Run one binary at a time: a parallel job moves every number.

import { sha256HwBlocks, sha512HwBlocks } from "std/crypto/pure/kernels/shaHw";
import { pureCpuFeatures } from "std/crypto/pure/hw";
import { sha256OracleBlocks, sha512OracleBlocks } from "../../../test/crypto/oracle/kernels";

const MIN_ROUND_MS = 60.0;
const ROUNDS = 5;
let sink: int64 = 0;

function median(xs: number[]): number {
	xs.sort((a, b) => a - b);
	return xs[xs.length >> 1];
}

function fixed(value: number, digits: number): string {
	const scale = Math.pow(10, digits);
	return (Math.round(value * scale) / scale).toString();
}

function row(kind: int32, blocks: int32): void {
	const wide = kind == 2;
	const name = wide ? "sha512" : "sha256";
	if ((pureCpuFeatures() & kind) == 0) {
		console.log(`${name} ${blocks} blocks: no hardware extension`);
		return;
	}
	const data = new Array<uint8>(blocks * (wide ? 128 : 64));
	for (let i = 0; i < data.length; i++) data[i] = ((i * 31 + 7) & 255) as uint8;
	const words = wide ? 16 : 8;
	const mine = new Array<uint32>(words);
	const theirs = new Array<uint32>(words);
	for (let i = 0; i < words; i++) {
		mine[i] = ((i * 0x1000193) as uint32) ^ 0x9e3779b1;
		theirs[i] = mine[i];
	}
	const doneMs = wide ? sha512HwBlocks(mine, data, 0, blocks) : sha256HwBlocks(mine, data, 0, blocks);
	const doneC = wide ? sha512OracleBlocks(theirs, data, 0, blocks) : sha256OracleBlocks(theirs, data, 0, blocks);
	if (doneMs != blocks || doneC != blocks) throw new Error(`${name} ${blocks} blocks: done ${doneMs}, C ${doneC}`);
	for (let i = 0; i < words; i++) {
		if (mine[i] != theirs[i]) throw new Error(`${name} ${blocks} blocks: word ${i} is ${mine[i]}, C ${theirs[i]}`);
	}
	let calls = 1;
	while (true) {
		const start = performance.now();
		for (let i = 0; i < calls; i++) sink += wide ? sha512HwBlocks(mine, data, 0, blocks) : sha256HwBlocks(mine, data, 0, blocks);
		if (performance.now() - start >= MIN_ROUND_MS) break;
		calls = calls * 4;
	}
	const msRounds: number[] = [];
	const cRounds: number[] = [];
	for (let r = 0; r < ROUNDS; r++) {
		const msStart = performance.now();
		for (let i = 0; i < calls; i++) sink += wide ? sha512HwBlocks(mine, data, 0, blocks) : sha256HwBlocks(mine, data, 0, blocks);
		msRounds.push(((performance.now() - msStart) * 1000000.0) / calls / blocks);
		const cStart = performance.now();
		for (let i = 0; i < calls; i++) sink += wide ? sha512OracleBlocks(theirs, data, 0, blocks) : sha256OracleBlocks(theirs, data, 0, blocks);
		cRounds.push(((performance.now() - cStart) * 1000000.0) / calls / blocks);
	}
	const ms = median(msRounds);
	const c = median(cRounds);
	console.log(`${name} ${blocks} blocks: ms ${fixed(ms, 2)} ns/block, c ${fixed(c, 2)} ns/block, ms/c ${fixed(ms / c, 3)}`);
}

for (const kind of [1, 2]) {
	for (const blocks of [1, 16, 256, 16384]) row(kind, blocks);
}
if (sink == 1) console.log("");

// Run one binary at a time: a parallel job moves every number.

import { poly1305OracleAead } from "../../../test/crypto/oracle/kernels";
import { poly1305HwAead } from "std/crypto/pure/kernels/poly1305x64";

const MIN_ROUND_MS = 250.0;
const ROUNDS = 5;

const key: uint8[] = [];
for (let i = 0; i < 32; i++) key.push(((i * 37 + 11) & 255) as uint8);
const aad: uint8[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
let sink = 0;

function median(times: number[]): number {
	times.sort((a, b) => a - b);
	return times[times.length >> 1];
}

function row(label: string, size: int32): void {
	const text: uint8[] = [];
	for (let i = 0; i < size; i++) text.push(((i * 31 + 7) & 255) as uint8);
	const tagMs: uint8[] = [];
	const tagC: uint8[] = [];
	for (let i = 0; i < 16; i++) {
		tagMs.push(0);
		tagC.push(0);
	}
	if (!poly1305HwAead(tagMs, key, aad, text, 0, size) || !poly1305OracleAead(tagC, key, aad, text, 0, size)) {
		console.log(label + "  a kernel declined");
		return;
	}
	for (let i = 0; i < 16; i++) {
		if (tagMs[i] != tagC[i]) {
			console.log(label + "  TAG MISMATCH");
			return;
		}
	}
	let calls = 1;
	while (true) {
		const start = performance.now();
		for (let i = 0; i < calls; i++) {
			poly1305OracleAead(tagC, key, aad, text, 0, size);
			sink = (sink + tagC[0]) & 255;
		}
		const elapsed = performance.now() - start;
		if (elapsed >= MIN_ROUND_MS) break;
		calls = (elapsed < 1.0 ? calls * 16.0 : Math.ceil(calls * (MIN_ROUND_MS * 1.2 / elapsed))) as int32;
	}
	const msTimes: number[] = [];
	const cTimes: number[] = [];
	for (let r = 0; r < ROUNDS; r++) {
		const msStart = performance.now();
		for (let i = 0; i < calls; i++) {
			poly1305HwAead(tagMs, key, aad, text, 0, size);
			sink = (sink + tagMs[0]) & 255;
		}
		msTimes.push((performance.now() - msStart) * 1000000.0 / calls);
		const cStart = performance.now();
		for (let i = 0; i < calls; i++) {
			poly1305OracleAead(tagC, key, aad, text, 0, size);
			sink = (sink + tagC[0]) & 255;
		}
		cTimes.push((performance.now() - cStart) * 1000000.0 / calls);
	}
	const ms = median(msTimes);
	const c = median(cTimes);
	console.log(label + "  ms " + Math.round(ms) + " ns  c " + Math.round(c) + " ns  ms/c " + (Math.round(ms / c * 1000.0) / 1000.0));
}

row("64 B ", 64);
row("1 KiB", 1024);
row("16 KiB", 16384);
row("1 MiB", 1048576);
if (sink < 0) console.log(sink);

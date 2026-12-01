import { sha256HwBlocks, sha512HwBlocks } from "std/crypto/pure/kernels/shaHw";
import { pureCpuFeatures } from "std/crypto/pure/hw";
import { sha256OracleBlocks, sha512OracleBlocks } from "../oracle/kernels";

let seed: uint32 = 0x9e3779b9;
let compared = 0;

function next(): uint32 {
	seed ^= seed << 13;
	seed ^= seed >> 17;
	seed ^= seed << 5;
	return seed;
}

function randomWords(count: int32): uint32[] {
	const words = new Array<uint32>(count);
	for (let i = 0; i < count; i++) words[i] = next();
	return words;
}

function randomBytes(count: int32): uint8[] {
	const bytes = new Array<uint8>(count);
	for (let i = 0; i < count; i++) bytes[i] = (next() >> 11) as uint8;
	return bytes;
}

function mismatch(kind: int32, blocks: int32, off: int32): string {
	const wide = kind == 2;
	const size = wide ? 128 : 64;
	const data = randomBytes(off + blocks * size + 7);
	const mine = randomWords(wide ? 16 : 8);
	const theirs = [...mine];
	const doneMs = wide ? sha512HwBlocks(mine, data, off, blocks) : sha256HwBlocks(mine, data, off, blocks);
	const doneC = wide ? sha512OracleBlocks(theirs, data, off, blocks) : sha256OracleBlocks(theirs, data, off, blocks);
	if (doneMs != doneC) return `kind ${kind} blocks ${blocks} off ${off}: returned ${doneMs}, C ${doneC}`;
	if (doneMs != ((pureCpuFeatures() & kind) != 0 ? blocks : 0)) return `kind ${kind} blocks ${blocks} off ${off}: returned ${doneMs}`;
	if (doneMs > 0) compared++;
	for (let i = 0; i < mine.length; i++) {
		if (mine[i] != theirs[i]) return `kind ${kind} blocks ${blocks} off ${off}: word ${i} is ${mine[i]}, C ${theirs[i]}`;
	}
	return "";
}

function sweep(kind: int32): string {
	compared = 0;
	if ((pureCpuFeatures() & kind) == 0) console.log(`kind ${kind}: no hardware extension, both sides return 0`);
	for (let blocks = 0; blocks <= 64; blocks++) {
		for (const off of [0, 1, 3, 13]) {
			const found = mismatch(kind, blocks, off);
			if (found != "") return found;
		}
	}
	for (const blocks of [65, 100, 257, 1000, 4096]) {
		for (const off of [0, 5]) {
			const found = mismatch(kind, blocks, off);
			if (found != "") return found;
		}
	}
	console.log(`kind ${kind}: ${compared} cases compared with real output`);
	return "";
}

test "sha256 kernel in MetaScript equals the C kernel word for word" {
	assert sweep(1) == "";
}

test "sha512 kernel in MetaScript equals the C kernel word for word" {
	assert sweep(2) == "";
}

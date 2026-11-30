// The growth and structure routines of the array runtime, each row one call of a routine on arrays it builds, so no
// call can be hoisted out of the timing loop. Rows report us/op; a row's work is named in its label.

import { bench } from "../harness";

struct Pair { a: int64; b: int64; }
class Cell { constructor(public n: int32) {} }

let sink: number = 0;
const COUNT: int32 = 4096;

function pushNumbers(): number {
	const out: number[] = [];
	for (let i: int32 = 0; i < COUNT; i++) out.push(i);
	return out.length;
}

function pushBytes(): number {
	const out: uint8[] = [];
	for (let i: int32 = 0; i < COUNT; i++) out.push((i & 255) as uint8);
	return out.length;
}

function pushStrings(): number {
	const out: string[] = [];
	for (let i: int32 = 0; i < 1024; i++) out.push("x");
	return out.length;
}

function pushPairs(): number {
	const out: Pair[] = [];
	for (let i: int32 = 0; i < COUNT; i++) out.push({ a: i, b: i });
	return out.length;
}

function pushCells(): number {
	const out: Cell[] = [];
	for (let i: int32 = 0; i < 1024; i++) out.push(new Cell(i));
	return out.length;
}

function pushLarge(): number {
	const out: number[] = [];
	for (let i: int32 = 0; i < 262144; i++) out.push(i);
	return out.length;
}

const base: number[] = [];
for (let i: int32 = 0; i < 1024; i++) base.push(i);
const names: string[] = [];
for (let i: int32 = 0; i < 256; i++) names.push("n" + i);

function spliceMiddle(): number {
	const work = base.slice(0);
	for (let i: int32 = 0; i < 64; i++) work.splice(500, 1, i);
	return work.length;
}

function spliceFront(): number {
	const work = base.slice(0);
	for (let i: int32 = 0; i < 64; i++) work.splice(0, 1);
	return work.length;
}

function spliceStrings(): number {
	const work = names.slice(0);
	for (let i: int32 = 0; i < 32; i++) work.splice(100, 1, "y");
	return work.length;
}

function shiftAll(): number {
	const work = base.slice(0);
	let total: number = 0;
	for (let i: int32 = 0; i < 64; i++) total += work.shift();
	return total;
}

function growLength(): number {
	const work: number[] = [];
	for (let i: int32 = 1; i <= 64; i++) work.length = i * 64;
	return work.length;
}

function sliceConcat(): number {
	return base.slice(10, 900).concat(base).length;
}

function sortNumbers(): number {
	const work: number[] = [];
	for (let i: int32 = 0; i < 1024; i++) work.push((i * 7919) % 1024);
	work.sort();
	return work[0];
}

bench("push number x4096", 0, () => { sink += pushNumbers(); });
bench("push uint8 x4096", 0, () => { sink += pushBytes(); });
bench("push string x1024", 0, () => { sink += pushStrings(); });
bench("push struct x4096", 0, () => { sink += pushPairs(); });
bench("push class x1024", 0, () => { sink += pushCells(); });
bench("push number x262144", 0, () => { sink += pushLarge(); });
bench("splice middle x64", 0, () => { sink += spliceMiddle(); });
bench("splice front x64", 0, () => { sink += spliceFront(); });
bench("splice string x32", 0, () => { sink += spliceStrings(); });
bench("shift x64", 0, () => { sink += shiftAll(); });
bench("length grow x64", 0, () => { sink += growLength(); });
bench("slice and concat", 0, () => { sink += sliceConcat(); });
bench("sort 1024 numbers", 0, () => { sink += sortNumbers(); });

if (sink < 0) console.log("unreachable", sink);

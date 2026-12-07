// @stdout: chained then on never settled: 100 of 100
// @stdout: catch on never settled: 100 of 100
// @stdout: value array holds the holder: 100 of 100
// @stdout: awaited settled promise: 100 of 100
// @stdout: two holders through two promises: 200 of 200
// @stdout: kept holder: 0 of 100 then 100 of 100
// @skip-js: onDestroy does not run on JS
// note: a cycle runs through a Promise by a pending callback (also a chained one), a resolved value held in an array, an awaited settled promise or two holders that hold each other's resolved promise; a holder still referenced from outside is kept until that reference goes.

import { collectCycles } from "std/runtime";

let dead = 0;

class Holder {
	p: Promise<int32> | null = null;
	n: int32 = 1;
}
function onDestroy(this h: Holder): void { dead += 1; }

class ArrayHolder {
	p: Promise<ArrayHolder[]> | null = null;
	n: int32 = 1;
}
function onDestroy(this h: ArrayHolder): void { dead += 1; }

class Nested {
	p: Promise<Nested> | null = null;
	n: int32 = 1;
}
function onDestroy(this h: Nested): void { dead += 1; }

function chainedThenOnNeverSettled(): void {
	const c = new Holder();
	const p = new Promise<int32>((res) => { });
	p.then((v: int32): int32 => v + c.n).then((v: int32): int32 => v + c.n);
}

function catchOnNeverSettled(): void {
	const c = new Holder();
	c.p = new Promise<int32>((res) => { });
	c.p!.catch((e: Error): int32 => c.n);
}

function valueArrayHoldsTheHolder(): void {
	const c = new ArrayHolder();
	c.p = Promise.resolve([c]);
}

async function readSettled(c: Holder, p: Promise<int32>): Promise<int32> {
	return c.n;
}

async function awaitedSettledPromise(): Promise<void> {
	const c = new Holder();
	c.p = Promise.resolve(c.n);
	const v = await readSettled(c, c.p!);
	if (v != 1) console.log("wrong " + v);
}

function twoHoldersThroughTwoPromises(): void {
	const a = new Nested();
	const b = new Nested();
	a.p = Promise.resolve(b);
	b.p = Promise.resolve(a);
}

function keep(kept: Holder[]): void {
	const c = new Holder();
	c.p = new Promise<int32>((res) => { });
	c.p!.then((v: int32): int32 => v + c.n);
	kept.push(c);
}

async function settle(): Promise<void> {
	for (let i: int32 = 0; i < 5; i++) await Promise.resolve(0);
}

async function report(label: string, total: int32 = 100): Promise<void> {
	await settle();
	collectCycles();
	await settle();
	collectCycles();
	console.log(`${label}: ${dead} of ${total}`);
	dead = 0;
}

async function main(): Promise<void> {
	for (let i: int32 = 0; i < 100; i++) chainedThenOnNeverSettled();
	await report("chained then on never settled");
	for (let i: int32 = 0; i < 100; i++) catchOnNeverSettled();
	await report("catch on never settled");
	for (let i: int32 = 0; i < 100; i++) valueArrayHoldsTheHolder();
	await report("value array holds the holder");
	for (let i: int32 = 0; i < 100; i++) await awaitedSettledPromise();
	await report("awaited settled promise");
	for (let i: int32 = 0; i < 100; i++) twoHoldersThroughTwoPromises();
	await report("two holders through two promises", 200);

	const kept: Holder[] = [];
	for (let i: int32 = 0; i < 100; i++) keep(kept);
	await settle();
	collectCycles();
	const before = dead;
	kept.length = 0;
	await settle();
	collectCycles();
	await settle();
	collectCycles();
	console.log(`kept holder: ${before} of 100 then ${dead} of 100`);
}

main();

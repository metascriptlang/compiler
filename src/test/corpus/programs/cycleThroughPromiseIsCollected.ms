// @stdout: await never settled: 100 of 100
// @stdout: then on never settled: 100 of 100
// @stdout: holder of never settled then: 100 of 100
// @stdout: async result: 100 of 100
// @stdout: executor resolved: 100 of 100
// @stdout: closure result: 100 of 100
// @stdout: rejection error: 100 of 100
// @stdout: held await before settle: 0
// @stdout: held await resumed: 42 destroyed 1
// @skip-js: onDestroy does not run on JS
// @xfail(raiser): the Raiser VM's futures are not cells its cycle collector traces (the NIM-REF AN-20 port covers the C runtime)
// note: a cycle that runs through a Promise (its value, its error, or a callback's env) is collected by collectCycles, as through any object; a pending await whose promise is still held is not.

import { collectCycles } from "std/runtime";

let dead = 0;

class Holder {
	p: Promise<int32> | null = null;
	n: int32 = 1;
}
function onDestroy(this h: Holder): void { dead += 1; }

class SelfHolder {
	p: Promise<SelfHolder> | null = null;
	n: int32 = 1;
}
function onDestroy(this h: SelfHolder): void { dead += 1; }

class ClosureHolder {
	p: Promise<() => int32> | null = null;
	n: int32 = 1;
}
function onDestroy(this h: ClosureHolder): void { dead += 1; }

class Boom extends Error {
	holder: Holder;
	constructor(holder: Holder) {
		super("boom");
		this.holder = holder;
	}
}

class Plain { n: int32 = 1; }
function onDestroy(this p: Plain): void { dead += 1; }

async function awaitHolding(c: Plain, p: Promise<int32>): Promise<int32> {
	const v = await p;
	return v + c.n;
}

function awaitNeverSettled(): void {
	const c = new Plain();
	const p = new Promise<int32>((res) => { });
	awaitHolding(c, p);
}

function thenOnNeverSettled(): void {
	const c = new Plain();
	const p = new Promise<int32>((res) => { });
	p.then((v: int32): int32 => v + c.n);
}

function holderOfNeverSettledThen(): void {
	const c = new Holder();
	c.p = new Promise<int32>((res) => { });
	c.p!.then((v: int32): int32 => { if (c.p != null) return v; return 0; });
}

async function giveBack(c: SelfHolder): Promise<SelfHolder> { return c; }

async function asyncResult(): Promise<void> {
	const c = new SelfHolder();
	c.p = giveBack(c);
	await c.p!;
}

function executorResolved(): void {
	const c = new SelfHolder();
	c.p = new Promise<SelfHolder>((res) => { res(c); });
}

async function readBack(c: ClosureHolder): Promise<() => int32> { return (): int32 => c.n; }

function closureResult(): void {
	const c = new ClosureHolder();
	c.p = readBack(c);
}

async function fail(c: Holder): Promise<int32> { throw new Boom(c); }

function rejectionError(): void {
	const c = new Holder();
	c.p = fail(c);
	c.p!.catch((e: Error): int32 => 0);
}

async function settle(): Promise<void> {
	for (let i: int32 = 0; i < 5; i++) await Promise.resolve(0);
}

async function report(label: string): Promise<void> {
	await settle();
	collectCycles();
	console.log(`${label}: ${dead} of 100`);
	dead = 0;
}

let resolveHeld: ((v: int32) => void) | null = null;
const held = new Promise<int32>((res) => { resolveHeld = res; });

async function main(): Promise<void> {
	for (let i: int32 = 0; i < 100; i++) awaitNeverSettled();
	await report("await never settled");
	for (let i: int32 = 0; i < 100; i++) thenOnNeverSettled();
	await report("then on never settled");
	for (let i: int32 = 0; i < 100; i++) holderOfNeverSettledThen();
	await report("holder of never settled then");
	for (let i: int32 = 0; i < 100; i++) await asyncResult();
	await report("async result");
	for (let i: int32 = 0; i < 100; i++) executorResolved();
	await report("executor resolved");
	for (let i: int32 = 0; i < 100; i++) closureResult();
	await report("closure result");
	for (let i: int32 = 0; i < 100; i++) rejectionError();
	await report("rejection error");

	const r = awaitHolding(new Plain(), held);
	await settle();
	collectCycles();
	console.log(`held await before settle: ${dead}`);
	resolveHeld!(41);
	const v = await r;
	await settle();
	collectCycles();
	console.log(`held await resumed: ${v} destroyed ${dead}`);
}

main();

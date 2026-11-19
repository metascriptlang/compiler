// @stdout: named 3
// @stdout: destroyed=1
// @stdout: inline 3
// @stdout: destroyed=2
// @stdout: loop 12
// @stdout: destroyed=3
// @stdout: twice 6
// @stdout: destroyed=4
// @stdout: array 3
// @stdout: both inline 6
// @stdout: destroyed=6
// @stdout: held 3
// @stdout: destroyed=7
// @stdout: held inline 3
// @stdout: destroyed=8
// @stdout: held moved 3
// @stdout: destroyed=9
// @stdout: all 6
// @stdout: destroyed=10
// @stdout: held loop 12
// @stdout: destroyed=14
// @stdout: left 1
// @stdout: caller threw
// @stdout: receiver failed
// @stdout: destroyed=17
// @stdout: nullable 3 0
// @stdout: destroyed=18
// @stdout: view 3
// @stdout: destroyed=19
// @stdout: blocking 3
// @stdout: destroyed=20
// @stdout: race -1
// @stdout: destroyed=21
// @stdout: stopped receiver
// @stdout: destroyed=22
// @stdout: ring 1 rings=2
// @stdout: cell 7 cells=1
// @exit: 0
// @skip-js: onDestroy runs where the DRC runs; JS has no destructors
// note: an object lent to an awaited actor CALL from an async function is released once, by its owner, after the reply (old compiler: the caller increfed it into the message and nothing released it, one object leaked per call)
// note: the same holds when the reply is awaited later, in a group, after the caller left its scope, or never arrives: the reply holds what the call lent and returns it where the reply reaches the caller (ULTRALOCK V6; old compiler: `destroyed=0` at every one of these rows)

import { stop, ExitReason } from "std/actor";

class State { count: int32 = 0; }
class Ring { next: Ring | null = null; id: int32 = 0; }
class Cell<T> { v: T; constructor(v: T) { this.v = v; } }

let destroyed = 0;
function onDestroy(this s: State): void { destroyed += 1; }
let rings = 0;
let cells = 0;
function onDestroy(this r: Ring): void { rings += 1; }
function onDestroy(this c: Cell<int32>): void { cells += 1; }

actor Tally {
	seen: int32 = 0;
	take(s: State): int32 { return s.count + 3; }
	both(a: State, b: State): int32 { return a.count + b.count + 6; }
	size(xs: int32[]): int32 { return xs.length; }
	slow(s: State): int32 { await sleepAsync(1); return s.count + 3; }
	fails(s: State): int32 { if (s.count == 0) throw new Error("no"); return 1; }
	maybe(s: State | null): int32 { return s == null ? 0 : s.count + 3; }
	view(s: Readonly<State>): int32 { return s.count + 3; }
	ring(r: Ring): int32 { return r.id + (r.next == null ? 0 : 1); }
	cell(c: Cell<int32>): int32 { return c.v; }
	ping(): int32 { return 0; }
}

async function held(w: Tally): Promise<void> {
	const st = new State();
	const p = w.take(st);
	console.log(`held ${await p}`);
}

async function heldInline(w: Tally): Promise<void> {
	const p = w.take(new State());
	console.log(`held inline ${await p}`);
}

async function heldMoved(w: Tally): Promise<void> {
	const st = new State();
	const p = w.take(move st);
	console.log(`held moved ${await p}`);
}

async function all(w: Tally, v: Tally): Promise<void> {
	const st = new State();
	const rs = await Promise.all([w.take(st), v.slow(st)]);
	console.log(`all ${rs[0] + rs[1]}`);
}

async function heldLoop(w: Tally): Promise<void> {
	let sum = 0;
	for (let i = 0; i < 4; i += 1) { const st = new State(); const p = w.take(st); sum += await p; }
	console.log(`held loop ${sum}`);
}

async function leavesEarly(w: Tally): Promise<int32> {
	const st = new State();
	const p = w.slow(st);
	if (st.count == 0) return 1;
	return await p;
}

async function throwsEarly(w: Tally): Promise<void> {
	const st = new State();
	const p = w.slow(st);
	if (st.count == 0) throw new Error("caller left");
	await p;
}

async function receiverFails(w: Tally): Promise<void> {
	const st = new State();
	const p = w.fails(st);
	const k = await p;
	console.log(`unreached ${k}`);
}

async function nullable(w: Tally): Promise<void> {
	const st = new State();
	const a = w.maybe(st);
	const b = w.maybe(null);
	console.log(`nullable ${await a} ${await b}`);
}

async function viewed(w: Tally): Promise<void> {
	const st = new State();
	const p = w.view(st);
	console.log(`view ${await p}`);
}

function blocking(w: Tally): int32 {
	const st = new State();
	const p = w.take(st);
	return await p;
}

async function raced(w: Tally): Promise<void> {
	const st = new State();
	const first = await Promise.race([w.slow(move st), Promise.resolve(-1)]);
	console.log(`race ${first}`);
}

async function stoppedReceiver(): Promise<void> {
	const gone = new Tally();
	stop(gone.pid, ExitReason.Normal);
	const st = new State();
	const p = gone.take(st);
	const k = await p;
	console.log(`unreached ${k}`);
}

async function cyclic(w: Tally): Promise<int32> {
	const a = new Ring();
	const b = new Ring();
	a.next = b;
	b.next = a;
	const p = w.ring(a);
	const k = await p;
	a.next = null;
	return k;
}

async function generic(w: Tally): Promise<int32> {
	const c = new Cell<int32>(7);
	const p = w.cell(c);
	return await p;
}

async function named(w: Tally): Promise<void> {
	const st = new State();
	const k = await w.take(st);
	console.log(`named ${k}`);
}

async function inline(w: Tally): Promise<void> {
	const k = await w.take(new State());
	console.log(`inline ${k}`);
}

async function loop(w: Tally): Promise<void> {
	const st = new State();
	let sum = 0;
	for (let i = 0; i < 4; i += 1) sum += await w.take(st);
	console.log(`loop ${sum}`);
}

async function twice(w: Tally): Promise<void> {
	const st = new State();
	const k = await w.both(st, st);
	console.log(`twice ${k}`);
}

async function array(w: Tally): Promise<void> {
	const xs: int32[] = [1, 2, 3];
	const k = await w.size(xs);
	console.log(`array ${k}`);
}

function makeState(): State { return new State(); }

async function bothInline(w: Tally): Promise<void> {
	const k = await w.both(new State(), makeState());
	console.log(`both inline ${k}`);
}

async function main(): Promise<void> {
	const w = new Tally();
	await named(w);
	console.log(`destroyed=${destroyed}`);
	await inline(w);
	console.log(`destroyed=${destroyed}`);
	await loop(w);
	console.log(`destroyed=${destroyed}`);
	await twice(w);
	console.log(`destroyed=${destroyed}`);
	await array(w);
	await bothInline(w);
	console.log(`destroyed=${destroyed}`);
	const v = new Tally();
	await held(w);
	console.log(`destroyed=${destroyed}`);
	await heldInline(w);
	console.log(`destroyed=${destroyed}`);
	await heldMoved(w);
	console.log(`destroyed=${destroyed}`);
	await all(w, v);
	console.log(`destroyed=${destroyed}`);
	await heldLoop(w);
	console.log(`destroyed=${destroyed}`);
	console.log(`left ${await leavesEarly(w)}`);
	try { await throwsEarly(w); } catch (e) { console.log("caller threw"); }
	try { await receiverFails(w); } catch (e) { console.log("receiver failed"); }
	await w.ping();
	console.log(`destroyed=${destroyed}`);
	await nullable(w);
	console.log(`destroyed=${destroyed}`);
	await viewed(w);
	console.log(`destroyed=${destroyed}`);
	console.log(`blocking ${blocking(w)}`);
	console.log(`destroyed=${destroyed}`);
	await raced(w);
	await w.ping();
	console.log(`destroyed=${destroyed}`);
	try { await stoppedReceiver(); } catch (e) { console.log("stopped receiver"); }
	console.log(`destroyed=${destroyed}`);
	const ringSeen = await cyclic(w);
	console.log(`ring ${ringSeen} rings=${rings}`);
	console.log(`cell ${await generic(w)} cells=${cells}`);
	stop(w.pid, ExitReason.Normal);
	stop(v.pid, ExitReason.Normal);
}

await main();

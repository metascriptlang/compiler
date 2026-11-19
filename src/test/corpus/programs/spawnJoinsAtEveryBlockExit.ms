// @stdout: break 0
// @stdout: continue 0
// @stdout: throw between 0
// @stdout: group break 0
// @stdout: sync group break 0
// @stdout: held outside its block 3
// @stdout: calls kept outside their block overlap true
// @exit: 0
// @serial
// @xfail(raiser): Locked cells are not built on the Raiser VM, and lockedUpdate has no host bridge there: stdout empty, exit 1
// @skip-js: spawn on JS is a microtask that starts after the scope has left, and an unawaited spawn has no join there (ULTRALOCK T2, JS row)
// note: a block that only awaits the handle of its borrowing spawn leaves by break, continue or a callee's throw only after the task has settled, in an async function and for handles awaited as a group; each row is how much the task saw its borrowed object change against the count the caller passed, and the caller adds 5 right after the block has left. A handle or a lending call's promise the block hands to an outer holder is joined by the routine's exit, so the tasks still overlap (ULTRALOCK T2; old compiler: 5 at the first five rows)

import { lockedUpdate, lockedRead } from "std/core/promise";

class State { count: int32 = 0; }

struct Seen { on: boolean; done: boolean; delta: int32; }

function fresh(): Locked<Seen> { return new Locked({ on: false, done: false, delta: 0 }); }

function reads(st: Readonly<State>, sent: int32, ms: int32, s: Locked<Seen>): int32 {
	lockedUpdate(s, (f: Seen): Seen => { return { on: true, done: false, delta: 0 }; });
	await sleepAsync(ms);
	const d = st.count - sent;
	lockedUpdate(s, (f: Seen): Seen => { return { on: true, done: true, delta: d }; });
	return d;
}

function isOn(s: Locked<Seen>): boolean { return lockedRead(s, (f: Seen): boolean => { return f.on; }); }
function isDone(s: Locked<Seen>): boolean { return lockedRead(s, (f: Seen): boolean => { return f.done; }); }
function delta(s: Locked<Seen>): int32 { return lockedRead(s, (f: Seen): int32 => { return f.delta; }); }

async function started(s: Locked<Seen>): Promise<void> {
	while (!isOn(s)) await sleepAsync(1);
}

function check(st: State): void { if (st.count >= 0) throw new Error("not ready"); }

async function leavesByBreak(st: State, s: Locked<Seen>): Promise<void> {
	for (let i = 0; i < 2; i += 1) {
		const sent = st.count;
		const h = spawn(() => reads(st, sent, 20, s));
		await started(s);
		if (i == 0) break;
		console.log(`${await h}`);
	}
	st.count = st.count + 5;
}

async function leavesByContinue(st: State, s: Locked<Seen>): Promise<void> {
	for (let i = 0; i < 1; i += 1) {
		const sent = st.count;
		const h = spawn(() => reads(st, sent, 20, s));
		await started(s);
		if (i == 0) continue;
		console.log(`${await h}`);
	}
	st.count = st.count + 5;
}

async function throwsBetween(st: State, s: Locked<Seen>): Promise<void> {
	try {
		const sent = st.count;
		const h = spawn(() => reads(st, sent, 20, s));
		await started(s);
		check(st);
		console.log(`${await h}`);
	} catch (e) {}
	st.count = st.count + 5;
}

async function groupLeftByBreak(st: State, s: Locked<Seen>, t: Locked<Seen>): Promise<void> {
	for (let i = 0; i < 2; i += 1) {
		const sent = st.count;
		const a = spawn(() => reads(st, sent, 20, s));
		const b = spawn(() => reads(st, sent, 1, t));
		await started(s);
		if (i == 0) break;
		const rs = await Promise.all([a, b]);
		console.log(`${rs[0]}`);
	}
	st.count = st.count + 5;
}

function syncGroupLeftByBreak(st: State, s: Locked<Seen>, t: Locked<Seen>): void {
	for (let i = 0; i < 2; i += 1) {
		const sent = st.count;
		const a = spawn(() => reads(st, sent, 20, s));
		const b = spawn(() => reads(st, sent, 1, t));
		while (!isOn(s)) {}
		if (i == 0) break;
		const rs = await Promise.all([a, b]);
		console.log(`${rs[0]}`);
	}
	st.count = st.count + 5;
}

async function heldOutside(st: State): Promise<int32> {
	const hs: Promise<int32>[] = [];
	for (let i = 0; i < 3; i += 1) {
		const k = i;
		const h = spawn((): int32 => { await sleepAsync(10); return st.count + k; });
		hs.push(h);
	}
	const rs = await Promise.all(hs);
	return rs[0] + rs[1] + rs[2];
}

async function lends(st: State, s: Locked<Seen>): Promise<int32> {
	const h = spawn(() => reads(st, 0, 200, s));
	return await h;
}

async function callsKeptOutside(st: State): Promise<boolean> {
	const ps: Promise<int32>[] = [];
	const first = fresh();
	const second = fresh();
	let overlap = false;
	for (let i = 0; i < 2; i += 1) {
		if (i == 1) overlap = !isDone(first);
		const p = lends(st, i == 0 ? first : second);
		ps.push(p);
	}
	await Promise.all(ps);
	return overlap;
}

async function main(): Promise<void> {
	const a = new State();
	const sa = fresh();
	await leavesByBreak(a, sa);
	console.log(`break ${delta(sa)}`);
	const b = new State();
	const sb = fresh();
	await leavesByContinue(b, sb);
	console.log(`continue ${delta(sb)}`);
	const c = new State();
	const sc = fresh();
	await throwsBetween(c, sc);
	console.log(`throw between ${delta(sc)}`);
	const d = new State();
	const sd = fresh();
	await groupLeftByBreak(d, sd, fresh());
	console.log(`group break ${delta(sd)}`);
	const e = new State();
	const se = fresh();
	syncGroupLeftByBreak(e, se, fresh());
	console.log(`sync group break ${delta(se)}`);
	const f = new State();
	console.log(`held outside its block ${await heldOutside(f)}`);
	const g = new State();
	console.log(`calls kept outside their block overlap ${await callsKeptOutside(g)}`);
}

await main();

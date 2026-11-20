// @stdout: early return 0
// @stdout: throw between 0
// @stdout: returned 0
// @stdout: break 0
// @stdout: continue 0
// @stdout: failing input 0
// @exit: 0
// @xfail(raiser): the Raiser VM has no actors: stdout empty, exit 1
// @xfail(js): JS joins nothing at a scope exit, so the caller's write lands while the actor still holds the object (inbox 2026-11-20-js-a-scope-that-binds-a-lending-actor-call-leaves-before-its-reply)
// @xfail(esm): the same JS gap as @xfail(js)
// note: a scope that binds the promise of a lending actor CALL leaves only after the reply, by a return, a throw from a callee, a break, a continue, or a throw of another input of the same `Promise.all`. Each row is how much the actor saw its lent object change against the count the caller passed with the call; the caller adds 5 right after the scope has left (ULTRALOCK V6, T2; old compiler: 5 at every row)
import { stop, ExitReason } from "std/actor";

class State { count: int32 = 0; }

actor Tally {
	seen: int32 = -1;
	slow(s: State, sent: int32): int32 { await sleepAsync(5); this.seen = s.count - sent; return this.seen; }
	last(): int32 { return this.seen; }
	fails(): int32 { throw new Error("no"); }
}

function check(st: State): void { if (st.count >= 0) throw new Error("not ready"); }

async function leavesEarly(w: Tally, st: State): Promise<int32> {
	const p = w.slow(st, st.count);
	if (st.count >= 0) return -1;
	return await p;
}

async function throwsBetween(w: Tally, st: State): Promise<int32> {
	const p = w.slow(st, st.count);
	check(st);
	return await p;
}

async function returnsLent(w: Tally): Promise<State> {
	const st = new State();
	const p = w.slow(st, st.count);
	if (st.count >= 0) return st;
	await p;
	return st;
}

async function breaksOut(w: Tally, st: State): Promise<void> {
	for (let i = 0; i < 2; i += 1) {
		const p = w.slow(st, st.count);
		if (i == 0) break;
		await p;
	}
	st.count = st.count + 5;
}

async function continues(w: Tally, st: State): Promise<void> {
	for (let i = 0; i < 1; i += 1) {
		const p = w.slow(st, st.count);
		if (i == 0) continue;
		await p;
	}
	st.count = st.count + 5;
}

async function failingInput(w: Tally, v: Tally, st: State): Promise<void> {
	try {
		await Promise.all([w.slow(st, st.count), v.fails()]);
	} catch (e) {}
	st.count = st.count + 5;
}

async function main(): Promise<void> {
	const w = new Tally();
	const a = new State();
	await leavesEarly(w, a);
	a.count = a.count + 5;
	console.log(`early return ${await w.last()}`);
	const b = new State();
	try { await throwsBetween(w, b); } catch (e) { b.count = b.count + 5; }
	console.log(`throw between ${await w.last()}`);
	const c = await returnsLent(w);
	c.count = c.count + 5;
	console.log(`returned ${await w.last()}`);
	const d = new State();
	await breaksOut(w, d);
	console.log(`break ${await w.last()}`);
	const e = new State();
	await continues(w, e);
	console.log(`continue ${await w.last()}`);
	const v = new Tally();
	const f = new State();
	await failingInput(w, v, f);
	console.log(`failing input ${await w.last()}`);
	stop(v.pid, ExitReason.Normal);
	stop(w.pid, ExitReason.Normal);
}

await main();

// An actor neither writes nor keeps, by any route, an argument an awaited CALL only lends it
//
// INVARIANT (ULTRALOCK V6, V5): a CALL carrying a BORROW lends the argument until the reply; the
//   receiving parameter is a read-only view that does not outlive the call. The caller may read
//   what it lent while the actor runs, and frees it after the reply.
//
// WHAT IT CATCHES: a receiver that writes through the lent parameter (a field, through a helper,
//   by growing a lent array, through a method of the lent object, by a Map's own `set`, in a callback it runs), keeps
//   it by a route the store does not show (a helper that stores it into the actor's own
//   container, a fresh container the actor then keeps, a value-or-fallback read, a spread of
//   its cells), or leaves code running that still reads it after the reply (a timer, a `.then`,
//   an async call it does not await, a helper that arms a timer).
//
// RED MEANS: the caller and the actor write one cell from two threads, or the actor reads a cell
//   the caller has freed.
//
// The reading neighbours are pinned by actorLentParamReadsRun.ms, which must build and run.
//
// GUARD-JS
// GUARD-CHECK-FAIL actor method 'bump' writes through its parameter 'b': it writes 'b.n'
// GUARD-CHECK-FAIL actor method 'viaHelper' writes through its parameter 'b': it passes it to 'bumpIt', which writes 'b.n'
// GUARD-CHECK-FAIL actor method 'grow' writes through its parameter 'a': it calls 'a.push'
// GUARD-CHECK-FAIL actor method 'viaMethod' writes through its parameter 'c': it passes it to 'reset', which writes 'this.n'
// GUARD-CHECK-FAIL actor method 'inCallback' writes through its parameter 'bag': it passes it to 'some' with a function that writes 'x.n'
// GUARD-CHECK-FAIL actor method 'tag' writes through its parameter 'm'
// GUARD-CHECK-FAIL actor method 'stash' keeps its parameter 'b': it passes it to 'stashInto'
// GUARD-CHECK-FAIL actor method 'put' keeps its parameter 'b': it passes it to 'this.store.put'
// GUARD-CHECK-FAIL actor method 'wrap' keeps its parameter 'b': it stores it in 'this.held'
// GUARD-CHECK-FAIL actor method 'fresh' keeps its parameter 'b': it passes it to 'this.rows.push'
// GUARD-CHECK-FAIL actor method 'orElse' keeps its parameter 'b': it stores it in 'this.last'
// GUARD-CHECK-FAIL actor method 'cells' keeps its parameter 'bag': it stores it in 'this.all'
// GUARD-CHECK-FAIL actor method 'timer' keeps its parameter 'b': it hands a function that reads it to 'setTimeout'
// GUARD-CHECK-FAIL actor method 'afterSleep' keeps its parameter 'b': it hands a function that reads it to 'then'
// GUARD-CHECK-FAIL actor method 'unawaited' keeps its parameter 'b': it starts 'later' with it and does not await it
// GUARD-CHECK-FAIL actor method 'armed' keeps its parameter 'b': it passes it to 'arm', which hands a function that reads it to 'setTimeout'
// GUARD-CHECK-FAIL is only lent for the awaited call

import { stop, ExitReason } from "std/actor";

class Box { n: int32 = 0; }
class Counter { n: int32 = 0; reset(): void { this.n = 0; } }
class Bag { items: Box[] = []; }
class Holder { inner: Box | null = null; }
class Store { items: Box[] = []; put(b: Box): void { this.items.push(b); } }

function bumpIt(b: Box): void { b.n = b.n + 1; }
function stashInto(bag: Bag, b: Box): void { bag.items.push(b); }
async function later(b: Box): Promise<int32> { await sleepAsync(1); return b.n; }
function arm(b: Box): void { setTimeout(() => { console.log(`${b.n}`); }, 1); }

actor Receiver {
	bag: Bag = new Bag();
	store: Store = new Store();
	held: Holder | null = null;
	rows: Box[][] = [];
	last: Box | null = null;
	all: Box[] = [];
	seen: int32 = 0;
	bump(b: Box): int32 { b.n = b.n + 1; return b.n; }
	viaHelper(b: Box): int32 { bumpIt(b); return b.n; }
	grow(a: int32[]): int32 { a.push(5); return a.length; }
	viaMethod(c: Counter): int32 { c.reset(); return c.n; }
	inCallback(bag: Bag): int32 { bag.items.some((x: Box): boolean => { x.n = 0; return false; }); return 1; }
	tag(m: Map<string, int32>): int32 { m.set("k", 1); return 1; }
	stash(b: Box): int32 { stashInto(this.bag, b); return 1; }
	put(b: Box): int32 { this.store.put(b); return 1; }
	wrap(b: Box): int32 { const h = new Holder(); h.inner = b; this.held = h; return b.n; }
	fresh(b: Box): int32 { const xs: Box[] = []; xs.push(b); this.rows.push(xs); return b.n; }
	orElse(b: Box | null): int32 { this.last = b ?? new Box(); return 1; }
	cells(bag: Bag): int32 { this.all = [...bag.items]; return 1; }
	timer(b: Box): int32 { setTimeout(() => { this.seen = b.n; }, 1); return 1; }
	afterSleep(b: Box): int32 { sleepAsync(1).then(() => { this.seen = b.n; }); return 1; }
	unawaited(b: Box): int32 { later(b).then((v: int32) => { this.seen = v; }); return 1; }
	armed(b: Box): int32 { arm(b); return 1; }
}

async function main(): Promise<void> {
	const r = new Receiver();
	const b = new Box();
	const a: int32[] = [1, 2];
	const c = new Counter();
	const bag = new Bag();
	const tags = new Map<string, int32>();
	let t = 0;
	t += await r.bump(b); // GUARD-REFUSED
	t += await r.viaHelper(b); // GUARD-REFUSED
	t += await r.grow(a); // GUARD-REFUSED
	t += await r.viaMethod(c); // GUARD-REFUSED
	t += await r.inCallback(bag); // GUARD-REFUSED
	t += await r.tag(tags); // GUARD-REFUSED
	t += await r.stash(b); // GUARD-REFUSED
	t += await r.put(b); // GUARD-REFUSED
	t += await r.wrap(b); // GUARD-REFUSED
	t += await r.fresh(b); // GUARD-REFUSED
	t += await r.orElse(b); // GUARD-REFUSED
	t += await r.cells(bag); // GUARD-REFUSED
	t += await r.timer(new Box()); // GUARD-REFUSED
	t += await r.afterSleep(new Box()); // GUARD-REFUSED
	t += await r.unawaited(new Box()); // GUARD-REFUSED
	t += await r.armed(new Box()); // GUARD-REFUSED
	stop(r.pid, ExitReason.Normal);
	console.log(`t=${t}`);
}

await main();

// @skip-js: the program awaits spawns in a sync function, and JS has no blocking wait
// note: an owned tree is built in a spawned worker and awaited, moved into a worker with { move: [t] } and returned, lent readonly to two workers while the spawner reads it, and pushed into an actor's Owned<T>[] field by move; each tree is destroyed once and the threads do not race.
// @stdout: 188947 41844 6170
// @stdout: 36674 2
// @stdout: same alive
// @stdout: adds up felled
class T {
	id: int32;
	kids: Owned<T>[] = [];
	next: Owned<T> | null = null;
	constructor(id: int32) { this.id = id; }
}
function build(depth: int32, from: int32): T {
	const t = new T(from);
	if (depth > 0) {
		t.kids.push(build(depth - 1, from * 2));
		t.kids.push(build(depth - 1, from * 2 + 1));
		t.next = build(depth - 1, from + 100);
	}
	return t;
}
function sum(t: Readonly<T>): int32 {
	let s = t.id;
	for (const k of t.kids) s += sum(k);
	if (t.next != null) s += sum(t.next);
	return s;
}

function ownedBuiltInAWorker(): void {
	const made = spawn((): T => build(5, 1));
	const other = spawn((): T => build(3, 2));
	const t = await made;
	const u = await other;
	t.kids.push(u);
	const first = sum(t);
	t.kids.shift();
	t.next = null;
	console.log(first.toString() + " " + sum(t).toString() + " " + sum(u).toString());
}
ownedBuiltInAWorker();
function ownedMovedIntoAWorker(): void {
	const t = build(5, 1);
	const grown = spawn((): T => {
		t.kids.push(new T(1000));
		t.kids.shift();
		t.next = null;
		return t;
	}, { move: [t] });
	const back = await grown;
	console.log(sum(back).toString() + " " + back.kids.length.toString());
}
ownedMovedIntoAWorker();
function many(t: Readonly<T>, rounds: int32): int32 {
	let n = 0;
	for (let i = 0; i < rounds; i += 1) n += sum(t) % 7;
	return n;
}
function ownedLentToWorkers(): void {
	const t = build(6, 1);
	const a = spawn((): int32 => many(t, 300));
	const b = spawn((): int32 => many(t, 300));
	const mine = many(t, 300);
	const total = await a + await b;
	console.log((total == mine * 2 ? "same" : "differ") + " " + (sum(t) > 0 ? "alive" : "gone"));
}
ownedLentToWorkers();
actor Forest {
	trees: Owned<T>[] = [];
	plant(t: T): void { this.trees.push(t); }
	fell(): int32 {
		const t = this.trees.pop();
		return t != null ? sum(t) : -1;
	}
	total(): int32 {
		let s = 0;
		for (const t of this.trees) s += sum(t);
		return s;
	}
}
function ownedHeldByAnActor(): void {
	const f = new Forest();
	for (let i = 1; i <= 20; i += 1) {
		const t = build(3, i);
		f.plant(move t);
	}
	const all = await f.total();
	const last = await f.fell();
	const rest = await f.total();
	console.log((all == last + rest ? "adds up" : "differs") + " " + (last > 0 ? "felled" : "none"));
}
ownedHeldByAnActor();

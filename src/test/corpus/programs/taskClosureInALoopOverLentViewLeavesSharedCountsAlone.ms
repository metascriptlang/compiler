// @serial
// @maxrcops: 60000
// @stdout: total=128000
// note: four tasks share one lent cyclic graph and one lent acyclic array; each task builds closures over views of them inside loops (for, while, for-of, an inner loop whose closure also reads a view of the outer iteration). The per-iteration env holds each view uncounted, as the frame env does, so no task touches a count of the shared cells. The rc budget is the per-iteration env traffic (57093 measured on d87, 2026-11-21); a counted view adds an inc and a dec on each of the 40000 iterations.
class Item { v: int32 = 0; next: Item | null = null; }
class Leaf { v: int32 = 0; }

function makeItems(): Item[] {
	const items: Item[] = [];
	for (let i = 0; i < 8; i++) { const it = new Item(); it.v = i as int32; items.push(it); }
	items[0].next = items[1];
	items[1].next = items[0];
	return items;
}

function makeLeaves(): Leaf[] {
	const leaves: Leaf[] = [];
	for (let i = 0; i < 8; i++) { const l = new Leaf(); l.v = i as int32; leaves.push(l); }
	return leaves;
}

const ROUNDS: int32 = 2000;

function forLoop(items: Readonly<Item[]>): int32 {
	let s: int32 = 0;
	for (let r: int32 = 0; r < ROUNDS; r++) {
		const pick = items[2];
		const f = (): int32 => pick.v;
		s += f();
	}
	return s;
}

function whileLoop(items: Readonly<Item[]>): int32 {
	let s: int32 = 0;
	let r: int32 = 0;
	while (r < ROUNDS) {
		const pick = items[3];
		const f = (): int32 => pick.v;
		s += f();
		r++;
	}
	return s;
}

function forOf(items: Readonly<Item[]>): int32 {
	let s: int32 = 0;
	for (let r: int32 = 0; r < 250; r++) {
		for (const it of items) {
			const f = (): int32 => it.v;
			s += f();
		}
	}
	return s;
}

function nestedLoops(items: Readonly<Item[]>): int32 {
	let s: int32 = 0;
	for (let r: int32 = 0; r < 250; r++) {
		const outer = items[2];
		for (let k: int32 = 0; k < 8; k++) {
			const inner = items[k];
			const f = (): int32 => outer.v + inner.v;
			s += f();
		}
	}
	return s;
}

function acyclic(leaves: Readonly<Leaf[]>): int32 {
	let s: int32 = 0;
	for (let r: int32 = 0; r < ROUNDS; r++) {
		const pick = leaves[2];
		const f = (): int32 => pick.v;
		s += f();
	}
	return s;
}

function work(items: Readonly<Item[]>, leaves: Readonly<Leaf[]>): int32 {
	return forLoop(items) + whileLoop(items) + forOf(items) + nestedLoops(items) + acyclic(leaves);
}

async function round(): Promise<int32> {
	const items = makeItems();
	const leaves = makeLeaves();
	const a = spawn((): int32 => work(items, leaves));
	const b = spawn((): int32 => work(items, leaves));
	const c = spawn((): int32 => work(items, leaves));
	const d = spawn((): int32 => work(items, leaves));
	return await a + await b + await c + await d;
}

console.log(`total=${await round()}`);

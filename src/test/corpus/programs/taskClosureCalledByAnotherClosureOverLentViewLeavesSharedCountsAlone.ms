// @serial
// @maxrcops: 45000
// @stdout: total=168000
// note: four tasks share one lent cyclic graph and one lent acyclic array; in each call a closure over a view of a shared cell is called by a second closure, by a third through the second, by a callee it is handed to, and by a callback literal handed to that callee. The closures are only called, never kept, so the env holds each view uncounted and no task touches a count of the shared cells. The rc budget is the release of each call's env (40073 measured on rtx, 2026-11-21); a counted view adds an inc and a dec on each of the 40000 calls.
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

function apply(f: () => int32): int32 {
	return f();
}

function calledByClosure(items: Readonly<Item[]>): int32 {
	const pick = items[2];
	const read = (): int32 => pick.v;
	const plusOne = (): int32 => read() + 1;
	return plusOne();
}

function calledThroughTwo(items: Readonly<Item[]>): int32 {
	const pick = items[1];
	const read = (): int32 => pick.v;
	const plusOne = (): int32 => read() + 1;
	const twice = (): int32 => plusOne() * 2;
	return twice();
}

function handedToCallee(items: Readonly<Item[]>): int32 {
	const pick = items[3];
	const read = (): int32 => pick.v;
	return apply(read);
}

function calledByCallback(items: Readonly<Item[]>): int32 {
	const pick = items[4];
	const read = (): int32 => pick.v;
	return apply((): int32 => read() + 1);
}

function leafCalledByClosure(leaves: Readonly<Leaf[]>): int32 {
	const pick = leaves[5];
	const read = (): int32 => pick.v;
	const plusOne = (): int32 => read() + 1;
	return plusOne();
}

function work(items: Readonly<Item[]>, leaves: Readonly<Leaf[]>): int32 {
	let s: int32 = 0;
	for (let r = 0; r < 2000; r++) {
		s += calledByClosure(items) + calledThroughTwo(items) + handedToCallee(items) + calledByCallback(items) + leafCalledByClosure(leaves);
	}
	return s;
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

import { compileToCWithStd } from "../helpers";

const PRELUDE = `
class Node { v: int32 = 0; }
class Box { items: Node[] = []; }
function mk(v: int32): Node { const n = new Node(); n.v = v; return n; }
function spin(g: Readonly<Node>): int32 { let i = 0; while (g.v < 100 && i < 300000000) { i += 1; } return g.v; }
function fill(b: Box, n: Node): void { b.items.push(n); }
function* walk(a: Node[]): Iterator<Node> { for (const x of a) yield x; }
function* counts(a: Node[]): Iterator<int32> { for (const x of a) yield x.v; }
`;
const LENT = "is lent to the spawn";

function outcome(body: string): string {
	const result = compileToCWithStd(PRELUDE + "function f(): int32 {\n" + body + "\n}\n");
	return result.ok ? "compiled" : result.error;
}

const SPAWN = " const t = spawn(() => spin(g));";
const MAP = "const g = mk(1); const m = new Map<string, Node>(); m.set('k', g);" + SPAWN;
const ARR = "const g = mk(1); const xs: Node[] = []; xs.push(g);" + SPAWN;
const SET = "const g = mk(1); const s = new Set<Node>(); s.add(g);" + SPAWN;
const HSET = "const g = mk(1); const s = new HashSet<Node>(); s.add(g);" + SPAWN;
const FIELD = "const g = mk(1); const b = new Box(); fill(b, g);" + SPAWN;

test "spawnContainerLend: a value stored into a container by a call is lent with the container's other readers" {
	const cases = [
		{ name: "Map.set", body: MAP + " m.get('k')!.v = 100; return await t;" },
		{ name: "push", body: ARR + " xs[0].v = 100; return await t;" },
		{ name: "Set.add, for of", body: SET + " for (const x of s) x.v = 100; return await t;" },
		{ name: "HashSet.add, for of", body: HSET + " for (const x of s) x.v = 100; return await t;" },
		{ name: "Set.add, spread", body: SET + " const a = [...s]; a[0].v = 100; return await t;" },
		{ name: "push, spread", body: ARR + " const a = [...xs]; a[0].v = 100; return await t;" },
		{ name: "Map.set, for of", body: MAP + " for (const [k, x] of m) x.v = 100; return await t;" },
		{ name: "class field filled by a helper", body: FIELD + " b.items[0].v = 100; return await t;" },
		{ name: "class field filled by a helper, for of", body: FIELD + " for (const x of b.items) x.v = 100; return await t;" },
		{ name: "generator over an array", body: ARR + " for (const x of walk(xs)) x.v = 100; return await t;" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got.contains(LENT), c.name + ": " + got;
	}
}

test "spawnContainerLend: the same write after the await, and a copy yielded by a generator, compile" {
	const cases = [
		{ name: "Map.set", body: MAP + " const r = await t; m.get('k')!.v = 100; return r;" },
		{ name: "push", body: ARR + " const r = await t; xs[0].v = 100; return r;" },
		{ name: "Set.add, for of", body: SET + " const r = await t; for (const x of s) x.v = 100; return r;" },
		{ name: "HashSet.add, for of", body: HSET + " const r = await t; for (const x of s) x.v = 100; return r;" },
		{ name: "Set.add, spread", body: SET + " const r = await t; const a = [...s]; a[0].v = 100; return r;" },
		{ name: "push, spread", body: ARR + " const r = await t; const a = [...xs]; a[0].v = 100; return r;" },
		{ name: "class field filled by a helper", body: FIELD + " const r = await t; b.items[0].v = 100; return r;" },
		{ name: "generator over an array", body: ARR + " const r = await t; for (const x of walk(xs)) x.v = 100; return r;" },
		{ name: "generator yielding copies", body: ARR + " let sum: int32 = 0; for (const n of counts(xs)) sum += n; sum += await t; return sum;" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got == "compiled", c.name + ": " + got;
	}
}

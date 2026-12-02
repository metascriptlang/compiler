import { compileToCWithStd } from "../helpers";

const PRELUDE = `
class P { name: string; constructor(name: string) { this.name = name; } }
class H { at: Unowned<P> | null = null; n: int32 = 1; }
class O { at: Owned<P> | null = null; n: int32 = 1; }
function readH(h: Readonly<H>): int32 { return h.n; }
function readO(o: Readonly<O>): int32 { return o.n; }
`;
const LENT = "is lent to the spawn";
const WRITE = "cannot write through Readonly";

function outcome(body: string): string {
	const result = compileToCWithStd(PRELUDE + "function f(): void {\n" + body + "\n}\n");
	return result.ok ? "compiled" : result.error;
}

const UNOWNED = "const p = new P('a'); const h = new H(); h.at = p;";
const OWNED = "const o = new O(); o.at = new P('a');";

test "spawnPairLend: a read-only pair in one Promise.all over a holder with an edge to a local compiles" {
	const cases = [
		{ name: "unowned edge", body: UNOWNED + " const r = await Promise.all([spawn((): int32 => readH(h)), spawn((): int32 => readH(h))]);" },
		{ name: "owned edge", body: OWNED + " const r = await Promise.all([spawn((): int32 => readO(o)), spawn((): int32 => readO(o))]);" },
		{ name: "race", body: UNOWNED + " const r = await Promise.race([spawn((): int32 => readH(h)), spawn((): int32 => readH(h))]);" },
		{ name: "allSettled", body: UNOWNED + " const r = await Promise.allSettled([spawn((): int32 => readH(h)), spawn((): int32 => readH(h))]);" },
		{ name: "write after the join", body: UNOWNED + " const r = await Promise.all([spawn((): int32 => readH(h)), spawn((): int32 => readH(h))]); h.n = 3; p.name = 'b';" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got == "compiled", c.name + ": " + got;
	}
}

test "spawnPairLend: a parent write to the holder or its target while the lend is open stays refused" {
	const cases = [
		{ name: "holder written, unowned", body: UNOWNED + " const a = spawn((): int32 => readH(h)); h.n = 2; await a;" },
		{ name: "target written, unowned", body: UNOWNED + " const a = spawn((): int32 => readH(h)); p.name = 'z'; await a;" },
		{ name: "holder written, owned", body: OWNED + " const a = spawn((): int32 => readO(o)); o.n = 2; await a;" },
		{ name: "holder written between two spawns", body: UNOWNED + " const a = spawn((): int32 => readH(h)); h.n = 2; const r = await Promise.all([a, spawn((): int32 => readH(h))]);" },
		{ name: "target written between two spawns", body: UNOWNED + " const a = spawn((): int32 => readH(h)); p.name = 'z'; const r = await Promise.all([a, spawn((): int32 => readH(h))]);" },
		{ name: "two bound spawns, holder written", body: UNOWNED + " const a = spawn((): int32 => readH(h)); const b = spawn((): int32 => readH(h)); h.n = 2; await a; await b;" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got.contains(LENT), c.name + ": " + got;
	}
}

test "spawnPairLend: a task that writes the holder or its target is refused beside a reading task" {
	const cases = [
		{ name: "holder written by a task", body: UNOWNED + " const r = await Promise.all([spawn((): int32 => readH(h)), spawn((): int32 => { h.n = 5; return 1; })]);" },
		{ name: "target written by a task", body: UNOWNED + " const r = await Promise.all([spawn((): int32 => readH(h)), spawn((): int32 => { p.name = 'q'; return 1; })]);" },
		{ name: "holder written by a task, owned", body: OWNED + " const r = await Promise.all([spawn((): int32 => readO(o)), spawn((): int32 => { o.n = 5; return 1; })]);" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got.contains(WRITE), c.name + ": " + got;
	}
}

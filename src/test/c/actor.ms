// E2E: actor model → C output
// Migrated/scaled-down from examples/benchActor* — actor runtime requires
// the C event loop + scheduler, which lang tests can't exercise
// it. Runtime correctness is covered by examples/benchActor1M.ms and
// examples/benchActorScale.ms (manual benchmarks). Here we only verify the
// pipeline compiles for the canonical actor patterns at small scale (100
// actors).

import { compileToC } from "../helpers";

test "E2E C: single actor SEND + CALL compiles" {
	const src = `
actor Counter {
	private n: number = 0;
	bump(): void { this.n = this.n + 1; }
	get(): number { return this.n; }
}

async function main(): Promise<void> {
	const c = new Counter();
	let i = 0;
	while (i < 100) { c.bump(); i = i + 1; }
	const n = await c.get();
}
`;
	const c = compileToC(src);
	assert c.ok;
}

test "E2E C: 100 actors fan-out compiles" {
	const src = `
actor Worker {
	private n: number = 0;
	bump(): void { this.n = this.n + 1; }
	get(): number { return this.n; }
}

async function main(): Promise<void> {
	const COUNT = 100;
	const actors: Worker[] = [];
	let i = 0;
	while (i < COUNT) { actors.push(new Worker()); i = i + 1; }

	for (const a of actors) { a.bump(); }

	let sum: number = 0;
	let j = 0;
	while (j < COUNT) {
		sum = sum + (await actors[j].get());
		j = j + 1;
	}
}
`;
	const c = compileToC(src);
	assert c.ok;
}

test "E2E C: actor with parameterized message compiles" {
	const src = `
actor Adder {
	private sum: number = 0;
	add(x: number): void { this.sum = this.sum + x; }
	total(): number { return this.sum; }
}

async function main(): Promise<void> {
	const a = new Adder();
	let i = 1;
	while (i <= 10) { a.add(i); i = i + 1; }
	const t = await a.total();
}
`;
	const c = compileToC(src);
	assert c.ok;
}

// ===== PARALOCK Phase 6 S1/S3 + Phase 9 E40: actor spawn thunk rules =====

test "E2E C: S1/E61 — bare 'this' capture in spawn thunk fails" {
	const src = `
actor W {
	data: number = 0;
	run(): number {
		const r = await spawn(() => { console.log(this); return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK S1/E61"); }
}

test "E2E C: S1/E61 — method call on 'this' in spawn thunk fails" {
	const src = `
actor W {
	rebuild(): void {}
	run(): number {
		const r = await spawn(() => { this.rebuild(); return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) {
		assert c.error.contains("PARALOCK S1/E61");
		assert c.error.contains("rebuild");
	}
}

test "E2E C: E24 — field assignment in spawn thunk fails" {
	const src = `
actor W {
	n: number = 0;
	run(): number {
		const r = await spawn(() => { this.n = 5; return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) {
		assert c.error.contains("PARALOCK E24");
		assert c.error.contains("Readonly<");
	}
}

test "E2E C: a spawn thunk inside an actor cannot call the actor's own method" {
	const src = `
actor W {
	n: number = 0;
	add(x: number): void { this.n = this.n + x; }
	run(): number {
		const r = await spawn(() => { this.add(1); return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) {
		assert c.error.contains("PARALOCK S1/E61");
	}
}

test "E2E C: a foreign actor captured by a spawn thunk can be sent to" {
	const src = `
actor Counter {
	n: number = 0;
	add(x: number): void { this.n = this.n + x; }
}
function main(): void {
	const c = new Counter();
	const h = spawn(() => { c.add(1); return 1; });
	console.log(await h);
}
main();
`;
	const c = compileToC(src);
	assert c.ok;
}

const STORE = `
class Item { n: int32 = 0; }
class Conn { n: int32 = 1; }
class Stmt {
	conn: Conn;
	constructor(c: Conn) { this.conn = c; }
}
class Db {
	conn: Conn = new Conn();
	prepare(): Stmt { return new Stmt(this.conn); }
}
actor Store {
	private db: Db = new Db();
	private kept: Readonly<Item>[] = [];
	record(key: string): int32 { return this.db.prepare().conn.n; }
	keep(it: Readonly<Item>): int32 { this.kept.push(it); return 1; }
	look(it: Readonly<Item>): int32 { return it.n; }
	see(it: Readonly<Item>): void { }
}
async function main(): Promise<void> {
	const store = new Store();
	const item = new Item();
`;

test "E2E C: a message to an actor crosses with its operands, so the actor's own state stays off the thread-crossing walk" {
	const rows = [
		{ name: "a SEND from a spawn thunk", body: "const a = spawn(() => { store.record(\"x\"); return 0; }); await a;" },
		{ name: "a CALL from a Sendable function", body: "const job: Sendable<() => Promise<int32>> = async (): Promise<int32> => await store.record(\"x\"); await job();" },
		{ name: "a view lent to a CALL the actor only reads", body: "const job: Sendable<() => Promise<int32>> = async (): Promise<int32> => await store.look(item); await job();" },
	];
	for (const row of rows) {
		const c = compileToC(STORE + row.body + "\n}\nawait main();\n");
		assert c.ok, row.name;
	}
}

test "E2E C: a view operand of an actor message from a task is still refused" {
	const kept = compileToC(STORE + "const job: Sendable<() => Promise<int32>> = async (): Promise<int32> => await store.keep(item); await job();\n}\nawait main();\n");
	assert !kept.ok && kept.error.contains("actor method 'keep' keeps its parameter 'it'"), "a CALL whose actor keeps the lent view";
	const sent = compileToC(STORE + "const a = spawn(() => { store.see(item); return 0; }); await a;\n}\nawait main();\n");
	assert !sent.ok && sent.error.contains("fire-and-forget actor call would share a plain reference"), "a SEND of a view";
}

test "E2E C: a view an actor lends to an async function that holds it across its await is refused at the lending call" {
	const src = `
import { sleepAsync } from "std/core/promise";
interface Route { name: string; handler: Sendable<(r: Route) => int32>; }
interface Table { routes: Route[]; }
async function pick(table: Readonly<Table>, i: int32): Promise<int32> {
	const route = table.routes[i];
	await sleepAsync(1);
	return route.name.length;
}
actor Worker {
	run(table: Readonly<Table>): int32 { return await pick(table, 0); }
	count(table: Readonly<Table>): int32 { return table.routes.length; }
}
async function main(): Promise<void> {
	const table: Table = { routes: [] };
	table.routes.push({ name: "socket", handler: (r: Route): int32 => 1 });
	console.log(await new Worker().METHOD_NAME(table));
}
await main();
`;
	const held = compileToC(src.replace("METHOD_NAME", "run"));
	assert !held.ok && held.error.contains("actor method 'run' keeps its parameter 'table': it passes it to 'pick', whose parameter 'table' is held in the frame it suspends in"), "the lent table reaches pick's frame";
	const read = compileToC(src.replace("METHOD_NAME", "count"));
	assert read.ok, "a method that only reads the lent table still builds";
}

test "E2E C: E24 — compound assignment in spawn thunk fails" {
	const src = `
actor W {
	n: number = 0;
	run(): number {
		const r = await spawn(() => { this.n += 1; return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK E24"); }
}

test "E2E C: E24 — increment of captured field fails" {
	const src = `
actor W {
	n: number = 0;
	run(): number {
		const r = await spawn(() => { this.n++; return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK E24"); }
}

test "E2E C: E24 — narrowing a union field with as keeps the view" {
	const src = `
class Leaf { v: int32 = 7; }
type PairData = { leaf: Leaf, other: Leaf };
type NameData = { label: string };
type Data = PairData | NameData;
interface Holder { data: Data; }
function mutate(h: Readonly<Holder>): void {
	const d = h.data as PairData;
	d.leaf.v = 999;
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK E24"); }
}

test "E2E C: E24 — a non-null assertion keeps the view" {
	const src = `
class Leaf { v: int32 = 7; }
interface Holder { leaf: Leaf | null; }
function mutate(h: Readonly<Holder>): void {
	const l = h.leaf!;
	l.v = 999;
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK E24"); }
}

test "E2E C: E24 — deep write through captured field fails" {
	const src = `
actor W {
	xs: number[] = [1, 2];
	run(): number {
		const r = await spawn(() => { this.xs[0] = 9; return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) {
		assert c.error.contains("PARALOCK E24");
		assert c.error.contains("Readonly<");
	}
}

test "E2E C: S1/S3 — read-only field borrow in spawn thunk compiles" {
	const src = `
actor R {
	items: number[] = [10, 20, 30];
	sum(): number {
		const r = await spawn(() => {
			let t: number = 0;
			for (const v of this.items) { t = t + v; }
			return t;
		});
		return r;
	}
}
`;
	const c = compileToC(src);
	assert c.ok;
}

test "E2E C: S1 scope — 'this' capture in a CLASS method spawn is allowed" {
	const src = `
class K {
	x: number = 1;
	async m(): Promise<number> {
		const r = await spawn(() => this.x + 1);
		return r;
	}
}
`;
	const c = compileToC(src);
	assert c.ok;
}

test "E2E C: E40 — sequential await spawn in loop stays a warning" {
	const src = `
async function main(): Promise<void> {
	const xs: number[] = [1, 2, 3];
	for (const x of xs) {
		const r = await spawn(() => x * 2);
	}
}
`;
	const c = compileToC(src);
	assert c.ok;
}

test "E2E C: E40 — warning text emitted (visible alongside an error)" {
	const src = `
actor B {
	run(): number {
		const r = await spawn(() => { console.log(this); return 0; });
		return r;
	}
}
async function main(): Promise<void> {
	const xs: number[] = [1, 2];
	for (const x of xs) {
		const r = await spawn(() => x);
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) {
		assert c.error.contains("PARALOCK E40/E41");
		assert c.error.contains("PARALOCK S1/E61");
	}
}

test "E2E C: E24 — move out of captured field fails" {
	const src = `
actor W {
	entries: string[] = ["a"];
	run(): number {
		const r = await spawn(() => { const t = move this.entries; return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK E24"); }
}

test "E2E C: S3 — captured field as out argument is rejected (parser today; S3 walker if out-member ever parses)" {
	const src = `
extern function takeOut(out x: number): void;
actor W {
	n: number = 0;
	run(): number {
		const r = await spawn(() => { takeOut(out this.n); return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
}

test "E2E C: E24 — write through a nested closure inside the thunk fails" {
	const src = `
actor W {
	n: number = 0;
	run(): number {
		const r = await spawn(() => {
			const g = () => { this.n = 7; };
			g();
			return 0;
		});
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK E24"); }
}

test "E2E C: S1/S3 — read through a nested closure inside the thunk compiles" {
	const src = `
actor W {
	n: number = 5;
	run(): number {
		const r = await spawn(() => {
			const g = () => this.n + 1;
			return g();
		});
		return r;
	}
}
`;
	const c = compileToC(src);
	assert c.ok;
}

test "E2E C: E24 — chained deep member write fails, names the root field" {
	const src = `
interface Cfg { depth: number; }
actor W {
	cfg: Cfg = { depth: 1 };
	run(): number {
		const r = await spawn(() => { this.cfg.depth = 3; return 0; });
		return r;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) {
		assert c.error.contains("PARALOCK E24");
		assert c.error.contains("Readonly<");
	}
}

test "E2E C: E40 — fires in while loops too" {
	const src = `
actor B {
	run(): number {
		const r = await spawn(() => { console.log(this); return 0; });
		return r;
	}
}
async function main(): Promise<void> {
	let i = 0;
	while (i < 3) {
		const r = await spawn(() => 1);
		i = i + 1;
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("PARALOCK E40/E41"); }
}

test "E2E C: E40 — await spawn inside a closure in a loop does NOT warn" {
	const src = `
actor B {
	run(): number {
		const r = await spawn(() => { console.log(this); return 0; });
		return r;
	}
}
async function main(): Promise<void> {
	const xs: number[] = [1, 2];
	for (const x of xs) {
		const f = async () => {
			const r = await spawn(() => x);
			return r;
		};
	}
}
`;
	const c = compileToC(src);
	assert !c.ok;
	if (!c.ok) {
		assert c.error.contains("PARALOCK S1/E61");
		assert !c.error.contains("PARALOCK E40/E41");
	}
}

import { checkProjectDiagnostics, compileToCWithStd } from "../helpers";

const TABLE = `
struct Table { name: string; keyOf: Sendable<(id: uint32) => uint32>; }
function make(base: uint32): Table {
	const salt = base * 3;
	return { name: "t" + String(base), keyOf: (id: uint32): uint32 => id + salt };
}
`;
const PLAIN = TABLE + "export const T = make(7);\n";
const READONLY = TABLE + "export const T: Readonly<Table> = make(7);\n";
const TASKS = `
const tasks: Promise<uint32>[] = [];
for (let i = 0; i < 4; i++) tasks.push(spawn(() => probe(3)));
let total: uint32 = 0;
for (const t of tasks) total = total + await t;
console.log(String(total));
`;

function routineC(c: string, name: string): string {
	let at = c.indexOf(" " + name + "__");
	while (at >= 0) {
		const eol = c.indexOf("\n", at);
		if (eol > 3 && c.substring(eol - 3, eol) == ") {") {
			const close = c.indexOf("\n}\n", eol);
			return close < 0 ? c.substring(eol) : c.substring(eol, close);
		}
		at = c.indexOf(" " + name + "__", at + 1);
	}
	return "";
}

function refuses(source: string, text: string): boolean {
	for (const m of checkProjectDiagnostics([{ entryPath: "src/main.ms", entrySource: source }], "src/main.ms")) {
		if (m.indexOf(text) >= 0) return true;
	}
	return false;
}

test "moduleConstShare: a local bound from a module const that tasks share takes no count, as the checker let it cross" {
	const shapes = [
		{ name: "a local bound to its closure field", probe: "function probe(i: uint32): uint32 { const k = T.keyOf; return k(i); }" },
		{ name: "a local copy of the const", probe: "function probe(i: uint32): uint32 { const t = T; return t.keyOf(i); }" },
		{ name: "a closure calling that local", probe: "function probe(i: uint32): uint32 { const k = T.keyOf; const g = (): uint32 => k(i); return g(); }" },
	];
	for (const arm of [{ name: "plain", decls: PLAIN }, { name: "Readonly", decls: READONLY }]) {
		for (const shape of shapes) {
			const label = arm.name + " const, " + shape.name;
			const result = compileToCWithStd(arm.decls + shape.probe + TASKS);
			assert result.ok, label + ": " + (result.ok ? "" : result.error);
			const body = routineC(result.value, "probe");
			assert body != "", label + ": probe not found in the emitted C";
			assert !body.contains("Copy(") && !body.contains("msIncref"), label + " counts the shared value:\n" + body;
		}
	}
}

const REFUSED = "uses module-level 'TA'";
const MORTAL = PLAIN + "export const TA: Readonly<Table> = T;\n";

test "moduleConstShare: an owned result returning the interior of a module const that stays mortal is refused in code a task runs" {
	const refused = [
		{ name: "an alias's closure field", source: MORTAL + "function get(): Sendable<(id: uint32) => uint32> { return TA.keyOf; }\nfunction probe(i: uint32): uint32 { return get()(i); }" + TASKS },
		{ name: "an arrow with an expression body", source: MORTAL + "const get = (): Sendable<(id: uint32) => uint32> => TA.keyOf;\nfunction probe(i: uint32): uint32 { return get()(i); }" + TASKS },
		{ name: "a return through a local", source: MORTAL + "function get(): Sendable<(id: uint32) => uint32> { const k = TA.keyOf; return k; }\nfunction probe(i: uint32): uint32 { return get()(i); }" + TASKS },
	];
	for (const item of refused) assert refuses(item.source, REFUSED), item.name;
}

test "moduleConstShare: an owned result returning the interior of an immortal module const compiles in code a task runs" {
	const shared = [
		{ name: "a plain const's closure field", source: PLAIN + "function get(): Sendable<(id: uint32) => uint32> { return T.keyOf; }\nfunction probe(i: uint32): uint32 { return get()(i); }" + TASKS },
		{ name: "a Readonly const's closure field", source: READONLY + "function get(): Sendable<(id: uint32) => uint32> { return T.keyOf; }\nfunction probe(i: uint32): uint32 { return get()(i); }" + TASKS },
		{ name: "an arrow with an expression body", source: READONLY + "const get = (): Sendable<(id: uint32) => uint32> => T.keyOf;\nfunction probe(i: uint32): uint32 { return get()(i); }" + TASKS },
		{ name: "a return through a local", source: PLAIN + "function get(): Sendable<(id: uint32) => uint32> { const k = T.keyOf; return k; }\nfunction probe(i: uint32): uint32 { return get()(i); }" + TASKS },
	];
	for (const item of shared) assert !refuses(item.source, "stores the module const"), item.name;
}

const CELLS = `
class Child { n: int32 = 1; }
class Cell { child: Child = new Child(); }
class Holder { c: Readonly<Child>; constructor(c: Readonly<Child>) { this.c = c; } }
class Builds { h: Holder; constructor(c: Readonly<Child>) { this.h = new Holder(c); } }
extern function bumpOf(c: Readonly<Child>): int32;
export const K: Readonly<Cell> = new Cell();
`;

test "moduleConstShare: a part of an immortal module const stored by a constructor a task calls compiles, and C still may not receive it" {
	const stored = [
		{ name: "an own constructor", source: CELLS + "function probe(i: uint32): uint32 { return (new Holder(K.child).c.n as uint32) + i; }" + TASKS },
		{ name: "a constructor that builds the storing object", source: CELLS + "function probe(i: uint32): uint32 { return (new Builds(K.child).h.c.n as uint32) + i; }" + TASKS },
	];
	for (const item of stored) assert !refuses(item.source, "the module const 'K'"), item.name;
	const foreign = CELLS + "function probe(i: uint32): uint32 { return (bumpOf(K.child) as uint32) + i; }" + TASKS;
	assert refuses(foreign, "C may count or write what it receives there"), "a C extern given a part of the immortal const";
}

test "moduleConstShare: only the array natives that move bytes without counting may receive a part of an immortal const in code a task runs" {
	const pushed = CELLS + "function probe(i: uint32): uint32 { const xs: Readonly<Child>[] = []; xs.push(K.child); return (xs.length as uint32) + i; }" + TASKS;
	assert !refuses(pushed, "C may count or write what it receives there"), "push";
	const lookalike = CELLS + "extern function smuggle(c: Readonly<Child>): int32 from \"msGenericArraySmuggle\";\n"
		+ "function probe(i: uint32): uint32 { return (smuggle(K.child) as uint32) + i; }" + TASKS;
	assert refuses(lookalike, "C may count or write what it receives there"), "an extern whose C name only shares the prefix";
}

test "moduleConstShare: a constructor parameter given a part of an immortal const and reassigned to a mortal view before it is stored is refused in code a task runs" {
	const reassigned = CELLS
		+ "class Swaps { c: Readonly<Child>; constructor(c: Readonly<Child>, d: Readonly<Child>) { c = d; this.c = c; } }\n"
		+ "function probe(i: uint32): uint32 { const own = new Child(); return (new Swaps(K.child, own).c.n as uint32) + i; }" + TASKS;
	const found = checkProjectDiagnostics([{ entryPath: "src/main.ms", entrySource: reassigned }], "src/main.ms");
	assert found.some((m) => m.indexOf("'c'") >= 0), found.join("\n");
}

test "moduleConstShare: a call through the field, a view result and a return outside tasks compile" {
	const legal = [
		{ name: "a call through the closure field", source: PLAIN + "function probe(i: uint32): uint32 { return T.keyOf(i); }" + TASKS },
		{ name: "a Readonly result returns the const as a borrow", source: READONLY + "function view(): Readonly<Table> { return T; }\nfunction probe(i: uint32): uint32 { return view().keyOf(i); }" + TASKS },
		{ name: "an owned return no task reaches", source: PLAIN + "function get(): Sendable<(id: uint32) => uint32> { return T.keyOf; }\nconsole.log(String(get()(1)));" },
	];
	for (const item of legal) {
		const result = compileToCWithStd(item.source);
		assert result.ok, item.name + ": " + (result.ok ? "" : result.error);
	}
}

test "moduleConstShare: a readonly array const crosses threads when its elements are values and it is built in its own initializer" {
	const probe = "function probe(i: uint32): uint32 { let n: uint32 = 0; for (const x of RO) n = n + 1; return n + i; }" + TASKS;
	const shared = [
		{ name: "numbers", decls: "export const RO: readonly uint32[] = [1, 2];\n" },
		{ name: "strings", decls: "export const RO: readonly string[] = [\"a\", \"b\"];\n" },
		{ name: "enum members", decls: "enum K { A, B }\nexport const RO: readonly K[] = [K.A, K.B];\n" },
	];
	for (const item of shared) assert !refuses(item.decls + probe, "uses module-level 'RO'"), item.name;
	const refused = [
		{ name: "class elements stay writable through it", decls: "class Cell { n: int32 = 1; }\nexport const RO: readonly Cell[] = [new Cell()];\n" },
		{ name: "an alias of a writable array", decls: "export const SRC: uint32[] = [1, 2];\nexport const RO: readonly uint32[] = SRC;\n" },
	];
	for (const item of refused) assert refuses(item.decls + probe, "uses module-level 'RO'"), item.name;
}

const INIT_ORDER_JOB = `
export class Job { run(): int32 { return 1; } }
let registered: Job | null = null;
export function register(j: Job): void { registered = j; }
export function pickJob(): Job { const r = registered; if (r != null) return r; return new Job(); }
`;

const INIT_ORDER_FAST = `
import { Job, register } from "./job";
actor Ticker { n: int32 = 0; }
export class Fast extends Job { override run(): int32 { const t = new Ticker(); return 4; } }
register(new Fast());
`;

const INIT_ORDER_CONSTS = `
import { pickJob } from "./job";
export class Node { kids: Node[] = []; }
export const started = pickJob().run();
export const ROOT: Readonly<Node> = new Node();
`;

const INIT_ORDER_TASKS = `
const r = spawn((): Readonly<Node> => ROOT);
console.log((await r) === ROOT, started, new Fast().run());
`;

function initOrderErrors(imports: string): string[] {
	return checkProjectDiagnostics([
		{ entryPath: "src/job.ms", entrySource: INIT_ORDER_JOB },
		{ entryPath: "src/fast.ms", entrySource: INIT_ORDER_FAST },
		{ entryPath: "src/a.ms", entrySource: INIT_ORDER_CONSTS },
		{ entryPath: "src/main.ms", entrySource: imports + INIT_ORDER_TASKS },
	], "src/main.ms");
}

test "moduleConstShare: a module const crosses threads when the override a call before it may reach belongs to a module that initialises after it, and is refused when that module initialises first" {
	const consts = "import { Node, ROOT, started } from \"./a\";\n";
	const fast = "import { Fast } from \"./fast\";\n";
	const later = initOrderErrors(consts + fast);
	assert later.length == 0, "the override's module initialises after the consts:\n" + later.join("\n");
	const first = initOrderErrors(fast + consts).join("\n");
	assert first.contains("module-level 'ROOT'"), "the override's module initialises first:\n" + first;
}

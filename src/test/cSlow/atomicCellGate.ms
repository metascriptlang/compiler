// An Atomic<T> module let is shared across threads only as the receiver of its operations (ULTRALOCK V7).
// Each program is built with the compiler under test ($MSC, else `./msc`) to C; the gate runs in the checker.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const RULE = "module state crosses threads only as a const value, a Locked<T> or an Arc<T>, or an Atomic<T> used through its operations";

const HEAD = `import { Atomic } from "std/atomic";
let n = Atomic.create<int32>(0);
let on = Atomic.create<boolean>(false);
let p = Atomic.create<Ptr<void> | null>(null);
`;

const ACCEPTED: [string, string][] = [
	["spawn direct", HEAD + `async function main(): Promise<void> {
	const t = spawn(() => { on.store(true); p.exchange(null); return n.fetchAdd(1 as int32); });
	await t;
}
main();
`],
	["callee of a spawn", HEAD + `function bump(): int32 { on.store(true); p.exchange(null); return n.fetchAdd(1 as int32); }
async function main(): Promise<void> {
	const t = spawn(() => bump());
	await t;
}
main();
`],
	["actor handler", HEAD + `actor Tally {
	add(): int32 { on.store(true); p.exchange(null); return n.fetchAdd(1 as int32); }
}
async function main(): Promise<void> {
	const a = new Tally();
	await a.add();
}
main();
`],
	["Sendable function", HEAD + `function run(h: Sendable<() => int32>): int32 { return h(); }
const r = run((): int32 => { on.store(true); p.exchange(null); return n.fetchAdd(1 as int32); });
`],
];

const REFUSED: [string, string, string][] = [
	["a whole-cell write", "n", "n = Atomic.create<int32>(1);"],
	["a copy", "n", "const c = n;"],
	["a field read", "n", "const v = n.value;"],
	["a pointer whole-cell write", "p", "p = Atomic.create<Ptr<void> | null>(null);"],
	["a pointer copy", "p", "const d = p;"],
	["a pointer field read", "p", "const v = p.value;"],
	["a plain let int32", "k", "k = k + 1;"],
	["a struct-wrapped cell", "w", "w.c.fetchAdd(1 as int32);"],
];

const REFUSED_HEAD = HEAD + `let k: int32 = 0;
struct Wrap { c: Atomic<int32>; }
let w: Wrap = { c: Atomic.create<int32>(0) };
`;

function refusedProgram(onActor: boolean, use: string): string {
	if (onActor) return REFUSED_HEAD + `actor Reach {\n\tgo(): void { ${use} }\n}\n`;
	return REFUSED_HEAD + `async function main(): Promise<void> {\n\tconst t = spawn(() => { ${use} return 0; });\n\tawait t;\n}\nmain();\n`;
}

class Outcome {
	code: int64 = 0;
	text: string = "";
}

function build(name: string, source: string): Outcome {
	const dir = `${root}/out/atomicCellGate/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/p.ms`, source);
	const r = execFileResult(msc, ["build", "p.ms", "--emit=c"], dir);
	return { code: r.exitCode, text: r.output + r.errorOutput };
}

function accepted(): string {
	for (const [name, source] of ACCEPTED) {
		const r = build("ok-" + name.replace(" ", "-"), source);
		if (r.code != 0) return name + " refused: " + r.text;
	}
	return "";
}

function refused(onActor: boolean): string {
	for (const [name, sym, use] of REFUSED) {
		const r = build((onActor ? "actor-" : "spawn-") + sym + "-" + name.replace(" ", "-").replace(" ", "-"), refusedProgram(onActor, use));
		if (r.code == 0) return name + " accepted";
		if (!r.text.contains(`module-level '${sym}'`) || !r.text.contains(RULE)) return name + " not named: " + r.text;
	}
	return "";
}

test "atomic gate: a cell used through its operations is accepted from a spawn, a callee, an actor and a Sendable function" { const why = accepted(); assert why == "", why; }
test "atomic gate: a whole write, a copy, a field read, a plain int32 and a struct-wrapped cell are refused from a spawn" { const why = refused(false); assert why == "", why; }
test "atomic gate: a whole write, a copy, a field read, a plain int32 and a struct-wrapped cell are refused from an actor" { const why = refused(true); assert why == "", why; }

const REFUSED_CELL_TYPES: [string, string, string][] = [
	["a typed pointer", "Ptr<int32>", "a typed Ptr<U>"],
	["a nullable typed pointer", "Ptr<int32> | null", "a typed Ptr<U>"],
	["a string", "string", "an integer, a boolean or a raw address"],
	["a number", "number", "an integer, a boolean or a raw address"],
];

test "atomic gate: a cell of a typed pointer, a string or a number is refused where Atomic<T> is written, naming the case" {
	for (const [name, t, said] of REFUSED_CELL_TYPES) {
		const r = build("type-" + name.replace(" ", "-").replace(" ", "-"), `import { Atomic } from "std/atomic";\nlet c: Atomic<${t}> | null = null;\n`);
		assert r.code != 0, name + " accepted";
		assert r.text.contains(said), name + " not named: " + r.text;
	}
}

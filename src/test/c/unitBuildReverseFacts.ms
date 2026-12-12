// A build with MSC_UNIT_BUILD=1 notes the program's edge reads, written fields and observed routines
// from every module before it analyses one, so it accepts, refuses, moves and copies as the plain build
// does. Each test builds with the compiler under test ($MSC, else `./msc`), a fresh cache per build.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	dir: string = "";
	ok: boolean = false;
	log: string = "";
}

function withEnv(name: string, value: string): string {
	const before = env.get(name);
	if (value == "") env.delete(name);
	else env.set(name, value);
	return before;
}

function build(name: string, unit: boolean, files: string[][], emitC: boolean): Built {
	const dir = `${root}/out/unitBuildReverseFacts/${name}-${unit ? "unit" : "plain"}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}.ms`, f[1]);
	const cache = withEnv("MSC_CACHE_DIR", `${dir}/cache`);
	const global = withEnv("MSC_NO_GLOBAL_CACHE", "1");
	const color = withEnv("NO_COLOR", "1");
	const mode = withEnv("MSC_UNIT_BUILD", unit ? "1" : "");
	const r = execFileResult(msc, ["build", "main.ms", emitC ? "--emit=c" : "--output=app"], dir);
	withEnv("MSC_CACHE_DIR", cache);
	withEnv("MSC_NO_GLOBAL_CACHE", global);
	withEnv("NO_COLOR", color);
	withEnv("MSC_UNIT_BUILD", mode);
	const b = new Built();
	b.dir = dir;
	b.ok = r.exitCode == 0;
	b.log = r.output + r.errorOutput;
	return b;
}

function stdoutOf(b: Built): string {
	if (!b.ok) return `BUILD-FAILED ${b.log}`;
	const app = exists(`${b.dir}/app.exe`) ? `${b.dir}/app.exe` : `${b.dir}/app`;
	const r = execFileResult(app, [], b.dir);
	return r.exitCode == 0 ? r.output : `EXIT ${r.exitCode} ${r.output}${r.errorOutput}`;
}

function firstError(b: Built): string {
	for (const line of b.log.split("\n")) {
		if (line.startsWith("error: ") && !line.contains("error(s) found")) return line;
	}
	return b.ok ? "accepted" : `no error line: ${b.log}`;
}

function moduleC(dir: string, mod: string): string {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			const inner = moduleC(`${dir}/${name.replace("/", "")}`, mod);
			if (inner != "") return inner;
			continue;
		}
		if (!name.endsWith(`Z${mod}Oms.c`) || name.startsWith("_hcrimage")) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) return text.value;
	}
	return "";
}

function functionC(code: string, fn: string): string {
	const lines = code.split("\n");
	for (let i = 0; i < lines.length; i++) {
		if (!lines[i].contains(` ${fn}__`) || !lines[i].endsWith("{")) continue;
		let j = i;
		while (j < lines.length && lines[j] != "}") j++;
		return lines.slice(i, j + 1).join("\n");
	}
	return "";
}

function stdoutMismatch(name: string, files: string[][]): string {
	const plain = stdoutOf(build(name, false, files, false));
	const unit = stdoutOf(build(name, true, files, false));
	if (plain.startsWith("BUILD-FAILED") || plain.startsWith("EXIT")) return `plain: ${plain}`;
	return unit == plain ? "" : `unit build: ${unit}\nplain build: ${plain}`;
}

function refusalMismatch(name: string, files: string[][]): string {
	const plain = build(name, false, files, true);
	const unit = build(name, true, files, true);
	if (plain.ok) return "the plain build accepts the program";
	return firstError(unit) == firstError(plain) ? "" : `unit build: ${firstError(unit)}\nplain build: ${firstError(plain)}`;
}

const HOLDER = `class C { v: int32 = 1; }
struct R { c: C; id: int32; }
struct Holder { r: R; }
let seen = "";
function onDestroy(this r: R): void { seen += \` R\${r.id}\`; }
function mk(id: int32): R { return { c: new C(), id: id }; }
let got = 0;
function viaParam(f: () => int32): void {
	const t = mk(9);
	const h: Holder = { r: t };
	got = f();
}
viaParam((): int32 => 4);
console.log(\`param:\${seen} got\${got}\`);
`;

test "in the unit build a struct with onDestroy and no onCopy moves at its last use before a closure or virtual call, as in the plain build" {
	const text = readFile(`${root}/src/test/corpus/programs/moveBeforeClosureOrVirtualCall.ms`);
	assert text.ok, "corpus moveBeforeClosureOrVirtualCall is missing";
	const miss = stdoutMismatch("moveBeforeClosure", [["main", text.value]]);
	assert miss == "", miss;
}

test "in the unit build a program with no Unowned edge moves a hooked struct before a closure call, as in the plain build" {
	const miss = stdoutMismatch("noEdge", [["main", HOLDER]]);
	assert miss == "", miss;
}

test "in the unit build an Unowned edge read in another module keeps the local alive and refuses the copy, as in the plain build" {
	const main = `import { N } from "./other";\nconst nn = new N(new C());\n${HOLDER.replace("class C {", "export class C {")}`;
	const other = `import { C } from "./main";
export class N { up: Unowned<C>; constructor(c: C) { this.up = c; } }
export function readUp(n: N): int32 { return n.up.v; }
`;
	const miss = refusalMismatch("edgeElsewhere", [["main", main], ["other", other]]);
	assert miss == "", miss;
}

test "in the unit build a copyable struct whose hooks print moves at its last use when no edge can see it, with no copy" {
	const src = HOLDER.replace("function mk(", "function onCopy(this ref d: R, s: R): void { d.c = s.c; d.id = s.id; seen += ` c${s.id}`; }\nfunction mk(");
	const unit = build("copyable", true, [["main", src]], true);
	assert unit.ok, unit.log;
	const body = functionC(moduleC(`${unit.dir}/out`, "main"), "viaParam");
	assert body != "", "viaParam has no C body";
	assert !body.contains("Copy((") && body.contains("WasMoved("), body;
}

const SINK_LIB = `struct R { id: int32; }
struct Box { r: R; }
export let seen = "";
function onDestroy(this r: R): void { seen += \` R\${r.id}\`; }
export function mk(id: int32): R { return { id: id }; }
let held: Box | null = null;
export function keep(r: R): void { held = { r: r }; }
`;

test "in the unit build an exported routine that stores its parameter takes it as a sink when no module names it as a value" {
	const miss = stdoutMismatch("sinkCalled", [["lib", SINK_LIB], ["main", `import { mk, keep, seen } from "./lib";\nkeep(mk(1));\nconsole.log(\`kept\${seen}\`);\n`]]);
	assert miss == "", miss;
}

test "in the unit build a routine another module names as a value is not a sink, and the copy it needs is refused as in the plain build" {
	const miss = refusalMismatch("sinkObserved", [["lib", SINK_LIB], ["main", `import { mk, keep, seen } from "./lib";\nconst f = keep;\nf(mk(1));\nconsole.log(\`kept\${seen}\`);\n`]]);
	assert miss == "", miss;
}

test "in the unit build a Sendable function field of a lent value, called in a task, is not copied when no code writes the field" {
	const lib = `export interface Ops { f: Sendable<(xs: int32[]) => int32>; base: int32; }
export function apply(ops: Readonly<Ops>, n: int32): int32 { return ops.f([n, 1]) + ops.base; }
`;
	const main = `import { Ops, apply } from "./lib";
async function round(k: int32): Promise<int32> {
	const ops: Ops = { f: (xs: int32[]): int32 => xs[0] + xs.length, base: k };
	const a = spawn(() => apply(ops, 2));
	const b = spawn(() => ops.f([3]) + ops.base);
	return await a + await b;
}
let total: int32 = 0;
for (let k = 0; k < 100; k++) total += await round(k as int32);
console.log(\`total=\${total}\`);
`;
	const unit = build("taskField", true, [["lib", lib], ["main", main]], true);
	assert unit.ok, unit.log;
	const libC = moduleC(`${unit.dir}/out`, "lib");
	const mainC = moduleC(`${unit.dir}/out`, "main");
	assert libC != "" && mainC != "", "the C of lib or main is missing";
	assert !libC.contains("msClosureCopy"), "lib: a copy of the field's closure is made in task code";
	assert !mainC.contains("msClosureCopy"), "main: a copy of the field's closure is made in the spawn thunk";
}

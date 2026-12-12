// A recorded read has a key and a value that are functions of the program's sources: the order its modules
// are imported in, the order its field holders were met in and whether the reads oracle runs change neither,
// and the write rows settle to what the trees say for an element store through a `ref` parameter. Each test
// builds small projects with the compiler under test ($MSC, else `./msc`).
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";
import { createArray, createFunction, createReadonlyView, createRef, createUnion, int32Type, nullType, voidType } from "../../checker/types";
import { claimedTypeIdentity } from "../../compiler/transam/lowered";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	reads: string[] = [];
	units: string[] = [];
}

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/readKeys/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function clearEnv(): void {
	for (const name of ["MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_A", "MSC_LOWER_READS", "MSC_CACHE_DIR", "MSC_NO_GLOBAL_CACHE"]) env.set(name, "");
}

// mode "oracle" records the reads with the oracle; "a" writes stage-A units without it; "oracleA" writes them with it.
function build(dir: string, mode: string, unitsMode: string = "rw"): Built {
	clearEnv();
	for (const part of ["out", "units", "reads", "cache"]) removeAll(`${dir}/${part}`);
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	if (mode == "oracle" || mode == "oracleA") env.set("MSC_LOWER_READS", `${dir}/reads`);
	if (mode == "a" || mode == "oracleA") {
		env.set("MSC_LOWER_UNITS", `${dir}/units`);
		env.set("MSC_LOWER_UNITS_MODE", unitsMode);
		env.set("MSC_LOWER_A", "1");
	}
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	clearEnv();
	const out = new Built();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`.substring(0, 1500);
	if (!out.ok) return out;
	if (mode == "oracle" || mode == "oracleA") {
		const seen = new HashSet<string>();
		for (const folder of readDir(`${dir}/reads`)) {
			const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
			if (!text.ok) continue;
			for (const line of text.value.split("\n")) {
				const f = line.split("\t");
				if (f.length < 7 || !f[3].startsWith(dir)) continue;
				for (const row of f[6].split("\u001e")) seen.add(row.replaceAll("\u001f", "\t").replaceAll(dir, "<dir>"));
			}
		}
		out.reads = [...seen].sort();
	}
	if (mode == "a" || mode == "oracleA") {
		for (const name of readDir(`${dir}/units`)) if (name.endsWith(".a")) out.units.push(name);
		out.units.sort();
	}
	return out;
}

function ofKind(rows: string[], kind: string): string[] {
	return rows.filter((r: string): boolean => r.startsWith(`${kind}\t`));
}

function registrationId(row: string): boolean {
	const key = row.split("\t")[1];
	for (let i = 0; i + 1 < key.length; i += 1) {
		const c = key.charAt(i + 1);
		if (key.charAt(i) == "@" && c >= "0" && c <= "9") return true;
	}
	return false;
}

const GENERIC = ["g.ms", "export function twice<T>(x: T): T { return x; }\nexport class Cell<T> { v: T; constructor(v: T) { this.v = v; } get(): T { return this.v; } }\n"];
const USER_A = ["a.ms", "import { twice, Cell } from \"./g\";\nexport function fa(): int32 { return twice<int32>(1) + new Cell<int32>(3).get(); }\n"];
const USER_B = ["b.ms", "import { twice, Cell } from \"./g\";\nexport function fb(): int32 { return twice<int32>(2) + new Cell<int32>(4).get(); }\n"];

test "the reads of a build do not depend on the order its modules import a generic's users" {
	const dir = project("order", [GENERIC, USER_A, USER_B]);
	writeFile(`${dir}/main.ms`, "import { fa } from \"./a\";\nimport { fb } from \"./b\";\nconsole.log(fa() + fb());\n");
	const ab = build(dir, "oracle");
	writeFile(`${dir}/main.ms`, "import { fb } from \"./b\";\nimport { fa } from \"./a\";\nconsole.log(fa() + fb());\n");
	const ba = build(dir, "oracle");
	assert ab.ok && ba.ok, `${ab.log} ## ${ba.log}`;
	assert ab.reads.length > 0, `the oracle recorded reads: ${ab.log}`;
	const only = ab.reads.filter((r: string): boolean => !ba.reads.includes(r)).concat(ba.reads.filter((r: string): boolean => !ab.reads.includes(r)));
	assert only.length == 0, only.slice(0, 8).join("|");
}

const FIELD_LIB = ["lib.ms", `export interface Ops { f: () => int32; }
export interface Fns { g: () => int32; }
export function runOps(o: Ops): int32 { return o.f(); }
export function runFns(o: Fns): int32 { return o.g(); }
`];

function fieldMain(first: string): string {
	const ops = "const o: Ops = { f: (): int32 => 1 };\nconsole.log(runOps(o));\n";
	const fns = "const p: Fns = { g: (): int32 => 2 };\nconsole.log(runFns(p));\n";
	return `import { Ops, Fns, runOps, runFns } from "./lib";\n${first == "ops" ? ops + fns : fns + ops}`;
}

test "a written-field read names its holder by type, never by the order holders were met in" {
	const dir = project("holders", [FIELD_LIB]);
	writeFile(`${dir}/main.ms`, fieldMain("ops"));
	const first = build(dir, "oracle");
	writeFile(`${dir}/main.ms`, fieldMain("fns"));
	const second = build(dir, "oracle");
	assert first.ok && second.ok, `${first.log} ## ${second.log}`;
	const a = ofKind(first.reads, "writtenField");
	const b = ofKind(second.reads, "writtenField");
	assert a.length > 0, "a closure called through a field records which fields are ever written";
	assert a.join("|") == b.join("|"), `${a.join("|")} ## ${b.join("|")}`;
	assert !a.some(registrationId), a.join("|");
}

function unitKeyDifference(unitsMode: string): string {
	const dir = project(`unitKey${unitsMode}`, [GENERIC, USER_A, USER_B, ["main.ms", "import { fa } from \"./a\";\nimport { fb } from \"./b\";\nconsole.log(fa() + fb());\n"]]);
	const plain = build(dir, "a", unitsMode);
	const oracle = build(dir, "oracleA", unitsMode);
	if (!plain.ok || !oracle.ok) return `build failed: ${plain.log} ## ${oracle.log}`;
	if (plain.units.length == 0) return "no units were written";
	const only = plain.units.filter((u: string): boolean => !oracle.units.includes(u)).concat(oracle.units.filter((u: string): boolean => !plain.units.includes(u)));
	return only.length == 0 ? "" : `${only.length} of ${plain.units.length} units differ, e.g. ${only.slice(0, 2).join(" ")}`;
}

test "the stage-A unit key is the same with and without the oracle" {
	assert unitKeyDifference("rw") == "", unitKeyDifference("rw");
}

test "the stage-A unit key of a write-mode build is the same with and without the oracle" {
	assert unitKeyDifference("write") == "", unitKeyDifference("write");
}

const REF_LIB = ["lib.ms", `export struct B { levels: Vec<int32>; }
export function fill(levels: Readonly<Span<int32>>, ref out: Vec<int32>): void {
	for (let k = 0; k < (levels.length as int32); k++) { out.push(levels[k]); }
	if ((levels.length as int32) > 0) { out[0] = 7; }
}
`];

test "write rows settle to the trees' summaries for an element store through a ref parameter" {
	const across = build(project("refElement", [REF_LIB, ["main.ms", `import { B, fill } from "./lib";
let gl: B = { levels: [2, 3] };
function written(): int32 {
	fill(gl.levels[0..1], gl.levels);
	return gl.levels[0];
}
function local(b: B): int32 {
	let out: Vec<int32> = new Array(0);
	fill(b.levels[0..1], out);
	return out[0];
}
console.log(written(), local({ levels: [2, 3, 5] }));
`]]), "oracle");
	assert across.ok, across.log;
	for (const name of ["refElementStoreLeavesTheCallersStructUncopied", "elementStoreIntoAnotherPlacesArrayLeavesAStructUncopied", "structParameterKeepsItsValueAcrossAnElementStoreThroughAModuleVariable"]) {
		const src = readFile(`${root}/src/test/corpus/programs/${name}.ms`);
		assert src.ok, name;
		const one = build(project(`corpus${name.length}`, [["main.ms", src.value]]), "oracle");
		assert one.ok, `${name}: ${one.log}`;
	}
}

class Warm {
	ok: boolean = false;
	log: string = "";
	loaded: int32 = -1;
	transformed: int32 = -1;
	c: string[] = [];
	line: string = "";
}

function cTexts(dir: string, prefix: string, out: string[]): void {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			cTexts(`${dir}/${name.replace("/", "")}`, `${prefix}${name}`, out);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) out.push(`${prefix}${name}\n${text.value}`);
	}
	out.sort();
}

function numberAfter(text: string, label: string): int32 {
	const at = text.indexOf(label);
	if (at < 0) return -1;
	let end = at + label.length;
	while (end < text.length && text.charAt(end) >= "0" && text.charAt(end) <= "9") end += 1;
	return parseInt(text.substring(at + label.length, end)) as int32;
}

// units "" is a cold build, else the rw store the build reads and writes.
function rwBuild(dir: string, units: string): Warm {
	clearEnv();
	removeAll(`${dir}/out`);
	removeAll(`${dir}/cache`);
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	if (units != "") {
		env.set("MSC_LOWER_UNITS", units);
		env.set("MSC_LOWER_UNITS_MODE", "rw");
	}
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--time", "--output=prog"], dir);
	clearEnv();
	const w = new Warm();
	w.ok = r.exitCode == 0;
	w.log = `${r.output}${r.errorOutput}`.substring(0, 1500);
	if (!w.ok) return w;
	w.loaded = numberAfter(r.output, "lowered: loaded=");
	w.transformed = numberAfter(r.output, " transformed=");
	const at = r.output.indexOf("lowered: loaded=");
	if (at >= 0) w.line = r.output.substring(at, r.output.indexOf("\n", at) < 0 ? r.output.length : r.output.indexOf("\n", at));
	cTexts(`${dir}/out`, "", w.c);
	return w;
}

const HUB = (bumpBody: string, makeSignature: string): string => `export class Cell { next: Cell | null = null; v: int32 = 0; }
function bump(x: int32): int32 { ${bumpBody} }
export function make(${makeSignature}): Cell { const c = new Cell(); c.v = bump(v); return c; }
export function sum(c: Cell | null): int32 { let t: int32 = 0; let at = c; while (at != null) { t += at!.v; at = at!.next; } return t; }
export function each<T>(xs: T[], f: (x: T) => void): void { for (const x of xs) f(x); }
`;

const HUB_USER = (name: string, k: int32): string => `import { Cell, make, sum, each } from "./hub";
export function ${name}(): int32 {
	let total: int32 = 0;
	each([${k}, ${k + 1}], (x: int32): void => { total += sum(make(x)); });
	const a = make(${k});
	a.next = make(${k + 2});
	return total + sum(a);
}
`;

function hubProject(name: string, bumpBody: string, makeSignature: string): string {
	return project(name, [["hub.ms", HUB(bumpBody, makeSignature)], ["a.ms", HUB_USER("fa", 1)], ["b.ms", HUB_USER("fb", 5)], ["c.ms", HUB_USER("fc", 9)],
		["main.ms", "import { fa } from \"./a\";\nimport { fb } from \"./b\";\nimport { fc } from \"./c\";\nconsole.log(fa() + fb() + fc());\n"]]);
}

test "a private body edit of a hub transforms only the hub and gives the cold build's C" {
	const dir = hubProject("hubBody", "return x + 1;", "v: int32");
	const first = rwBuild(dir, `${dir}/units`);
	assert first.ok, first.log;
	const same = rwBuild(dir, `${dir}/units`);
	assert same.ok && same.loaded > 0, `an unedited rebuild loads units: ${same.log}`;
	writeFile(`${dir}/hub.ms`, HUB("const k = x; return k + 1;", "v: int32"));
	const warm = rwBuild(dir, `${dir}/units`);
	assert warm.ok, warm.log;
	const cold = rwBuild(dir, "");
	assert cold.ok, cold.log;
	assert warm.c.join("\n") == cold.c.join("\n"), "the warm build's C is the cold build's C";
	assert warm.transformed <= same.transformed + 1, `${warm.transformed} modules were transformed after the edit, ${same.transformed} without it: ${warm.line}`;
}

test "an interface edit of a hub transforms the importers that read it and gives the cold build's C" {
	const dir = hubProject("hubIface", "return x + 1;", "v: int32");
	const first = rwBuild(dir, `${dir}/units`);
	assert first.ok, first.log;
	const same = rwBuild(dir, `${dir}/units`);
	assert same.ok && same.loaded > 0, `an unedited rebuild loads units: ${same.log}`;
	writeFile(`${dir}/hub.ms`, HUB("return x + 1;", "v: int32, w: int32 = 0"));
	const warm = rwBuild(dir, `${dir}/units`);
	assert warm.ok, warm.log;
	const cold = rwBuild(dir, "");
	assert cold.ok, cold.log;
	assert warm.c.join("\n") == cold.c.join("\n"), "the warm build's C is the cold build's C";
	assert warm.transformed >= same.transformed + 4, `${warm.transformed} modules were transformed after the edit, ${same.transformed} without it: ${warm.line}`;
}

test "a claimed type's identity tells a read-only view from the type it views" {
	const cells = createRef(createArray(int32Type()));
	const maybe = createUnion([cells, nullType()]);
	assert claimedTypeIdentity(createReadonlyView(maybe)) != claimedTypeIdentity(maybe);
	assert claimedTypeIdentity(createUnion([cells, nullType()])) == claimedTypeIdentity(maybe);
	const reads = createFunction([createReadonlyView(cells)], ["xs"], voidType());
	const writes = createFunction([cells], ["xs"], voidType());
	assert claimedTypeIdentity(reads) != claimedTypeIdentity(writes);
}

// n.ms holds the read-only view of `next`'s type in a cold build; a warm build loads n.ms and leaves the view to o.ms, met there before the result type of `firstOf` that i.ms names.
function fieldViewFiles(edit: string, cycle: boolean): string[][] {
	return [
		["n.ms", "export class Cell { v: int32 = 0; next: Cell | null = null; }\n"],
		["o.ms", `import { Cell } from "./n";\n${cycle ? "import { mid } from \"./m\";\nexport function viaMid(): int32 { return mid(); }\n" : ""}export function peek(c: Readonly<Cell>): int32 { const nx = c.next; return nx == null ? 0 : nx.v; }\nfunction pad(k: int32): int32 { ${edit} return k; }\nexport function firstOf(k: int32): Cell | null { if (pad(k) > 0) return null; return null; }\n`],
		["i.ms", "import { Cell } from \"./n\";\nimport { firstOf } from \"./o\";\nexport function use(k: int32): int32 { const d = firstOf(k) ?? new Cell(); return d.v; }\n"],
		["m.ms", "import { peek } from \"./o\";\nimport { Cell } from \"./n\";\nexport function mid(): int32 { return 1; }\nexport function back(): int32 { return peek(new Cell()); }\n"],
		["main.ms", "import { use } from \"./i\";\nimport { peek } from \"./o\";\nimport { Cell } from \"./n\";\nconsole.log(use(1) + peek(new Cell()));\n"],
	];
}

function fieldViewWarmMismatch(name: string, cycle: boolean): string {
	const dir = project(name, fieldViewFiles("", cycle));
	const first = rwBuild(dir, `${dir}/units`);
	if (!first.ok) return first.log;
	writeFile(`${dir}/o.ms`, fieldViewFiles("const z = k + 1; if (z < 0) return z;", cycle)[1][1]);
	const warm = rwBuild(dir, `${dir}/units`);
	if (!warm.ok || warm.loaded <= 0) return `the warm build loads units: ${warm.log}`;
	const cold = rwBuild(dir, "");
	if (!cold.ok) return cold.log;
	return warm.c.join("\n") == cold.c.join("\n") ? "" : `the warm build's C is not the cold build's C: ${warm.line}`;
}

test "a body edit gives the cold build's C when a loaded module held the read-only view of a field's type" {
	const wrong = fieldViewWarmMismatch("fieldView", false);
	assert wrong == "", wrong;
}

test "a body edit gives the cold build's C when the module that meets the read-only view is in an import cycle" {
	const wrong = fieldViewWarmMismatch("fieldViewCycle", true);
	assert wrong == "", wrong;
}

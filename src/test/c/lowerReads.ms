// The lowering of a module records every fact of another module it read, so an importer that changes
// one of them shows in the recorded reads of the library and nowhere else. Each test builds two small
// projects with the compiler under test ($MSC, else `./msc`) and MSC_LOWER_READS set, and compares the
// rows the build wrote for lib.ms.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Rows {
	hash: string = "";
	reads: string[] = [];
	found: boolean = false;
	built: boolean = false;
}

function project(name: string, lib: string, main: string): string {
	const dir = `${root}/out/lowerReads/${name == "js" ? "js" : "p"}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, lib);
	writeFile(`${dir}/main.ms`, main);
	return dir;
}

function libRows(dir: string): Rows {
	return rowsOf(dir, "/lib.ms");
}

function rowsOf(dir: string, file: string): Rows {
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/lowerReads/");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	const rows = new Rows();
	rows.built = built.exitCode == 0;
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
		if (!text.ok) continue;
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length < 7 || !f[3].endsWith(file)) continue;
			rows.hash = f[2];
			rows.reads = f[6].split("\u001e").map((r: string): string => r.replaceAll("\u001f", "\t"));
			rows.found = true;
		}
	}
	return rows;
}

function onlyIn(a: Rows, b: Rows): string[] {
	return a.reads.filter((r: string): boolean => !b.reads.includes(r));
}

const SINK_LIB = `export class Box { n: int32 = 0; }
let kept: Box | null = null;
export function keep(b: Box): void { kept = b; }
export function count(): int32 { return kept == null ? 0 : kept!.n; }
`;

test "an importer that takes a library routine as a value changes only that routine's observed fact" {
	const called = libRows(project("sinkCall", SINK_LIB, "import { Box, keep, count } from \"./lib\";\nkeep(new Box());\nconsole.log(count());\n"));
	const value = libRows(project("sinkValue", SINK_LIB, "import { Box, keep, count } from \"./lib\";\nconst f = keep;\nf(new Box());\nconsole.log(count());\n"));
	assert called.built && value.built && called.found && value.found, "lib.ms has a row in both builds";
	const a = onlyIn(called, value);
	const b = onlyIn(value, called);
	assert a.some((r: string): boolean => r.startsWith("sinkObserved\tkeep.") && r.endsWith("\t0")), a.join("|");
	assert b.some((r: string): boolean => r.startsWith("sinkObserved\tkeep.") && r.endsWith("\t1")), b.join("|");
	const other = a.concat(b).filter((r: string): boolean => !r.startsWith("sinkObserved\tkeep.") && !r.startsWith("edgeReads\t"));
	assert other.length == 0, other.join("|");
	assert called.hash != value.hash, "the observed fact moves the lowered tree";
}

const OVERRIDE_LIB = `export class Animal { sound(): int32 { return 1; } }
export function hear(a: Animal): int32 { return a.sound(); }
`;

test "an importer that overrides a library virtual changes that method's override set" {
	const plain = libRows(project("overridePlain", OVERRIDE_LIB, "import { Animal, hear } from \"./lib\";\nconsole.log(hear(new Animal()));\n"));
	const over = libRows(project("overrideDog", OVERRIDE_LIB, "import { Animal, hear } from \"./lib\";\nclass Dog extends Animal { sound(): int32 { return 2; } }\nconsole.log(hear(new Dog()));\n"));
	assert plain.built && over.built && plain.found && over.found, "lib.ms has a row in both builds";
	const a = onlyIn(plain, over);
	const b = onlyIn(over, plain);
	assert a.some((r: string): boolean => r.startsWith("overrides\tAnimal.") && !r.contains("Dog")), a.join("|");
	assert b.some((r: string): boolean => r.startsWith("overrides\tAnimal.") && r.contains("Dog_sound")), b.join("|");
	assert !a.some((r: string): boolean => r.startsWith("sinkObserved\thear.")) && !b.some((r: string): boolean => r.startsWith("sinkObserved\thear.")), "the observed fact of hear is untouched";
}

test "an importer that changes none of them leaves the library's reads and lowered tree equal" {
	const first = libRows(project("controlA", SINK_LIB, "import { Box, keep, count } from \"./lib\";\nkeep(new Box());\nconsole.log(count());\n"));
	const second = libRows(project("controlB", SINK_LIB, "import { Box, keep, count } from \"./lib\";\nkeep(new Box());\nkeep(new Box());\nconsole.log(count(), 2);\n"));
	assert first.built && second.built && first.found && second.found, "lib.ms has a row in both builds";
	assert first.reads.join("\n") == second.reads.join("\n"), `${onlyIn(first, second).join("|")} ## ${onlyIn(second, first).join("|")}`;
	assert first.hash == second.hash, "equal reads, equal lowered tree";
	assert first.reads.length > 0, "the sink recorded something";
}

test "a JS build runs no lowering that records reads" {
	const dir = project("js", SINK_LIB, "import { Box, keep, count } from \"./lib\";\nkeep(new Box());\nconsole.log(count());\n");
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--target=js", "--output=out.js"], dir);
	env.set("MSC_LOWER_READS", "");
	assert built.exitCode == 0, `${built.output}${built.errorOutput}`;
	assert readDir(`${dir}/reads`).length == 0, "no rows directory is made";
}

const MACRO_LIB = `import { Node, NodeKind } from "std/meta";
export macro nonNegative(value: Node): Node {
	if (value.line < 0) error("a position before the first line", value);
	return value;
}
export function twice(n: int32): int32 { return n * 2; }
`;

test "an importer that expands a library macro leaves the macro body the library's lowering starts from as the library declared it" {
	const unused = libRows(project("macroUnused", MACRO_LIB, "import { twice } from \"./lib\";\nconsole.log(twice(2));\n"));
	const used = libRows(project("macroUsed", MACRO_LIB, "import { twice, nonNegative } from \"./lib\";\nconsole.log(twice(nonNegative(2)));\n"));
	assert unused.built && used.built && unused.found && used.found, "lib.ms has a row in both builds";
	const a = onlyIn(unused, used).filter((r: string): boolean => r.startsWith("macroBody\t"));
	const b = onlyIn(used, unused).filter((r: string): boolean => r.startsWith("macroBody\t"));
	assert a.length == 0 && b.length == 0, `${a.join("|")} ## ${b.join("|")}`;
	assert unused.reads.some((r: string): boolean => r.startsWith("macroBody\ttail:nonNegative\t")), "the macro is recorded by name";
}

const FIELD_LIB = `export interface Ops { f: () => int32; }
export function run(o: Ops): int32 { return o.f(); }
`;

test "an importer that writes a closure field the library calls through changes that field's written fact" {
	const read = libRows(project("fieldRead", FIELD_LIB, "import { Ops, run } from \"./lib\";\nconst o: Ops = { f: (): int32 => 1 };\nconsole.log(run(o));\n"));
	const written = libRows(project("fieldWritten", FIELD_LIB, "import { Ops, run } from \"./lib\";\nconst o: Ops = { f: (): int32 => 1 };\no.f = (): int32 => 2;\nconsole.log(run(o));\n"));
	assert read.built && written.built && read.found && written.found, "lib.ms has a row in both builds";
	const a = onlyIn(read, written);
	const b = onlyIn(written, read);
	assert a.some((r: string): boolean => r.startsWith("writtenField\t") && r.endsWith("\t0")), a.join("|");
	assert b.some((r: string): boolean => r.startsWith("writtenField\t") && r.endsWith("\t1")), b.join("|");
	assert read.hash != written.hash, "the written fact moves the lowered tree";
}

const RAISE_MAIN = `import { f } from "./lib";
function twice(x: int32): int32 { return f(x) + f(x); }
console.log(twice(1));
`;

test "a library routine that starts to throw changes the raise fact its importer's calls took" {
	const quiet = rowsOf(project("raiseQuiet", "export function f(x: int32): int32 { return x + 1; }\n", RAISE_MAIN), "/main.ms");
	const loud = rowsOf(project("raiseLoud", "export function f(x: int32): int32 {\n\tif (x > 7) throw new Error(\"boom\");\n\treturn x + 1;\n}\n", RAISE_MAIN), "/main.ms");
	assert quiet.built && loud.built && quiet.found && loud.found, "main.ms has a row in both builds";
	const a = onlyIn(quiet, loud).filter((r: string): boolean => r.startsWith("raises\tf."));
	const b = onlyIn(loud, quiet).filter((r: string): boolean => r.startsWith("raises\tf."));
	assert a.length == 1 && b.length == 1, `${onlyIn(quiet, loud).join("|")} ## ${onlyIn(loud, quiet).join("|")}`;
	assert quiet.hash != loud.hash, "the raise fact moves the importer's analysed tree";
}

const NOTHROW_LIB = `export type Visit = NoThrow<CFunction<(n: int32) => void>>;
export struct Table { visit: Visit | null; n: int32; }
export function visitOf(t: Table): void {
	if (t.visit != null) t.visit(t.n);
}
export function run(v: Visit, n: int32): void {
	v(n);
}
`;

const NOTHROW_MAIN = `import { Table, visitOf, run } from "./lib";
function calm(n: int32): void { }
const t: Table = { visit: calm, n: 2 };
visitOf(t);
run(calm, 3);
console.log(t.n);
`;

test "a call through a NoThrow function value settles from the raise rows as it does from the trees" {
	const rows = rowsOf(project("noThrowRows", NOTHROW_LIB, NOTHROW_MAIN), "/lib.ms");
	assert rows.built, "the build whose oracle settles every routine from its raise rows succeeds";
	assert rows.found, "lib.ms has a row";
}

function unitRowsOf(dir: string, kind: string, file: string): string {
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.facts`);
		if (!text.ok) continue;
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length == 4 && f[0] == kind && f[1].endsWith(file)) return `${f[2]} rows ${f[3]}`;
		}
	}
	return "";
}

test "a library routine that starts to throw moves the library's raise rows and leaves its importer's" {
	const quietDir = project("rowsQuiet", "export function f(x: int32): int32 { return x + 1; }\n", RAISE_MAIN);
	assert rowsOf(quietDir, "/main.ms").built, "the quiet library builds";
	const quietLib = unitRowsOf(quietDir, "raises", "/lib.ms");
	const quietMain = unitRowsOf(quietDir, "raises", "/main.ms");
	const loudDir = project("rowsLoud", "export function f(x: int32): int32 {\n\tif (x > 7) throw new Error(\"boom\");\n\treturn x + 1;\n}\n", RAISE_MAIN);
	assert rowsOf(loudDir, "/main.ms").built, "the throwing library builds";
	const loudLib = unitRowsOf(loudDir, "raises", "/lib.ms");
	const loudMain = unitRowsOf(loudDir, "raises", "/main.ms");
	assert quietLib != "" && quietMain != "" && loudLib != "" && loudMain != "", `rows of both units in both builds: ${quietLib}|${quietMain}|${loudLib}|${loudMain}`;
	assert quietLib != loudLib, `the library's rows carry its own throw: ${quietLib}`;
	assert quietMain == loudMain, `the importer's rows name the callee and not its verdict: ${quietMain} ## ${loudMain}`;
	assert quietMain.startsWith("3 rows "), `one routine and its two calls: ${quietMain}`;
}

function unitRowLines(dir: string, kind: string, file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const facts = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.facts`);
		if (!facts.ok) continue;
		for (const line of facts.value.split("\n")) {
			const f = line.split("\t");
			if (f.length != 4 || f[0] != kind || !f[1].endsWith(file)) continue;
			const rows = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.${kind}.${f[3]}.txt`);
			return rows.ok ? rows.value.split("\n") : [];
		}
	}
	return [];
}

function rowOf(lines: string[], head: string): string {
	for (const line of lines) if (line.startsWith(head)) return line;
	return "";
}

const KEEP_MAIN = `import { Box, keep, count } from "./lib";
function pass(b: Box): void { keep(b); }
pass(new Box());
console.log(count());
`;

test "a library routine that starts to keep its parameter moves the library's sink rows and leaves its importer's" {
	const lendDir = project("sinkRowsLend", SINK_LIB.replace("kept = b;", "kept = null; console.log(b.n);"), KEEP_MAIN);
	const lend = rowsOf(lendDir, "/main.ms");
	const lendLib = unitRowLines(lendDir, "sinks", "/lib.ms");
	const lendMain = unitRowLines(lendDir, "sinks", "/main.ms");
	const keepDir = project("sinkRowsKeep", SINK_LIB, KEEP_MAIN);
	const keep = rowsOf(keepDir, "/main.ms");
	const keepLib = unitRowLines(keepDir, "sinks", "/lib.ms");
	const keepMain = unitRowLines(keepDir, "sinks", "/main.ms");
	assert lend.built && keep.built && lend.found && keep.found, "main.ms has a row in both builds";
	assert rowOf(lendLib, "R\tkeep.").endsWith("\t1\t0"), `a routine that only reads its parameter could take it and does not: ${lendLib.join("|")}`;
	assert rowOf(keepLib, "R\tkeep.").endsWith("\t1\t1"), `a routine that stores its parameter takes it: ${keepLib.join("|")}`;
	assert keepMain.length == 4 && keepMain.join("|") == lendMain.join("|"), `the importer's rows name the callee's parameter and not what it settles to: ${lendMain.join("|")} ## ${keepMain.join("|")}`;
	assert rowOf(keepMain, "K\t") == `K\t${rowOf(keepMain, "P\t0\t").split("\t")[2]}`, `the callee whose formals its walk reads is named by its key alone, not by what it settles to: ${keepMain.join("|")}`;
	assert rowOf(keepMain, "O\tBox_init.") != "", `the routine a new names is held as a value: ${keepMain.join("|")}`;
	assert rowOf(keepMain, "R\tpass.").endsWith("\t1\t0"), `the importer's routine does not keep its parameter by itself: ${keepMain.join("|")}`;
	assert rowOf(keepMain, "P\t0\tkeep.").endsWith("\t0"), `it hands parameter 0 to parameter 0 of keep: ${keepMain.join("|")}`;
	const before = onlyIn(lend, keep).filter((r: string): boolean => r.startsWith("sinkFormals\tkeep."));
	const after = onlyIn(keep, lend).filter((r: string): boolean => r.startsWith("sinkFormals\tkeep."));
	assert before.length == 1 && before[0].endsWith("\t0") && after.length == 1 && after[0].endsWith("\t1"), `${onlyIn(lend, keep).join("|")} ## ${onlyIn(keep, lend).join("|")}`;
	assert lend.hash != keep.hash, "the parameter the importer now gives away moves its analysed tree";
}

const SINK_CALLEES = `export class Box { n: int32 = 0; hold(b: Box): void { kept = b; } }
let kept: Box | null = null;
export function over(b: Box): void;
export function over(b: Box, c: int32): void;
export function over(b: Box, c: int32 = 0): void { kept = b; }
export function each<T>(v: T, cb: (x: T) => void): void { cb(v); }
export function count(): int32 { return kept == null ? 0 : kept!.n; }
`;

const SINK_CALLEES_MAIN = `import { Box, over, each, count } from "./lib";
const a = new Box();
over(a);
over(new Box(), 2);
a.hold(new Box());
each<int32>(3, (x: int32): void => { console.log(x); });
console.log(count());
`;

test "an importer records the sink formals of every callee its analysis reads: an overload body, a method, a function value a library generic calls" {
	const rows = rowsOf(project("calleeReads", SINK_CALLEES, SINK_CALLEES_MAIN), "/main.ms");
	assert rows.built && rows.found, "main.ms has a row";
	for (const head of ["sinkFormals\tover.", "sinkFormals\tBox_hold.", "sinkFormals\tL:"]) {
		const found = rows.reads.filter((r: string): boolean => r.startsWith(head) && (head != "sinkFormals\tL:" || r.contains(":cb:")));
		assert found.length >= 1, `no ${head} row in the importer's reads: ${rows.reads.filter((r: string): boolean => r.startsWith("sinkFormals")).join("|")}`;
	}
}

const COMPTIME_LIB = `export class Box { n: int32 = 0; }
export class Holder { b: Box | null = null; n: int32 = 0; }
export function keep(h: Holder, b: Box): void { BODY }
`;

const COMPTIME_MAIN = `import { Box, Holder, keep } from "./lib";
const n = @comptime { const h = new Holder(); keep(h, new Box()); return h.n; };
console.log(n);
`;

const RUNTIME_MAIN = `import { Box, Holder, keep } from "./lib";
const h = new Holder();
keep(h, new Box());
console.log(h.n);
`;

// The compile-time machine lowers and analyses the library's routines for itself while no module is under lowering, so those reads belong to no module's tree; the same call at run time is a read of the importer.
test "a library routine only an @comptime block calls leaves its importer's reads and tree alone when its sink formal moves, and the same call at run time does not" {
	const keepLib = COMPTIME_LIB.replace("BODY", "h.b = b;");
	const lendLib = COMPTIME_LIB.replace("BODY", "h.n = b.n;");
	const foldedKeep = rowsOf(project("comptimeKeep", keepLib, COMPTIME_MAIN), "/main.ms");
	const foldedLend = rowsOf(project("comptimeLend", lendLib, COMPTIME_MAIN), "/main.ms");
	assert foldedKeep.built && foldedLend.built && foldedKeep.found && foldedLend.found, "main.ms has a row in both builds";
	assert foldedKeep.reads.join("\n") == foldedLend.reads.join("\n"), `${onlyIn(foldedKeep, foldedLend).join("|")} ## ${onlyIn(foldedLend, foldedKeep).join("|")}`;
	assert foldedKeep.hash == foldedLend.hash, "the folded constant is the same tree";
	const runKeep = rowsOf(project("runtimeKeep", keepLib, RUNTIME_MAIN), "/main.ms");
	const runLend = rowsOf(project("runtimeLend", lendLib, RUNTIME_MAIN), "/main.ms");
	assert runKeep.built && runLend.built && runKeep.found && runLend.found, "main.ms has a row in both builds";
	assert runKeep.hash != runLend.hash, "the control moves: a call at run time reads the sink formal";
}

const DISPATCH_LIB = `export class Animal { sound(): int32 { return 1; } }
export function hear(a: Animal): int32 { return a.sound(); }
`;

const DISPATCH_MAIN = `import { Animal, hear } from "./lib";
function f(): void BODY
class Dog extends Animal { sound(): int32 { f(); return 2; } }
console.log(hear(new Dog()));
`;

// The whole-program raise walk reads the override set while no module is under lowering; what it decides for a unit's call is what the unit records as a raise row, so a callee that starts to throw behind an override moves that row.
test "an importer's override that starts to throw moves a raise row of the library's virtual call" {
	const plain = rowsOf(project("dispatchPlain", DISPATCH_LIB, DISPATCH_MAIN.replace("BODY", "{ }")), "/lib.ms");
	const throws = rowsOf(project("dispatchThrows", DISPATCH_LIB, DISPATCH_MAIN.replace("BODY", "{ if (Math.random() > 5) throw new Error(\"x\"); }")), "/lib.ms");
	assert plain.built && throws.built && plain.found && throws.found, "lib.ms has a row in both builds";
	const a = onlyIn(plain, throws).filter((r: string): boolean => r.startsWith("raises\t"));
	const b = onlyIn(throws, plain).filter((r: string): boolean => r.startsWith("raises\t"));
	assert a.length >= 1 && b.length >= 1, `no raise row of the library moved: ${onlyIn(plain, throws).join("|")} ## ${onlyIn(throws, plain).join("|")}`;
	assert plain.hash != throws.hash, "the call's raise flag moves the library's tree";
}

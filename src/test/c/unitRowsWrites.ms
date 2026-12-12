// The write summaries a module reads of another are recorded by digest and the unit's own contribution is
// recorded as rows. Each test builds small projects with the compiler under test ($MSC, else `./msc`) and
// MSC_LOWER_READS set, in one directory so unit paths match, and compares what the build wrote.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/unitRowsWrites/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function build(dir: string): boolean {
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/unitRowsWrites/");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	return built.exitCode == 0;
}

function readsOf(dir: string, file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
		if (!text.ok) continue;
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length >= 7 && f[3].endsWith(file)) return f[6].split("\u001e").map((r: string): string => r.replaceAll("\u001f", "\t"));
		}
	}
	return [];
}

function rowOf(lines: string[], head: string): string {
	for (const line of lines) if (line.startsWith(head)) return line;
	return "";
}

const LIB = `export class Box { s: string = ""; }
export function bump(b: Box): void { b.s = b.s + "x"; }
`;

const PRE = `export class Other { m: string = ""; k: string = ""; }
export function poke(o: Other): void { o.m = "a"; o.k = "b"; }
`;

test "the digest of a write summary does not depend on which holders the build met first" {
	const alone = project("digest", [["lib.ms", LIB], ["main.ms", "import { Box, bump } from \"./lib\";\nconst b = new Box();\nbump(b);\nconsole.log(b.s);\n"]]);
	assert build(alone), "the project without the unrelated module builds";
	const a = rowOf(readsOf(alone, "/main.ms"), "writeSummary\t0:bump.");
	const first = project("digest", [["lib.ms", LIB], ["pre.ms", PRE], ["main.ms", "import { poke, Other } from \"./pre\";\nimport { Box, bump } from \"./lib\";\npoke(new Other());\nconst b = new Box();\nbump(b);\nconsole.log(b.s);\n"]]);
	assert build(first), "the project met the unrelated holders first builds";
	const b = rowOf(readsOf(first, "/main.ms"), "writeSummary\t0:bump.");
	assert a != "" && b != "", `main reads the summary of bump: ${a}|${b}`;
	assert a == b, `${a} ## ${b}`;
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

function ownRows(lines: string[], routine: string): string[] {
	return lines.filter((r: string): boolean => r.split("\t")[1].includes(`#${routine}.`));
}

const GLOBAL_LIB = (writes: boolean): string => `let total: int32 = 0;
export function add(n: int32): int32 { ${writes ? "total = total + n; return total;" : "return total + n;"} }
`;

const GLOBAL_MAIN = `import { add } from "./lib";
function go(): int32 { return add(2); }
console.log(go());
`;

test "a library routine that starts to write a module variable moves the library's write rows and leaves its importer's" {
	const quietDir = project("rows", [["lib.ms", GLOBAL_LIB(false)], ["main.ms", GLOBAL_MAIN]]);
	assert build(quietDir), "the reading library builds";
	const quietLib = unitRowLines(quietDir, "writes", "/lib.ms");
	const quietMain = unitRowLines(quietDir, "writes", "/main.ms");
	const loudDir = project("rows", [["lib.ms", GLOBAL_LIB(true)], ["main.ms", GLOBAL_MAIN]]);
	assert build(loudDir), "the writing library builds";
	const loudLib = unitRowLines(loudDir, "writes", "/lib.ms");
	const loudMain = unitRowLines(loudDir, "writes", "/main.ms");
	assert quietLib.length > 0 && quietMain.length > 0, `rows of both units: ${quietLib.length}|${quietMain.length}`;
	assert ownRows(quietLib, "add").some((r: string): boolean => r.startsWith("W\t")) == false, `a routine that only reads writes no slot: ${ownRows(quietLib, "add").join("|")}`;
	assert ownRows(loudLib, "add").some((r: string): boolean => r.startsWith("W\t") && r.includes("G:")), `a routine that stores to a module variable writes its slot: ${ownRows(loudLib, "add").join("|")}`;
	assert quietMain.join("|") == loudMain.join("|"), `the importer's rows name the callee and not its writes: ${quietMain.join("|")} ## ${loudMain.join("|")}`;
	assert ownRows(loudMain, "go").some((r: string): boolean => r.startsWith("L\t")), `the importer's routine has an edge to add: ${ownRows(loudMain, "go").join("|")}`;
}

const REF_LIB = (writes: boolean): string => `export function put(ref arr: string[]): void { ${writes ? "arr = [\"z\"];" : "console.log(arr.length);"} }
`;

const REF_MAIN = `import { put } from "./lib";
let cells: string[] = ["a", "b"];
function go(): void { put(cells); }
go();
console.log(cells[0]);
`;

test "a library routine that starts to write through a ref parameter moves its own rows and the importer's edge row stays" {
	const quietDir = project("ref", [["lib.ms", REF_LIB(false)], ["main.ms", REF_MAIN]]);
	assert build(quietDir), "the reading library builds";
	const quietLib = unitRowLines(quietDir, "writes", "/lib.ms");
	const quietMain = unitRowLines(quietDir, "writes", "/main.ms");
	const loudDir = project("ref", [["lib.ms", REF_LIB(true)], ["main.ms", REF_MAIN]]);
	assert build(loudDir), "the writing library builds";
	const loudLib = unitRowLines(loudDir, "writes", "/lib.ms");
	const loudMain = unitRowLines(loudDir, "writes", "/main.ms");
	assert ownRows(quietLib, "put").join("|") != ownRows(loudLib, "put").join("|"), `the library's rows carry its own store: ${ownRows(loudLib, "put").join("|")}`;
	assert quietMain.join("|") == loudMain.join("|"), `the importer's rows hold what each argument would write, whichever the callee does: ${quietMain.join("|")} ## ${loudMain.join("|")}`;
	assert ownRows(loudMain, "go").some((r: string): boolean => r.startsWith("X\t")), `the importer's call records what its argument names: ${ownRows(loudMain, "go").join("|")}`;
}

const RETAIN_LIB = (retains: boolean): string => `export class Box { n: int32 = 0; }
export function touch(b: Box): void { ${retains ? "b.n = 1;" : ""} }
`;

const RETAIN_MAIN = `import { Box, touch } from "./lib";
function go(b: Box): void { touch(b); }
go(new Box());
`;

test "a library routine that starts to retain its parameter moves the library's retained rows and leaves its importer's" {
	const lendDir = project("retain", [["lib.ms", RETAIN_LIB(false)], ["main.ms", RETAIN_MAIN]]);
	assert build(lendDir), "the library that only receives the parameter builds";
	const lendLib = unitRowLines(lendDir, "retained", "/lib.ms");
	const lendMain = unitRowLines(lendDir, "retained", "/main.ms");
	const keepDir = project("retain", [["lib.ms", RETAIN_LIB(true)], ["main.ms", RETAIN_MAIN]]);
	assert build(keepDir), "the library that stores through the parameter builds";
	const keepLib = unitRowLines(keepDir, "retained", "/lib.ms");
	const keepMain = unitRowLines(keepDir, "retained", "/main.ms");
	assert rowOf(lendLib, "B\t").length > 0 && ownRows(lendLib, "touch").some((r: string): boolean => r.startsWith("B\t") && r.endsWith("\t0")), `a parameter that is only received is not retained: ${ownRows(lendLib, "touch").join("|")}`;
	assert ownRows(keepLib, "touch").some((r: string): boolean => r.startsWith("B\t") && r.endsWith("\t1")), `a parameter written through is retained: ${ownRows(keepLib, "touch").join("|")}`;
	assert lendMain.join("|") == keepMain.join("|"), `the importer's rows name the callee's formal and not its answer: ${lendMain.join("|")} ## ${keepMain.join("|")}`;
	assert ownRows(keepMain, "go").some((r: string): boolean => r.startsWith("D\t")), `the importer hands its parameter to the callee's: ${ownRows(keepMain, "go").join("|")}`;
}

const VIEW_LIB = (second: boolean): string => `export class Box { s: string = ""; }
export class Group { first: Box = new Box(); second: Box = new Box(); }
export function pick(g: Group): Borrow<Box> { return g.${second ? "second" : "first"}; }
`;

const VIEW_MAIN = `import { Group, pick } from "./lib";
function go(g: Group): string {
	const h = pick(g);
	return h.s;
}
console.log(go(new Group()));
`;

test "a view-returning library routine whose return path changes moves the library's view rows and leaves its importer's" {
	const firstDir = project("view", [["lib.ms", VIEW_LIB(false)], ["main.ms", VIEW_MAIN]]);
	assert build(firstDir), "the library returning its first field builds";
	const firstLib = unitRowLines(firstDir, "views", "/lib.ms");
	const firstMain = unitRowLines(firstDir, "views", "/main.ms");
	const secondDir = project("view", [["lib.ms", VIEW_LIB(true)], ["main.ms", VIEW_MAIN]]);
	assert build(secondDir), "the library returning its second field builds";
	const secondLib = unitRowLines(secondDir, "views", "/lib.ms");
	const secondMain = unitRowLines(secondDir, "views", "/main.ms");
	assert ownRows(firstLib, "pick").some((r: string): boolean => r.startsWith("S\t") && r.includes("F:first")), `the first field is the return path: ${ownRows(firstLib, "pick").join("|")}`;
	assert ownRows(secondLib, "pick").some((r: string): boolean => r.startsWith("S\t") && r.includes("F:second")), `the second field is the return path: ${ownRows(secondLib, "pick").join("|")}`;
	assert firstMain.join("|") == secondMain.join("|"), `the importer's rows carry no slot of the callee: ${firstMain.join("|")} ## ${secondMain.join("|")}`;
}

test "a library routine that starts to write a module variable gives the library a globals row and leaves its importer's" {
	const quietDir = project("globals", [["lib.ms", GLOBAL_LIB(false)], ["main.ms", GLOBAL_MAIN]]);
	assert build(quietDir), "the reading library builds";
	const quietLib = unitRowLines(quietDir, "globals", "/lib.ms");
	const quietMain = unitRowLines(quietDir, "globals", "/main.ms");
	const loudDir = project("globals", [["lib.ms", GLOBAL_LIB(true)], ["main.ms", GLOBAL_MAIN]]);
	assert build(loudDir), "the writing library builds";
	const loudLib = unitRowLines(loudDir, "globals", "/lib.ms");
	const loudMain = unitRowLines(loudDir, "globals", "/main.ms");
	assert quietLib.filter((r: string): boolean => r.startsWith("G\t")).length == 0, `a library that only reads populates nothing: ${quietLib.join("|")}`;
	assert loudLib.some((r: string): boolean => r.startsWith("G\tG:") && r.includes("|total|") && r.endsWith("\t1")), `the written variable is a row with its type and that it frees nothing: ${loudLib.join("|")}`;
	assert quietMain.join("|") == loudMain.join("|"), `the importer's rows name no variable of the library: ${quietMain.join("|")} ## ${loudMain.join("|")}`;
}

const HOOK_LIB = (hooked: boolean): string => `export class Box { s: string = ""; }
${hooked ? "export function onDestroy(this b: Box): void { console.log(\"bye\"); }\n" : ""}`;

const HOOK_MAIN = `import { Box } from "./lib";
function make(): string {
	const b = new Box();
	return b.s;
}
console.log(make());
`;

test "an importer records the hook list of a type a library declares hooks for" {
	const bareDir = project("hooks", [["lib.ms", HOOK_LIB(false)], ["main.ms", HOOK_MAIN]]);
	assert build(bareDir), "the library without a hook builds";
	const bare = readsOf(bareDir, "/main.ms").filter((r: string): boolean => r.startsWith("hookList\t"));
	const hookedDir = project("hooks", [["lib.ms", HOOK_LIB(true)], ["main.ms", HOOK_MAIN]]);
	assert build(hookedDir), "the library with a hook builds";
	const hooked = readsOf(hookedDir, "/main.ms").filter((r: string): boolean => r.startsWith("hookList\t"));
	assert bare.some((r: string): boolean => r.includes("Box")) && hooked.some((r: string): boolean => r.includes("Box")), `main reads the hooks of Box: ${bare.join("|")} ## ${hooked.join("|")}`;
	assert bare.join("|") != hooked.join("|"), `the hook list moves the read: ${bare.join("|")}`;
}

function holderIdFree(row: string): boolean {
	for (let at = row.indexOf("@"); at >= 0; at = row.indexOf("@", at + 1)) {
		const next = row.charAt(at + 1);
		if (next >= "0" && next <= "9") return false;
	}
	return true;
}

const EACH_LIB = `export class Box { s: string = ""; }
export function each(xs: Box[], f: () => void): number {
	let n = 0;
	for (const b of xs) {
		f();
		n += b.s.length;
	}
	return n;
}
`;

test "the contract an importer reads names its slot holders by type, not by registration number" {
	const main = "import { Box, each } from \"./lib\";\nconsole.log(each([new Box()], (): void => { console.log(\"x\"); }));\n";
	const alone = project("contract", [["lib.ms", EACH_LIB], ["main.ms", main]]);
	assert build(alone), "the project without the unrelated module builds";
	const a = readsOf(alone, "/main.ms").filter((r: string): boolean => r.startsWith("contract\t") && r.includes("each."));
	const first = project("contract", [["lib.ms", EACH_LIB], ["pre.ms", PRE], ["main.ms", `import { poke, Other } from "./pre";\npoke(new Other());\n${main}`]]);
	assert build(first), "the project that met other holders first builds";
	const b = readsOf(first, "/main.ms").filter((r: string): boolean => r.startsWith("contract\t") && r.includes("each."));
	assert a.some((r: string): boolean => r.includes("each.")), `main reads the contract of each: ${a.join("|")}`;
	assert a.every(holderIdFree) && b.every(holderIdFree), `a slot holder is named by its registration number: ${a.join("|")}`;
	assert a.join("|") == b.join("|"), `${a.join("|")} ## ${b.join("|")}`;
}

const CB_LIB = (holds: boolean): string => `export class Box { s: string = ""; }
export function each(xs: Box[], f: () => void): number {
	${holds ? "const b = xs[0];\n\tf();\n\treturn b.s.length;" : "f();\n\treturn 0;"}
}
`;

const CB_MAIN = `import { Box, each } from "./lib";
function run(xs: Box[], f: () => void): number { return each(xs, f); }
console.log(run([new Box()], (): void => { console.log("x"); }));
console.log(each([new Box()], (): void => { console.log("y"); }));
`;

test "a library routine that starts to call its callback while it holds a borrowed slot moves the library's contract rows and leaves its importer's" {
	const quietDir = project("contracts", [["lib.ms", CB_LIB(false)], ["main.ms", CB_MAIN]]);
	assert build(quietDir), "the library that calls its callback last builds";
	const quietLib = unitRowLines(quietDir, "contracts", "/lib.ms");
	const quietMain = unitRowLines(quietDir, "contracts", "/main.ms");
	const holdDir = project("contracts", [["lib.ms", CB_LIB(true)], ["main.ms", CB_MAIN]]);
	assert build(holdDir), "the library that holds a slot across its callback builds";
	const holdLib = unitRowLines(holdDir, "contracts", "/lib.ms");
	const holdMain = unitRowLines(holdDir, "contracts", "/main.ms");
	assert quietLib.some((r: string): boolean => r.startsWith("C\t") && r.includes("each") && r.endsWith("$lent")), `a callback reader has a contract row naming the clone it would mint: ${quietLib.join("|")}`;
	assert quietLib.filter((r: string): boolean => r.startsWith("H\t")).length == 0, `nothing is held across the callback: ${quietLib.join("|")}`;
	assert holdLib.some((r: string): boolean => r.startsWith("H\t") && r.includes("each")), `a slot held across the callback is a row: ${holdLib.join("|")}`;
	assert holdLib.every(holderIdFree), `a held slot names its holder by type: ${holdLib.join("|")}`;
	assert quietMain.join("|") == holdMain.join("|"), `the importer's rows name the routine it forwards to and not its slots: ${quietMain.join("|")} ## ${holdMain.join("|")}`;
	assert holdMain.some((r: string): boolean => r.startsWith("F\t") && r.includes("run") && r.includes("each")), `the importer's callback reader forwards to the library's: ${holdMain.join("|")}`;
}

test "a contract that opens in the library is the one a call in the importer reads, and the importer's own rows do not move" {
	const quietDir = project("contractClone", [["lib.ms", CB_LIB(false)], ["main.ms", CB_MAIN]]);
	assert build(quietDir), "the library that calls its callback last builds";
	const quiet = readsOf(quietDir, "/main.ms").filter((r: string): boolean => r.startsWith("contract\t") && r.includes("each."));
	const quietMain = unitRowLines(quietDir, "contracts", "/main.ms");
	const holdDir = project("contractClone", [["lib.ms", CB_LIB(true)], ["main.ms", CB_MAIN]]);
	assert build(holdDir), "the library that holds a slot across its callback builds";
	const hold = readsOf(holdDir, "/main.ms").filter((r: string): boolean => r.startsWith("contract\t") && r.includes("each."));
	assert quiet.length > 0 && hold.length > 0, `main reads the contract of each: ${quiet.join("|")} ## ${hold.join("|")}`;
	assert quiet.every((r: string): boolean => r.includes("\t-|")) && hold.every((r: string): boolean => r.includes("$lent|")), `only a held slot keeps the clone a call takes: ${quiet.join("|")} ## ${hold.join("|")}`;
	assert quietMain.length > 0 && quietMain.join("|") == unitRowLines(holdDir, "contracts", "/main.ms").join("|"), "the importer's callback reader has contract rows of its own, whichever the library does";
}

const CYCLE_BOX = `export class Box { s: string = ""; }
`;

const CYCLE_A = `import { Box } from "./box";
import { eachB } from "./b";
export function eachA(xs: Box[], f: () => void): number { return eachB(xs, f); }
`;

const CYCLE_B = `import { Box } from "./box";
import { eachA } from "./a";
export function eachB(xs: Box[], f: () => void): number {
	let n = 0;
	for (const b of xs) {
		f();
		n += b.s.length;
	}
	return n;
}
export function viaA(xs: Box[], f: () => void): number { return eachA(xs, f); }
`;

function cycleMain(aFirst: boolean): string {
	const a = "import { eachA } from \"./a\";\n";
	const b = "import { viaA } from \"./b\";\n";
	return `${aFirst ? a + b : b + a}import { Box } from "./box";
console.log(eachA([new Box()], (): void => { console.log("x"); }) + viaA([new Box()], (): void => { console.log("y"); }));
`;
}

function cycleProject(aFirst: boolean): string {
	return project("cycle", [["box.ms", CYCLE_BOX], ["a.ms", CYCLE_A], ["b.ms", CYCLE_B], ["main.ms", cycleMain(aFirst)]]);
}

function cycleReads(dir: string): string[] {
	return readsOf(dir, "/main.ms").filter((r: string): boolean => r.startsWith("contract\t") && (r.includes("eachA.") || r.includes("viaA.")));
}

test "a callback reader that forwards to the reader of a module later in an import cycle keeps its clone whichever module of the cycle is prepared first" {
	const aDir = cycleProject(true);
	assert build(aDir), "the two modules that forward callbacks to each other build with a imported first";
	const aFirst = cycleReads(aDir);
	const bDir = cycleProject(false);
	assert build(bDir), "the two modules that forward callbacks to each other build with b imported first";
	const bFirst = cycleReads(bDir);
	assert aFirst.length == 2 && bFirst.length == 2, `main reads the contracts of eachA and viaA: ${aFirst.join("|")} ## ${bFirst.join("|")}`;
	assert aFirst.every((r: string): boolean => r.includes("$lent|")), `the slot eachB holds across its callback reaches eachA and viaA through the forwards: ${aFirst.join("|")}`;
	assert aFirst.join("|") == bFirst.join("|"), `${aFirst.join("|")} ## ${bFirst.join("|")}`;
}

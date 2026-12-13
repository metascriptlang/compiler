import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const LIB = `export function libSum(n: int32): int32 {
	let s: int32 = 1;
	for (let i: int32 = 0; i < n; i++) s += 2;
	return s;
}
export function libThrows(n: int32): int32 {
	if (n > 1000) throw new Error("big");
	return libSum(n);
}
export class Base {
	m(n: int32): int32 { return libSum(n); }
	m2(n: int32): int32 { return libSum(n) + 1; }
}
`;

const MAIN = `import { libSum, libThrows, Base } from "./lib";
function ownSum(n: int32): int32 {
	let s: int32 = 0;
	for (let i: int32 = 0; i < n; i++) s += i;
	return s;
}
function ownThrows(n: int32): int32 {
	if (n > 1000) throw new Error("big");
	return ownSum(n);
}
class Local {
	k(n: int32): int32 { return ownSum(n) + 2; }
}
class Derived extends Base {
	m(n: int32): int32 { return ownSum(n); }
}
function viaBase(b: Base, n: int32): int32 {
	const r = b.m2(n);
	return r;
}
function run(n: int32, b: Base): int32 {
	const x = ownSum(n);
	const y = ownThrows(x);
	const z = libSum(y);
	const t = libThrows(z);
	const l = new Local();
	const v = l.k(t);
	const w = viaBase(b, v);
	return w;
}
console.log(run(3, new Derived()));
`;

function build(name: string, unit: boolean, files: string[][]): string {
	const dir = `${root}/out/unitBuildRaises/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}.ms`, f[1]);
	if (unit) env.set("MSC_UNIT_BUILD", "1");
	try {
		const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
		if (built.exitCode != 0) throw new Error(`${built.output}${built.errorOutput}`);
	} finally {
		env.delete("MSC_UNIT_BUILD");
	}
	return `${dir}/out`;
}

function moduleC(dir: string, mod: string): string {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			const inner = moduleC(`${dir}/${name.replace("/", "")}`, mod);
			if (inner != "") return inner;
			continue;
		}
		if (!name.endsWith(`Z${mod}Oms.c`)) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) return text.value;
	}
	return "";
}

function checksAfter(code: string, callee: string): string {
	const lines = code.split("\n");
	const verdicts: string[] = [];
	for (let i = 0; i < lines.length; i++) {
		if (!lines[i].contains(` = ${callee}__`)) continue;
		let j = i + 1;
		while (j < lines.length && (lines[j].trim() == "" || lines[j].startsWith("#line"))) j++;
		verdicts.push(j < lines.length && lines[j].contains("MS_UNLIKELY(msErr)") ? "check" : "none");
	}
	return verdicts.join(",");
}

function noCheck(code: string, callee: string): boolean {
	const verdicts = checksAfter(code, callee);
	return verdicts != "" && !verdicts.contains("check");
}

function onlyChecks(code: string, callee: string): boolean {
	const verdicts = checksAfter(code, callee);
	return verdicts != "" && !verdicts.contains("none");
}

test "in the unit build a call to a routine of the same module that cannot raise has no error check after it" {
	const main = moduleC(build("same", true, [["lib", LIB], ["main", MAIN]]), "main");
	assert noCheck(main, "ownSum"), `ownSum: ${checksAfter(main, "ownSum")}`;
	assert noCheck(main, "Local_k"), `Local.k: ${checksAfter(main, "Local_k")}`;
}

test "in the unit build a call to a routine of the same module that throws keeps the error check" {
	const main = moduleC(build("throws", true, [["lib", LIB], ["main", MAIN]]), "main");
	assert onlyChecks(main, "ownThrows"), `ownThrows: ${checksAfter(main, "ownThrows")}`;
}

test "in the unit build a call into an imported module reads the raises its analysis published: no check after a callee that cannot raise, the check after one that throws" {
	const unit = moduleC(build("apart", true, [["lib", LIB], ["main", MAIN]]), "main");
	const plain = moduleC(build("apartPlain", false, [["lib", LIB], ["main", MAIN]]), "main");
	assert noCheck(unit, "libSum"), `unit build libSum: ${checksAfter(unit, "libSum")}`;
	assert noCheck(plain, "libSum"), `whole-program build libSum: ${checksAfter(plain, "libSum")}`;
	assert onlyChecks(unit, "libThrows"), `unit build libThrows: ${checksAfter(unit, "libThrows")}`;
	assert onlyChecks(plain, "libThrows"), `whole-program build libThrows: ${checksAfter(plain, "libThrows")}`;
}

test "in the unit build a method called through a base class declared in an imported module reads the raises its analysis published" {
	const unit = moduleC(build("base", true, [["lib", LIB], ["main", MAIN]]), "main");
	const plain = moduleC(build("basePlain", false, [["lib", LIB], ["main", MAIN]]), "main");
	assert noCheck(unit, "Base_m2"), `unit build Base.m2: ${checksAfter(unit, "Base_m2")}`;
	assert noCheck(plain, "Base_m2"), `whole-program build Base.m2: ${checksAfter(plain, "Base_m2")}`;
}

const CYCLE_A = `import { bSum } from "./b";
function aSum(n: int32): int32 {
	let s: int32 = 0;
	for (let i: int32 = 0; i < n; i++) s += i;
	return s;
}
export function aRun(n: int32): int32 {
	const x = aSum(n);
	const y = bSum(x);
	return y;
}
`;

const CYCLE_B = `import { aRun } from "./a";
export function bSum(n: int32): int32 {
	let s: int32 = 1;
	for (let i: int32 = 0; i < n; i++) s += 2;
	return s;
}
function bOwn(n: int32): int32 {
	let s: int32 = 2;
	for (let i: int32 = 0; i < n; i++) s += 3;
	return s;
}
export function bRun(n: int32): int32 {
	const x = bOwn(n);
	const y = aRun(x);
	return y;
}
`;

test "in the unit build each module of an import cycle emits the same C whichever module main imports first" {
	const ab = build("cycle", true, [["a", CYCLE_A], ["b", CYCLE_B], ["main", "import { aRun } from \"./a\";\nimport { bRun } from \"./b\";\nconsole.log(aRun(3) + bRun(2));\n"]]);
	const abA = moduleC(ab, "a");
	const abB = moduleC(ab, "b");
	const ba = build("cycle", true, [["a", CYCLE_A], ["b", CYCLE_B], ["main", "import { bRun } from \"./b\";\nimport { aRun } from \"./a\";\nconsole.log(aRun(3) + bRun(2));\n"]]);
	assert noCheck(abA, "aSum") && onlyChecks(abA, "bSum"), `a: aSum ${checksAfter(abA, "aSum")}, bSum ${checksAfter(abA, "bSum")}`;
	assert noCheck(abB, "bOwn") && onlyChecks(abB, "aRun"), `b: bOwn ${checksAfter(abB, "bOwn")}, aRun ${checksAfter(abB, "aRun")}`;
	assert moduleC(ba, "a") == abA, "the C of module a does not depend on the order of main's imports";
	assert moduleC(ba, "b") == abB, "the C of module b does not depend on the order of main's imports";
}

const STANDING_ENV = ["MSC_UNIT_BUILD", "MSC_NO_GLOBAL_CACHE", "MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_EMITTED", "MSC_LOWER_EMITTED_REUSE", "MSC_LOWER_A", "MSC_LOWER_A_CEILING", "MSC_LOWER_A_PROBE", "MSC_LOWER_A_REUSE", "MSC_LOWER_A_PROBE_VERIFY", "MSC_CACHE_DIR"];

function verifiedRebuild(name: string): string {
	const dir = `${root}/out/unitBuildRaises/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, LIB);
	writeFile(`${dir}/main.ms`, MAIN);
	const vars = [["MSC_UNIT_BUILD", "1"], ["MSC_NO_GLOBAL_CACHE", "1"], ["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "rw"], ["MSC_LOWER_EMITTED", "1"], ["MSC_LOWER_EMITTED_REUSE", "1"], ["MSC_LOWER_A", "1"], ["MSC_LOWER_A_CEILING", "1"], ["MSC_LOWER_A_PROBE", "1"], ["MSC_LOWER_A_REUSE", "1"]];
	try {
		for (const v of vars) env.set(v[0], v[1]);
		env.set("MSC_CACHE_DIR", `${dir}/cache0`);
		const first = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
		if (first.exitCode != 0) throw new Error(`the first unit build failed: ${first.output}${first.errorOutput}`);
		writeFile(`${dir}/lib.ms`, LIB.replace("let s: int32 = 1;", "let s: int32 = 0;\n\ts += 1;"));
		removeAll(`${dir}/out`);
		env.set("MSC_CACHE_DIR", `${dir}/cache1`);
		env.set("MSC_LOWER_A_PROBE_VERIFY", "1");
		const second = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
		return second.exitCode == 0 ? "" : `${second.output}${second.errorOutput}`.substring(0, 1500);
	} finally {
		for (const name of STANDING_ENV) env.delete(name);
	}
}

test "in the unit build a verified rebuild takes from each standing unit's rows the raise reads the walk of its tree takes, and the lifted-op reads of its analysis apart from them" {
	const failed = verifiedRebuild("standingReads");
	assert !failed.contains("the raise pass: the stored rows give the read"), failed;
}

test "in the unit build a verified rebuild reads each standing unit as the tree its module analyses to, though the raise pass after analysis flags the lifted ops both trees name" {
	const failed = verifiedRebuild("standingTrees");
	assert failed == "", failed;
}

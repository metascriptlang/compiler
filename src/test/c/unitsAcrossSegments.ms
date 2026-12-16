// Lowered units written by a plain build are read back by a build whose segments are restored, where modules are
// numbered in another order than in the writing build. The load must succeed and emit the C of a build without units.
// Each test builds small projects with the compiler under test ($MSC, else `./msc`).
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function build(dir: string, arm: string, vars: string[][]): string {
	const work = `${dir}/${arm}`;
	ensureDir(work);
	for (const v of vars) env.set(v[0], v[1]);
	env.set("MSC_NO_GLOBAL_CACHE", "");
	env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/global`);
	env.set("MSC_CACHE_DIR", `${dir}/cache${vars.some((v: string[]): boolean => v[0] == "MSC_SEGMENTS") ? "Seg" : arm}`);
	const built = execFileResult(msc, ["build", `${dir}/src/main.ms`, "--emit=c", "--time", "--output=prog"], work);
	for (const v of vars) env.set(v[0], "");
	env.set("MSC_GLOBAL_CACHE_DIR", "");
	return `${built.exitCode == 0 ? "" : "failed: "}${built.output}${built.errorOutput}`;
}

function emitted(dir: string, arm: string): string {
	let text = "";
	const names = readDir(`${dir}/${arm}/out/debug`).sort();
	for (const name of names) {
		const file = readFile(`${dir}/${arm}/out/debug/${name}`);
		if (file.ok) text += `#### ${name}\n${file.value}`;
	}
	return text;
}

function lines(files: string[][]): string {
	return files.map((f: string[]): string => f[0]).join(",");
}

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/unitsAcrossSegments/${name}`;
	removeAll(dir);
	ensureDir(`${dir}/src`);
	for (const f of files) writeFile(`${dir}/src/${f[0]}`, f[1]);
	return dir;
}

function unitsThenSegments(name: string, files: string[][]): string {
	const dir = project(name, files);
	const control = build(dir, "control", []);
	if (control.startsWith("failed")) return `${lines(files)} control: ${control}`;
	const written = build(dir, "rw", [["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "rw"]]);
	if (written.startsWith("failed")) return `${lines(files)} write: ${written}`;
	const first = build(dir, "segCold", [["MSC_SEGMENTS", "1"]]);
	if (first.startsWith("failed")) return `${lines(files)} segments written: ${first}`;
	const loaded = build(dir, "segLoad", [["MSC_SEGMENTS", "1"], ["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "rw"]]);
	if (loaded.startsWith("failed")) return `${lines(files)} units loaded over restored segments: ${loaded}`;
	if (!loaded.includes("segments: restored=")) return "the segments were not restored";
	if (!loaded.includes("lowered: loaded=") || loaded.includes("lowered: loaded=0 ")) return "the units were not loaded";
	if (emitted(dir, "control").length < 1000) return "the control build emitted no C";
	if (emitted(dir, "segLoad") != emitted(dir, "control")) return "the C differs from a build without units";
	return "";
}

const CYCLE = [
	["a.ms", "import { fromB } from \"./b\";\nexport function fromA(n: int32): int32 { return n <= 0 ? 0 : fromB(n - 1) + 1; }\nexport class A { n: int32 = 1; }\n"],
	["b.ms", "import { fromA, A } from \"./a\";\nexport function fromB(n: int32): int32 { return n <= 0 ? 0 : fromA(n - 1) + new A().n; }\nexport class B { a: A = new A(); }\n"],
	["c.ms", "import { B } from \"./b\";\nimport { A } from \"./a\";\nexport function both(): int32 { return new B().a.n + new A().n; }\n"],
	["main.ms", "import { both } from \"./c\";\nimport { fromA } from \"./a\";\nconsole.log(both() + fromA(3));\n"],
];

test "units written by a plain build load over restored segments of a cycle with a module above it" {
	const problem = unitsThenSegments("cycle", CYCLE);
	assert problem == "", problem;
}

const TWO_CYCLES = [
	["x.ms", "import { y } from \"./y\";\nexport function x(n: int32): int32 { return n <= 0 ? 0 : y(n - 1) + 1; }\n"],
	["y.ms", "import { x } from \"./x\";\nexport function y(n: int32): int32 { return n <= 0 ? 0 : x(n - 1) + 1; }\nexport class Y { s: string[] = []; }\n"],
	["p.ms", "import { q } from \"./q\";\nimport { Y } from \"./y\";\nexport function p(n: int32): int32 { return n <= 0 ? 0 : q(n - 1) + new Y().s.length; }\n"],
	["q.ms", "import { p } from \"./p\";\nexport function q(n: int32): int32 { return n <= 0 ? 0 : p(n - 1) + 1; }\n"],
	["main.ms", "import { p } from \"./p\";\nimport { x } from \"./x\";\nconsole.log(p(4) + x(2));\n"],
];

test "units written by a plain build load over restored segments of two cycles, the second importing the first" {
	const problem = unitsThenSegments("twoCycles", TWO_CYCLES);
	assert problem == "", problem;
}

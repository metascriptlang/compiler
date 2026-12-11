// A build under units rw with MSC_LOWER_A and MSC_LOWER_A_CEILING compares the reads of each module with those its stage-A unit of the same key
// stored in the build before: a module whose reads are the same is green, and its tree and rows must be the same too.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const LIB = `export class Box {
	n: int32 = 0;
	label: string = "";
}
let held: ((s: string) => int32) | null = null;
export function keep(fn: (s: string) => int32): void {
	held = fn;
}
export function twice(n: int32): int32 {
	return n * 2;
}
export function fill(b: Box, s: string): void {
	b.label = s;
	b.n = twice(b.n);
}
`;
const MAIN = `import { Box, keep, twice, fill } from "./lib";
const b = new Box();
fill(b, "x");
keep((s: string): int32 => s.length + b.n);
console.log(twice(4));
`;

function project(name: string): string {
	const dir = `${root}/out/analysedCeiling/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, LIB);
	writeFile(`${dir}/main.ms`, MAIN);
	return dir;
}

function build(dir: string): string {
	const vars = [["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "rw"], ["MSC_LOWER_A", "1"], ["MSC_LOWER_A_CEILING", "1"], ["MSC_LOWER_UNITS_LIST", "1"], ["MSC_NO_GLOBAL_CACHE", "1"], ["MSC_CACHE_DIR", `${dir}/cache`]];
	for (const v of vars) env.set(v[0], v[1]);
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--time", "--output=prog"], dir);
	for (const v of vars) env.set(v[0], "");
	if (r.exitCode != 0) throw new Error(`${r.output}${r.errorOutput}`.substring(0, 1500));
	return `${r.output}${r.errorOutput}`;
}

function verdict(log: string, dir: string, file: string): string {
	for (const line of log.split("\n")) {
		if (line.startsWith(`analysed unit: green ${dir}/${file}`)) return "green";
		if (line.startsWith(`analysed unit: red ${dir}/${file}`)) return line.substring(`analysed unit: red ${dir}/${file}`.length);
	}
	return "none";
}

test "a rebuild of the same sources finds every module green" {
	const dir = project("same");
	const first = build(dir);
	assert verdict(first, dir, "main.ms") == " (no unit)" || verdict(first, dir, "main.ms") == " (no unit for the key of its closure)", `first build: ${verdict(first, dir, "main.ms")}`;
	const second = build(dir);
	assert verdict(second, dir, "lib.ms") == "green", `lib.ms: ${verdict(second, dir, "lib.ms")}`;
	assert verdict(second, dir, "main.ms") == "green", `main.ms: ${verdict(second, dir, "main.ms")}`;
	assert second.includes("analysed ceiling:"), "the summary line is printed";
}

test "a rebuild of the same sources finds no module red, std modules included" {
	const dir = project("std");
	writeFile(`${dir}/main.ms`, `import { readFile } from "std/fs";\nconsole.log(JSON.stringify({ a: [1, 2] }));\n`);
	build(dir);
	const log = build(dir);
	const red = log.split("\n").filter((l: string): boolean => l.startsWith("analysed unit: red "));
	assert red.length == 0, `${red.length} modules red after an unchanged rebuild, e.g. ${red.slice(0, 3).join("; ")}`;
}

test "a private function added to a callee leaves the importer green" {
	const dir = project("private");
	build(dir);
	writeFile(`${dir}/lib.ms`, `${LIB}function unused(): int32 {\n\treturn 9;\n}\n`);
	const log = build(dir);
	assert verdict(log, dir, "main.ms") == "green", `main.ms: ${verdict(log, dir, "main.ms")}`;
}

test "a callee body that changes and is read by no one leaves the importer green" {
	const dir = project("body");
	build(dir);
	writeFile(`${dir}/lib.ms`, LIB.replace("return n * 2;", "return n * 3;"));
	const log = build(dir);
	assert verdict(log, dir, "lib.ms") != "green", "the edited module has no unit of its key";
	assert verdict(log, dir, "main.ms") == "green", `main.ms: ${verdict(log, dir, "main.ms")}`;
}

test "a callee that starts to throw turns the importer red" {
	const dir = project("throws");
	build(dir);
	writeFile(`${dir}/lib.ms`, LIB.replace("return n * 2;", "if (n < 0) throw new Error(\"neg\");\n\treturn n * 2;"));
	const log = build(dir);
	const main = verdict(log, dir, "main.ms");
	assert main != "green" && main != "none", `main.ms: ${main}`;
}

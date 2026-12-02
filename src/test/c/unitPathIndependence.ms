// A lowered unit written by one checkout is found and loaded by a second checkout of the same sources at another
// absolute path: the units are named, headed and claimed by the rooted module key. Each test builds a project at two
// directories through one units store (a fresh cache and no global store per build) with the compiler under test
// ($MSC, else `./msc`), and compares the second build's C with a cold build at that same directory in the same units
// mode, because a units `rw` build places some hooks apart from a plain build at any path.
import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function scratchRoot(): string {
	const base = platform == "windows" ? "C:/tmp" : "/tmp";
	ensureDir(base);
	let n = performance.now() as int64;
	while (exists(`${base}/msc-unit-paths-${n}`)) n = n + 1;
	return `${base}/msc-unit-paths-${n}`;
}

class Built {
	ok: boolean = false;
	log: string = "";
	loaded: int32 = -1;
	line: string = "";
	c: string = "";
}

function numberAfter(text: string, label: string): int32 {
	const at = text.indexOf(label);
	if (at < 0) return -1;
	let end = at + label.length;
	while (end < text.length && text.charAt(end) >= "0" && text.charAt(end) <= "9") end += 1;
	return parseInt(text.substring(at + label.length, end)) as int32;
}

function emittedC(dir: string): string {
	const names: string[] = [];
	if (exists(dir)) for (const e of readDir(dir)) if (e.endsWith(".c")) names.push(e);
	names.sort();
	let out = "";
	for (const name of names) {
		const text = readFile(`${dir}/${name}`);
		out = `${out}${name}\n${text.ok ? text.value : ""}\n`;
	}
	return out;
}

function place(dir: string, files: string[][]): void {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
}

function build(dir: string, cache: string, units: string, mode: string, trim: boolean = true): Built {
	removeAll(`${dir}/out`);
	removeAll(cache);
	env.set("MSC_CACHE_DIR", cache);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	if (units != "") {
		env.set("MSC_LOWER_UNITS", units);
		env.set("MSC_LOWER_UNITS_MODE", mode);
	}
	const args = ["build", `${dir}/main.ms`, "--emit=c", "--time", "--output=prog"];
	if (trim) args.push("--trimpath");
	const r = execFileResult(msc, args, dir);
	env.delete("MSC_LOWER_UNITS");
	env.delete("MSC_LOWER_UNITS_MODE");
	env.delete("MSC_CACHE_DIR");
	const b = new Built();
	b.ok = r.exitCode == 0;
	b.log = `${r.output}${r.errorOutput}`;
	if (!b.ok) {
		b.log = b.log.split("\n").filter((l: string): boolean => l.includes("error")).join("\n");
		return b;
	}
	const at = b.log.indexOf("lowered: loaded=");
	if (at >= 0) b.line = b.log.substring(at, b.log.indexOf("\n", at) < 0 ? b.log.length : b.log.indexOf("\n", at));
	b.loaded = numberAfter(b.log, "lowered: loaded=");
	b.c = emittedC(`${dir}/out/debug`);
	return b;
}

const LIB = `export function twice<T>(x: T): T { return x; }
export class Wrap<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	get(): T { return this.v; }
}
export const shared = new Wrap<int32>(3);
`;
const LOCAL = [
	["lib.ms", LIB],
	["main.ms", "import { twice, Wrap, shared } from \"./lib\";\nconst list: Array<Wrap<string>> = [new Wrap<string>(\"x\")];\nconsole.log(twice(2), list.length, shared.get(), twice<Wrap<int32>>(shared).get());\n"]];
const WITH_STD = [
	["lib.ms", LIB],
	["main.ms", "import { twice, shared } from \"./lib\";\nconst m = new HashMap<string, int32>();\nm.set(\"a\", twice(2));\nconsole.log(m.get(\"a\"), shared.get(), \"a,b\".split(\",\").length);\n"]];

function checkTwoPaths(files: string[][], mode: string, trim: boolean = true): string {
	const work = scratchRoot();
	const a = `${work}/a`;
	const b = `${work}/bb/cc/dd`;
	const units = `${work}/units`;
	place(a, files);
	place(b, files);
	const first = build(a, `${work}/cacheA`, units, mode == "load" ? "write" : "rw", trim);
	const again = build(a, `${work}/cacheA2`, units, mode, trim);
	const second = build(b, `${work}/cacheB`, units, mode, trim);
	const cold = build(b, `${work}/cacheCold`, mode == "rw" ? `${work}/unitsCold` : "", "rw", trim);
	removeAll(work);
	if (!first.ok) return `first: ${first.log.substring(0, 1500)}`;
	if (!again.ok) return `same path again: ${again.log.substring(0, 1500)}`;
	if (!second.ok) return `second path: ${second.log.substring(0, 1500)}`;
	if (!cold.ok) return `cold: ${cold.log.substring(0, 1500)}`;
	if (again.loaded <= 0) return `the same path loaded ${again.loaded} modules`;
	if (second.loaded != again.loaded) return `the second path loaded ${second.loaded} modules, the same path ${again.loaded}: ${second.line}`;
	if (second.c != cold.c) return "the C at the second path differs from a cold build there";
	return "";
}

test "a second checkout at another path loads the units of the first (rw)" {
	const moved = checkTwoPaths(LOCAL, "rw");
	assert moved == "", moved;
}

test "a second checkout at another path loads the units of the first (load)" {
	const moved = checkTwoPaths(LOCAL, "load");
	assert moved == "", moved;
}

test "a second checkout of a project that imports std loads the units of the first" {
	const moved = checkTwoPaths(WITH_STD, "rw");
	assert moved == "", moved;
}

test "a second checkout without --trimpath loads the units of the first" {
	const moved = checkTwoPaths(LOCAL, "rw", false);
	assert moved == "", moved;
}

test "a project that reads its projectDir at compile time misses the units of another path by name" {
	const work = scratchRoot();
	const files = [["lib.ms", LIB], ["main.ms", "import { twice } from \"./lib\";\nimport { define } from \"std/meta\";\nconst here = @comptime { return define(\"projectDir\"); };\nconsole.log(twice(2), here.length);\n"]];
	place(`${work}/a`, files);
	place(`${work}/bb/cc/dd`, files);
	const first = build(`${work}/a`, `${work}/cacheA`, `${work}/units`, "write");
	const second = build(`${work}/bb/cc/dd`, `${work}/cacheB`, `${work}/units`, "load");
	const cold = build(`${work}/bb/cc/dd`, `${work}/cacheCold`, "", "rw");
	removeAll(work);
	assert first.ok, first.log.substring(0, 1500);
	assert second.ok && cold.ok, `${second.log}\n${cold.log}`.substring(0, 1500);
	assert second.loaded == 0 && second.line.includes("compile-time inputs"), `the second path built from the units of a project that read its path: ${second.line}`;
	assert second.c == cold.c, "the C at the second path differs from a cold build there";
}

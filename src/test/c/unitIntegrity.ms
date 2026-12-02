// A lowered unit a build finds torn, corrupted or half-written is a counted miss: the module is transformed
// again, the build's C equals a build with no units, and nothing throws. The same damage to a whole-program
// unit (MSC_LOWER_UNITS_MODE=load), or a unit missing or written for another source, is a miss of the whole set
// named on the `lowered:` line, after which every module is transformed and the C equals a build with no units.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const BASE = `${root}/out/unitIntegrity`;

const FILES: string[][] = [
	["a.ms", `export class Box<T> { v: T; constructor(v: T) { this.v = v; } }
export function mk<T>(v: T): Box<T> { return new Box<T>(v); }
`],
	["main.ms", `import { mk } from "./a";
console.log(mk<int32>(3).v);
`],
];

function read(path: string): string {
	const r = readFile(path);
	return r.ok ? r.value : "";
}

class Run {
	code: int64 = 0;
	log: string = "";
	c: string = "";
}

function cText(dir: string): string {
	let all = "";
	const names = readDir(`${dir}/out/debug`).filter((n: string): boolean => n.endsWith(".c"));
	names.sort();
	for (const n of names) all += `${n}\n${read(`${dir}/out/debug/${n}`)}\n`;
	return all;
}

function build(dir: string, units: string, mode: string, cache: string): Run {
	removeAll(`${dir}/out`);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	env.set("MSC_CACHE_DIR", `${BASE}/${cache}`);
	env.set("MSC_LOWER_UNITS", units);
	env.set("MSC_LOWER_UNITS_MODE", mode);
	env.set("MSC_LOWER_UNITS_LIST", units == "" ? "" : "1");
	const r = execFileResult(msc, ["build", "main.ms", "--force", "--emit=c", "--time"], dir);
	const out = new Run();
	out.code = r.exitCode;
	out.log = `${r.output}${r.errorOutput}`;
	if (r.exitCode == 0) out.c = cText(dir);
	return out;
}

function project(name: string): string {
	const dir = `${BASE}/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of FILES) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function unitOf(units: string, suffix: string, ext: string): string {
	for (const n of readDir(units)) {
		if (!n.endsWith(ext)) continue;
		const text = read(`${units}/${n}`);
		if (text.contains(`\nK\t`) && text.split("\n")[1].endsWith(suffix)) return `${units}/${n}`;
	}
	return "";
}

function loweredLine(log: string): string {
	for (const l of log.split("\n")) if (l.contains("lowered: loaded=")) return l;
	return "";
}

function damage(kind: string, text: string): string {
	if (kind == "truncate half") return text.slice(0, text.length / 2);
	if (kind == "truncate five bytes") return text.slice(0, text.length - 5);
	if (kind == "append") return `${text}garbage\n`;
	const at = text.length / 2;
	return `${text.slice(0, at)}${text.charAt(at) == "x" ? "y" : "x"}${text.slice(at + 1, text.length)}`;
}

const KINDS = ["truncate half", "truncate five bytes", "append", "flip a byte"];

test "a damaged unit of the partial-hit store is a counted miss, never a load or a throw" {
	for (const kind of KINDS) {
		const dir = project("rw");
		const cold = build(dir, "", "", "coldRw");
		assert cold.code == 0, cold.log;
		const units = `${BASE}/rw/units`;
		const seeded = build(dir, units, "rw", "seedRw");
		assert seeded.code == 0, seeded.log;
		const victim = unitOf(units, "/a.ms", ".lt");
		assert victim != "", "no unit of a.ms was written";
		writeFile(victim, damage(kind, read(victim)));
		const warm = build(dir, units, "rw", "warmRw");
		assert warm.code == 0, `${kind}: ${warm.log}`.slice(0, 600);
		assert warm.c == cold.c, `${kind}: the C differs from a build with no units`;
		const line = warm.log.split("\n").filter((l: string): boolean => l.contains("lowered unit:") && l.contains("/a.ms"))[0] ?? "";
		assert line.contains("transformed") && line.contains("payload checksum"), `${kind}: ${line}`;
	}
}

function wholeMiss(kind: string): string {
	const dir = project("whole");
	const cold = build(dir, "", "", "coldWhole");
	if (cold.code != 0) return `${kind}: cold ${cold.log}`;
	const units = `${BASE}/whole/units`;
	const written = build(dir, units, "write", "seedWhole");
	if (written.code != 0) return `${kind}: write ${written.log}`;
	const victim = unitOf(units, "/a.ms", ".lu");
	if (victim == "") return "no whole-program unit of a.ms was written";
	if (kind == "remove") removeAll(victim);
	else if (kind == "source") writeFile(`${dir}/a.ms`, `${read(`${dir}/a.ms`)}\n`);
	else writeFile(victim, damage(kind, read(victim)));
	const after = kind == "source" ? build(dir, "", "", "coldWhole2") : cold;
	const loaded = build(dir, units, "load", "loadWhole");
	if (loaded.code != 0) return `${kind}: ${loaded.log}`.slice(0, 600);
	if (loaded.c != after.c) return `${kind}: the C differs from a build with no units`;
	const line = loweredLine(loaded.log);
	const want = kind == "remove" ? "no unit in the unit of" : kind == "source" ? "module source in the unit of" : "payload checksum in the unit of";
	if (!line.contains("loaded=0 transformed=") || !line.contains(want) || !line.contains("/a.ms]")) return `${kind}: ${line}`;
	return "";
}

test "a damaged, missing or out-of-date whole-program unit is a named miss and the build equals one with no units" {
	for (const kind of [...KINDS, "remove", "source"]) {
		const problem = wholeMiss(kind);
		assert problem == "", problem;
	}
}

test "an undamaged whole-program unit set loads" {
	const dir = project("whole");
	const cold = build(dir, "", "", "coldWhole");
	assert cold.code == 0, cold.log;
	const units = `${BASE}/whole/units`;
	const written = build(dir, units, "write", "seedWhole");
	assert written.code == 0, written.log;
	const loaded = build(dir, units, "load", "loadWhole");
	assert loaded.code == 0, loaded.log;
	const line = loweredLine(loaded.log);
	assert line != "" && !line.contains("loaded=0 ") && line.contains(" transformed=0 "), loaded.log;
	assert loaded.c == cold.c, "the C of a load differs from a build with no units";
}

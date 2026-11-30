// A lowered unit a build finds torn, corrupted or half-written is a counted miss: the module is transformed
// again, the build's C equals a build with no units, and nothing throws. The same damage to a whole-program
// unit (MSC_LOWER_UNITS_MODE=load) fails loud with the checksum named.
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
	const r = execFileResult(msc, ["build", "main.ms", "--force", "--emit=c"], dir);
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

test "a damaged whole-program unit fails loud and names its checksum" {
	for (const kind of KINDS) {
		const dir = project("whole");
		const units = `${BASE}/whole/units`;
		const written = build(dir, units, "write", "seedWhole");
		assert written.code == 0, written.log;
		const victim = unitOf(units, "/a.ms", ".lu");
		assert victim != "", "no whole-program unit of a.ms was written";
		writeFile(victim, damage(kind, read(victim)));
		const loaded = build(dir, units, "load", "loadWhole");
		assert loaded.code != 0 && loaded.log.contains("fails its payload checksum"), `${kind}: ${loaded.code} ${loaded.log}`.slice(0, 600);
	}
}

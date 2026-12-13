// A lowered unit a build finds torn, corrupted or half-written is a counted miss: the module is transformed
// again, the build's C equals a build with no units, and nothing throws. The same damage to a whole-program
// unit (MSC_LOWER_UNITS_MODE=load), or a unit missing or written for another source, is a miss of the whole set
// named on the `lowered:` line, after which every module is transformed and the C equals a build with no units.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir, exists } from "std/fs";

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

// A stored unit keeps its node rows in a file of their own, named by the digest its head records, read and
// checked only when a tree of the unit is decoded. Reuse mode, one store shared by the tests below: a test
// that damages a file leaves the store whole again, because the build it runs rewrites what it found bad.
const REUSE_ENV = ["MSC_LOWER_UNITS_LIST", "MSC_LOWER_A", "MSC_LOWER_A_PROBE", "MSC_LOWER_A_REUSE", "MSC_UNIT_BUILD", "MSC_LOWER_EMITTED", "MSC_LOWER_EMITTED_REUSE"];
const REUSE_FILES: string[][] = [
	["b.ms", "export function twice(n: int32): int32 { return n * 2; }\n"],
	["c.ms", "export function label(n: int32): string { return `n=${n}`; }\n"],
	["main.ms", "import { twice } from \"./b\";\nimport { label } from \"./c\";\nconsole.log(label(twice(21)));\n"],
];

class Reuse {
	dir: string = "";
	units: string = "";
	stem: string = "";
	cold: string = "";
	leaf: Run = new Run();
	leafRead: int64 = 0;
	leafNodes: int64 = 0;
	steady: string = "";
	otherT: string = "";
	otherA: string = "";
}

function reuseBuild(dir: string, units: string, extra: string[][]): Run {
	removeAll(`${dir}/out`);
	removeAll(`${dir}/flows.tsv`);
	env.delete("MSC_NO_GLOBAL_CACHE");
	env.set("MSC_GLOBAL_CACHE_DIR", `${BASE}/reuseGlobal`);
	env.set("MSC_CACHE_DIR", `${BASE}/reuseCache`);
	env.set("MSC_LOWER_UNITS", units);
	env.set("MSC_LOWER_UNITS_MODE", "rw");
	env.set("MSC_FLOWS", `${dir}/flows.tsv`);
	for (const k of REUSE_ENV) env.set(k, "1");
	for (const e of extra) env.set(e[0], e[1]);
	const r = execFileResult(msc, ["build", "main.ms", "--force", "--emit=c", "--time"], dir);
	for (const k of REUSE_ENV) env.delete(k);
	for (const e of extra) env.delete(e[0]);
	env.delete("MSC_FLOWS");
	env.delete("MSC_GLOBAL_CACHE_DIR");
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	const out = new Run();
	out.code = r.exitCode;
	out.log = `${r.output}${r.errorOutput}`;
	if (r.exitCode == 0) out.c = cText(dir);
	return out;
}

function flowCount(dir: string, name: string): int64 {
	for (const line of read(`${dir}/flows.tsv`).split("\n")) {
		const cols = line.split("\t");
		if (cols.length == 4 && cols[1] == name && cols[2] == "count") return parseInt(cols[3]);
	}
	return 0;
}

function lastLine(log: string, head: string): string {
	let found = "";
	for (const l of log.split("\n")) if (l.trim().startsWith(head)) found = l;
	return found;
}

function dirBytes(dir: string, exts: string[]): int64 {
	let total: int64 = 0;
	for (const n of readDir(dir)) if (exts.some((e: string): boolean => n.endsWith(e))) total += read(`${dir}/${n}`).length;
	return total;
}

function need(ok: boolean, why: string): void {
	if (!ok) throw new Error(why);
}

let reuseFixture: Reuse | null = null;

function reuse(): Reuse {
	if (reuseFixture != null) return reuseFixture!;
	const f = new Reuse();
	f.dir = `${BASE}/reuse`;
	removeAll(f.dir);
	removeAll(`${BASE}/reuseGlobal`);
	ensureDir(f.dir);
	for (const file of REUSE_FILES) writeFile(`${f.dir}/${file[0]}`, file[1]);
	f.units = `${f.dir}/units`;
	const seeded = reuseBuild(f.dir, f.units, []);
	need(seeded.code == 0, seeded.log.slice(0, 600));
	writeFile(`${f.dir}/b.ms`, "export function twice(n: int32): int32 { const k = 2; return n * k; }\n");
	f.leaf = reuseBuild(f.dir, f.units, []);
	need(f.leaf.code == 0, f.leaf.log.slice(0, 600));
	f.leafRead = flowCount(f.dir, "t.file.bytes") + flowCount(f.dir, "a.file.bytes") + flowCount(f.dir, "am.file.bytes");
	f.leafNodes = flowCount(f.dir, "n.file.bytes");
	const coldBuild = reuseBuild(f.dir, `${f.dir}/coldUnits`, []);
	need(coldBuild.code == 0, coldBuild.log.slice(0, 600));
	f.cold = coldBuild.c;
	need(f.leaf.c == f.cold, "an edit build over stored units differs from a build with none, in the same mode");
	const head = unitOf(f.units, "/main.ms", ".lt");
	need(head != "", "no stage-T unit of main.ms was written");
	f.stem = head.slice(0, head.length - 3);
	const other = unitOf(f.units, "/c.ms", ".lt");
	need(other != "", "no stage-T unit of c.ms was written");
	f.otherT = nodeFileOf(other);
	f.otherA = nodeFileOf(`${other.slice(0, other.length - 3)}.a`);
	const steady = reuseBuild(f.dir, f.units, []);
	f.steady = loadedOf(lastLine(steady.log, "lowered:"));
	need(f.steady != "", steady.log.slice(0, 600));
	reuseFixture = f;
	return f;
}

function loadedOf(line: string): string {
	const at = line.indexOf("loaded=");
	return at < 0 ? "" : line.slice(at, line.indexOf(" ", at));
}

function nodeFileOf(unit: string): string {
	for (const line of read(unit).split("\n")) {
		if (!line.startsWith("V\t")) continue;
		const cols = line.split("\t");
		return `${unit.slice(0, unit.lastIndexOf("/"))}/${cols[cols.length - 1]}.ln`;
	}
	return "";
}

function damageNode(kind: string, file: string, other: string): void {
	if (kind == "missing") removeAll(file);
	else if (kind == "swapped") writeFile(file, read(other));
	else writeFile(file, damage(kind, read(file)));
}

const NODE_KINDS = ["flip a byte", "truncate half", "missing", "swapped"];

test "a reuse-mode edit build reads under half of its unit bytes and no node file" {
	const f = reuse();
	assert f.leafNodes == 0, "a node file was read";
	assert f.leafRead > 0, "no unit bytes were counted";
	const stored = dirBytes(f.units, [".lt", ".a", ".am", ".ln"]);
	assert f.leafRead * 2 < stored, `${f.leafRead} bytes read of ${stored} stored`;
}

// Deleting the stored C record of main.ms makes its emit decode the tree of its analysed unit; deleting its
// analysed unit leaves its stage-T unit to be decoded when the module is analysed again.
function decodeTrigger(f: Reuse, which: string): void {
	removeAll(`${f.stem}.e`);
	if (which == "T") {
		removeAll(`${f.stem}.a`);
		removeAll(`${f.stem}.am`);
	}
}

test "a tree decoded from a stored unit reads its node file and the C equals a cold build" {
	const f = reuse();
	for (const which of ["A", "T"]) {
		decodeTrigger(f, which);
		const run = reuseBuild(f.dir, f.units, []);
		assert run.code == 0, run.log.slice(0, 600);
		assert flowCount(f.dir, "n.file.bytes") > 0, `${which}: no node file was read`;
		assert lastLine(run.log, "lowered:").contains("restarted=0"), `${which}: ${lastLine(run.log, "lowered:")}`;
		assert run.c == f.cold, `${which}: the C differs from a build with no units`;
	}
}

function restartAfter(f: Reuse, which: string, kind: string, healed: boolean): string {
	decodeTrigger(f, which);
	const node = nodeFileOf(`${f.stem}.${which == "A" ? "a" : "lt"}`);
	need(node != "", `${which}: the unit names no node file`);
	damageNode(kind, node, which == "A" ? f.otherA : f.otherT);
	const run = reuseBuild(f.dir, f.units, []);
	if (run.code != 0) return `${which} ${kind}: ${run.log}`.slice(0, 600);
	if (run.c != f.cold) return `${which} ${kind}: the C differs from a build with no units`;
	const line = lastLine(run.log, which == "A" ? "analysed-reused:" : "lowered:");
	if (!line.contains("restarted=1")) return `${which} ${kind}: ${line}`;
	if (run.log.split("building again with node rows").length != 2) return `${which} ${kind}: the build did not start again exactly once`;
	if (!exists(node)) return `${which} ${kind}: the unit's node file was not written again`;
	if (!healed) return "";
	const next = reuseBuild(f.dir, f.units, []);
	const nextLine = lastLine(next.log, "lowered:");
	if (next.code != 0 || !nextLine.contains("restarted=0") || !nextLine.contains(f.steady) || next.c != f.cold) return `${which} ${kind}: the build after it: ${nextLine}`;
	return "";
}

test "a node file that fails when a tree of an analysed unit is decoded starts the build once, equals a cold build, and is written again" {
	const f = reuse();
	for (const kind of [NODE_KINDS[0], NODE_KINDS[1]]) {
		const problem = restartAfter(f, "A", kind, kind == NODE_KINDS[0]);
		assert problem == "", problem;
	}
}

test "a node file that fails when a tree of a stage-T unit is decoded starts the build once, equals a cold build, and is written again" {
	const f = reuse();
	for (const kind of [NODE_KINDS[2], NODE_KINDS[3]]) {
		const problem = restartAfter(f, "T", kind, kind == NODE_KINDS[2]);
		assert problem == "", problem;
	}
}

// Two builds cover the four kinds on both units: the stage-T node file takes the first kind of a pair and the analysed one the second.
const KIND_PAIRS = [[NODE_KINDS[0], NODE_KINDS[2]], [NODE_KINDS[1], NODE_KINDS[3]]];

test "a damaged node file of a unit whose tree is never decoded is never read: the build hits and equals cold, and a verify build names the miss" {
	const f = reuse();
	const nodes = [nodeFileOf(`${f.stem}.lt`), nodeFileOf(`${f.stem}.a`)];
	const keep = [read(nodes[0]), read(nodes[1])];
	for (const pair of KIND_PAIRS) {
		damageNode(pair[0], nodes[0], f.otherT);
		damageNode(pair[1], nodes[1], f.otherA);
		const run = reuseBuild(f.dir, f.units, []);
		assert run.code == 0, `${pair[0]}, ${pair[1]}: ${run.log}`.slice(0, 600);
		assert run.c == f.cold, `${pair[0]}, ${pair[1]}: the C differs from a build with no units`;
		assert lastLine(run.log, "lowered:").contains("restarted=0") && !run.log.contains("building again"), `${pair[0]}, ${pair[1]}: ${lastLine(run.log, "lowered:")}`;
		assert flowCount(f.dir, "n.file.bytes") == 0, `${pair[0]}, ${pair[1]}: a node file was read`;
		for (let i = 0; i < nodes.length; i += 1) writeFile(nodes[i], keep[i]);
	}
	damageNode("flip a byte", nodes[1], f.otherA);
	const verify = reuseBuild(f.dir, f.units, [["MSC_IC_VERIFY", "1"]]);
	assert verify.log.contains("main.ms (unit unreadable: node rows payload checksum)"), verify.log.slice(0, 800);
	writeFile(nodes[1], keep[1]);
}

test "with node files read at plan time a damaged one is a counted miss of its module, no restart" {
	const f = reuse();
	for (const pair of KIND_PAIRS) {
		const nodes = [nodeFileOf(`${f.stem}.lt`), nodeFileOf(`${f.stem}.a`)];
		damageNode(pair[0], nodes[0], f.otherT);
		damageNode(pair[1], nodes[1], f.otherA);
		const run = reuseBuild(f.dir, f.units, [["MSC_LOWER_NODES_EAGER", "1"]]);
		assert run.code == 0, `${pair[0]}, ${pair[1]}: ${run.log}`.slice(0, 600);
		assert run.c == f.cold, `${pair[0]}, ${pair[1]}: the C differs from a build with no units`;
		assert lastLine(run.log, "lowered:").contains("restarted=0") && !run.log.contains("building again"), `${pair[0]}, ${pair[1]}: ${lastLine(run.log, "lowered:")}`;
		assert run.log.contains("main.ms (node rows"), `${pair[0]}, ${pair[1]}: the unit was not a plan-time miss`;
	}
}

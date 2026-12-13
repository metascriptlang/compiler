// A build under MSC_LOWER_UNITS (write or rw) with MSC_LOWER_A_ROUNDTRIP writes a stage-A unit beside the units of
// every module, then reads every unit among the units alone: each name must resolve to a module's own
// definition, the units must link, and each must write the bytes it was read from. The unit changes no emitted C, and a
// file that is missing, foreign, cut short or altered is a reason, never a crash.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";
import { probeLoweredA, decodeLoweredA, STANDING_KINDS, AProbe, AReuse, lateCheckAnalysedReuse, finishAnalysedReuse } from "../../compiler/transam/loweredA";
import { makeSymbol } from "../../checker/symbol";
import { SymbolKind } from "../../ast/node";
import { noneType } from "../../checker/types";
import { homeSym } from "../../checker/rowCodec";
import { LoweredGuard, LoweredHomes, loweredTextId, itemIdentityNow } from "../../compiler/transam/lowered";
import { createContext } from "../../checker/context";
import { setModuleNameRoots } from "../../codegen/c/names";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	files: string[] = [];
	texts: string[] = [];
}

function filesUnder(dir: string, prefix: string, out: Built): void {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			filesUnder(`${dir}/${name.replace("/", "")}`, `${prefix}${name}`, out);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (!text.ok) continue;
		out.files.push(`${prefix}${name}`);
		out.texts.push(text.value);
	}
}

function build(dir: string, mode: string): Built {
	removeAll(`${dir}/out`);
	removeAll(`${dir}/units`);
	removeAll(`${dir}/reads`);
	if (mode != "") {
		env.set("MSC_LOWER_UNITS", `${dir}/units`);
		env.set("MSC_LOWER_UNITS_MODE", mode);
		env.set("MSC_LOWER_READS", `${dir}/reads`);
		env.set("MSC_LOWER_A_ROUNDTRIP", "1");
	}
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog", "--time"], dir);
	env.set("MSC_LOWER_UNITS", "");
	env.set("MSC_LOWER_UNITS_MODE", "");
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_A_ROUNDTRIP", "");
	const out = new Built();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`;
	if (out.ok) filesUnder(`${dir}/out`, "", out);
	return out;
}

function firstDifference(a: Built, b: Built): string {
	if (!a.ok || !b.ok) return `build failed: ${a.ok ? "" : a.log} ${b.ok ? "" : b.log}`.substring(0, 1500);
	if (a.files.length != b.files.length) return `${a.files.length} C files without the flag, ${b.files.length} with it`;
	for (let i = 0; i < a.files.length; i += 1) {
		if (a.files[i] != b.files[i]) return `file ${a.files[i]} against ${b.files[i]}`;
		if (a.texts[i] != b.texts[i]) return `${a.files[i]} differs`;
	}
	return "";
}

function unitFiles(dir: string, ext: string): string[] {
	return readDir(`${dir}/units`).filter((f: string): boolean => f.endsWith(ext));
}

function oracleModules(dir: string): number {
	let n = 0;
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
		if (text.ok) n += text.value.split("\n").filter((l: string): boolean => l != "").length;
	}
	return n;
}

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/loweredAUnits/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function checked(dir: string): string {
	const plain = build(dir, "");
	if (!plain.ok) return `plain build failed: ${plain.log}`.substring(0, 1500);
	for (const mode of ["write", "rw"]) {
		const a = build(dir, mode);
		const moved = firstDifference(plain, a);
		if (moved != "") return `${mode}: ${moved}`;
		if (!a.log.includes("units linked among themselves, 0 unresolved names")) return `${mode}: no unit was linked among the units: ${a.log}`.substring(0, 1500);
		const wrote = unitFiles(dir, ".a").length;
		const modules = oracleModules(dir);
		if (wrote == 0 || wrote != modules) return `${mode}: ${wrote} stage-A units for ${modules} modules`;
	}
	return "";
}

const HOOK_FILES = [
	["bag.ms", `export class Bag<T> {
	n: T;
	constructor(n: T) { this.n = n; }
	onDestroy(): void { console.log("bye"); }
}
`],
	["other.ms", `import { Bag } from "./bag";
export function useOther(): int32 {
	const b = new Bag<int32>(4);
	return b.n;
}
`],
	["main.ms", `import { Bag } from "./bag";
import { useOther } from "./other";
function use(): int32 {
	const b = new Bag<int32>(3);
	return b.n;
}
console.log(use(), useOther());
`]];

// The tests that only read the units a write build of HOOK_FILES made share that one build; none of them changes a unit.
let hookDir = "";
let hookBuilt: Built | null = null;
function hookWritten(): Built {
	if (hookBuilt == null) {
		hookDir = project("hookWritten", HOOK_FILES);
		hookBuilt = build(hookDir, "write");
	}
	return hookBuilt!;
}

const CALLBACK_FILES = [
	["a.ms", `let saved: ((s: string) => int32) | null = null;
export function each(xs: string[], fn: (s: string) => int32): int32 {
	saved = fn;
	let n: int32 = 0;
	for (const x of xs) n += fn(x);
	return n;
}
export function again(): int32 {
	return saved == null ? -1 : saved!("zz");
}
`],
	["main.ms", `import { each, again } from "./a";
function run(): int32 {
	let total: int32 = 0;
	const n = each(["a", "bb"], (s: string): int32 => {
		total += 1;
		return s.length;
	});
	return n + total;
}
console.log(\`\${run()} \${again()}\`);
`]];

test "a stage-A unit of every module of two modules reads back and the C is unchanged" {
	const moved = checked(project("plain", [
		["lib.ms", "export function twice(n: int32): int32 { return n * 2; }\n"],
		["main.ms", "import { twice } from \"./lib\";\nconsole.log(twice(4));\n"]]));
	assert moved == "", moved;
}

test "a tree that holds a hook routine of a generic instance another module minted reads back" {
	const moved = checked(project("hook", HOOK_FILES));
	assert moved == "", moved;
}

test "a tree that holds the clone of a callback reader another module declares reads back" {
	const moved = checked(project("callback", CALLBACK_FILES));
	assert moved == "", moved;
}

const CLONE_FILES = [
	["lib.ms", `export class Tree { v: int32 = 0; kids: Tree[] = []; }
export function forEachKid(t: Tree, cb: (k: Tree) => void): void {
	for (let i = 0; i < t.kids.length; i++) cb(t.kids[i]);
}
`],
	["main.ms", `import { Tree, forEachKid } from "./lib";
const root = new Tree();
for (let i = 0; i < 3; i++) root.kids.push(new Tree());
let s: int32 = 0;
forEachKid(root, (k: Tree): void => { s += k.v; });
console.log(s);
`]];

test "a tree that calls the clone a callee's preparation made for a reader reads back among the units" {
	const moved = checked(project("clone", CLONE_FILES));
	assert moved == "", moved;
}

function headLines(text: string, count: number): string[] {
	const out: string[] = [];
	let at = 0;
	while (out.length < count) {
		const stop = text.indexOf("\n", at);
		if (stop < 0) break;
		out.push(text.substring(at, stop));
		at = stop + 1;
	}
	return out;
}

function guardOf(text: string): LoweredGuard {
	const guard = new LoweredGuard();
	for (const line of headLines(text, 7)) {
		const f = line.split("\t");
		if (f[0] != "G") continue;
		if (f[1] == "source") guard.source = f[2];
		else if (f[1] == "config") guard.config = f[2].replaceAll("\\n", "\n");
		else if (f[1] == "compiler") guard.compiler = f[2].replaceAll("\\n", "\n");
		else if (f[1] == "key") guard.key = f[2];
	}
	return guard;
}

test "a stage-A unit that is missing, foreign, cut short or altered is a reason" {
	const dir = project("probe", [
		["lib.ms", "export function twice(n: int32): int32 { return n * 2; }\n"],
		["main.ms", "import { twice } from \"./lib\";\nconsole.log(twice(4));\n"]]);
	const built = build(dir, "write");
	assert built.ok, built.log;
	const names = unitFiles(dir, ".a");
	assert names.length >= 2, `${names.length} units`;
	let found = false;
	for (const name of names.slice(0, 3)) {
		const path = `${dir}/units/${name}`;
		const read = readFile(path);
		assert read.ok, `${name} unreadable`;
		const whole = read.ok ? read.value : "";
		const modPath = whole.split("\n")[1].substring(2);
		const guard = guardOf(whole);
		assert guard.key != "" && guard.source != "", `${name}: guard not read`;
		const good = probeLoweredA(`${dir}/units`, modPath, guard);
		assert good.reason == "" && good.body != "", `${name}: ${good.reason}`;
		const rows = probeLoweredA(`${dir}/units`, modPath, guard, true);
		assert rows.reason == "" && rows.body == "", `${name}: the rows file alone reads, without the tree: ${rows.reason}`;
		assert rows.headId == good.headId && rows.reads.join("\n") == good.reads.join("\n") && rows.owners.length == good.owners.length && rows.items.length == good.items.length, `${name}: the rows file holds the rows of the unit`;
		const standing = good.facts.filter((list: string[]): boolean => STANDING_KINDS.includes(list[0])).map((list: string[]): string => list.join("\t"));
		assert good.facts.length > standing.length && rows.facts.map((list: string[]): string => list.join("\t")).join("\n") == standing.join("\n"), `${name}: the rows file the decision reads holds only the fact lists of the passes it stands in for: ${good.facts.length} in the whole file, ${standing.length} standing, ${rows.facts.length} in the rows file`;
		const other = new LoweredGuard();
		other.source = guard.source;
		other.config = `${guard.config}x`;
		other.compiler = guard.compiler;
		other.key = guard.key;
		assert probeLoweredA(`${dir}/units`, modPath, other).reason == "config", "foreign config is a reason";
		const moved = new LoweredGuard();
		moved.source = guard.source;
		moved.config = guard.config;
		moved.compiler = guard.compiler;
		moved.key = `${guard.key.substring(0, 8)}00${guard.key.substring(10)}`;
		assert probeLoweredA(`${dir}/units`, modPath, moved).reason == "no unit", "another key finds no unit";
		writeFile(path, whole.substring(0, whole.length - 40));
		assert probeLoweredA(`${dir}/units`, modPath, guard).reason == "payload checksum", "a cut file fails its payload checksum";
		writeFile(path, `${whole.substring(0, whole.length - 3)}zzz`);
		assert probeLoweredA(`${dir}/units`, modPath, guard).reason == "payload checksum", "an altered file fails its payload checksum";
		writeFile(path, whole.substring(0, whole.indexOf("\nR\t") + 1));
		assert probeLoweredA(`${dir}/units`, modPath, guard).reason == "payload checksum", "a file with no body fails its payload checksum";
		writeFile(path, "");
		assert probeLoweredA(`${dir}/units`, modPath, guard).reason == "payload checksum", "an empty file fails its payload checksum";
		writeFile(`${path}m`, `${whole.substring(0, whole.length - 3)}zzz`);
		assert probeLoweredA(`${dir}/units`, modPath, guard, true).reason == "payload checksum", "an altered rows file fails its payload checksum";
		writeFile(`${path}m`, whole);
		assert probeLoweredA(`${dir}/units`, modPath, guard, true).reason == "torn", "a rows file that holds the tree is torn";
		found = true;
	}
	assert found, "a unit was probed";
}

class UnitAt {
	path: string = "";
	probe: AProbe = new AProbe();
}

function unitsIn(dir: string): UnitAt[] {
	const out: UnitAt[] = [];
	for (const name of unitFiles(dir, ".a")) {
		const whole = readFile(`${dir}/units/${name}`);
		if (!whole.ok) continue;
		const at = new UnitAt();
		at.path = headLines(whole.value, 2)[1].substring(2);
		at.probe = probeLoweredA(`${dir}/units`, at.path, guardOf(whole.value));
		out.push(at);
	}
	return out;
}

function unitOf(units: UnitAt[], path: string): UnitAt | null {
	for (const u of units) if (u.path == path) return u;
	return null;
}

function inProject(u: UnitAt, dir: string): boolean {
	return u.path.includes(`${dir.substring(root.length + 1)}/`);
}

function claimOwner(u: UnitAt): string {
	for (const it of u.probe.items) if (it[0] == "c") return it[1].substring(1, it[1].lastIndexOf("#"));
	return "";
}

test "a unit lists each module whose items it names, and an item row with the identity it depended on for each" {
	const built = hookWritten();
	const dir = hookDir;
	assert built.ok, built.log;
	const units = unitsIn(dir);
	let claimed = 0;
	let keyed = 0;
	for (const u of units) {
		assert u.probe.reason == "", `${u.path}: ${u.probe.reason}`;
		for (const o of u.probe.owners) {
			assert o[0] != u.path, `${u.path} lists itself as an owner`;
			assert o[1] != "", `${u.path} lists ${o[0]} with no key of its own`;
		}
		for (const it of u.probe.items) {
			assert it[1] != "" && it[2] != "", `${u.path} has an item with no name or identity`;
			if (it[0] == "c") {
				claimed += 1;
				const owner = it[1].substring(1, it[1].lastIndexOf("#"));
				assert u.probe.owners.some((o: string[]): boolean => o[0] == owner), `${u.path} names ${it[1]} and does not list ${owner}`;
				const held = unitOf(units, owner);
				assert held != null && held!.probe.reason == "", `${u.path} names ${it[1]} of ${owner}, which has no unit`;
			} else {
				assert it[0] == "k", `${u.path} has an item of kind ${it[0]}`;
				keyed += 1;
			}
		}
	}
	assert claimed > 0, "no unit names a claim of another module";
	assert keyed > 0, "no unit names a symbol of another module by its key";
	let main: UnitAt | null = null;
	for (const u of units) if (inProject(u, dir) && u.path.endsWith("/main.ms")) main = u;
	assert main != null && claimOwner(main!) != "", "main.ms names no claim of the module that minted the instance and its hook";
}

test "no symbol that has an identity of its own is held in full by two units" {
	const built = hookWritten();
	const dir = hookDir;
	assert built.ok, built.log;
	const holder = new HashMap<string, string>();
	let rows = 0;
	for (const u of unitsIn(dir)) {
		if (!inProject(u, dir)) continue;
		for (const line of u.probe.body.split("\n")) {
			if (!line.startsWith("S\t")) continue;
			const c = line.split("\t");
			assert c.length == 46, `${u.path}: a symbol row of ${c.length} columns`;
			if (c[39] == "0") continue;
			rows += 1;
			const id = `${c[38]}:${c[39]}`;
			const held = holder.get(id);
			assert held == null || held == u.path, `${c[14]} (${id}) is held in full by ${held} and by ${u.path}`;
			holder.set(id, u.path);
		}
	}
	assert rows > 0, "no unit holds a symbol with an identity";
}

test "a unit whose owner is not in the build is refused by name" {
	const built = hookWritten();
	const dir = hookDir;
	assert built.ok, built.log;
	setModuleNameRoots({ compiler: root, packages: "", project: root, uniqueNames: new HashMap<string, string>() });
	let tried = 0;
	for (const u of unitsIn(dir)) {
		const owner = claimOwner(u);
		if (owner == "" || !inProject(u, dir)) continue;
		tried += 1;
		let message = "";
		try {
			decodeLoweredA(u.probe, u.path, createContext(), new LoweredHomes());
		} catch (e) {
			message = (e as Error).message;
		}
		assert message.startsWith(`internal: stage-A unit of ${u.path} refers to `) && message.includes(owner) && message.endsWith(", which this build does not have"), `a pinned owner that is absent: ${message}`;
		const named = new AProbe();
		named.body = u.probe.body;
		for (const o of u.probe.owners) named.owners.push([o[0], o[1]]);
		message = "";
		try {
			decodeLoweredA(named, u.path, createContext(), new LoweredHomes());
		} catch (e) {
			message = (e as Error).message;
		}
		assert message.startsWith(`internal: stage-A unit of ${u.path} refers to `) && message.includes(" of ") && message.endsWith(", which this build does not have"), `a name that is absent: ${message}`;
		assert !message.includes("a module it does not list"), `the owner of the missing name is not found: ${message}`;
	}
	assert tried > 0, "no unit names a claim of another module";
}

test "a candidate that names an item with another identity than it was stored with, or one that is absent, is a late miss and is never listed green" {
	setModuleNameRoots({ compiler: root, packages: "", project: root, uniqueNames: new HashMap<string, string>() });
	const reg = new LoweredHomes();
	const sym = makeSymbol("f", SymbolKind.Function, noneType(), false);
	sym.modulePath = `${root}/owner.ms`;
	assert reg.homes.homeSym("f.0.owner", sym);
	const now = itemIdentityNow(reg, "k", "f.0.owner");
	assert now != "";
	assert itemIdentityNow(reg, "k", "g.0.owner") == "";
	const r = new AReuse();
	const names = ["same.ms", "other.ms", "absent.ms", "above.ms"];
	r.candidates = names;
	r.items.set("same.ms", [["k", "f.0.owner", now]]);
	r.items.set("other.ms", [["k", "f.0.owner", "0000000000000000_1"]]);
	r.items.set("absent.ms", [["k", "g.0.owner", now]]);
	r.items.set("above.ms", []);
	r.producers.set("same.ms", []);
	r.producers.set("other.ms", []);
	r.producers.set("absent.ms", []);
	r.producers.set("above.ms", ["other.ms"]);
	for (const n of names) r.green.set(n, "d");
	lateCheckAnalysedReuse(r, reg);
	finishAnalysedReuse(r, false, false);
	assert r.finalListing.includes("analysed reuse: green same.ms"), r.finalListing.join("\n");
	for (const n of ["other.ms", "absent.ms", "above.ms"]) {
		assert !r.finalListing.includes(`analysed reuse: green ${n}`), `${n} is listed green`;
		assert !r.green.has(n), `${n} stays in the green set`;
		assert r.late.has(n), `${n} has no late miss`;
	}
	assert r.late.get("absent.ms")!.includes("now absent"), r.late.get("absent.ms")!;
	assert r.late.get("other.ms")!.includes("stored 0000000000000000_1, now "), r.late.get("other.ms")!;
	assert r.late.get("above.ms")!.includes("other.ms"), r.late.get("above.ms")!;
	assert r.reasons.get("late miss") == 3;
}

// A stage-A unit written with MSC_LOWER_A and no MSC_LOWER_READS holds every read of another module's fact that its
// module's analysis took, the same rows the oracle records, and the build's C is the C of a build without the unit.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	c: string[] = [];
	units: string[][] = [];
}

function cFiles(dir: string, prefix: string, out: string[]): void {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			cFiles(`${dir}/${name.replace("/", "")}`, `${prefix}${name}`, out);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) out.push(`${prefix}${name}\n${text.value}`);
	}
}

// mode "" is a plain build, "a" writes the units with MSC_LOWER_A, "oracle" writes them with the oracle and the read-back check.
function build(dir: string, mode: string): Built {
	removeAll(`${dir}/out`);
	removeAll(`${dir}/units`);
	removeAll(`${dir}/reads`);
	if (mode != "") {
		env.set("MSC_LOWER_UNITS", `${dir}/units`);
		env.set("MSC_LOWER_UNITS_MODE", "write");
	}
	if (mode == "a") env.set("MSC_LOWER_A", "1");
	if (mode == "oracle") {
		env.set("MSC_LOWER_READS", `${dir}/reads`);
		env.set("MSC_LOWER_A_ROUNDTRIP", "1");
	}
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	for (const name of ["MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_A", "MSC_LOWER_READS", "MSC_LOWER_A_ROUNDTRIP"]) env.set(name, "");
	const out = new Built();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`.substring(0, 1500);
	if (!out.ok) return out;
	cFiles(`${dir}/out`, "", out.c);
	if (mode != "") {
		for (const name of readDir(`${dir}/units`)) {
			if (!name.endsWith(".a")) continue;
			const text = readFile(`${dir}/units/${name}`);
			if (!text.ok) continue;
			const lines = text.value.split("\n");
			out.units.push([lines[1], lines.filter((l: string): boolean => l.startsWith("R\t") || l.startsWith("Q\t")).join("\n")]);
		}
	}
	return out;
}

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/loweredAReads/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function readsOf(b: Built, file: string): string {
	for (const u of b.units) if (u[0].endsWith(file)) return u[1];
	return "";
}

const BUMP_FILES = [
	["lib.ms", `export class Box { n: int32 = 0; }
let total: int32 = 0;
export function bump(b: Box): int32 {
	total += b.n;
	return total;
}
`],
	["main.ms", `import { Box, bump } from "./lib";
const b = new Box();
b.n = 3;
console.log(bump(b));
`]];

const RAISE_FILES = [
	["lib.ms", `export function mayFail(n: int32): int32 {
	if (n > 2) throw new Error("big");
	return n;
}
`],
	["main.ms", `import { mayFail } from "./lib";
function run(n: int32): int32 {
	try {
		return mayFail(n);
	} catch (e) {
		return -1;
	}
}
console.log(run(1), run(5));
`]];

const CALLBACK_FILES = [
	["a.ms", `let saved: ((s: string) => int32) | null = null;
export function each(xs: string[], fn: (s: string) => int32): int32 {
	saved = fn;
	let n: int32 = 0;
	for (const x of xs) n += fn(x);
	return n;
}
`],
	["main.ms", `import { each } from "./a";
function run(): int32 {
	let total: int32 = 0;
	const n = each(["a", "bb"], (s: string): int32 => {
		total += 1;
		return s.length;
	});
	return n + total;
}
console.log(run());
`]];

test "the unit of a module that calls a library routine holds the routine's write summary and body" {
	const dir = project("bump", BUMP_FILES);
	const built = build(dir, "a");
	assert built.ok, built.log;
	const reads = readsOf(built, "main.ms");
	assert reads.includes("R\twriteSummary\t0:bump."), reads;
	assert reads.includes("R\twriteBody\tbump."), reads;
	assert reads.includes("R\tsinkFormals\tbump."), reads;
	assert !readsOf(built, "lib.ms").includes("R\twriteSummary\t0:bump."), "a module does not record the facts it produced itself";
}

function withoutIds(text: string): string {
	let out = "";
	let i = 0;
	while (i < text.length) {
		const c = text.charAt(i);
		out += c;
		i += 1;
		if (c != "@") continue;
		while (i < text.length && text.charCodeAt(i) >= 48 && text.charCodeAt(i) <= 57) i += 1;
	}
	return out;
}

function sameReads(name: string, files: string[][]): string {
	const dir = project(name, files);
	const alone = build(dir, "a");
	if (!alone.ok) return `${name}: ${alone.log}`;
	const checked = build(dir, "oracle");
	if (!checked.ok) return `${name}: ${checked.log}`;
	if (alone.units.length == 0 || alone.units.length != checked.units.length) return `${name}: ${alone.units.length} units against ${checked.units.length}`;
	for (const u of alone.units) {
		const held = withoutIds(readsOf(checked, u[0])).split("\n");
		for (const row of withoutIds(u[1]).split("\n")) if (!held.includes(row)) return `${name}: ${u[0]} holds '${row}', which the oracle's build does not`;
	}
	return "";
}

test "the reads a unit holds without the oracle are reads the oracle records, and its check finds no difference" {
	for (const found of [sameReads("bump", BUMP_FILES), sameReads("raise", RAISE_FILES), sameReads("callback", CALLBACK_FILES)]) assert found == "", found;
}

test "the C of a build that writes units with MSC_LOWER_A is the C of a plain build" {
	const dir = project("c", BUMP_FILES);
	const plain = build(dir, "");
	const written = build(dir, "a");
	assert plain.ok && written.ok, `${plain.log} ${written.log}`;
	assert plain.c.length == written.c.length, `${plain.c.length} C files against ${written.c.length}`;
	for (let i = 0; i < plain.c.length; i += 1) assert plain.c[i] == written.c[i], `C file ${i} differs`;
}

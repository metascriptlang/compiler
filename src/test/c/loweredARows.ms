// A build with MSC_LOWER_A and no oracle collects the rows each whole-program pass takes from every module, a stage-A unit
// stores them (the passes that run after the unit is written, beside it), and they are the rows the oracle records for the
// same build. A build without the flag collects nothing.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";
import { probeLoweredA, probeLoweredALate, LATE_FACT_KINDS } from "../../compiler/transam/loweredA";
import { LoweredGuard } from "../../compiler/transam/lowered";
import { lowerDigest } from "../../compiler/transam/lowerReads";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const FILES = [
	["lib.ms", `export class Box {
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
export function mayThrow(n: int32): int32 {
	if (n < 0) throw new Error("neg");
	return n;
}
`],
	["main.ms", `import { Box, keep, twice, fill, mayThrow } from "./lib";
const b = new Box();
fill(b, "x");
keep((s: string): int32 => s.length + b.n);
console.log(twice(4), mayThrow(3));
`]];

function project(name: string): string {
	const dir = `${root}/out/loweredARows/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of FILES) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function build(dir: string, vars: string[][]): string {
	for (const v of vars) env.set(v[0], v[1]);
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	for (const v of vars) env.set(v[0], "");
	return r.exitCode == 0 ? "" : `${r.output}${r.errorOutput}`.substring(0, 1500);
}

function guardOf(text: string): LoweredGuard {
	const guard = new LoweredGuard();
	for (const line of text.split("\n").slice(0, 7)) {
		const f = line.split("\t");
		if (f[0] != "G") continue;
		if (f[1] == "source") guard.source = f[2];
		else if (f[1] == "config") guard.config = f[2].replaceAll("\\n", "\n");
		else if (f[1] == "compiler") guard.compiler = f[2].replaceAll("\\n", "\n");
		else if (f[1] == "key") guard.key = f[2];
	}
	return guard;
}

// A module's path below its project directory, or from `std/` for a std module, as a stored unit names it by its rooted key and the oracle by its absolute path.
function underProject(dir: string, modPath: string): string {
	const rel = `${dir.substring(root.length + 1)}/`;
	const at = modPath.lastIndexOf(rel);
	if (at >= 0) return modPath.substring(at + rel.length);
	const std = modPath.lastIndexOf("/std/");
	return std >= 0 ? modPath.substring(std + 1) : modPath;
}

// The digest of every (pass, unit) the stored units hold, early and late.
function storedDigests(dir: string): HashMap<string, string> {
	const out = new HashMap<string, string>();
	for (const name of readDir(`${dir}/units`)) {
		if (!name.endsWith(".a")) continue;
		const whole = readFile(`${dir}/units/${name}`);
		if (!whole.ok) continue;
		const modPath = whole.value.split("\n")[1].substring(2);
		const guard = guardOf(whole.value);
		const probe = probeLoweredA(`${dir}/units`, modPath, guard);
		if (probe.reason != "") throw new Error(`${name}: ${probe.reason}`);
		for (const list of probe.facts) out.set(`${list[0]}\t${underProject(dir, modPath)}`, lowerDigest(list.slice(1).join("\n")));
		const late: string[][] = [];
		const why = probeLoweredALate(`${dir}/units`, modPath, guard.key, late);
		if (why != "") throw new Error(`${name}: ${why}`);
		for (const list of late) out.set(`${list[0]}\t${underProject(dir, modPath)}`, lowerDigest(list.slice(1).join("\n")));
	}
	return out;
}

function oracleDigests(dir: string): HashMap<string, string> {
	const out = new HashMap<string, string>();
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.facts`);
		if (!text.ok) continue;
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length == 4) out.set(`${f[0]}\t${underProject(dir, f[1])}`, f[3]);
		}
	}
	return out;
}

test "a build with MSC_LOWER_A stores the rows of every pass in each stage-A unit" {
	const dir = project("stored");
	const failed = build(dir, [["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "write"], ["MSC_LOWER_A", "1"], ["MSC_LOWER_A_ROUNDTRIP", "1"]]);
	assert failed == "", failed;
	const stored = storedDigests(dir);
	const kinds = ["raises", "raisesB", "sinks", "edgeReads", "writtenFields", "writes", "retained", "views", "globals", "reach", "claims"];
	for (const kind of kinds) {
		let held = 0;
		for (const key of stored.keys()) if (key.startsWith(`${kind}\t`)) held += 1;
		assert held >= 2, `${held} units hold '${kind}' rows`;
	}
	assert LATE_FACT_KINDS.includes("claims"), "claims are a late pass";
}

test "the stored rows are the rows the oracle records for the same build" {
	const dir = project("oracle");
	const failed = build(dir, [["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "write"], ["MSC_LOWER_A", "1"]]);
	assert failed == "", failed;
	const failedOracle = build(dir, [["MSC_LOWER_READS", `${dir}/reads`]]);
	assert failedOracle == "", failedOracle;
	const stored = storedDigests(dir);
	const oracle = oracleDigests(dir);
	let compared = 0;
	for (const [key, digest] of stored) {
		const other = oracle.get(key);
		if (other == null) continue;
		compared += 1;
		assert other == digest, `${key.replace("\t", " ")}: stored ${digest}, oracle ${other}`;
	}
	assert compared >= 20, `${compared} rows compared`;
}

test "a build without the flag stores no rows" {
	const dir = project("none");
	const failed = build(dir, [["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "write"]]);
	assert failed == "", failed;
	for (const name of readDir(`${dir}/units`)) assert !name.endsWith(".a") && !name.endsWith(".ar"), `${name} is written without MSC_LOWER_A`;
}

import { execFileResult, ExecFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Arm {
	ok: boolean = false;
	log: string = "";
	emitted: string = "";
	loaded: boolean = false;
	restored: boolean = false;
}

class Scenario {
	dir: string = "";
	cold: Arm = new Arm();
	plainWrite: Arm = new Arm();
	plainLoad: Arm = new Arm();
	segmentWrite: Arm = new Arm();
	plainUnitsUnderSegments: Arm = new Arm();
}

function write(path: string, text: string): void {
	const slash = path.lastIndexOf("/");
	if (slash > 0) ensureDir(path.slice(0, slash));
	if (!writeFile(path, text).ok) throw new Error(`cannot write ${path}`);
}

function read(path: string): string {
	const r = readFile(path);
	return r.ok ? r.value : "";
}

function cFiles(dir: string): string[] {
	const names: string[] = [];
	if (exists(dir)) for (const e of readDir(dir)) if (e.endsWith(".c")) names.push(e);
	names.sort();
	return names;
}

function emittedC(dir: string): string {
	let out = "";
	for (const name of cFiles(dir)) out = `${out}${name}\n${read(`${dir}/${name}`)}\n`;
	return out;
}

function succeeded(r: ExecFileResult): boolean {
	return r.started && r.pipeOk && r.exitCode == 0 && r.signal == 0;
}

function build(dir: string, tag: string, segments: boolean, units: string, mode: string): Arm {
	const work = `${dir}/work-${tag}`;
	removeAll(work);
	ensureDir(work);
	env.delete("MSC_NO_GLOBAL_CACHE");
	env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/global`);
	env.set("MSC_CACHE_DIR", `${dir}/cache-${segments ? "segments" : "plain"}`);
	if (segments) env.set("MSC_SEGMENTS", "1");
	if (units != "") {
		env.set("MSC_LOWER_UNITS", units);
		env.set("MSC_LOWER_UNITS_MODE", mode);
	}
	const r = execFileResult(msc, ["build", `${dir}/src/main.ms`, "--emit=c", "--time", "--output=prog"], work);
	env.delete("MSC_SEGMENTS");
	env.delete("MSC_GLOBAL_CACHE_DIR");
	env.delete("MSC_LOWER_UNITS");
	env.delete("MSC_LOWER_UNITS_MODE");
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	const arm = new Arm();
	arm.log = r.output + r.errorOutput;
	arm.ok = succeeded(r);
	arm.emitted = emittedC(`${work}/out/debug`);
	arm.loaded = arm.log.includes("lowered: loaded=") && !arm.log.includes("lowered: loaded=0 ");
	arm.restored = arm.log.includes("segments: restored=") && !arm.log.includes("segments: restored=0");
	return arm;
}

function scenario(name: string, a: string, b: string): Scenario {
	const dir = `${root}/out/unitCycleLoad/${name}`;
	removeAll(dir);
	write(`${dir}/src/main.ms`, MAIN);
	write(`${dir}/src/a.ms`, a);
	write(`${dir}/src/b.ms`, b);
	const s = new Scenario();
	s.dir = dir;
	s.cold = build(dir, "cold", false, "", "");
	s.plainWrite = build(dir, "plainWrite", false, `${dir}/plain`, "rw");
	s.plainLoad = build(dir, "plainLoad", false, `${dir}/plain`, "rw");
	s.segmentWrite = build(dir, "segmentWrite", true, `${dir}/segments`, "rw");
	s.plainUnitsUnderSegments = build(dir, "plainUnitsUnderSegments", true, `${dir}/plain`, "rw");
	return s;
}

function failure(arm: Arm): string {
	return arm.log.split("\n").filter((l: string): boolean => l.includes("error") || l.includes("internal")).slice(0, 3).join(" | ");
}

function loadsDiffer(s: Scenario): string {
	if (!s.cold.ok || !s.plainWrite.ok || !s.segmentWrite.ok) return `the writing builds failed: ${failure(s.cold)} ${failure(s.plainWrite)} ${failure(s.segmentWrite)}`;
	if (s.cold.emitted == "") return "the cold build emitted no C";
	if (!s.plainLoad.ok || !s.plainLoad.loaded) return `the plain load loaded no unit: ${failure(s.plainLoad)}`;
	if (s.plainLoad.emitted != s.cold.emitted) return `the C of a plain load differs from the cold build (diff -r ${s.dir}/work-cold/out/debug ${s.dir}/work-plainLoad/out/debug)`;
	if (!s.plainUnitsUnderSegments.ok || !s.plainUnitsUnderSegments.loaded || !s.plainUnitsUnderSegments.restored) return `the load under restored segments did not load and restore: ${failure(s.plainUnitsUnderSegments)}`;
	if (s.plainUnitsUnderSegments.emitted != s.cold.emitted) return `the C of a load under restored segments differs from the cold build (diff -r ${s.dir}/work-cold/out/debug ${s.dir}/work-plainUnitsUnderSegments/out/debug)`;
	return "";
}

// Whether the cold build checks the error flag right after storing the constructed object.
function checksAfterConstruction(s: Scenario): boolean {
	const text = s.cold.emitted;
	const at = text.indexOf("(c_1_ = _new1_);");
	if (at < 0) throw new Error(`the cold C of b stores no constructed object: ${s.dir}/work-cold/out/debug`);
	return text.slice(at + 16).trimStart().startsWith("if (MS_UNLIKELY(msErr))");
}

const MAIN = `import { fa } from "./a";
console.log(fa(1));
`;

const FIELD_CLASS = `import { fb } from "./b";
export class CA {
	v: int32 = 1;
}
export function fa(n: int32): int32 {
	return fb(n);
}
`;

const WRITTEN_CLASS = `import { fb } from "./b";
export class CA {
	v: int32;
	constructor() {
		this.v = 1;
	}
}
export function fa(n: int32): int32 {
	return fb(n);
}
`;

const KEEPING_CLASS = `import { fb } from "./b";
export class CA {
	s: string;
	constructor(s: string) {
		this.s = s;
	}
}
export function fa(n: int32): int32 {
	return fb(n);
}
`;

const THROWING_CLASS = `import { fb } from "./b";
export class CA {
	v: int32;
	constructor() {
		this.v = 1;
		if (this.v > 5) throw new Error("x");
	}
}
export function fa(n: int32): int32 {
	return fb(n);
}
`;

const NEW_PLAIN = `import { CA } from "./a";
export function fb(n: int32): int32 {
	const c = new CA();
	return n + c.v;
}
`;

const NEW_KEEPING = `import { CA } from "./a";
export function fb(n: int32): int32 {
	const t = "x".repeat(n + 3);
	const c = new CA(t);
	return c.s.length + t.length;
}
`;

test "a cycle partner checked against the early collection constructs the class's own routine, so units load to the cold build's C" {
	for (const v of [["fieldInit", FIELD_CLASS, NEW_PLAIN], ["written", WRITTEN_CLASS, NEW_PLAIN], ["keepsParam", KEEPING_CLASS, NEW_KEEPING]]) {
		const s = scenario(v[0], v[1], v[2]);
		const problem = loadsDiffer(s);
		assert problem == "", `${v[0]}: ${problem}`;
		assert !checksAfterConstruction(s), `${v[0]}: the cold build checks the error flag after a constructor that cannot raise (${s.dir}/work-cold/out/debug)`;
	}
}

test "a constructor that can throw keeps its check in the cold build and in every load" {
	const s = scenario("throwing", THROWING_CLASS, NEW_PLAIN);
	const problem = loadsDiffer(s);
	assert problem == "", problem;
	assert checksAfterConstruction(s), `the cold build dropped the check after a constructor that can throw (${s.dir}/work-cold/out/debug)`;
}

// A kept session adopts the class from its previous check: a written constructor appears, changes arity, then goes.
test "an adopted class whose constructor gains, changes and loses its written form emits a cold build's C at each step" {
	const dir = `${root}/out/unitCycleLoad/kindChange`;
	removeAll(dir);
	const work = `${dir}/work`;
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	const steps: string[][] = [
		[FIELD_CLASS, NEW_PLAIN],
		[WRITTEN_CLASS, NEW_PLAIN],
		[KEEPING_CLASS, NEW_KEEPING],
		[FIELD_CLASS, NEW_PLAIN],
	];
	let replay = "";
	for (let k = 1; k < steps.length; k += 1) {
		write(`${dir}/steps/${k}/a.ms`, steps[k][0]);
		write(`${dir}/steps/${k}/b.ms`, steps[k][1]);
		replay = `${replay}${dir}/steps/${k}/a.ms a.ms ${dir}/steps/${k}/b.ms b.ms\n`;
	}
	write(`${dir}/replay.txt`, replay);
	write(`${work}/main.ms`, MAIN);
	write(`${work}/a.ms`, steps[0][0]);
	write(`${work}/b.ms`, steps[0][1]);
	env.set("MSC_CACHE_DIR", `${dir}/warmCache`);
	const watched = execFileResult(msc, ["build", "main.ms", "--hcr", `--watch-replay=${dir}/replay.txt`, "--emit=c"], work);
	const log = watched.output + watched.errorOutput;
	assert succeeded(watched) && !log.includes("internal"), `the kept session failed: ${log}`;
	const debug = `${work}/out/debug`;
	for (let k = 0; k < steps.length; k += 1) {
		write(`${work}/a.ms`, steps[k][0]);
		write(`${work}/b.ms`, steps[k][1]);
		env.set("MSC_CACHE_DIR", `${dir}/coldCache${k}`);
		const cold = execFileResult(msc, ["build", "main.ms", "--hcr", "--emit=c"], work);
		assert succeeded(cold), `step ${k + 1}: the cold build failed: ${cold.output}${cold.errorOutput}`;
		const warmFiles = cFiles(`${debug}/watch${k}`);
		assert warmFiles.length > 0 && warmFiles.join(",") == cFiles(debug).join(","), `step ${k + 1}: the kept session emitted [${warmFiles.join(", ")}], a cold build [${cFiles(debug).join(", ")}]`;
		for (const f of warmFiles) {
			assert read(`${debug}/watch${k}/${f}`) == read(`${debug}/${f}`), `step ${k + 1}: ${f} differs from a cold build (diff ${debug}/watch${k}/${f} ${debug}/${f})`;
		}
	}
}

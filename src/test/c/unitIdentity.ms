import { execFileResult, ExecFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Arm {
	ok: boolean = false;
	log: string = "";
	emitted: string = "";
	restored: int32 = 0;
	loaded: boolean = false;
}

class Scenario {
	control: Arm = new Arm();
	planWrite: Arm = new Arm();
	segmentWrite: Arm = new Arm();
	planUnitsUnderSegments: Arm = new Arm();
	segmentUnitsUnderPlan: Arm = new Arm();
}

function write(path: string, text: string): void {
	const slash = path.lastIndexOf("/");
	if (slash > 0) ensureDir(path.slice(0, slash));
	if (!writeFile(path, text).ok) throw new Error(`cannot write ${path}`);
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

function restoredCount(log: string): int32 {
	const at = log.indexOf("segments: restored=");
	if (at < 0) return 0;
	let end = at + 19;
	while (end < log.length && log.charAt(end) >= "0" && log.charAt(end) <= "9") end += 1;
	return parseInt(log.slice(at + 19, end)) as int32;
}

function build(dir: string, entry: string, tag: string, segments: boolean, units: string, mode: string): Arm {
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
	const r: ExecFileResult = execFileResult(msc, ["build", entry, "--emit=c", "--time", "--output=prog"], work);
	env.delete("MSC_SEGMENTS");
	env.delete("MSC_GLOBAL_CACHE_DIR");
	env.delete("MSC_LOWER_UNITS");
	env.delete("MSC_LOWER_UNITS_MODE");
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	const arm = new Arm();
	arm.log = r.output + r.errorOutput;
	arm.ok = r.started && r.pipeOk && r.exitCode == 0 && r.signal == 0;
	arm.emitted = emittedC(`${work}/out/debug`);
	arm.restored = restoredCount(arm.log);
	arm.loaded = arm.log.includes("lowered: loaded=") && !arm.log.includes("lowered: loaded=0 ");
	return arm;
}

function scenario(name: string, entryFile: string, files: string[][]): Scenario {
	const dir = `${root}/out/unitIdentity/${name}`;
	removeAll(dir);
	for (const f of files) write(`${dir}/${f[0]}`, f[1]);
	const entry = entryFile != "" ? entryFile : `${dir}/main.ms`;
	const s = new Scenario();
	s.control = build(dir, entry, "control", false, "", "");
	s.planWrite = build(dir, entry, "planWrite", false, `${dir}/plan`, "rw");
	s.segmentWrite = build(dir, entry, "segmentWrite", true, `${dir}/segments`, "rw");
	s.planUnitsUnderSegments = build(dir, entry, "planUnitsUnderSegments", true, `${dir}/plan`, "rw");
	s.segmentUnitsUnderPlan = build(dir, entry, "segmentUnitsUnderPlan", false, `${dir}/segments`, "rw");
	return s;
}

function failure(arm: Arm): string {
	const lines = arm.log.split("\n").filter((l: string): boolean => l.includes("error") || l.includes("internal"));
	return lines.slice(0, 3).join(" | ");
}

const LIB = `export class Plain {
	v: int32 = 1;
}
export class Pair<T> {
	a: T;
	b: T;
	constructor(a: T, b: T) {
		this.a = a;
		this.b = b;
	}
	first(): T {
		return this.a;
	}
}
export function twice<T>(x: T): T[] {
	return [x, x];
}
`;

const FIRST = `import { fromA } from "./a";
import { Plain, Pair, twice } from "./lib";
export const pb = new Plain().v + twice<int32>(1).length + new Pair<int32>(1, 2).first();
export function laterB1(n: int32): int32 {
	const x: int32 = n;
	return x + pb;
}
export function laterB2(n: int32): int32 {
	const x: int32 = n + 1;
	function inner(v: int32): int32 {
		return v + x;
	}
	return inner(n);
}
export class LaterB {
	k: int32 = 4;
	get(): int32 {
		return this.k;
	}
}
export function backToA(n: int32): int32 {
	return n <= 0 ? new LaterB().get() : fromA(n - 1);
}
`;

const SECOND = `import { Plain, Pair, twice } from "./lib";
export const py = new Plain().v + twice<int32>(2).length + new Pair<int32>(3, 4).first();
export function laterY1(n: int32): int32 {
	const x: int32 = n;
	return x + py;
}
export function laterY2(n: int32): int32 {
	const x: int32 = n + 2;
	function inner(v: int32): int32 {
		return v * x;
	}
	return inner(n);
}
export class LaterY {
	k: int32 = 5;
	get(): int32 {
		return this.k;
	}
}
export function useY(): int32 {
	return new LaterY().get();
}
`;

const ROOT_AB = `import { backToA, laterB1, laterB2 } from "./b";
import { laterY1, laterY2, useY } from "./y";
export function fromA(n: int32): int32 {
	return laterB1(n) + laterB2(n) + laterY1(n) + laterY2(n) + backToA(0) + useY();
}
`;

const ROOT_BA = `import { laterY1, laterY2, useY } from "./y";
import { backToA, laterB1, laterB2 } from "./b";
export function fromA(n: int32): int32 {
	return laterB1(n) + laterB2(n) + laterY1(n) + laterY2(n) + backToA(0) + useY();
}
`;

const MAIN = `import { fromA } from "./a";
console.log(fromA(1));
`;

function project(root: string): string[][] {
	return [["lib.ms", LIB], ["b.ms", FIRST], ["y.ms", SECOND], ["a.ms", root], ["main.ms", MAIN]];
}

function refusal(s: Scenario): string {
	if (!s.control.ok || !s.planWrite.ok || !s.segmentWrite.ok) return `the writing builds failed: ${failure(s.control)} ${failure(s.planWrite)} ${failure(s.segmentWrite)}`;
	if (s.control.emitted == "") return "the control build emitted no C";
	if (s.planUnitsUnderSegments.restored == 0) return "the build under segments restored no module";
	if (!s.planUnitsUnderSegments.ok) return `plain-written units refused under restored segments: ${failure(s.planUnitsUnderSegments)}`;
	if (!s.planUnitsUnderSegments.loaded) return "no unit was loaded under restored segments";
	if (s.planUnitsUnderSegments.emitted != s.planWrite.emitted) return "the C under restored segments differs from the rw build that wrote the units";
	if (!s.segmentUnitsUnderPlan.ok) return `segment-written units refused by a plain build: ${failure(s.segmentUnitsUnderPlan)}`;
	if (!s.segmentUnitsUnderPlan.loaded) return "no unit was loaded by the plain build";
	if (s.segmentUnitsUnderPlan.emitted != s.segmentWrite.emitted) return "the C from segment-written units differs from the rw build that wrote them";
	return "";
}

test "units written by a plain build load under restored segments and the reverse, on the checker's own import cycles" {
	const problem = refusal(scenario("checker", `${root}/src/checker/symbol.ms`, []));
	assert problem == "", problem;
}

test "units load across modes with a generic instantiated from two modules of an import cycle and same-name locals" {
	const first = refusal(scenario("cycleFirst", "", project(ROOT_AB)));
	assert first == "", first;
	const second = refusal(scenario("cycleSecond", "", project(ROOT_BA)));
	assert second == "", second;
}

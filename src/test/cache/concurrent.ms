import { env, execFileResult, spawn, ChildProcess, ChildStream, ProcessErrorKind, platform } from "std/process";
import { ensureDir, exists, writeFile } from "std/fs";

export interface ConcurrentCase {
	name: string;
	expected: string;
	actual: string;
}

interface Outcome {
	text: string;
	code: int32;
	killed: boolean;
}

const WRITERS = 4;
const ROUNDS = 3;
const PAUSE_MS = "20";
const POLL_MS = 10;
const DRIVE_LIMIT_MS = 900000;
const VARIABLES = [
	"MSC_CACHE_DIR", "MSC_GLOBAL_CACHE_DIR", "MSC_NO_GLOBAL_CACHE", "MSC_SEGMENTS", "MSC_LOWER_UNITS",
	"MSC_LOWER_UNITS_MODE", "MSC_TEST_PUBLISH_PAUSE_MS", "MSC_NO_STD_UNIT", "MSC_NO_PRELUDE_PACK",
	"MSC_NO_HEADER_CACHE", "MSC_IC_VERIFY", "MSC_TRIMPATH", "NO_COLOR",
];
const EMIT_KILLED = [[0, 1], [1, 2], [2, 3]];
const EMIT_KILL_AT = [[3000, 8000], [800, 2500], [300, 2000]];
const NATIVE_KILLED = [[0, 1], [1, 2], [2, 3]];
const NATIVE_KILL_AT = [[6000, 15000], [800, 3000], [1500, 3500]];
const EXPECTED = "every survivor and the reader: exit 0, no internal error, diagnostics, C, linked program and output equal to a cold private-cache build, every store filled";

let compiler = "";

function need(ok: boolean, what: string): void {
	if (!ok) throw new Error(`internal: concurrent cache check cannot ${what}`);
}

function put(path: string, content: string): void {
	need(writeFile(path, content).ok, `write ${path}`);
}

function setVariables(vars: string[][]): void {
	for (const name of VARIABLES) env.delete(name);
	env.set("NO_COLOR", "1");
	for (const pair of vars) env.set(pair[0], pair[1]);
}

function writeFixture(dir: string, round: int32): void {
	ensureDir(dir);
	put(`${dir}/build.ms`, "export default {};\n");
	put(`${dir}/a.ms`, `export function fa(x: int32): int32 { return x + ${round}; }\n`);
	put(`${dir}/b.ms`, "import { fa } from \"./a\";\nexport function fb(x: int32): int32 { return fa(x); }\n");
	put(`${dir}/c.ms`, "export function fc(x: int32): string { return `${x}`; }\n");
	put(`${dir}/main.ms`, [
		"import { Node, NodeKind } from \"std/meta\";",
		"import { fb } from \"./b\";",
		"import { fc } from \"./c\";",
		"macro probe(n: Node): Node { const text = \"m\"; return { kind: NodeKind.StringLiteral, line: n.line, column: n.column, value: text }; }",
		"console.log(`${fb(40)}${fc(0)}${probe(0)}`);",
		"",
	].join("\n"));
}

function outputOf(round: int32): string {
	return `${40 + round}0m`;
}

function launch(args: string[], dir: string, vars: string[][]): ChildProcess {
	ensureDir(dir);
	setVariables(vars);
	const started = spawn(compiler, args, { cwd: dir, mergeStderr: true });
	if (!started.ok) throw new Error(`internal: concurrent cache check cannot start ${compiler}: ${started.error.message}`);
	return started.value;
}

function drive(children: ChildProcess[], killed: int32[], killAt: int32[]): Outcome[] {
	const texts: string[] = children.map((c: ChildProcess): string => "");
	const ended: boolean[] = children.map((c: ChildProcess): boolean => false);
	const cut: boolean[] = children.map((c: ChildProcess): boolean => false);
	const begun = performance.now();
	while (ended.some((e: boolean): boolean => !e) && performance.now() - begun < DRIVE_LIMIT_MS) {
		for (let i = 0; i < children.length; i += 1) {
			if (ended[i]) continue;
			const slot = killed.indexOf(i);
			if (slot >= 0 && performance.now() - begun >= killAt[slot]) {
				children[i].kill();
				cut[i] = true;
				ended[i] = true;
				continue;
			}
			const got = children[i].read(ChildStream.Stdout, POLL_MS);
			if (got.ok) {
				texts[i] += got.value.data;
				ended[i] = got.value.ended;
			} else if (got.error.kind != ProcessErrorKind.Timeout) {
				texts[i] += `[read failed: ${got.error.message}]`;
				ended[i] = true;
			}
		}
	}
	const outcomes: Outcome[] = [];
	for (let i = 0; i < children.length; i += 1) {
		if (cut[i]) {
			outcomes.push({ text: texts[i], code: -1, killed: true });
			continue;
		}
		const status = ended[i] ? children[i].wait(60000) : children[i].kill();
		const code: int32 = status.ok && ended[i] ? status.value.code as int32 : -1;
		outcomes.push({ text: ended[i] ? texts[i] : `${texts[i]}[exceeded ${DRIVE_LIMIT_MS} ms]`, code, killed: false });
	}
	for (const child of children) child.close();
	return outcomes;
}

function build(args: string[], dir: string, vars: string[][]): Outcome {
	return drive([launch(args, dir, vars)], [], [])[0];
}

function diagnosticLines(text: string): string {
	return text.split("\n").filter((l: string): boolean => l.trim().startsWith("warning") || l.trim().startsWith("error")).join("\n");
}

function cChecksum(outDir: string): string {
	const r = execFileResult("sh", ["-c", "cd \"$1\" && for f in $(ls | grep '\\.c$' | LC_ALL=C sort); do echo \"$f\"; cat \"$f\"; done | cksum", "sh", outDir]);
	return r.exitCode == 0 ? r.output.trim() : `no C in ${outDir}`;
}

function filesNamed(dir: string, pattern: string): int32 {
	if (!exists(dir)) return 0;
	const r = execFileResult("find", [dir, "-type", "f", "-name", pattern]);
	return r.exitCode == 0 ? r.output.split("\n").filter((l: string): boolean => l != "").length : -1;
}

function expectFilled(what: string, dir: string, pattern: string, bad: string[]): void {
	if (filesNamed(dir, pattern) <= 0) bad.push(`store not filled: ${what} (${pattern} under ${dir})`);
}

function judgeRun(who: string, o: Outcome, coldDiagnostics: string, bad: string[]): void {
	if (o.code != 0) bad.push(`${who}: exit ${o.code}: ${o.text.slice(o.text.length > 300 ? o.text.length - 300 : 0, o.text.length)}`);
	if (o.text.indexOf("internal", 0) >= 0) bad.push(`${who}: internal error in output: ${o.text.slice(0, 300)}`);
	if (diagnosticLines(o.text) != coldDiagnostics) bad.push(`${who}: diagnostics differ from cold`);
}

function judgeC(who: string, outDir: string, coldC: string, bad: string[]): void {
	const got = cChecksum(outDir);
	if (got != coldC) bad.push(`${who}: C differs from cold (${got} against ${coldC})`);
}

function judgeProgram(who: string, program: string, expected: string, bad: string[]): void {
	const ran = execFileResult(program, []);
	if (ran.exitCode != 0 || ran.output.trim() != expected) bad.push(`${who}: program printed '${ran.output.trim()}' (exit ${ran.exitCode}), expected '${expected}'`);
}

function report(results: ConcurrentCase[], group: string, round: int32, killed: int32[], finished: int32, bad: string[]): void {
	console.log(`concurrent ${group} round ${round + 1}: ${WRITERS} writers, ${WRITERS - finished} killed, ${bad.length == 0 ? "all equal to cold" : `${bad.length} problems`}`);
	results.push({ name: `concurrent: ${group}, round ${round + 1}: ${WRITERS} writers, pause ${PAUSE_MS} ms, writers ${killed.join(",")} killed`, expected: EXPECTED, actual: bad.length == 0 ? EXPECTED : bad.join(" | ") });
}

function runEmitGroup(base: string, results: ConcurrentCase[]): void {
	const fixture = `${base}/fixture`;
	const entry = `${fixture}/main.ms`;
	const units = `${base}/units`;
	const global = `${base}/global`;
	const args = ["build", entry, "--force", "--emit=c", "--emit-jobs=1"];
	const shared = (cache: string): string[][] => [
		["MSC_CACHE_DIR", cache], ["MSC_GLOBAL_CACHE_DIR", global], ["MSC_SEGMENTS", "1"],
		["MSC_LOWER_UNITS", units], ["MSC_LOWER_UNITS_MODE", "rw"],
	];
	for (let round = 0; round < ROUNDS; round += 1) {
		writeFixture(fixture, round + 1);
		const coldDir = `${base}/cold${round}`;
		const coldVars: string[][] = [
			["MSC_CACHE_DIR", `${coldDir}/cache`], ["MSC_GLOBAL_CACHE_DIR", `${coldDir}/global`], ["MSC_SEGMENTS", "1"],
			["MSC_LOWER_UNITS", `${coldDir}/units`], ["MSC_LOWER_UNITS_MODE", "rw"],
		];
		const cold = build(args, coldDir, coldVars);
		const bad: string[] = [];
		need(cold.code == 0, `build the cold oracle: ${cold.text.slice(0, 300)}`);
		const coldC = cChecksum(`${coldDir}/out/debug`);
		const coldDiagnostics = diagnosticLines(cold.text);
		const killed = EMIT_KILLED[round];
		const children: ChildProcess[] = [];
		for (let i = 0; i < WRITERS; i += 1) {
			children.push(launch(args, `${base}/w${i}`, [...shared(`${base}/w${i}/cache`), ["MSC_TEST_PUBLISH_PAUSE_MS", PAUSE_MS]]));
		}
		const outcomes = drive(children, killed, EMIT_KILL_AT[round]);
		let finished = 0;
		for (let i = 0; i < WRITERS; i += 1) {
			if (outcomes[i].killed) continue;
			finished += 1;
			judgeRun(`writer ${i}`, outcomes[i], coldDiagnostics, bad);
			judgeC(`writer ${i}`, `${base}/w${i}/out/debug`, coldC, bad);
		}
		const reader = build(args, `${base}/r${round}`, shared(`${base}/r${round}/cache`));
		judgeRun("reader", reader, coldDiagnostics, bad);
		judgeC("reader", `${base}/r${round}/out/debug`, coldC, bad);
		expectFilled("lowered units", units, "*.lt", bad);
		expectFilled("module segments", `${global}/segments`, "*.seg", bad);
		expectFilled("std unit", `${global}/stdunit`, "*.su", bad);
		expectFilled("prelude pack", `${global}/prelude`, "*.pk", bad);
		report(results, "units+segments+std unit+prelude pack", round, killed, finished, bad);
	}
}

function fileChecksum(path: string): string {
	const r = execFileResult("cksum", [path]);
	if (r.exitCode != 0) return `no file ${path}`;
	const parts = r.output.trim().split(" ");
	return `${parts[0]} ${parts[1]}`;
}

function differenceHint(path: string, coldPath: string): string {
	const r = execFileResult("bash", ["-c", "echo \"$(cmp -l \"$1\" \"$2\" 2>&1 | wc -l) bytes differ; strings: $(diff <(strings -a \"$1\") <(strings -a \"$2\") | grep '^[<>]' | head -4 | tr '\\n' ' ')\"", "bash", path, coldPath]);
	return r.output.trim();
}

function judgeBinary(who: string, path: string, coldPath: string, bad: string[]): void {
	const got = fileChecksum(path);
	const cold = fileChecksum(coldPath);
	if (got != cold) bad.push(`${who}: linked program differs from cold (${got} against ${cold}; ${differenceHint(path, coldPath)})`);
}

function outputNames(dir: string): string[] {
	const names: string[] = [];
	for (let i = 0; i < WRITERS; i += 1) names.push(`${dir}/prog${i}`);
	return names;
}

function runNativeGroup(base: string, results: ConcurrentCase[]): void {
	const global = `${base}/global`;
	const flags = ["--trimpath", "--cc=clang"];
	const shared: string[][] = [["MSC_GLOBAL_CACHE_DIR", global]];
	const colds: ChildProcess[] = [];
	for (let round = 0; round < ROUNDS; round += 1) {
		const work = `${base}/r${round}/work`;
		const dir = `${base}/r${round}`;
		writeFixture(work, round + 1);
		colds.push(launch(["build", `${work}/main.ms`, "--output=prog0", ...flags], dir, [["MSC_GLOBAL_CACHE_DIR", `${base}/r${round}/coldGlobal`]]));
	}
	const coldOutcomes = drive(colds, [], []);
	for (let round = 0; round < ROUNDS; round += 1) {
		const work = `${base}/r${round}/work`;
		const dir = `${base}/r${round}`;
		const coldBinary = `${base}/r${round}/coldBinary`;
		need(coldOutcomes[round].code == 0, `build the cold oracle: ${coldOutcomes[round].text.slice(0, 300)}`);
		need(execFileResult("cp", [`${dir}/prog0`, coldBinary]).exitCode == 0, "keep the cold program");
		for (let i = 1; i < WRITERS; i += 1) {
			const named = build(["build", `${work}/main.ms`, `--output=prog${i}`, ...flags], dir, [["MSC_GLOBAL_CACHE_DIR", `${base}/r${round}/coldGlobal`], ["MSC_NO_GLOBAL_CACHE", "1"]]);
			need(named.code == 0, `build the cold oracle of prog${i}: ${named.text.slice(0, 300)}`);
			need(execFileResult("cp", [`${dir}/prog${i}`, `${coldBinary}${i}`]).exitCode == 0, `keep the cold prog${i}`);
		}
		need(execFileResult("rm", ["-rf", `${dir}/out`, ...outputNames(dir)]).exitCode == 0, "clear the cold build");
	}
	for (let round = 0; round < ROUNDS; round += 1) {
		const work = `${base}/r${round}/work`;
		const dir = `${base}/r${round}`;
		const entry = `${work}/main.ms`;
		const coldBinary = `${base}/r${round}/coldBinary`;
		const coldDiagnostics = diagnosticLines(coldOutcomes[round].text);
		const bad: string[] = [];
		const killed = NATIVE_KILLED[round];
		const children: ChildProcess[] = [];
		for (let i = 0; i < WRITERS; i += 1) {
			children.push(launch(["build", entry, `--output=prog${i}`, ...flags], dir, [...shared, ["MSC_TEST_PUBLISH_PAUSE_MS", PAUSE_MS]]));
		}
		const outcomes = drive(children, killed, NATIVE_KILL_AT[round]);
		let finished = 0;
		for (let i = 0; i < WRITERS; i += 1) {
			if (outcomes[i].killed) continue;
			finished += 1;
			judgeRun(`writer ${i}`, outcomes[i], coldDiagnostics, bad);
			judgeProgram(`writer ${i}`, `${dir}/prog${i}`, outputOf(round + 1), bad);
			judgeBinary(`writer ${i}`, `${dir}/prog${i}`, i == 0 ? coldBinary : `${coldBinary}${i}`, bad);
		}
		const again = build(["build", entry, "--output=prog0", ...flags], dir, shared);
		judgeRun("reader in the shared tree", again, coldDiagnostics, bad);
		judgeProgram("reader in the shared tree", `${dir}/prog0`, outputOf(round + 1), bad);
		judgeBinary("reader in the shared tree", `${dir}/prog0`, coldBinary, bad);
		expectFilled("global object store objects", `${global}/store`, "*.o", bad);
		expectFilled("global object store manifests", `${global}/store`, "*.m", bad);
		expectFilled("link image", `${global}/build`, "image", bad);
		expectFilled("local objects", `${dir}/out/debug/.cache`, "*.o", bad);
		expectFilled("local fingerprints", `${dir}/out/debug/.cache`, "*.fp", bad);
		need(execFileResult("rm", ["-rf", `${dir}/out`, `${dir}/prog0`]).exitCode == 0, "clear the local cache before the store-only reader");
		const fresh = build(["build", entry, "--output=prog0", "--verbose", ...flags], dir, shared);
		judgeRun("reader with only the global store", fresh, coldDiagnostics, bad);
		judgeProgram("reader with only the global store", `${dir}/prog0`, outputOf(round + 1), bad);
		judgeBinary("reader with only the global store", `${dir}/prog0`, coldBinary, bad);
		if (fresh.text.indexOf("restored the linked image from the store", 0) < 0) bad.push("reader with only the global store: did not restore the linked image");
		report(results, "local objects+global object store+link image", round, killed, finished, bad);
	}
}

export function runConcurrentStores(compilerPath: string, root: string): ConcurrentCase[] {
	const results: ConcurrentCase[] = [];
	if (platform == "windows") return results;
	compiler = compilerPath;
	const saved = VARIABLES.map((name: string): string => env.get(name));
	const started = performance.now();
	try {
		runEmitGroup(`${root}/concurrentEmit`, results);
		runNativeGroup(`${root}/concurrentNative`, results);
	} finally {
		for (let i = 0; i < VARIABLES.length; i += 1) {
			if (saved[i] == "") env.delete(VARIABLES[i]);
			else env.set(VARIABLES[i], saved[i]);
		}
	}
	console.log(`concurrent stores: ${results.length} rounds in ${((performance.now() - started) / 1000) as int32} s`);
	return results;
}

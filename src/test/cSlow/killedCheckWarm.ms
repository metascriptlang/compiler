import { execFileResult, cwd, env, platform } from "std/process";
import { spawn, ChildProcess } from "std/process/child";
import { writeFile, ensureDir, removeAll, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const SWITCHES = ["MSC_NO_GLOBAL_CACHE", "MSC_NO_PRELUDE_PACK", "MSC_GLOBAL_CACHE_DIR", "MSC_CACHE_DIR", "NO_COLOR"];
const FRACTIONS = [10, 30, 50, 70, 90];

function scratchRoot(): string {
	const base = platform == "windows" ? "C:/tmp" : "/tmp";
	ensureDir(base);
	let n = performance.now() as int64;
	while (exists(`${base}/msc-killed-check-${n}`)) n = n + 1;
	return `${base}/msc-killed-check-${n}`;
}

function firstError(text: string): string {
	for (const line of text.split("\n")) if (line.contains("error:")) return line.trim();
	return "";
}

function checkArgs(dir: string): string[] {
	return ["check", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/local`, "p.ms"];
}

function writeProgram(dir: string, files: string[][]): void {
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
}

// A check killed at each point of a cold run, then run again twice on the caches it left, must end as the cold check does.
function killedThenWarm(files: string[][]): string {
	const prev = SWITCHES.map((name: string): string => env.get(name));
	for (const name of SWITCHES) env.delete(name);
	env.set("NO_COLOR", "1");
	const base = scratchRoot();
	const problems: string[] = [];
	try {
		writeProgram(`${base}/cold`, files);
		const t0 = performance.now();
		const cold = execFileResult(msc, checkArgs(`${base}/cold`), `${base}/cold`);
		const coldMs = performance.now() - t0;
		const coldError = firstError(cold.output + cold.errorOutput);
		if (cold.exitCode != 1 || coldError == "") return `cold check: exit ${cold.exitCode}, ${cold.output}${cold.errorOutput}`;
		for (const pct of FRACTIONS) {
			const dir = `${base}/k${pct}`;
			writeProgram(dir, files);
			const started = spawn(msc, checkArgs(dir), { cwd: dir, mergeStderr: true });
			if (!started.ok) return `cannot start msc: ${started.error.message}`;
			const child: ChildProcess = started.value;
			const waited = child.wait((coldMs * pct / 100) as int32);
			if (!waited.ok) child.kill();
			child.close();
			for (let i = 1; i <= 2; i += 1) {
				const warm = execFileResult(msc, checkArgs(dir), dir);
				const warmError = firstError(warm.output + warm.errorOutput);
				if (warm.exitCode != cold.exitCode || warmError != coldError) {
					problems.push(`killed at ${pct}% (${waited.ok ? "it ended first" : "killed"}), warm run ${i}: exit ${warm.exitCode} '${warmError}', cold: exit ${cold.exitCode} '${coldError}'`);
				}
			}
		}
	} finally {
		for (let i = 0; i < SWITCHES.length; i += 1) {
			if (prev[i] == "") env.delete(SWITCHES[i]);
			else env.set(SWITCHES[i], prev[i]);
		}
		removeAll(base);
	}
	return problems.join("\n");
}

test "a check killed partway leaves no cache that turns the program's type error into exit 0" {
	const problems = killedThenWarm([["p.ms", `import { readFile } from "std/fs";\nconst x: int32 = "nope";\nconsole.log(x, readFile);\n`]]);
	assert problems == "", problems;
}

test "a check killed partway leaves no cache that turns an imported module's type error into exit 0" {
	const problems = killedThenWarm([
		["lib.ms", `import { readFile } from "std/fs";\nexport function f(): int32 { const y: int32 = "nope"; return y; }\nexport const r = readFile;\n`],
		["p.ms", `import { f } from "./lib";\nconsole.log(f());\n`],
	]);
	assert problems == "", problems;
}

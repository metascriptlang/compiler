import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const SWITCHES = ["MSC_NO_GLOBAL_CACHE", "MSC_NO_PRELUDE_PACK", "MSC_GLOBAL_CACHE_DIR", "MSC_CACHE_DIR", "NO_COLOR"];
const MAIN = `import { f, T } from "./lib";\nconst x: int32 = f();\nconst t: T = { a: 3 };\nconsole.log(x + t.a);\n`;
const LIB_OK = `export function f(): int32 { return 1111; } export type T = { a: int32 };`;
const LIB_BAD = `export function f(): string { return "1"; } export type T = { a: string };`;

function scratchRoot(): string {
	const base = platform == "windows" ? "C:/tmp" : "/tmp";
	ensureDir(base);
	let n = performance.now() as int64;
	while (exists(`${base}/msc-alternating-trees-${n}`)) n = n + 1;
	return `${base}/msc-alternating-trees-${n}`;
}

// Both variants have one length, so a flip keeps the file's size.
function libText(ok: boolean): string {
	let text = ok ? LIB_OK : LIB_BAD;
	const width = LIB_OK.length > LIB_BAD.length ? LIB_OK.length : LIB_BAD.length;
	while (text.length < width) text = text + " ";
	return text + "\n";
}

function verdict(dir: string, args: string[]): string {
	const r = execFileResult(msc, ["check", ...args, "p.ms"], dir);
	let first = "";
	for (const line of (r.output + r.errorOutput).split("\n")) {
		if (line.contains("error:")) {
			first = line.trim();
			break;
		}
	}
	return `exit ${r.exitCode} ${first}`;
}

function withCleanEnv(body: (base: string) => string): string {
	const prev = SWITCHES.map((name: string): string => env.get(name));
	for (const name of SWITCHES) env.delete(name);
	env.set("NO_COLOR", "1");
	const base = scratchRoot();
	try {
		return body(base);
	} finally {
		for (let i = 0; i < SWITCHES.length; i += 1) {
			if (prev[i] == "") env.delete(SWITCHES[i]);
			else env.set(SWITCHES[i], prev[i]);
		}
		removeAll(base);
	}
}

function coldVerdicts(base: string): string[] {
	const out: string[] = [];
	for (const ok of [true, false]) {
		const dir = `${base}/cold-${ok}`;
		ensureDir(dir);
		writeFile(`${dir}/p.ms`, MAIN);
		writeFile(`${dir}/lib.ms`, libText(ok));
		out.push(verdict(dir, ["--no-global-cache", `--cache-dir=${dir}/local`]));
	}
	return out;
}

test "an imported module flipped in place between two revisions under one cache gets the cold verdict of each" {
	const problems = withCleanEnv((base: string): string => {
		const cold = coldVerdicts(base);
		if (!cold[0].startsWith("exit 0") || !cold[1].startsWith("exit 1 ")) return `cold verdicts: ${cold.join(" | ")}`;
		const dir = `${base}/flip`;
		ensureDir(dir);
		writeFile(`${dir}/p.ms`, MAIN);
		const seen: string[] = [];
		for (const ok of [true, false, true, false, false, true, true, false]) {
			writeFile(`${dir}/lib.ms`, libText(ok));
			const got = verdict(dir, [`--global-cache-dir=${base}/store`, `--cache-dir=${dir}/local`]);
			const want = cold[ok ? 0 : 1];
			if (got != want) seen.push(`${ok ? "ok" : "bad"} revision: ${got}, cold: ${want}`);
		}
		return seen.join("\n");
	});
	assert problems == "", problems;
}

test "two near-identical trees alternating on one global store each get their cold verdict" {
	const problems = withCleanEnv((base: string): string => {
		const cold = coldVerdicts(base);
		const seen: string[] = [];
		for (const ok of [true, false]) {
			const dir = `${base}/tree-${ok}`;
			ensureDir(dir);
			writeFile(`${dir}/p.ms`, MAIN);
			writeFile(`${dir}/lib.ms`, libText(ok));
		}
		for (let round = 0; round < 3; round += 1) {
			for (const ok of [true, false]) {
				const dir = `${base}/tree-${ok}`;
				const got = verdict(dir, [`--global-cache-dir=${base}/store`, `--cache-dir=${dir}/local`]);
				const want = cold[ok ? 0 : 1];
				if (got != want) seen.push(`round ${round}, ${ok ? "ok" : "bad"} tree: ${got}, cold: ${want}`);
			}
		}
		return seen.join("\n");
	});
	assert problems == "", problems;
}

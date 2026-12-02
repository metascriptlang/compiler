// A debug object restored from the global store at another directory is the object a cold build in
// that directory writes: the compile directory is part of the object key unless --trimpath hides it.
// Each test builds a project at `a`, again at `bb/cc` through the same store, and again cold at `bb/cc`
// through a fresh store, then compares (the first restored copy moved aside) the objects of the last two with cmp. Linux only.
import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const linux = platform == "linux";

function scratchRoot(): string {
	ensureDir("/tmp");
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-restore-cold-${n}`)) n = n + 1;
	return `/tmp/msc-restore-cold-${n}`;
}

function build(dir: string, store: string, flag: string): string {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	writeFile(`${dir}/a.ms`, "export function fa(x: int32): int32 { return x + 4100; }\n");
	writeFile(`${dir}/main.ms`, "import { fa } from \"./a\";\nconsole.log(`${fa(41)}`);\n");
	const args = ["build", "main.ms", "--output=app", `--global-cache-dir=${store}`];
	if (flag != "") args.push(flag);
	const r = execFileResult(msc, args, dir);
	return r.exitCode == 0 ? "" : `BUILD-FAILED ${r.output}${r.errorOutput}`;
}

function cacheOf(dir: string): string {
	for (const mode of ["debug", "release"]) {
		if (exists(`${dir}/out/${mode}/.cache`)) return `${dir}/out/${mode}/.cache`;
	}
	return "";
}

function objectsByStem(dir: string): Map<string, string> {
	const cache = cacheOf(dir);
	const found = new Map<string, string>();
	for (const name of readDir(cache)) {
		if (name.endsWith(".o")) found.set(name.slice(0, name.indexOf(".")), `${cache}/${name}`);
	}
	return found;
}

function restoredEqualsCold(flag: string): string[] {
	const work = scratchRoot();
	const failed: string[] = [];
	let errors = build(`${work}/a`, `${work}/s1`, flag) + build(`${work}/bb/cc`, `${work}/s1`, flag);
	if (errors == "") errors = execFileResult("mv", [`${work}/bb/cc`, `${work}/restored`]).exitCode == 0 ? build(`${work}/bb/cc`, `${work}/s2`, flag) : "mv failed";
	if (errors != "") failed.push(errors);
	if (errors == "") {
		const restored = objectsByStem(`${work}/restored`);
		const cold = objectsByStem(`${work}/bb/cc`);
		let compared = 0;
		for (const stem of restored.keys()) {
			const other = cold.get(stem);
			if (other == null) continue;
			compared = compared + 1;
			if (execFileResult("cmp", ["-s", restored.get(stem) ?? "", other]).exitCode != 0) failed.push(stem);
		}
		if (compared < 3) failed.push(`only ${compared} objects compared`);
	}
	removeAll(work);
	return failed;
}

test "a debug object restored at another directory equals the cold build there" {
	if (!linux) return;
	const failed = restoredEqualsCold("");
	assert failed.length == 0, failed.join("\n");
}

test "a release object restored at another directory equals the cold build there" {
	if (!linux) return;
	const failed = restoredEqualsCold("--release");
	assert failed.length == 0, failed.join("\n");
}

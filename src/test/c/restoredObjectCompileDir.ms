// A program linked from objects restored out of the global store equals the cold build in the same compile
// directory, whether or not the directory lies under the project root: the key names the compile directory
// after the build's prefix maps, so a map that covers only the root never hides another directory.
// Each test builds one project from directory c1 through a fresh store, again from c2 through that store,
// keeps c2's program, then builds again from c2 through a fresh store and compares the two programs. Linux only.
import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const linux = platform == "linux";

function scratchRoot(): string {
	ensureDir("/tmp");
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-compile-dir-${n}`)) n = n + 1;
	return `/tmp/msc-compile-dir-${n}`;
}

function writeProject(project: string): void {
	ensureDir(project);
	writeFile(`${project}/build.ms`, "const config = {};\nexport default config;\n");
	writeFile(`${project}/a.ms`, "export function fa(x: int32): int32 { return x + 4100; }\n");
	writeFile(`${project}/main.ms`, "import { fa } from \"./a\";\nconsole.log(`${fa(41)}`);\n");
}

function build(project: string, dir: string, store: string, flag: string): string {
	removeAll(`${dir}/out`);
	removeAll(`${dir}/app`);
	ensureDir(dir);
	const args = ["-u", "MSC_CACHE_DIR", "-u", "MSC_GLOBAL_CACHE_DIR", msc, "build", `${project}/main.ms`, "--output=app", `--global-cache-dir=${store}`];
	if (flag != "") args.push(flag);
	const r = execFileResult("env", args, dir);
	return r.exitCode == 0 ? "" : `BUILD-FAILED ${r.output}${r.errorOutput}`;
}

function restoredEqualsCold(inside: boolean, flag: string): string {
	const work = scratchRoot();
	const project = `${work}/proj`;
	writeProject(project);
	const c1 = inside ? `${project}/c1` : `${work}/c1`;
	const c2 = inside ? `${project}/c2` : `${work}/c2`;
	let failed = build(project, c1, `${work}/s1`, flag) + build(project, c2, `${work}/s1`, flag);
	if (failed == "") {
		failed = execFileResult("cp", [`${c2}/app`, `${work}/restored`]).exitCode == 0 ? build(project, c2, `${work}/s2`, flag) : "cp failed";
	}
	if (failed == "" && execFileResult("cmp", ["-s", `${work}/restored`, `${c2}/app`]).exitCode != 0) {
		const differs = execFileResult("cmp", ["-l", `${work}/restored`, `${c2}/app`]).output.split("\n").length;
		failed = `the program restored through the store differs from the cold build in ${c2} in ${differs} bytes`;
	}
	removeAll(work);
	return failed;
}

test "under --trimpath a directory outside the project root is never hidden by the root's map" {
	if (!linux) return;
	const failed = restoredEqualsCold(false, "--trimpath");
	assert failed == "", failed;
}

test "under --trimpath a directory inside the project root keys as its mapped form" {
	if (!linux) return;
	const failed = restoredEqualsCold(true, "--trimpath");
	assert failed == "", failed;
}

test "without --trimpath a restored program equals the cold build in another directory" {
	if (!linux) return;
	const failed = restoredEqualsCold(false, "");
	assert failed == "", failed;
}

// The local object cache never removes, for another build's publish, an object a build may still link:
// a version of a module that another entry program emitted differently stays for days after its last use, so a sibling build that decided a cache hit on it links it.
// Each test builds one module three ways (-d:va, -d:vb, -d:vc) into one out/, ages every cache file by two days, then builds the third way and counts the objects of the module: the two older versions must remain.
import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, exists, remove } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const posix = platform == "linux";

function scratchRoot(): string {
	ensureDir("/tmp");
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-retention-${n}`)) n = n + 1;
	return `/tmp/msc-retention-${n}`;
}

function build(dir: string, store: string, define: string): string {
	const r = execFileResult(msc, ["build", "main.ms", `--output=app${define}`, `-d:${define}`, `--global-cache-dir=${store}`], dir);
	return r.exitCode == 0 ? "" : `BUILD-FAILED ${define}: ${r.output}${r.errorOutput}`;
}

function cacheOf(dir: string): string {
	return exists(`${dir}/out/debug/.cache`) ? `${dir}/out/debug/.cache` : `${dir}/out/release/.cache`;
}

function libObjects(dir: string): string[] {
	const found: string[] = [];
	for (const name of readDir(cacheOf(dir))) {
		if (name.endsWith(".o") && name.includes("lib_x_ms.")) found.push(name);
	}
	return found;
}

function ageCache(dir: string): string {
	const cache = cacheOf(dir);
	const paths: string[] = [];
	for (const name of readDir(cache)) {
		if (name.endsWith("/")) continue;
		paths.push(`${cache}/${name}`);
	}
	const stamp = execFileResult("date", ["-d", "2 days ago", "+%Y%m%d%H%M"]);
	if (stamp.exitCode != 0) return `date failed (${stamp.exitCode}): ${stamp.errorOutput}`;
	const touched = execFileResult("touch", ["-t", stamp.output.trim(), ...paths]);
	return touched.exitCode == 0 ? "" : `touch -t ${stamp.output.trim()} failed (${touched.exitCode}): ${touched.errorOutput}; paths ${paths.join(" ")}`;
}

function project(dir: string): void {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	writeFile(`${dir}/lib.ms`, "export function pick(): int32 {\n\twhen (va) { return 1; } else {\n\t\twhen (vb) { return 2; } else { return 3; }\n\t}\n}\n");
	writeFile(`${dir}/main.ms`, "import { pick } from \"./lib\";\nconsole.log(`${pick()}`);\n");
}

function olderVersionsAfterAFreshOne(dropRecord: boolean): string {
	const work = scratchRoot();
	const dir = `${work}/p`;
	project(dir);
	let error = build(dir, `${work}/s`, "va") + build(dir, `${work}/s`, "vb");
	const older = error == "" ? libObjects(dir) : [];
	if (error == "") {
		if (dropRecord) {
			for (const name of readDir(cacheOf(dir))) {
				if (name.endsWith(".versions")) remove(`${cacheOf(dir)}/${name}`);
			}
		}
		error = ageCache(dir);
	}
	if (error == "") error = build(dir, `${work}/s`, "vc");
	const after = error == "" ? libObjects(dir) : [];
	removeAll(work);
	if (error != "") return error;
	if (older.length < 2) return `only ${older.length} objects of lib.ms before the third build: ${older.join(" ")}`;
	const lost = older.filter((name: string): boolean => !after.includes(name));
	return lost.length == 0 ? "" : `removed ${lost.join(" ")}; before ${older.join(" ")}; after ${after.join(" ")}`;
}

function inProjectCache(dropRecord: boolean): string {
	const prev = env.get("MSC_CACHE_DIR");
	env.delete("MSC_CACHE_DIR");
	try {
		return olderVersionsAfterAFreshOne(dropRecord);
	} finally {
		if (prev != "") env.set("MSC_CACHE_DIR", prev);
	}
}

test "a version two days unused is still there after another version of its module is published" {
	if (!posix) return;
	const failed = inProjectCache(false);
	assert failed == "", failed;
}

test "the versions an older compiler left without a record are kept just the same" {
	if (!posix) return;
	const failed = inProjectCache(true);
	assert failed == "", failed;
}

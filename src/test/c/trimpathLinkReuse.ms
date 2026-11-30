// Under --trimpath a second checkout of one project reuses the first one's linked image: no object
// names the directory it was built in, so the objects, and with them the link key, are the same at
// both paths. Each test builds the project at two directories with the compiler under test ($MSC, else
// `./msc`) through one fresh global store. Reading object debug info needs grep and cmp: Linux only.
import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const linux = platform == "linux";

function scratchRoot(): string {
	ensureDir("/tmp");
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-trimpath-link-${n}`)) n = n + 1;
	return `/tmp/msc-trimpath-link-${n}`;
}

function build(dir: string, store: string, trim: boolean): string {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	writeFile(`${dir}/a.ms`, "export function fa(x: int32): int32 { return x + 4100; }\n");
	writeFile(`${dir}/main.ms`, "import { fa } from \"./a\";\nconsole.log(`${fa(41)}`);\n");
	const args = ["build", "main.ms", "--output=app", "--verbose", `--global-cache-dir=${store}`];
	if (trim) args.push("--trimpath");
	const r = execFileResult(msc, args, dir);
	return r.exitCode == 0 ? r.output + r.errorOutput : `BUILD-FAILED ${r.output}${r.errorOutput}`;
}

function objectsOf(dir: string): string[] {
	const cache = `${dir}/out/debug/.cache`;
	return readDir(cache).filter((name: string): boolean => name.endsWith(".o") && (name.startsWith("@p_") || name.startsWith("_dispatch"))).map((name: string): string => `${cache}/${name}`);
}

test "under --trimpath the second checkout restores the linked image" {
	if (!linux) return;
	const work = scratchRoot();
	const first = build(`${work}/a`, `${work}/store`, true);
	const second = build(`${work}/bb/cc/dd`, `${work}/store`, true);
	removeAll(work);
	assert !first.startsWith("BUILD-FAILED") && !second.startsWith("BUILD-FAILED"), first + second;
	assert second.includes("restored the linked image from the store"), "the second checkout linked again";
}

test "under --trimpath the project and dispatch objects are byte-equal at two paths and name neither directory" {
	if (!linux) return;
	const work = scratchRoot();
	const first = build(`${work}/a`, `${work}/store`, true);
	const second = build(`${work}/bb/cc/dd`, `${work}/store`, true);
	assert !first.startsWith("BUILD-FAILED") && !second.startsWith("BUILD-FAILED"), first + second;
	const left = objectsOf(`${work}/a`);
	assert left.length >= 3, `only ${left.length} project objects`;
	for (const path of left) {
		const other = path.replace(`${work}/a/`, `${work}/bb/cc/dd/`);
		if (!exists(other)) continue;
		assert execFileResult("cmp", ["-s", path, other]).exitCode == 0, `${path} differs from ${other}`;
	}
	for (const dir of [`${work}/a`, `${work}/bb/cc/dd`]) {
		for (const path of objectsOf(dir)) {
			assert execFileResult("grep", ["-qF", work, path]).exitCode == 1, `${path} names its build directory`;
		}
	}
	removeAll(work);
}

test "without --trimpath objects keep naming their build directory, so the flag is what removes it" {
	if (!linux) return;
	const work = scratchRoot();
	const out = build(`${work}/a`, `${work}/store`, false);
	assert !out.startsWith("BUILD-FAILED"), out;
	const named = objectsOf(`${work}/a`).filter((path: string): boolean => execFileResult("grep", ["-qF", work, path]).exitCode == 0);
	removeAll(work);
	assert named.length > 0, "no object names its directory: the control proves nothing";
}

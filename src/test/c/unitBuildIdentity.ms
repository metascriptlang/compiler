// A build with MSC_UNIT_BUILD=1 and a plain build of one program into one output never share an
// up-to-date verdict, because the two analyses emit different C. Each test builds one project twice
// with the compiler under test ($MSC, else `./msc`), in one local cache and no global store.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function scratchRoot(): string {
	ensureDir("/tmp");
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-unit-identity-${n}`)) n = n + 1;
	return `/tmp/msc-unit-identity-${n}`;
}

function project(): string {
	const dir = scratchRoot();
	ensureDir(dir);
	writeFile(`${dir}/main.ms`, "console.log(`${40 + 2}`);\n");
	return dir;
}

function build(dir: string, unitBuild: boolean): string {
	const cacheBefore = env.get("MSC_CACHE_DIR");
	const unitBefore = env.get("MSC_UNIT_BUILD");
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	if (unitBuild) env.set("MSC_UNIT_BUILD", "1");
	else env.delete("MSC_UNIT_BUILD");
	const r = execFileResult(msc, ["build", "main.ms", "--output=app"], dir);
	if (cacheBefore == "") env.delete("MSC_CACHE_DIR");
	else env.set("MSC_CACHE_DIR", cacheBefore);
	if (unitBefore == "") env.delete("MSC_UNIT_BUILD");
	else env.set("MSC_UNIT_BUILD", unitBefore);
	return r.exitCode == 0 ? r.output + r.errorOutput : `BUILD-FAILED ${r.output}${r.errorOutput}`;
}

test "the same plain build twice is up to date, so the verdict is observable" {
	const dir = project();
	const first = build(dir, false);
	const second = build(dir, false);
	removeAll(dir);
	assert !first.startsWith("BUILD-FAILED") && !second.startsWith("BUILD-FAILED"), first + second;
	assert second.includes("Up to date"), second;
}

test "a unit-mode build after a plain build of the same output builds again" {
	const dir = project();
	const plain = build(dir, false);
	const unit = build(dir, true);
	removeAll(dir);
	assert !plain.startsWith("BUILD-FAILED") && !unit.startsWith("BUILD-FAILED"), plain + unit;
	assert !unit.includes("Up to date"), unit;
}

test "a plain build after a unit-mode build of the same output builds again" {
	const dir = project();
	const unit = build(dir, true);
	const plain = build(dir, false);
	removeAll(dir);
	assert !unit.startsWith("BUILD-FAILED") && !plain.startsWith("BUILD-FAILED"), unit + plain;
	assert !plain.includes("Up to date"), plain;
}

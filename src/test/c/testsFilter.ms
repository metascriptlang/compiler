import { cwd, env, execFileCapture } from "std/process";
import { writeFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

const twoTests = `test "passes" { assert 1 + 1 == 2; }
test "breaks" { assert 1 + 1 == 3; }
`;

const oneUnchecked = `test "passes" { assert 1 + 1 == 2; }
test "unchecked" { const n: int32 = "text"; assert n == 0; }
`;

function sandbox(name: string, source: string): string {
	const dir = `${cwd()}/out/testsFilter-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	if (!writeFile(`${dir}/main.ms`, source).ok) throw new Error("cannot write " + dir);
	return dir;
}

function mscTest(dir: string, flags: string[]): string {
	const r = execFileCapture(compilerPath(), ["test", "main.ms", "--tests-in-dir"].concat(flags), dir);
	return r.ok ? r.value : "FAILED " + r.error.output + r.error.errorOutput;
}

test "msc test runs only the tests whose path and name contain a filter" {
	const dir = sandbox("c", twoTests);
	assert mscTest(dir, []).startsWith("FAILED");
	const out = mscTest(dir, ["--tests-filter=main.ms > pass"]);
	assert !out.startsWith("FAILED"), out;
	assert out.includes("1 passed"), out;
}

test "a test no filter keeps is not checked" {
	const dir = sandbox("unchecked", oneUnchecked);
	assert mscTest(dir, []).startsWith("FAILED");
	const out = mscTest(dir, ["--tests-filter=passes"]);
	assert !out.startsWith("FAILED"), out;
	assert out.includes("1 passed"), out;
}

test "msc test --target=js runs only the tests a filter keeps" {
	const dir = sandbox("js", twoTests);
	assert mscTest(dir, ["--target=js"]).startsWith("FAILED");
	const out = mscTest(dir, ["--target=js", "--tests-filter=passes"]);
	assert !out.startsWith("FAILED"), out;
}

test "each filter keeps its tests, and one that matches none is named" {
	const dir = sandbox("several", twoTests);
	const both = mscTest(dir, ["--tests-filter=passes", "--tests-filter=breaks"]);
	assert both.startsWith("FAILED"), both;
	const out = mscTest(dir, ["--tests-filter=passes", "--tests-filter=typo"]);
	assert !out.startsWith("FAILED"), out;
	assert out.includes("--tests-filter=typo: matches no test of this run"), out;
}

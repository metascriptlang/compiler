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

function sandbox(name: string, list: string): string {
	const dir = `${cwd()}/out/testsSkipFrom-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	if (!writeFile(`${dir}/main.ms`, twoTests).ok) throw new Error("cannot write " + dir);
	if (!writeFile(`${dir}/skip.txt`, list).ok) throw new Error("cannot write " + dir);
	return dir;
}

function mscTest(dir: string, flags: string[]): string {
	const r = execFileCapture(compilerPath(), ["test", "main.ms", "--tests-in-dir"].concat(flags), dir);
	return r.ok ? r.value : "FAILED " + r.error.output + r.error.errorOutput;
}

const listed = "# slow\nmain.ms > breaks\nmain.ms > renamed since\n";

test "msc test runs a listed test unless the list is given, and counts what it skipped" {
	const dir = sandbox("c", listed);
	assert mscTest(dir, []).startsWith("FAILED");
	const out = mscTest(dir, ["--tests-skip-from=skip.txt"]);
	assert !out.startsWith("FAILED"), out;
	assert out.includes("skipped 1 tests listed in skip.txt"), out;
	assert out.includes("skip.txt:3: names no test of this run"), out;
	assert out.includes("1 passed"), out;
}

test "msc test --target=js skips the same listed test" {
	const dir = sandbox("js", listed);
	assert mscTest(dir, ["--target=js"]).startsWith("FAILED");
	const out = mscTest(dir, ["--target=js", "--tests-skip-from=skip.txt"]);
	assert !out.startsWith("FAILED"), out;
	assert out.includes("skipped 1 tests listed in skip.txt"), out;
	assert out.includes("skip.txt:3: names no test of this run"), out;
}

test "a list line without a test name stops msc test, naming the line" {
	const out = mscTest(sandbox("bad", "main.ms\n"), ["--tests-skip-from=skip.txt"]);
	assert out.startsWith("FAILED"), out;
	assert out.includes("skip.txt: line 1: expected '<path> > <test name>'"), out;
}

test "a list that cannot be read stops msc test" {
	const out = mscTest(sandbox("missing", ""), ["--tests-skip-from=none.txt"]);
	assert out.startsWith("FAILED"), out;
	assert out.includes("--tests-skip-from: cannot read none.txt"), out;
}

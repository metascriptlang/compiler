import { cwd, env, execFileCapture } from "std/process";
import { writeFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

const modules: string[][] = [
	["main.ms", `import "./a";\nimport "./b";\nimport "./c";\n`],
	["a.ms", `test "a passes" { assert 1 + 1 == 2; }\n`],
	["b.ms", `test "b hangs" { while (performance.now() >= 0) {} }\ntest "b runs after the hang" { assert 2 + 2 == 4; }\n`],
	["c.ms", `import { exit } from "std/process";\ntest "c ends its process" { exit(3); }\ntest "c runs after the end" { assert 3 + 3 == 6; }\n`],
];

function sandbox(name: string): string {
	const dir = `${cwd()}/out/testsTimeout-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	for (const module of modules) {
		if (!writeFile(`${dir}/${module[0]}`, module[1]).ok) throw new Error("cannot write " + dir);
	}
	return dir;
}

function mscTest(dir: string, flags: string[]): string {
	const r = execFileCapture(compilerPath(), ["test", "main.ms", "--tests-in-dir", "--colors=off"].concat(flags), dir);
	return r.ok ? "OK " + r.value : "FAILED " + r.error.output + r.error.errorOutput;
}

const timedLines = [
	"a.ms (1)",
	"b.ms (2)",
	"× b hangs",
	"AssertionError: timed out after 2 s",
	"c.ms (2)",
	"× c ends its process",
	"AssertionError: the test process exited with status 3 while it ran",
	" Test Files  1 passed | 2 failed (3)",
	"      Tests  3 passed | 2 failed (5)",
];

function missingFromTimedRun(name: string, flags: string[]): string[] {
	const out = mscTest(sandbox(name), ["--tests-timeout=2"].concat(flags));
	const missing = timedLines.filter((line: string): boolean => !out.includes(line));
	if (!out.startsWith("FAILED")) missing.push("a failed run");
	return missing.length == 0 ? [] : missing.concat([out]);
}

test "a test past its deadline or one that ends its process fails by name and the tests after it still run" {
	const missing = missingFromTimedRun("release", ["--release", "--lto=off"]);
	assert missing.length == 0, missing.join("\n");
}

test "a timed run under --tests-timeout still prints each finished test's TESTTIME row for the slow-test list" {
	const out = mscTest(sandbox("timed"), ["--tests-timeout=2", "--time", "--release", "--lto=off"]);
	const rows = out.split("\n").filter((line: string): boolean => line.startsWith("TESTTIME\t"));
	assert rows.length == 3, out;
}

test "a hung test is named in a danger build too" {
	const missing = missingFromTimedRun("danger", ["--danger", "--lto=off"]);
	assert missing.length == 0, missing.join("\n");
}

test "msc test --target=js refuses --tests-timeout by name" {
	const out = mscTest(sandbox("js"), ["--target=js", "--tests-timeout=2"]);
	assert out.startsWith("FAILED"), out;
	assert out.includes("--tests-timeout holds a deadline on each test of a C test binary"), out;
}

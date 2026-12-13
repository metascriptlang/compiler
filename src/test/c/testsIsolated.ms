import { cwd, env, execFileCapture } from "std/process";
import { writeFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

const modules: string[][] = [
	["main.ms", `import "./a";\nimport "./b";\nimport "./c";\nimport "./d";\nimport "./e";\n`],
	["a.ms", `test "a passes" { assert 1 + 1 == 2; }\n`],
	["b.ms", `import { exit } from "std/process";\ntest "b ends its process" { exit(3); }\n`],
	["c.ms", `test "c passes" { assert 2 + 2 == 4; }\ntest "c breaks" { assert 2 + 2 == 5; }\n`],
	["driver.ms", `let installed = false;\nexport function install(): void { installed = true; }\nexport function isInstalled(): boolean { return installed; }\n`],
	["d.ms", `import { install, isInstalled } from "./driver";\ninstall();\ntest "d sees what its top level installed" { assert isInstalled(); }\n`],
	["e.ms", `import { isInstalled } from "./driver";\ntest "e sees nothing of a module it does not import" { assert !isInstalled(); }\n`],
];

function sandbox(name: string): string {
	const dir = `${cwd()}/out/testsIsolated-${name}-${performance.now().toString()}`;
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

const isolatedLines = [
	"a.ms (1)",
	"b.ms: its test process exited with status 3",
	"c.ms (2)",
	"× c breaks",
	"d.ms (1)",
	"e.ms (1)",
	" Test Files  3 passed | 2 failed (5)",
	"      Tests  4 passed | 1 failed (5)",
];

function missingFromIsolatedRun(name: string, flags: string[]): string[] {
	const out = mscTest(sandbox(name), ["--tests-isolated"].concat(flags));
	const missing = isolatedLines.filter((line: string): boolean => !out.includes(line));
	if (!out.startsWith("FAILED")) missing.push("a failed run");
	return missing.length == 0 ? [] : missing.concat([out]);
}

test "a module that ends its process fails alone when each module runs in its own process" {
	const out = mscTest(sandbox("shared"), []);
	assert !out.includes("c.ms (2)"), out;
	const missing = missingFromIsolatedRun("c", []);
	assert missing.length == 0, missing.join("\n");
}

test "each module runs in its own process in a danger build" {
	const missing = missingFromIsolatedRun("danger", ["--danger"]);
	assert missing.length == 0, missing.join("\n");
}

test "msc test --target=js refuses --tests-isolated by name" {
	const out = mscTest(sandbox("js"), ["--target=js", "--tests-isolated"]);
	assert out.startsWith("FAILED"), out;
	assert out.includes("--tests-isolated runs a C test binary once per module"), out;
}

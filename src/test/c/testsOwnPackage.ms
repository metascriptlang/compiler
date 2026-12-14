import { cwd, env, execFileCapture } from "std/process";
import { writeFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";
import { tmpDir } from "std/os";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

const brokenDepTest = `test "lib dep" { const n: int32 = "text"; assert n == 0; }\n`;
const failingDepTest = `test "lib dep" { assert two() == 3; }\n`;

function writeAll(dir: string, files: string[][]): void {
	for (const file of files) {
		const path = `${dir}/${file[0]}`;
		ensureDir(path.substring(0, path.lastIndexOf("/")));
		if (!writeFile(path, file[1]).ok) throw new Error("cannot write " + path);
	}
}

// app/ is the package: its own build.ms names lib (beside it, with its own build.ms) and
// vendor/inner (inside it, without one) as file: dependencies, and reaches other/ (another
// package) by a relative import.
function appSandbox(name: string, libTest: string): string {
	const dir = `${cwd()}/out/testsOwnPackage-${name}-${performance.now().toString()}`;
	writeAll(dir, [
		["app/build.ms", `const config = {\n\tdeps: { "lib": "file:../lib", "inner": "file:./vendor/inner" },\n};\nexport default config;\n`],
		["app/main.ms", `import { two } from "lib";\nimport { three } from "inner";\nimport { one } from "./helper";\nimport { four } from "../other/index";\nimport { basename } from "std/fs/path";\ntest "main" { assert one() + two() + three() + four() == 10 && basename("a/b") == "b"; }\n`],
		["app/helper.ms", `export function one(): int32 { return 1; }\ntest "helper" { assert one() == 1; }\n`],
		["app/vendor/inner/index.ms", `export function three(): int32 { return 3; }\ntest "inner dep" { assert three() == 4; }\n`],
		["lib/build.ms", `const config = {};\nexport default config;\n`],
		["lib/index.ms", `export function two(): int32 { return 2; }\n${libTest}`],
		["other/build.ms", `const config = {};\nexport default config;\n`],
		["other/index.ms", `export function four(): int32 { return 4; }\ntest "other package" { assert four() == 5; }\n`],
	]);
	return `${dir}/app`;
}

function mscTest(dir: string, flags: string[]): string {
	const r = execFileCapture(compilerPath(), ["test", "main.ms"].concat(flags), dir);
	return r.ok ? r.value : "FAILED " + r.error.output + r.error.errorOutput;
}

function testsOnlyTheApp(out: string): boolean {
	return !out.startsWith("FAILED") && out.includes("main.ms") && out.includes("helper.ms")
		&& !out.includes("/lib/") && !out.includes("/vendor/") && !out.includes("/other/") && !out.includes("/std/");
}

test "msc test runs its own package's tests and no dependency's, std included" {
	const out = mscTest(appSandbox("c", brokenDepTest), []);
	assert testsOnlyTheApp(out), out;
}

test "msc test --target=js runs its own package's tests and no dependency's" {
	const out = mscTest(appSandbox("js", failingDepTest), ["--target=js"]);
	assert testsOnlyTheApp(out), out;
}

test "without a build.ms, msc test runs the tests under the entry's directory" {
	const dir = `${tmpDir()}/testsOwnPackage-${performance.now().toString()}`;
	writeAll(dir, [
		["app/main.ms", `import { one } from "./sub/helper";\nimport { two } from "../outside";\ntest "main" { assert one() + two() == 3; }\n`],
		["app/sub/helper.ms", `export function one(): int32 { return 1; }\ntest "helper" { assert one() == 1; }\n`],
		["outside.ms", `export function two(): int32 { return 2; }\ntest "outside" { assert two() == 3; }\n`],
	]);
	const out = mscTest(`${dir}/app`, []);
	assert !out.startsWith("FAILED"), out;
	assert out.includes("helper.ms") && !out.includes("outside.ms") && !out.includes("/std/"), out;
}

test "a compiler run from its own repository tests the std inside it" {
	const dir = `${cwd()}/out/testsOwnPackage-std-${performance.now().toString()}`;
	writeAll(dir, [["main.ms", `import { basename } from "std/fs/path";\ntest "main" { assert basename("a/b") == "b"; }\n`]]);
	const out = mscTest(dir, ["--tests-filter=/std/fs/path.ms"]);
	assert !out.startsWith("FAILED") && out.includes("/std/fs/path.ms"), out;
}

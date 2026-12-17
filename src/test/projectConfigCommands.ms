// Project-config boundary test: every command takes the project's build.ms from the project root of the
// entry file, so it must run the real `msc` over a project whose build.ms is not in the working directory.
// Run: msc run --target=raiser src/test/projectConfigCommands.ms <msc>
import { argv, arch, cwd, env, execFileCapture, exit, pid, platform } from "std/process";
import { changeStamp, copyFile, ensureDir, exists, readDir, readFile, readFileBytes, removeAll, writeFile } from "std/fs";

interface CaseResult {
	name: string;
	expected: string;
	actual: string;
}

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const compiler = params.length > 0 && (params[0].startsWith("/") || params[0].charAt(1) == ":") ? params[0] : `${cwd()}/${params.length > 0 ? params[0] : "msc"}`;

// the process id keeps two runs started together out of one root, where the first to pass removed the other's files
function makeRoot(): string {
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-project-config-${pid}-${n}`)) n = n + 1;
	const dir = `/tmp/msc-project-config-${pid}-${n}`;
	ensureDir(dir);
	return dir;
}

const root = makeRoot();
const results: CaseResult[] = [];

function put(path: string, content: string): void {
	if (writeFile(path, content).ok) return;
	console.log(`project-config: cannot write ${path}`);
	exit(1);
}

function project(name: string, config: string): string {
	const dir = `${root}/${name}`;
	ensureDir(`${dir}/src`);
	put(`${dir}/build.ms`, `import { BuildConfig } from "std/build";\nconst config: BuildConfig = ${config};\nexport default config;\n`);
	return dir;
}

function run(cwdDir: string, args: string[]): string {
	const r = execFileCapture(compiler, args, cwdDir);
	if (r.ok) return r.value.trim();
	return `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`;
}

function record(name: string, expected: string, actual: string): void {
	results.push({ name, expected, actual });
}

const skipped: string[] = [];

function runsHere(group: string, applies: boolean): boolean {
	if (!applies) skipped.push(group);
	return applies;
}

function buildCorrectness(): void {
	const local = `${root}/buildLibrary`;
	ensureDir(local);
	put(`${local}/index.ms`, 'export const greeting = "one";\n');
	put(`${local}/build.ms`, "export default {};\n");

	const scaffold = `${root}/scaffold`;
	ensureDir(scaffold);
	run(scaffold, ["init"]);
	put(`${scaffold}/src/index.ms`, 'import { greeting } from "lib/index";\nconsole.log(greeting);\n');
	record("add writes a dependency in the init scaffold without breaking the graph", "passed|default  executable|one", [
		passes(run(scaffold, ["add", "lib@file:../buildLibrary"])),
		run(scaffold, ["build", "--list", "--colors=off"]),
		run(scaffold, ["run", "--target=raiser", "src/index.ms"]),
	].join("|"));
	const literal = `${root}/literal`;
	ensureDir(literal);
	put(`${literal}/build.ms`, "export default {};\n");
	put(`${literal}/main.ms`, 'import { greeting } from "lib/index";\nconsole.log(greeting);\n');
	record("add writes a dependency in the default config object", "passed|one", [
		passes(run(literal, ["add", "lib@file:../buildLibrary", "-D"])),
		run(literal, ["run", "--target=raiser", "main.ms"]),
	].join("|"));

	const graph = `${root}/resolvedGraph`;
	const other = `${root}/otherLibrary`;
	ensureDir(graph);
	ensureDir(other);
	put(`${other}/index.ms`, 'export const greeting = "two";\n');
	put(`${graph}/build.ms`, [
		'import { project, systemCommand } from "std/build";',
		'import { greeting } from "lib/index";',
		'project({ deps: { bridge: "file:../bridge" } });',
		'export default systemCommand(["echo", greeting]);',
	].join("\n"));
	const bridge = `${root}/bridge`;
	ensureDir(bridge);
	const outputs: string[] = [];
	for (const folder of ["buildLibrary", "otherLibrary", "buildLibrary"]) {
		put(`${bridge}/build.ms`, `export default { deps: { lib: "file:../${folder}" } };\n`);
		outputs.push(run(graph, ["build", "--colors=off"]));
	}
	record("configure cache invalidates when a transitive file alias changes", "one|two|one", outputs.join("|"));

	const header = withDrive(`${root}/lateGraphHeader`);
	ensureDir(header);
	put(`${header}/build.ms`, [
		'import { executable, option, path, step } from "std/build";',
		'import { writeFile, remove } from "std/fs";',
		'export const first = executable({ entry: path("main.ms") });',
		'const mutation = option("mutation", "change header", "keep");',
		'const edit = step({ description: "edit header", inputs: [first], make: (): void => {',
		'\tif (mutation == "add") writeFile("late.h", "// present\\n");',
		'\tif (mutation == "remove") remove("late.h");',
		'} });',
		'export const second = executable({ entry: path("main.ms") });',
		'second.deps.push(edit);',
	].join("\n"));
	put(`${header}/main.ms`, '@include("./api.h");\n@compile("./native.c");\nextern function probeValue(): int32;\nconsole.log(probeValue());\n');
	put(`${header}/api.h`, "int probeValue(void);\n");
	put(`${header}/native.c`, '#if __has_include("late.h")\n#define VALUE 22\n#else\n#define VALUE 11\n#endif\nint probeValue(void) { return VALUE; }\n');
	const runs: string[] = [];
	for (const mutation of ["keep", "keep", "add", "keep", "remove"]) {
		runs.push(run(header, ["run", "--colors=off", "-j1",
			`--global-cache-dir=${header}/store`, `--cache-dir=${header}/cache`,
			`-Dmutation=${mutation}`, "second"]));
	}
	record("unchanged header reuses both compile nodes", "first|second",
		reusedNodes(runs[1]).join("|"));
	record("compile node notices a header added or removed by its dependency",
		"11|11|22|22|11", runs.map((out: string): string => lastLine(out)).join("|"));
}

function cSourceChecks(): void {
	const dir = withDrive(`${root}/cSources`);
	ensureDir(`${dir}/c`);
	put(`${dir}/build.ms`, [
		'import { configHeader, executable, library, Linkage, option, path, step, writeFiles } from "std/build";',
		'const bias = option("bias", "what bfAdd adds", 100);',
		'const config = configHeader({ includePath: "bias.h" });',
		'config.addValue("BF_BIAS", bias);',
		'const made = writeFiles();',
		'const generated = made.add("gen.c", "int bfGen(void) { return 7; }\\n");',
		'export const app = executable({ entry: path("app.ms") });',
		'app.addCSourceFiles({ root: path("c"), files: ["mul.cpp"], flags: ["-std=c++17", "-DBF_CPP_ONLY"] });',
		'app.addCSourceFiles({ root: path("c"), files: ["add.c"] });',
		'app.addCSourceFile({ file: generated });',
		'app.addIncludePath(config.getOutputDir());',
		'app.addCMacro("BF_SCALE", "2");',
		'export const clib = library({ linkage: Linkage.Static, entry: path("clib.ms") });',
		'clib.addCSourceFiles({ root: path("c"), files: ["add.c"] });',
		'clib.addIncludePath(config.getOutputDir());',
		'clib.addCMacro("BF_SCALE", "2");',
		'export const linked = executable({ entry: path("linked.ms"), link: [clib] });',
		'export const both = step({ description: "both executables", inputs: [app, linked] });',
		'export const absolute = executable({ entry: path("app.ms") });',
		'if (option("absolute", "name a source by an absolute path", false)) absolute.addCSourceFiles({ root: path("c"), files: ["/tmp/add.c"] });',
	].join("\n"));
	put(`${dir}/c/add.h`, "int bfAdd(int a, int b);\nint bfMul(int a, int b);\nint bfGen(void);\n");
	const addC = (extra: string): string => `#ifdef BF_CPP_ONLY\n#error another group's flags reached add.c\n#endif\n#include "add.h"\n#include "bias.h"\nint bfAdd(int a, int b) { return a + b + BF_BIAS + BF_SCALE${extra}; }\n`;
	put(`${dir}/c/add.c`, addC(""));
	put(`${dir}/c/mul.cpp`, "#ifndef BF_CPP_ONLY\n#error the group's flags did not reach mul.cpp\n#endif\n#include <vector>\nextern \"C\" int bfMul(int a, int b) { std::vector<int> v(1, a * b); return v[0]; }\n");
	const externs = '@include("./c/add.h")\nextern function bfAdd(a: int32, b: int32): int32;\nextern function bfMul(a: int32, b: int32): int32;\nextern function bfGen(): int32;\n';
	put(`${dir}/app.ms`, `${externs}console.log(\`\${bfAdd(1, 2)} \${bfMul(3, 4)} \${bfGen()}\`);\n`);
	put(`${dir}/clib.ms`, "export function clibVersion(): int32 { return 1; }\n");
	put(`${dir}/linked.ms`, `${externs}console.log(\`\${bfAdd(1, 2)}\`);\n`);
	const built = (node: string, extra: string[]): string => run(dir, ["run", "--colors=off", "-j1",
		`--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, ...extra, node]);
	const both = run(dir, ["build", "--colors=off", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, "both"]);
	const first = built("app", []);
	record("an executable node compiles the C and C++ sources it names, a generated one included, with its include path and macro",
		"105 12 7", both.startsWith("exit ") ? both : lastLine(first));
	const again = built("app", []);
	record("a no-change build reuses a node with C sources", "reused", reusedNodes(again).includes("app") ? "reused" : again);
	record("an executable links a library node built from C sources", "105", lastLine(built("linked", [])));
	const plan = run(dir, ["build", "--colors=off", "--dry-run", "app"]).split("\n").filter((l: string): boolean => l.includes("app.ms")).join("|");
	const switches = plan.replaceAll("\\", "/").split(" --")
		.filter((w: string): boolean => w.startsWith("cflags=") || w.startsWith("compile="))
		.map((w: string): string => w.startsWith("compile=") ? `compile=${w.split("/").pop()}` : w);
	record("the flags of a source group go to that group's sources only",
		"cflags=-std=c++17 -DBF_CPP_ONLY|compile=mul.cpp|cflags=|compile=add.c|cflags=|compile=gen.c", switches.join("|"));
	put(`${dir}/c/add.c`, addC(" + 1"));
	record("an edit of a C source a node names builds it again", "106 12 7", lastLine(built("app", [])));
	record("a changed value of a generated header on a node's include path builds it again", "206 12 7", lastLine(built("app", ["-Dbias=200"])));
	const refused = run(dir, ["build", "--colors=off", "--list", "-Dabsolute"]);
	record("an absolute path in addCSourceFiles stops configure naming it", "refused",
		refused.includes("addCSourceFiles takes paths relative to root, and '/tmp/add.c' is absolute") ? "refused" : refused);
}

function compileFlagChecks(): void {
	const dir = withDrive(`${root}/compileFlags`);
	ensureDir(dir);
	put(`${dir}/one.c`, "int bfOne(void) { return ONE; }\n");
	put(`${dir}/one.h`, "int bfOne(void);\n");
	put(`${dir}/direct.ms`, "@include(\"./one.h\")\nextern function bfOne(): int32;\nconsole.log(bfOne());\n");
	const direct = (): string => lastLine(run(dir, ["run", "--colors=off", `--cache-dir=${dir}/directCache`, "--cflags=-DONE=41", "--compile=one.c", "direct.ms"]));
	const before = direct();
	put(`${dir}/one.c`, "int bfOne(void) { return ONE + 1; }\n");
	record("--compile= builds a C source into the program with the --cflags= before it, and again after an edit", "41|42", `${before}|${direct()}`);
}

function withPkgConfig(dir: string, pkgConfig: string, args: string[]): string {
	const r = execFileCapture("env", [`PKG_CONFIG=${pkgConfig}`, compiler, args[0], "--colors=off", "-j1",
		`--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, ...args.slice(1)], dir);
	return r.ok ? r.value.trim() : `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`;
}

function passSwitches(dryRun: string, prefix: string): string {
	return dryRun.split("\n").filter((l: string): boolean => l.includes("app.ms")).join("|").replaceAll(prefix, "<prefix>")
		.split(" --").filter((w: string): boolean => w.startsWith("pass")).join("|");
}

function systemLibraryChecks(): void {
	if (!runsHere("systemLibraryChecks", platform != "windows")) return;
	const dir = `${root}/systemLibrary`;
	const prefix = `${dir}/prefix`;
	for (const sub of ["c", "pc", "prefix/include", "prefix/lib"]) ensureDir(`${dir}/${sub}`);
	put(`${dir}/build.ms`, [
		'import { executable, library, Linkage, option, path, UsePkgConfig } from "std/build";',
		'export const bfsys = library({ linkage: Linkage.Static, entry: path("bfsys.ms") });',
		'bfsys.addCSourceFile({ file: path("c/bfsys.c") });',
		'const mode = option("mode", "whether pkg-config is asked", "yes");',
		'export const app = executable({ entry: path("app.ms") });',
		'app.addCSourceFile({ file: path("c/scaled.c") });',
		'app.linkSystemLibrary("bfsys", {',
		'  usePkgConfig: mode == "no" ? UsePkgConfig.No : mode == "force" ? UsePkgConfig.Force : UsePkgConfig.Yes });',
		'export const mid = library({ linkage: Linkage.Static, entry: path("mid.ms") });',
		'mid.addCSourceFile({ file: path("c/mid.c") });',
		'mid.linkSystemLibrary("bfsys");',
		'export const viaMid = executable({ entry: path("viaMid.ms"), link: [mid] });',
	].join("\n"));
	put(`${dir}/c/bfsys.c`, "int bfSys(void) { return 7; }\n");
	put(`${dir}/bfsys.ms`, "export function bfsysVersion(): int32 { return 1; }\n");
	put(`${prefix}/include/bfsys.h`, "int bfSys(void);\n");
	put(`${dir}/c/scaled.c`, "#include <bfsys.h>\n#ifndef BF_SYS_SCALE\n#define BF_SYS_SCALE 1\n#endif\nint bfScaled(void) { return bfSys() * BF_SYS_SCALE; }\n");
	put(`${dir}/c/scaled.h`, "int bfScaled(void);\n");
	put(`${dir}/app.ms`, '@include("./c/scaled.h")\nextern function bfScaled(): int32;\nconsole.log(bfScaled());\n');
	put(`${dir}/c/mid.c`, "#include <bfsys.h>\nint bfMid(void) { return bfSys() + 1; }\n");
	put(`${dir}/c/mid.h`, "int bfMid(void);\n");
	put(`${dir}/mid.ms`, "export function midVersion(): int32 { return 1; }\n");
	put(`${dir}/viaMid.ms`, '@include("./c/mid.h")\nextern function bfMid(): int32;\nconsole.log(bfMid());\n');
	const fake = `${dir}/pc/pkg-config`;
	put(fake, '#!/bin/sh\nhere=$(dirname "$0")\necho "$*" >> "$here/calls"\ncase "$1" in\n--list-all) cat "$here/list" ;;\nlibbfsys) cat "$here/answer" ;;\n*) exit 1 ;;\nesac\n');
	execFileCapture("chmod", ["+x", fake]);
	const listed = "libbfsys  a library this test built\n";
	const answer = (scale: int32): string => `-I${prefix}/include -L${prefix}/lib -lbfsys -DBF_SYS_SCALE=${scale} -pthread\n`;
	put(`${dir}/pc/list`, listed);
	put(`${dir}/pc/answer`, answer(3));
	const msc = (pkgConfig: string, command: string, extra: string[], node: string): string =>
		withPkgConfig(dir, pkgConfig, [command, ...extra, node]);
	const made = msc(fake, "build", [], "bfsys");
	if (!copyFile(`${dir}/out/bfsys`, `${prefix}/lib/libbfsys.a`).ok) return record("a library node builds the archive the system library stands for", "built", made);

	record("an executable links a system library with the include path, macro and library pkg-config answers",
		"21", lastLine(msc(fake, "run", [], "app")));
	const again = msc(fake, "run", [], "app");
	record("a no-change build reuses a node with a system library", "reused", reusedNodes(again).includes("app") ? "reused" : again);
	put(`${dir}/pc/answer`, answer(4));
	record("a changed pkg-config answer builds the node again", "28", lastLine(msc(fake, "run", [], "app")));
	record("the dry run shows pkg-config's answer as the compiler's switches",
		"passC=-I<prefix>/include|passL=-L<prefix>/lib|passL=-lbfsys|passC=-DBF_SYS_SCALE=4", passSwitches(msc(fake, "build", ["--dry-run"], "app"), prefix));
	record("an executable links the system library that a static library it links names",
		"8", lastLine(msc(fake, "run", [], "viaMid")));

	const viaPrefix = ["--search-prefix", prefix];
	const byName = "passL=-lbfsys|passL=-L<prefix>/lib|passC=-I<prefix>/include";
	put(`${dir}/pc/list`, "other  a library that is not asked for\n");
	record("a library pkg-config does not list is linked by name and found in a --search-prefix",
		`${byName}|7`, `${passSwitches(msc(fake, "build", ["--dry-run", ...viaPrefix], "app"), prefix)}|${lastLine(msc(fake, "run", viaPrefix, "app"))}`);
	const forced = msc(fake, "build", ["-Dmode=force"], "app");
	record("UsePkgConfig.Force stops the node when pkg-config lacks the package",
		"refused", forced.includes("package not found: bfsys") ? "refused" : forced);
	record("with no pkg-config to run, the library is linked by name",
		"7", lastLine(msc(`${dir}/pc/absent`, "run", viaPrefix, "app")));
	put(`${dir}/pc/list`, listed);
	const calls = (): string => try readFile(`${dir}/pc/calls`) catch "";
	const before = calls();
	const unasked = passSwitches(msc(fake, "build", ["--dry-run", "-Dmode=no", ...viaPrefix], "app"), prefix);
	record("UsePkgConfig.No links by name without asking pkg-config",
		`${byName}|unasked`, `${unasked}|${calls() == before ? "unasked" : "asked"}`);
}

function linkedLibraryChecks(): void {
	if (!runsHere("linkedLibraryChecks", platform != "windows")) return;
	const dir = `${root}/linkedLibrary`;
	for (const sub of ["lib", "first"]) ensureDir(`${dir}/${sub}`);
	put(`${dir}/bfsys.h`, "int bfSys(void);\n");
	put(`${dir}/app.ms`, '@include("./bfsys.h")\nextern function bfSys(): int32;\nconsole.log(bfSys());\n');
	put(`${dir}/build.ms`, [
		'import { executable, path, UsePkgConfig } from "std/build";',
		'export const app = executable({ entry: path("app.ms") });',
		'app.linkSystemLibrary("bfsys", { usePkgConfig: UsePkgConfig.No });',
	].join("\n"));
	const archive = (into: string, value: int32): void => {
		put(`${dir}/bfsys.c`, `int bfSys(void) { return ${value}; }\n`);
		run(dir, ["cc", "-c", "bfsys.c", "-o", "bfsys.o"]);
		run(dir, ["ar", "rcs", `${dir}/${into}/libbfsys.a`, "bfsys.o"]);
	};
	const caches = ["--colors=off", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`];
	const named = [...caches, `--passL=-L${dir}/first`, `--passL=-L${dir}/lib`, "--passL=-lbfsys", "app.ms"];
	archive("lib", 7);
	const seven = lastLine(run(dir, ["run", ...named]));
	archive("lib", 9);
	record("a program linked to a library by name is built again when the library's file changes",
		"7|9", `${seven}|${lastLine(run(dir, ["run", ...named]))}`);
	run(dir, ["build", ...named]);
	const told = execFileCapture("sh", ["-c", '"$0" "$@" 2>&1', compiler, "build", ...named], dir);
	const unchanged = told.ok ? told.value.trim() : told.error.output + told.error.errorOutput;
	record("and is up to date while the library is the same", "Up to date", unchanged.includes("Up to date") ? "Up to date" : unchanged);
	archive("first", 11);
	record("and is built again when the library appears in a directory searched earlier", "11", lastLine(run(dir, ["run", ...named])));

	const byPath = [...caches, `--passL=${dir}/lib/libbfsys.a`, "--output=out/byPath", "app.ms"];
	const nine = lastLine(run(dir, ["run", ...byPath]));
	archive("lib", 5);
	record("a program linked to a library by path is built again when the file changes",
		"9|5", `${nine}|${lastLine(run(dir, ["run", ...byPath]))}`);

	const node = ["run", ...caches, "-j1", "--search-prefix", dir, "app"];
	const five = lastLine(run(dir, node));
	archive("lib", 6);
	const six = run(dir, node);
	record("a node that links a system library runs again when the library's file changes",
		"5|6", `${five}|${lastLine(six)}`);
	run(dir, node);
	const again = run(dir, node);
	record("and is reused while the library is the same", "reused", reusedNodes(again).includes("app") ? "reused" : again);
}

function plain(text: string): string {
	const parts = text.split("\x1b");
	let out = parts[0];
	for (let i = 1; i < parts.length; i += 1) out += parts[i].slice(parts[i].indexOf("m") + 1, parts[i].length);
	return out;
}

function unformatted(dir: string, output: string): string {
	const found: string[] = [];
	for (const line of plain(output).split("\n")) {
		const at = line.indexOf("Unformatted ");
		if (at >= 0) found.push(line.slice(at + 12, line.length).replace(`${dir}/`, ""));
	}
	return found.join(",");
}

function packageCommandChecks(): void {
	const dir = `${root}/packageCommands`;
	const home = `${dir}/home`;
	ensureDir(`${dir}/src`);
	ensureDir(home);
	put(`${dir}/build.ms`, 'export default {\n\tpackage: { name: "probe", version: "1.0.0" },\n};\n');
	put(`${dir}/src/index.ms`, "export const one = 1;\n");
	const msc = (args: string[]): string => {
		const r = execFileCapture("env", [`HOME=${home}`, `USERPROFILE=${home}`, "MSC_NO_UPDATE_CHECK=1", compiler, "--colors=off", ...args], dir);
		return plain(r.ok ? r.value.trim() : `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`);
	};
	const dryRun = (args: string[]): string => {
		const out = msc(args);
		return out.includes("(dry run — not uploading)") ? "dry run" : out;
	};
	record("publish --dry-run lists the files and uploads nothing, the flag after or before the command",
		"dry run|dry run", `${dryRun(["publish", "--dry-run"])}|${dryRun(["--dry-run", "publish"])}`);
	record("install refuses a package it would drop, naming it",
		"exit 1: error: unexpected argument 'foo': msc install takes no package; msc add <spec> adds one to the project, msc install -g <spec> installs one globally",
		msc(["install", "foo"]));
}

function fmtChecks(): void {
	if (!runsHere("fmtChecks", platform != "windows")) return;
	const dir = `${root}/fmt`;
	const messy = (name: string): string => `const   ${name} =   1;\nconsole.log( ${name} );\n`;
	const tidy = (name: string): string => `const ${name} = 1;\nconsole.log(${name});\n`;
	for (const sub of ["src/sub", "src/.hid", "src/vendor", "outside"]) ensureDir(`${dir}/${sub}`);
	put(`${dir}/build.ms`, [
		'import { fmt, path, writeFiles } from "std/build";',
		'export const lint = fmt({ paths: [path("src")], excludePaths: [path("src/vendor")], check: true });',
		'export const tidy = fmt({ paths: [path("src")], excludePaths: [path("src/vendor")] });',
		'const made = writeFiles();',
		'made.add("gen.ms", "const   g =   1;\\nconsole.log( g );\\n");',
		'export const generated = fmt({ paths: [made.getDirectory()], check: true });',
		"",
	].join("\n"));
	put(`${dir}/src/good.ms`, tidy("good"));
	put(`${dir}/src/bad.ms`, messy("bad"));
	put(`${dir}/src/sub/deep.ms`, messy("deep"));
	put(`${dir}/src/sub/bind.cms`, messy("bind"));
	put(`${dir}/src/.hid/hidden.ms`, messy("hidden"));
	put(`${dir}/src/notes.txt`, messy("notes"));
	put(`${dir}/src/vendor/theirs.ms`, messy("theirs"));
	put(`${dir}/outside/far.ms`, messy("far"));
	execFileCapture("ln", ["-s", `${dir}/outside`, `${dir}/src/linked`], dir);
	const check = ["fmt", "--check", "--colors=off"];
	const walked = run(dir, [...check, "src", "--exclude", "src/vendor"]);
	record("fmt --check walks a directory for source files, lists each unformatted one and exits 1, leaving out dot names, other files, symlinks and an excluded directory",
		"exit 1|src/bad.ms,src/sub/bind.cms,src/sub/deep.ms", `${walked.slice(0, 6)}|${unformatted(dir, walked)}`);
	record("fmt takes several paths, a file reached twice once, an excluded file and an excluded path that does not exist",
		"src/sub/deep.ms,src/sub/bind.cms,outside/far.ms",
		unformatted(dir, run(dir, [...check, "src/sub/deep.ms", "src", "outside", "--exclude=src/bad.ms", "--exclude", "src/vendor", "--exclude", "nowhere"])));
	record("a file named on the command line is formatted whatever its name", "src/.hid/hidden.ms,src/notes.txt",
		unformatted(dir, run(dir, [...check, "src/.hid/hidden.ms", "src/notes.txt"])));
	const missing = run(dir, [...check, "gone.ms", "src/sub"]);
	record("a path that does not exist is named and the other paths are still checked", "named|src/sub/bind.cms,src/sub/deep.ms",
		`${missing.includes("gone.ms") ? "named" : missing}|${unformatted(dir, missing)}`);
	put(`${dir}/src/broken.ms`, "const (;\n");
	const broken = run(dir, [...check, "src", "--exclude", "src/vendor"]);
	record("a file that does not parse is named and the walk goes on", "named|src/bad.ms,src/sub/bind.cms,src/sub/deep.ms",
		`${broken.includes("parse error") && broken.includes("src/broken.ms") ? "named" : broken}|${unformatted(dir, broken)}`);
	removeAll(`${dir}/src/broken.ms`);

	const caches = ["--colors=off", "-j1", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`];
	const linted = run(dir, ["build", ...caches, "lint"]);
	record("a fmt node with check fails naming each unformatted file under its paths, the excluded directory left out",
		"exit 1|src/bad.ms,src/sub/bind.cms,src/sub/deep.ms", `${linted.slice(0, 6)}|${unformatted(dir, linted)}`);
	const generated = run(dir, ["build", ...caches, "generated"]);
	record("a fmt node takes a path another node writes", "gen.ms", plain(generated).includes("Unformatted ") && generated.includes("/gen.ms") ? "gen.ms" : generated);
	const tidied = run(dir, ["build", ...caches, "tidy"]);
	record("a fmt node without check rewrites the files and passes", "3|tidy",
		`${plain(tidied).split("\n").filter((line: string): boolean => line.startsWith("Formatted ")).length}|${(try readFile(`${dir}/src/bad.ms`) catch "") == tidy("bad") ? "tidy" : "messy"}`);
	const clean = run(dir, ["build", ...caches, "lint"]);
	record("and the check node then passes and prints no file", "passed", clean.startsWith("exit ") || clean.includes("src/") ? clean : "passed");
	record("an unchanged file prints nothing", "", run(dir, [...check, "src/good.ms"]));
	put(`${dir}/src/bad.ms`, messy("bad"));
	record("a fmt node runs on every build, so a file edited after a pass is caught", "src/bad.ms", unformatted(dir, run(dir, ["build", ...caches, "lint"])));
	record("fmt with no value after --exclude is refused", "refused", run(dir, ["fmt", "src", "--exclude"]).includes("--exclude: expected a path") ? "refused" : "accepted");
}

function foreignBuild(dir: string, fakes: string, args: string[], jobs: string[] = ["-j1"]): string {
	const r = execFileCapture("env", [`PATH=${fakes}`, compiler, "build", "--colors=off", ...jobs,
		`--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, ...args], dir);
	return plain(r.ok ? r.value.trim() : `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`);
}

function foreignShape(dir: string, out: string): string {
	return out.split(" ").map((w: string): string => w.startsWith(`${dir}/libc`) ? w.replaceAll(dir, "<dir>") : w.startsWith(`${dir}/`) ? "<exe>" : w).join(" ");
}

function programLine(out: string): string {
	const kept = out.split("\n").filter((l: string): boolean => !l.startsWith("reused: ") && !l.includes("Built "));
	return kept.length == 0 ? `(no program line) ${out}` : kept[kept.length - 1];
}

function foreignRunChecks(): void {
	if (!runsHere("foreignRunChecks", platform == "linux")) return;
	const dir = `${root}/foreign`;
	const same = arch == "arm64" ? "aarch64" : "x86_64";
	const other = arch == "arm64" ? "x86_64" : "aarch64";
	ensureDir(`${dir}/fake`);
	ensureDir(`${dir}/empty`);
	for (const name of [`qemu-${other}`, "darling"]) put(`${dir}/fake/${name}`, `#!/bin/sh\necho "fake ${name} $* mark=\${FOREIGN_MARK-unset}"\n`);
	put(`${dir}/fake/wine`, '#!/bin/sh\necho "fake wine $* WINEDEBUG=${WINEDEBUG-unset} mark=${FOREIGN_MARK-unset}"\n');
	put(`${dir}/fake/wasmtime`, '#!/bin/sh\necho "fake wasmtime $* WASMTIME_BACKTRACE_DETAILS=${WASMTIME_BACKTRACE_DETAILS-unset}"\n');
	execFileCapture("chmod", ["+x", ...[`qemu-${other}`, "darling", "wine", "wasmtime"].map((n: string): string => `${dir}/fake/${n}`)]);
	put(`${dir}/main.ms`, 'console.log("ran");\n');
	const target = (os: string, cpu: string, abi: string): string => `{ os: "${os}", cpu: "${cpu}", abi: "${abi}" }`;
	const nodes: string[][] = [
		["native", ""],
		["musl", target("linux", other, "musl")],
		["gnu", target("linux", other, "gnu")],
		["win", target("windows", same, "")],
		["winOther", target("windows", other, "")],
		["wasm", target("wasm", "wasm32", "")],
		["mac", target("macos", same, "")],
	];
	const lines: string[] = ['import { executable, runArtifact, path, step } from "std/build";'];
	for (const node of nodes) {
		lines.push(`export const ${node[0]} = executable({ entry: path("main.ms")${node[1] == "" ? "" : `, target: ${node[1]}`} });`);
		lines.push(`export const ${node[0]}Run = runArtifact(${node[0]});`);
	}
	lines.push('export const muslEnv = runArtifact(musl, [], { env: { FOREIGN_MARK: "set" } });');
	lines.push('export const winEnv = runArtifact(win, [], { env: { FOREIGN_MARK: "set" } });');
	lines.push('export const muslChecked = runArtifact(musl, [], { expectExitCode: 0 });');
	lines.push('export const muslSkipped = runArtifact(musl, [], { expectExitCode: 0, skipForeignChecks: true });');
	lines.push('export const muslUncheckedSkip = runArtifact(musl, [], { skipForeignChecks: true });');
	lines.push(`export const every = step({ description: "every target", inputs: [${nodes.map((node: string[]): string => node[0]).join(", ")}] });`);
	put(`${dir}/build.ms`, lines.join("\n"));
	const here = `${dir}/fake:/usr/bin:/bin`;
	foreignBuild(dir, here, ["every"], []);
	const built: string[] = [];
	for (const node of nodes) {
		if (node[0] == "native" || !foreignBuild(dir, here, [node[0]]).startsWith("exit ")) built.push(node[0]);
		else console.log(`foreign-run: skipped the ${node[0]} cases, the host bundle cannot build it`);
	}
	const has = (node: string): boolean => built.includes(node);
	const via = (flags: string[], node: string): string => {
		const out = foreignShape(dir, foreignBuild(dir, here, [...flags, `${node}Run`]));
		return out.startsWith("exit ") ? out : programLine(out);
	};
	const nativeOut = foreignBuild(dir, here, ["-fqemu", "-fwine", "nativeRun"]);
	record("a run of a binary the host runs starts it as it is", "ran", nativeOut.split("\n").includes("ran") ? "ran" : nativeOut.replaceAll("\n", "|"));
	if (has("musl")) {
		record("a linux binary of another cpu runs under qemu with -fqemu", `fake qemu-${other} <exe> mark=unset`, via(["-fqemu"], "musl"));
		const refused = via([], "musl");
		record("without -fqemu the run fails naming the switch, the target and the host", `true|true|true`,
			`${refused.includes("consider using -fqemu")}|${refused.includes(`(${other}-linux-musl)`)}|${refused.includes(`host system (${same}-linux)`)}`);
		const summary = foreignShape(dir, foreignBuild(dir, here, ["--summary=all", "muslSkipped"]));
		record("a run that checks its result and sets skipForeignChecks is skipped and the build succeeds",
			"true|true", `${!summary.startsWith("exit ") && summary.includes("(1 skipped)")}|${summary.includes("skipped")}`);
		const unchecked = foreignBuild(dir, here, ["muslUncheckedSkip"]);
		record("a run that checks nothing is not skipped by skipForeignChecks", "true|false",
			`${unchecked.includes("consider using -fqemu")}|${unchecked.includes("skipForeignChecks")}`);
		record("a checked run's refusal names skipForeignChecks too", "true", `${foreignBuild(dir, here, ["muslChecked"]).includes("-fqemu or setting skipForeignChecks")}`);
		record("a run with an environment goes through its executor, which sees the variable", `fake qemu-${other} <exe> mark=set`, programLine(foreignShape(dir, foreignBuild(dir, here, ["-fqemu", "muslEnv"]))));
		record("a run with an environment is refused naming the switch", "true", `${foreignBuild(dir, here, ["muslEnv"]).includes("consider using -fqemu")}`);
		const absent = foreignBuild(dir, `${dir}/empty`, ["-fqemu", "muslRun"]);
		record("an emulator that cannot be started fails naming it", "true", `${absent.includes(`unable to spawn interpreter qemu-${other}`)}`);
	}
	if (has("gnu")) {
		record("a dynamically linked linux binary under -fqemu without --libc-runtimes is refused naming it", "true",
			`${via(["-fqemu"], "gnu").includes("consider using --libc-runtimes")}`);
		record("--libc-runtimes gives qemu the runtime directory of the target", `fake qemu-${other} -L <dir>/libc/${other}-linux-gnu <exe> mark=unset`,
			via(["-fqemu", `--libc-runtimes=${dir}/libc`], "gnu"));
	}
	if (has("win")) record("a windows run with an environment still gets WINEDEBUG=-all", "fake wine <exe> WINEDEBUG=-all mark=set", programLine(foreignShape(dir, foreignBuild(dir, here, ["-fwine", "winEnv"]))));
	if (has("win")) record("a windows binary of the host's cpu runs under wine with WINEDEBUG=-all", "fake wine <exe> WINEDEBUG=-all mark=unset", via(["-fwine"], "win"));
	if (has("wasm")) record("a wasm binary runs under wasmtime with the directory and environment arguments",
		"fake wasmtime --dir=. -Sinherit-env <exe> WASMTIME_BACKTRACE_DETAILS=1", via(["-fwasmtime"], "wasm"));
	if (has("mac")) record("a macOS binary of the host's cpu runs under darling", "fake darling <exe> mark=unset", via(["-fdarling"], "mac"));
	if (has("winOther")) record("a target no emulator runs on this host is refused as unable to execute", "true",
		`${via(["-fwine", "-fqemu", "-fwasmtime", "-fdarling"], "winOther").includes(`unable to execute binaries from the target (${other}-windows)`)}`);
}

function headerChecks(): void {
	const dir = withDrive(`${root}/headers`);
	ensureDir(`${dir}/c`);
	put(`${dir}/build.ms`, [
		'import { configHeader, executable, installArtifact, library, Linkage, option, path, step } from "std/build";',
		'const config = configHeader({ includePath: "bf/config.h" });',
		'config.addValue("BF_BIAS", option("bias", "what bfAdd adds", 100));',
		'export const clib = library({ linkage: Linkage.Static, entry: path("clib.ms") });',
		'clib.addCSourceFile({ file: path("c/add.c") });',
		'export const user = executable({ entry: path("user.ms"), link: [clib] });',
		'user.addCSourceFile({ file: path("c/user.c") });',
		'clib.installHeader(path("c/add.h"), "bf/add.h");',
		'clib.installConfigHeader(config);',
		'export const wrap = library({ linkage: Linkage.Static, entry: path("wrap.ms") });',
		'wrap.addCSourceFile({ file: path("c/twice.c") });',
		'wrap.installLibraryHeaders(clib);',
		'wrap.installHeader(path("c/twice.h"), "bf/twice.h");',
		'export const viaWrap = executable({ entry: path("viaWrap.ms"), link: [wrap] });',
		'viaWrap.addCSourceFile({ file: path("c/via.c") });',
		'export const both = step({ description: "both executables", inputs: [user, viaWrap] });',
		'export const staged = installArtifact(clib);',
		'export const escaping = library({ linkage: Linkage.Static, entry: path("clib.ms") });',
		'if (option("escape", "install a header outside the include directory", false)) escaping.installHeader(path("c/add.h"), "../add.h");',
	].join("\n"));
	const addH = (shift: int32): string => `int bfAdd(int a, int b);\n#define BF_SHIFT ${shift}\n`;
	put(`${dir}/c/add.h`, addH(0));
	put(`${dir}/c/add.c`, "int bfAdd(int a, int b);\nint bfAdd(int a, int b) { return a + b; }\n");
	put(`${dir}/clib.ms`, "export function clibVersion(): int32 { return 1; }\n");
	put(`${dir}/c/user.c`, "#include <bf/add.h>\n#include <bf/config.h>\nint bfUser(void) { return bfAdd(1, 2) + BF_SHIFT + BF_BIAS; }\n");
	put(`${dir}/c/user.h`, "int bfUser(void);\n");
	put(`${dir}/user.ms`, '@include("./c/user.h")\nextern function bfUser(): int32;\nconsole.log(bfUser());\n');
	put(`${dir}/c/twice.h`, "int bfTwice(int a);\n");
	put(`${dir}/c/twice.c`, '#include "twice.h"\nint bfTwice(int a) { return 2 * a; }\n');
	put(`${dir}/wrap.ms`, "export function wrapVersion(): int32 { return 1; }\n");
	put(`${dir}/c/via.c`, "#include <bf/add.h>\n#include <bf/twice.h>\nint bfVia(void) { return bfTwice(4) + BF_SHIFT; }\n");
	put(`${dir}/c/via.h`, "int bfVia(void);\n");
	put(`${dir}/viaWrap.ms`, '@include("./c/via.h")\nextern function bfVia(): int32;\nconsole.log(bfVia());\n');
	const built = (node: string, extra: string[]): string => run(dir, ["run", "--colors=off", "-j1",
		`--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, ...extra, node]);
	const both = (): string => run(dir, ["build", "--colors=off", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, "both"]);
	const cold = both();
	record("an executable compiles against the headers a library it links installs, named after the link",
		"103", cold.startsWith("exit ") ? cold : lastLine(built("user", [])));
	const again = built("user", []);
	record("a no-change build reuses the executable and the library's header tree", "reused", reusedNodes(again).includes("user") ? "reused" : again);
	put(`${dir}/c/add.h`, addH(1000));
	const edited = both();
	record("an edit of an installed header builds the executable that links the library again", "1103|true",
		`${lastLine(built("user", []))}|${!edited.startsWith("exit ") && !reusedNodes(edited).includes("user") && reusedNodes(edited).includes("clib")}`);
	record("a library forwards the headers of another to the executable that links it", "1008", lastLine(built("viaWrap", [])));
	const stage = `${dir}/stage`;
	const installed = run(dir, ["build", "--colors=off", "-j1", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, `--prefix=${stage}`, "staged"]);
	const found = ["include/bf/add.h", "include/bf/config.h", "staged"].filter((sub: string): boolean => exists(`${stage}/${sub}`));
	record("installing a library puts its headers under the prefix's include directory, beside the archive",
		"include/bf/add.h|include/bf/config.h|staged", found.length == 3 ? found.join("|") : `${found.join("|")} ${installed}`);
	record("a config header a library installs reaches the executable with its new value", "1203", lastLine(built("user", ["-Dbias=200"])));
	const refused = run(dir, ["build", "--colors=off", "--list", "-Descape"]);
	record("a header destination that leaves the include directory stops configure naming it", "refused",
		refused.includes("installHeader: '../add.h' is not a path under the include directory") ? "refused" : refused);
}

function toolOutput(program: string, args: string[], dir: string): string {
	const r = execFileCapture(program, args, dir);
	return r.ok ? r.value.trim() : `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`;
}

function dynamicBuild(dir: string, command: string, extra: string[], node: string): string {
	return plain(run(dir, [command, "--colors=off", "-j1", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`, ...extra, node])).replaceAll("/private/tmp/", "/tmp/");
}

// the plan line of the compile that writes the file `output` names, wherever the store keeps it
function planOf(plan: string, output: string): string[] {
	const file = output.split("/").pop();
	const named = plan.split("\n").filter((l: string): boolean => l.split(" ").some((w: string): boolean => w.startsWith("--output=") && w.split("/").pop() == file));
	return named.length == 0 ? [] : named[0].split(" ");
}

function plannedOutput(plan: string[]): string {
	const word = plan.find((w: string): boolean => w.startsWith("--output="));
	return word == null ? "" : word.slice("--output=".length, word.length);
}

function parentOf(file: string): string {
	return file.slice(0, file.lastIndexOf("/"));
}

function elfEntries(file: string, tag: string, dir: string): string[] {
	const found: string[] = [];
	for (const line of toolOutput("readelf", ["-d", file], dir).split("\n")) {
		if (!line.includes(`(${tag})`)) continue;
		found.push(line.slice(line.indexOf("[") + 1, line.indexOf("]")));
	}
	return found;
}

function withoutEnvironment(file: string, dir: string): string {
	return toolOutput("env", ["-i", file], dir);
}

function dynamicLibraryFixture(dir: string, suffix: string): void {
	ensureDir(`${dir}/pre`);
	put(`${dir}/build.ms`, [
		'import { executable, installArtifact, library, Linkage, option, path, runArtifact, UsePkgConfig } from "std/build";',
		'const shared = option("shared", "build the library dynamically", true);',
		'export const dyn = library({ linkage: shared ? Linkage.Dynamic : Linkage.Static, entry: path("dyn.ms") });',
		'export const sta = library({ linkage: Linkage.Static, entry: path("dyn.ms") });',
		'export const app = executable({ entry: path("app.ms"), link: [dyn] });',
		'export const appSta = executable({ entry: path("app.ms"), link: [sta] });',
		'export const appRun = runArtifact(app);',
		'export const inst = installArtifact(dyn);',
		'export const sysDyn = library({ linkage: Linkage.Dynamic, entry: path("dyn.ms") });',
		'sysDyn.linkSystemLibrary("m", { usePkgConfig: UsePkgConfig.No });',
		'export const sysSta = library({ linkage: Linkage.Static, entry: path("dyn.ms") });',
		'sysSta.linkSystemLibrary("m", { usePkgConfig: UsePkgConfig.No });',
		'export const sysApp = executable({ entry: path("app.ms"), link: [sysDyn] });',
		'export const sysAppSta = executable({ entry: path("app.ms"), link: [sysSta] });',
		`export const pre = library({ linkage: Linkage.Dynamic, from: path("pre/libpre${suffix}") });`,
		'export const appPre = executable({ entry: path("app.ms"), link: [pre] });',
		'export const instPre = installArtifact(pre);',
	].join("\n"));
	put(`${dir}/dyn.h`, "int dynOne(void);\n");
	put(`${dir}/dyn.ms`, '@exportName("dynOne")\nexport function dynOne(): int32 { return 1; }\n');
	put(`${dir}/app.ms`, '@include("./dyn.h")\nextern function dynOne(): int32;\nconsole.log(dynOne());\n');
}

function libraryInitChecks(): void {
	if (!runsHere("libraryInitChecks", platform == "linux" || platform == "darwin")) return;
	const suffix = platform == "darwin" ? ".dylib" : ".so";
	const init = `${root}/dynamicLibraryInit`;
	ensureDir(init);
	put(`${init}/second.ms`, [
		"function make(): int32 {",
		'\tconsole.log("second ran");',
		"\treturn 0;",
		"}",
		"let base = make();",
		"export function offset(): int32 { return base; }",
	].join("\n") + "\n");
	put(`${init}/lib.ms`, [
		'import { offset } from "./second";',
		'import { platform } from "std/process";',
		"function compute(): int32 {",
		'\tconsole.log("lib ran");',
		"\tlet total = 0;",
		"\tfor (let i = 0; i < 42; i += 1) total += 1;",
		"\treturn total;",
		"}",
		"let held = compute();",
		'@exportName("libGet")',
		"export function get(): int32 { return held + offset(); }",
		'@exportName("libPlat")',
		"export function plat(): int32 { return platform.length as int32; }",
	].join("\n") + "\n");
	put(`${init}/lib.h`, "void libMsMain(void);\nint libGet(void);\nint libPlat(void);\n");
	put(`${init}/plat.ms`, [
		'import { platform } from "std/process";',
		'@include("./lib.h")',
		"extern function libPlat(): int32;",
		"console.log(`${libPlat()}|${platform.length}`);",
	].join("\n") + "\n");
	put(`${init}/staticHost.c`, "#include <stdio.h>\nvoid libMsMain(void);\nint libGet(void);\nint main(void) { libMsMain(); printf(\"%d\\n\", libGet()); return 0; }\n");
	put(`${init}/before.ms`, '@include("./lib.h")\nextern function libGet(): int32;\nconsole.log("exe");\nconsole.log(libGet());\n');
	put(`${init}/after.ms`, [
		'@include("./lib.h")',
		"extern function libMsMain(): void;",
		"extern function libGet(): int32;",
		"extern function libPlat(): int32;",
		"console.log(\"exe\");",
		"libMsMain();",
		"console.log(libGet());",
		"console.log(libPlat());",
	].join("\n") + "\n");
	put(`${init}/host.c`, [
		"#include <dlfcn.h>",
		"#include <stdio.h>",
		"int main(int argc, char** argv) {",
		"\tvoid* lib = dlopen(argv[1], RTLD_NOW);",
		'\tif (lib == 0) { printf("dlopen failed\\n"); return 1; }',
		'\tprintf("loaded\\n");',
		"\tfflush(stdout);",
		"\tfor (int i = 2; i < argc; i += 1) ((void (*)(void))dlsym(lib, argv[i]))();",
		'\tprintf("%d\\n", ((int (*)(void))dlsym(lib, "libGet"))());',
		"\treturn 0;",
		"}",
	].join("\n") + "\n");
	const identity = suffix == ".so" ? "--passL=-Wl,-soname,libinit.so" : "--passL=-Wl,-install_name,@rpath/libinit.dylib";
	toolOutput(compiler, ["build", "lib.ms", "--colors=off", "--app=lib", `--output=${init}/libinit${suffix}`, identity], init);
	toolOutput(compiler, ["build", "lib.ms", "--colors=off", "--app=lib", "--main-prefix=lib", `--output=${init}/libprefixed${suffix}`], init);
	toolOutput(compiler, ["build", "lib.ms", "--colors=off", "--app=staticlib", "--main-prefix=lib", `--output=${init}/lib.a`], init);
	const linkedDynamic = [`--passL=${init}/libinit${suffix}`, `--passL=-Wl,-rpath,${init}`];
	const made = toolOutput(compiler, ["build", "before.ms", "--colors=off", ...linkedDynamic, `--output=${init}/beforeDynamic`], init);
	record("a program that links a shared library finds the library's top level run before its own",
		"second ran|lib ran|exe|42", exists(`${init}/beforeDynamic`) ? withoutEnvironment(`${init}/beforeDynamic`, init).split("\n").join("|") : plain(made).split("\n").slice(0, 3).join(" "));
	const cc = toolOutput("cc", ["host.c", "-o", "host", "-ldl"], init);
	const host = (library: string, extra: string[]): string => exists(`${init}/host`) ? toolOutput(`${init}/host`, [`${init}/${library}${suffix}`, ...extra], init).split("\n").join("|") : cc;
	record("a C host that loads a shared library sees its top level run once, at load", "second ran|lib ran|loaded|42", host("libinit", []));
	const stoppedBy = (out: string, text: string): string => out.includes(text) ? "stopped by name" : out;
	record("a C host that calls MsMain on a shared library that ran its init at load is stopped by name",
		"stopped by name", stoppedBy(host("libinit", ["MsMain"]), "initialised a second time"));
	record("a C host that calls MsDestroyGlobals twice is stopped by name",
		"stopped by name", stoppedBy(host("libinit", ["MsDestroyGlobals", "MsDestroyGlobals"]), "destroyed its globals a second time"));
	const plat = toolOutput(compiler, ["build", "plat.ms", "--colors=off", ...linkedDynamic, `--output=${init}/plat`], init);
	record("a program that links a shared library reads the library's own std/process platform, not zero",
		`${platform.length}|${platform.length}`, exists(`${init}/plat`) ? withoutEnvironment(`${init}/plat`, init).trim().split("\n").pop() : plain(plat).split("\n").slice(0, 3).join(" "));
	record("a shared library built with --main-prefix exports its init under that prefix, and a host that calls it after the load-time init is stopped by name",
		"stopped by name", stoppedBy(host("libprefixed", ["libMsMain"]), "initialised a second time"));
	const results: string[] = [];
	for (const program of ["before", "after"]) {
		const exe = `${init}/${program}Static`;
		const built = toolOutput(compiler, ["build", `${program}.ms`, "--colors=off", `--passL=${init}/lib.a`, `--output=${exe}`], init);
		results.push(exists(exe) ? withoutEnvironment(exe, init).split("\n").join(",") : plain(built).split("\n").slice(0, 3).join(" "));
	}
	record("a program that links a static MetaScript library importing std/process keeps its modules apart from the library's, which run once on its prefixed init",
		`exe,0|exe,second ran,lib ran,42,${platform.length}`, results.join("|"));
	toolOutput(compiler, ["build", "lib.ms", "--colors=off", "--app=staticlib", "--main-prefix=lib", "--release", `--output=${init}/librel.a`], init);
	const relHost = toolOutput("cc", ["staticHost.c", `${init}/librel.a`, "-o", "staticHost", ...(platform == "darwin" ? [] : ["-lm", "-lpthread", "-ldl"])], init);
	record("a C toolchain other than the bundle links a release static library and runs its init",
		"second ran|lib ran|42", exists(`${init}/staticHost`) ? toolOutput(`${init}/staticHost`, [], init).split("\n").join("|") : relHost.split("\n").slice(0, 2).join(" "));
	const refused = toolOutput(compiler, ["build", "before.ms", "--colors=off", "--main-prefix=lib", `--output=${init}/refused`], init);
	record("--main-prefix on an executable is refused naming the app modes", "true", `${plain(refused).includes("--app=lib or --app=staticlib")}`);
}

function dynamicLibraryChecks(): void {
	if (!runsHere("dynamicLibraryChecks", platform == "linux" || platform == "darwin")) return;
	const dir = `${root}/dynamicLibrary`;
	ensureDir(dir);
	const mac = platform == "darwin";
	const suffix = mac ? ".dylib" : ".so";
	dynamicLibraryFixture(dir, suffix);
	const file = `libdyn${suffix}`;
	const identity = mac ? "--passL=-Wl,-install_name,@rpath/libdyn.dylib" : "--passL=-Wl,-soname,libdyn.so";
	const out = `${dir}/out`;
	const dynPlan = planOf(dynamicBuild(dir, "build", ["--dry-run"], "dyn"), `${out}/${file}`);
	record("a dynamic library node plans a shared-library build named lib<name> with its identity flag",
		"true|true|false", `${dynPlan.includes("--app=lib")}|${dynPlan.includes(identity)}|${dynPlan.includes("--app=staticlib")}`);
	const staPlan = planOf(dynamicBuild(dir, "build", ["--dry-run"], "sta"), `${out}/sta`);
	record("its static twin still plans the archive build, with no identity flag",
		"true|false|false", `${staPlan.includes("--app=staticlib")}|${staPlan.includes("--app=lib")}|${staPlan.includes(identity)}`);
	const built = dynamicBuild(dir, "build", [], "dyn");
	if (!exists(`${out}/${file}`)) return record("a dynamic library node writes lib<name> in the output directory", "written", built);
	if (mac) {
		record("the library's install name is @rpath/lib<name>.dylib", "@rpath/libdyn.dylib",
			toolOutput("otool", ["-D", `${out}/${file}`], dir).split("\n").pop());
	} else {
		record("the library is a shared object whose SONAME is lib<name>.so", "true|libdyn.so",
			`${toolOutput("file", [`${out}/${file}`], dir).includes("shared object")}|${elfEntries(`${out}/${file}`, "SONAME", dir).join(",")}`);
	}
	dynamicBuild(dir, "build", [], "app");
	const appPlan = planOf(dynamicBuild(dir, "build", ["--dry-run"], "app"), `${out}/app`);
	const libPlanned = plannedOutput(dynPlan);
	record("an executable that links it names the library's stored file and the rpath of its directory",
		"true|true", `${libPlanned != "" && appPlan.includes(`--passL=${libPlanned}`)}|${appPlan.includes(`--passL=-Wl,-rpath,${parentOf(libPlanned)}`)}`);
	const stored = `${dir}/store/`;
	if (mac) {
		const commands = toolOutput("otool", ["-l", `${out}/app`], dir).replaceAll("/private/tmp/", "/tmp/");
		record("the executable records the install name and an rpath of the library's directory", "true|true",
			`${commands.includes("@rpath/libdyn.dylib")}|${commands.includes(`path ${stored}`)}`);
	} else {
		record("the executable records NEEDED lib<name>.so and a RUNPATH of the library's stored directory", "libdyn.so|true",
			`${elfEntries(`${out}/app`, "NEEDED", dir).filter((n: string): boolean => n == "libdyn.so").join(",")}|${elfEntries(`${out}/app`, "RUNPATH", dir).some((p: string): boolean => p.startsWith(stored) && exists(`${p}/${file}`))}`);
		dynamicBuild(dir, "build", [], "appSta");
		record("the executable of the static twin records no NEEDED for the library", "",
			elfEntries(`${out}/appSta`, "NEEDED", dir).filter((n: string): boolean => n.includes("dyn")).join(","));
	}
	record("the executable runs from a shell with an empty environment", "1", withoutEnvironment(`${out}/app`, dir));
	record("the executable runs through runArtifact", "1", programLine(dynamicBuild(dir, "build", [], "appRun")));

	const sysPlan = dynamicBuild(dir, "build", ["--dry-run"], "sysApp");
	const sysLib = planOf(sysPlan, `${out}/libsysDyn${suffix}`);
	const sysApp = planOf(sysPlan, `${out}/sysApp`);
	const sysAppSta = planOf(dynamicBuild(dir, "build", ["--dry-run"], "sysAppSta"), `${out}/sysAppSta`);
	record("a static library's system library is forwarded to the executable and a dynamic library's is not",
		"true|false|true", `${sysLib.includes("--passL=-lm")}|${sysApp.includes("--passL=-lm")}|${sysAppSta.includes("--passL=-lm")}`);

	const stage = `${dir}/stage`;
	const installed = dynamicBuild(dir, "build", [`--prefix=${stage}`], "inst");
	record("installArtifact of a dynamic library installs it under its emitted name", file,
		exists(`${stage}/${file}`) && !exists(`${stage}/inst`) && !exists(`${stage}/dyn`) ? file : installed);
	if (!mac) {
		const beside = toolOutput(compiler, ["build", "app.ms", "--colors=off", `--passL=${stage}/${file}`, "--passL=-Wl,-rpath,$ORIGIN", `--output=${stage}/user`], dir);
		record("an executable with an $ORIGIN rpath beside the installed library runs", "1", exists(`${stage}/user`) ? withoutEnvironment(`${stage}/user`, dir) : beside);
	}

	const again = dynamicBuild(dir, "build", [], "app");
	record("a no-change build reuses the library and the executable", "true|true", `${reusedNodes(again).includes("dyn")}|${reusedNodes(again).includes("app")}`);
	put(`${dir}/dyn.ms`, '@exportName("dynOne")\nexport function dynOne(): int32 { return 2; }\n');
	const edited = dynamicBuild(dir, "build", [], "app");
	record("an edit of the library's source builds the library and the executable that links it again",
		"false|false|2", `${reusedNodes(edited).includes("dyn")}|${reusedNodes(edited).includes("app")}|${withoutEnvironment(`${out}/app`, dir)}`);
	const archived = dynamicBuild(dir, "build", ["-Dshared=false"], "dyn");
	record("switching linkage builds the library node again, as an archive",
		"false|true", `${reusedNodes(archived).includes("dyn")}|${toolOutput("file", [`${out}/dyn`], dir).includes("archive")}`);

	const prebuilt = `${dir}/pre/libpre${suffix}`;
	toolOutput(compiler, ["build", "dyn.ms", "--colors=off", "--app=lib", `--output=${prebuilt}`, `--passL=-Wl,-${mac ? "install_name,@rpath/libpre.dylib" : "soname,libpre.so"}`], dir);
	const prePlan = planOf(dynamicBuild(dir, "build", ["--dry-run"], "appPre"), `${out}/appPre`);
	dynamicBuild(dir, "build", [`--prefix=${stage}`], "instPre");
	const preBuilt = dynamicBuild(dir, "build", [], "appPre");
	record("a dynamic library made from a prebuilt file is linked by path with an rpath and installed under its basename",
		"true|true|true|2", `${prePlan.includes(`--passL=${prebuilt}`)}|${prePlan.includes(`--passL=-Wl,-rpath,${dir}/pre`)}|${exists(`${stage}/libpre${suffix}`)}|${exists(`${out}/appPre`) ? withoutEnvironment(`${out}/appPre`, dir) : preBuilt}`);

	if (mac) return;
	dynamicBuild(dir, "build", [], "app");
	const moved = `${dir}/moved`;
	ensureDir(moved);
	const runpath = elfEntries(`${out}/app`, "RUNPATH", dir).find((p: string): boolean => p.startsWith(stored)) ?? `${out}`;
	copyFile(`${runpath}/${file}`, `${moved}/${file}`);
	removeAll(`${runpath}/${file}`);
	const lost = withoutEnvironment(`${out}/app`, dir);
	const found = toolOutput("env", [`LD_LIBRARY_PATH=${moved}`, `${out}/app`], dir);
	copyFile(`${moved}/${file}`, `${runpath}/${file}`);
	record("with a soname and an rpath the executable fails once the library file is moved and runs again under LD_LIBRARY_PATH",
		"true|2", `${lost.includes("cannot open shared object file")}|${found}`);
}

function commandEnvironmentCache(): void {
	const dir = withDrive(`${root}/commandEnvironment`);
	ensureDir(dir);
	put(`${dir}/build.ms`, [
		'import { path, systemCommand } from "std/build";',
		'const args = ["sh", "-c", \'test "$BUILD_AUDIT_MODE" = good\'];',
		'export const check = systemCommand(args, { expectExitCode: 0 });',
		'export const fixed = systemCommand([...args, "fixed"], {',
		'  expectExitCode: 0, env: { BUILD_AUDIT_MODE: "good" } });',
		'export const clear = systemCommand(["sh", "-c", \'test -z "$BUILD_AUDIT_MODE"\'], { expectExitCode: 0 });',
		'clear.clearEnvironment();',
		'export const required = systemCommand(["sh", "-c", \'test "$LOGONSERVER" = good\'], { expectExitCode: 0 });',
		'required.clearEnvironment();',
		'export const frame = systemCommand(["sh", "-c", "exit 0"], { expectExitCode: 0 });',
		'export const wrapped = systemCommand(["sh", "-c", "exit 0"], {',
		'  expectExitCode: 0, env: { BUILD_AUDIT_MODE: "good" } });',
		'export const input = systemCommand(["sh", "-c", \'test "$(cat "$INPUT_FILE")" = good\'], { expectExitCode: 0 });',
		'input.setEnvironmentVariable("INPUT_FILE", path("input.txt"));',
	].join("\n"));

	const good = ["BUILD_AUDIT_MODE=good"];
	const bad = ["BUILD_AUDIT_MODE=bad"];
	record("a cached check observes a changed inherited variable", "ran|reused|check failed|reused",
		commandOutcomes(dir, "check", [good, good, bad, good]));
	record("an overridden inherited value does not invalidate a command", "ran|reused",
		commandOutcomes(dir, "fixed", [good, bad]));
	record("clearing the environment masks an ordinary inherited change", "ran|reused",
		commandOutcomes(dir, "clear", [good, bad]));
	if (platform == "windows") {
		record("clearing the Windows environment still inherits required variables", "ran|check failed",
			commandOutcomes(dir, "required", [["LOGONSERVER=good"], ["LOGONSERVER=bad"]]));
	} else {
		const direct = commandOutcomes(dir, "frame", [good, good]);
		const wrapped = commandOutcomes(dir, "wrapped", [good, good]);
		record("direct and /usr/bin/env launches do not share a cache entry", "ran|reused|ran|reused",
			`${direct}|${wrapped}`);
	}
	// The space quotes the complete argv token for Git Bash's env.exe, which otherwise splits at the newline.
	const a = platform == "windows" ? "BUILD_AUDIT_A=x value" : "BUILD_AUDIT_A=x";
	const single = ["-u", "BUILD_AUDIT_B", `${a}\nBUILD_AUDIT_B=y`];
	const split = [a, "BUILD_AUDIT_B=y"];
	record("environment entries are framed independently of newlines and order", "ran|ran|reused",
		commandOutcomes(dir, "frame", [single, split, [split[1], split[0]]]));
	record("an empty environment value is not an absent name", "ran|ran|reused",
		commandOutcomes(dir, "frame", [["-u", "BUILD_AUDIT_A"], ["BUILD_AUDIT_A="], ["BUILD_AUDIT_A="]]));
	put(`${dir}/input.txt`, "good");
	const first = commandOutcomes(dir, "input", [good, good]);
	put(`${dir}/input.txt`, "bad");
	record("a file-valued environment variable depends on the file contents", "ran|reused|check failed",
		`${first}|${commandOutcomes(dir, "input", [good])}`);
}

function commandOutcomes(dir: string, node: string, environments: string[][]): string {
	const outcomes: string[] = [];
	for (const args of environments) {
		const result = execFileCapture("env", args.concat([
			compiler,
			"build",
			node,
			"--colors=off",
			`--global-cache-dir=${dir}/store`,
			`--cache-dir=${dir}/cache`,
		]), dir);
		if (result.ok) {
			outcomes.push(result.value.includes(`reused: ${node}`) ? "reused" : "ran");
			continue;
		}
		const error = result.error;
		const output = error.output + error.errorOutput;
		outcomes.push(error.exitCode == 1 && output.includes("exited with 1, expected 0")
			? "check failed" : `exit ${error.exitCode}: ${output}`);
	}
	return outcomes.join("|");
}

function projectBindingChecks(): void {
	ensureDir(`${root}/bindingLibrary`);
	put(`${root}/bindingLibrary/build.ms`, "export default {};\n");
	put(`${root}/bindingLibrary/index.ms`, 'export const greeting = "binding-ok";\n');
	const graph = '\nimport { systemCommand } from "std/build";\n';
	const usesDep = 'import { greeting } from "lib/index";\n' +
		'export default systemCommand(["echo", greeting]);\n';
	const command = ["add", "lib@file:../bindingLibrary", "-D"];
	const devDeps = 'devDeps: {\n\t\t"lib": "file:../bindingLibrary",\n\t}';
	const edited = `{\n\t${devDeps},\n\t}`;
	const local = 'function project(x: { entry: string }): string { return x.entry; }\n' +
		'const label = project({ entry: "not-settings" });';
	const valueCases = [
		{ name: "named alias", source: 'import { project as config } from "std/build";\nconfig({});' },
		{ name: "namespace", source: 'import * as build from "std/build";\nbuild.project({});' },
		{ name: "mixed", source: 'import { project, type project as Fn } from "std/build";\nproject({});' },
		{ name: "mixed reverse", source: 'import { type project, project as config } from "std/build";\nconfig({});' },
		{ name: "alias beside a local", source: 'import { project as config } from "std/build";\n' + local + '\nconfig({});' },
	];
	for (let i: int32 = 0; i < valueCases.length; i += 1) {
		const cell = valueCases[i];
		const dir = `${root}/valueBinding${i}`;
		ensureDir(dir);
		const file = `${dir}/build.ms`;
		put(file, cell.source + graph + usesDep);
		const add = run(dir, command);
		const content = try readFile(file) catch "";
		record(`add edits the value binding (${cell.name})`, "passed|exact|binding-ok", [
			passes(add),
			content == cell.source.replace("{}", edited) + graph + usesDep ? "exact" : "wrong edit",
			run(dir, ["build", "--colors=off"]),
		].join("|"));
	}
	const mixedScaffold = `${root}/mixedScaffold`;
	ensureDir(mixedScaffold);
	const mixed = 'import { project, type project as Fn } from "std/build";' + graph + usesDep;
	const mixedFile = `${mixedScaffold}/build.ms`;
	put(mixedFile, mixed);
	const added = run(mixedScaffold, command);
	const scaffold = try readFile(mixedFile) catch "";
	const expected = `project({\n\t${devDeps},\n});\n${mixed}`;
	record("add reuses the value specifier in a mixed import", "passed|reused|binding-ok", [
		passes(added), scaffold == expected ? "reused" : "wrong edit",
		run(mixedScaffold, ["build", "--colors=off"]),
	].join("|"));

	const refused = [
		{ name: "local function", source: local },
		{ name: "shadowed import", source: 'import { project } from "std/build";\n' + local },
		{ name: "type clause", source: 'import type { project } from "std/build";' },
		{ name: "type specifier", source: 'import { type project } from "std/build";' },
		{ name: "type alias first", source: 'import { type project, project as config } from "std/build";\nproject({});' },
		{ name: "two declarations", source: 'import { project } from "std/build";\nproject({});\nproject({});' },
		{ name: "nonliteral settings", source: 'import { project } from "std/build";\nconst options = {};\nproject(options);' },
		{ name: "unbound nested use", source: 'console.log(project({}));' },
	];
	for (let i: int32 = 0; i < refused.length; i += 1) {
		const cell = refused[i];
		const dir = `${root}/refusedBinding${i}`;
		ensureDir(dir);
		const file = `${dir}/build.ms`;
		put(file, cell.source + graph + 'export default systemCommand(["echo", "untouched"]);\n');
		const before = readFileBytes(file);
		const add = run(dir, command);
		const after = readFileBytes(file);
		record(`add refuses byte-identically (${cell.name})`, "refused|unchanged", [
			add.startsWith("exit 1:") && add.includes("using a value import") ? "refused" : add,
			before.ok && after.ok && before.value.toHex() == after.value.toHex()
				? "unchanged" : "changed",
		].join("|"));
	}
	const dir = `${root}/projectProperty`;
	ensureDir(dir);
	put(`${dir}/build.ms`, 'const metadata = { project: "label" };\n' +
		'const label = metadata.project;' + graph + usesDep);
	record("a property named project does not block adding settings", "passed|binding-ok", [
		passes(run(dir, command)), run(dir, ["build", "--colors=off"]),
	].join("|"));
}

const WATCH_DRIVER = [
	"cd \"$1\" || exit 2",
	"\"$2\" build --colors=off -j1 \"$3\" --watch > log.txt 2>&1 &",
	"pid=$!",
	"trap 'kill $pid 2>/dev/null; wait $pid 2>/dev/null' EXIT",
	"waiting() { i=0; while [ $i -lt 200 ]; do",
	"\t[ \"$(grep -c '^watching' log.txt)\" -ge \"$1\" ] && return 0",
	"\tkill -0 $pid 2>/dev/null || { echo \"msc exited before watching $1\"; return 1; }",
	"\ti=$((i+1)); sleep 0.1; done; echo \"no watching line $1 in 20 s\"; return 1; }",
	"waiting 1 || exit 0",
	"eval \"$4\"",
	"waiting 2 || exit 0",
	"echo ok",
	"",
].join("\n");

function watchedTree(name: string, files: string[]): string {
	const dir = `${root}/watchedInputs/${name}`;
	ensureDir(`${dir}/tree/sub`);
	for (const f of files) put(`${dir}/${f}`, "one\n");
	put(`${dir}/build.ms`, [
		"import { systemCommand, path } from \"std/build\";",
		`export const t = systemCommand(["sh", "-c", "echo x >> ${dir}/count.t"]);`,
		"t.addFileArg(path(\"tree\"));",
		"t.expectExitCode(0);",
		"",
	].join("\n"));
	return dir;
}

function watchedEdit(dir: string, node: string, edit: string): string {
	const driver = `${root}/watchedInputs/driver.sh`;
	if (!exists(driver)) put(driver, WATCH_DRIVER);
	const r = execFileCapture("sh", [driver, dir, compiler, node, edit], root);
	return r.ok ? r.value.trim() : `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`;
}

function watchInputChecks(): void {
	if (!runsHere("watchInputChecks", platform == "linux")) return;
	ensureDir(`${root}/watchedInputs`);
	const added = watchedTree("added", ["tree/a.txt"]);
	record("build --watch reruns a command with a directory argument when a file is added to the directory", "ok|2", `${watchedEdit(added, "t", "sleep 0.3; echo n > tree/new.txt")}|${lines(`${added}/count.t`)}`);
	const deep = watchedTree("deep", ["tree/sub/a.txt"]);
	record("build --watch reruns it when a file is added to a subdirectory of the directory", "ok|2", `${watchedEdit(deep, "t", "sleep 0.3; echo n > tree/sub/new.txt")}|${lines(`${deep}/count.t`)}`);
	const removed = watchedTree("removed", ["tree/a.txt", "tree/b.txt"]);
	record("build --watch reruns it when a file is removed from the directory", "ok|2", `${watchedEdit(removed, "t", "sleep 0.3; rm tree/b.txt")}|${lines(`${removed}/count.t`)}`);
	const beside = watchedTree("beside", ["a.txt"]);
	put(`${beside}/build.ms`, [
		"import { systemCommand, path } from \"std/build\";",
		`export const t = systemCommand(["sh", "-c", "echo x >> ${beside}/count.t"]);`,
		"t.addFileInput(path(\"a.txt\"));",
		"t.expectExitCode(0);",
		"",
	].join("\n"));
	record("build --watch does not rebuild when a file is added beside the single-file input of a node", "no watching line 2 in 20 s|1", `${watchedEdit(beside, "t", "sleep 0.3; echo n > extra.txt")}|${lines(`${beside}/count.t`)}`);
}

function configureCacheChecks(): void {
	const configured = (out: string): string => out.includes("configured") ? "evaluated" : "cached";
	const exeProject = `${root}/exeProject`;
	ensureDir(exeProject);
	put(`${exeProject}/build.ms`, [
		"import { systemCommand, option, mscExe } from \"std/build\";",
		"console.log(\"configured\");",
		"const tag = option(\"tag\", \"a label\") ?? \"none\";",
		"export default systemCommand([\"echo\", `exe=${mscExe()} tag=${tag}`]);",
		"",
	].join("\n"));
	const compilerDir = compiler.slice(0, compiler.lastIndexOf("/"));
	const copies = [`${compilerDir}/mscPinA`, `${compilerDir}/mscPinB`];
	for (const c of copies) {
		copyFile(compiler, c);
		execFileCapture("chmod", ["+x", c], compilerDir);
	}
	function runExe(path: string, extra: string[] = []): string {
		const out = execFileCapture(path, ["build", "--colors=off", ...extra], exeProject);
		return out.ok ? out.value : `failed: ${out.error.output}${out.error.errorOutput}`;
	}
	const exeRuns = [runExe(copies[0]), runExe(copies[1]), runExe(copies[1]), runExe(copies[1], ["-Dtag=x"])];
	for (const c of copies) removeAll(c);
	record("a graph that read the compiler's path is configured again by a compiler at another path", `${copies[0]}|${copies[1]}`,
		exeRuns.slice(0, 2).map((o: string): string => { const at = o.indexOf("exe=", 0); return at < 0 ? o : o.slice(at + 4, o.indexOf(" ", at)).replaceAll("\\", "/"); }).join("|"));
	record("a build with nothing changed reuses the configure that read the compiler's path", "cached", configured(exeRuns[2]));
	record("a -D option still configures again", "evaluated", configured(exeRuns[3]));

	const configurer = `${exeProject}/out/.configure/configurer.bin`;
	const before = changeStamp(configurer);
	const tagged = (tag: string): string => configured(runExe(compiler, [`-Dtag=${tag}`]));
	record("each -D option set keeps its own configured graph", "evaluated|evaluated|cached|cached", [tagged("a"), tagged("b"), tagged("a"), tagged("b")].join("|"));
	record("a new -D option set runs the saved configurer without compiling build.ms again", before, changeStamp(configurer));
	const edited = readFile(`${exeProject}/build.ms`);
	put(`${exeProject}/build.ms`, `${edited.ok ? edited.value : ""}// edited\n`);
	record("an edit to build.ms compiles the configurer again", "evaluated", tagged("a"));
	record("the edited build.ms replaced the saved configurer", "true", `${changeStamp(configurer) != before && before != ""}`);

	const twice = `${root}/globTwice`;
	ensureDir(`${twice}/src`);
	put(`${twice}/src/a.txt`, "x\n");
	put(`${twice}/build.ms`, [
		"import { systemCommand, option, glob } from \"std/build\";",
		"console.log(\"configured\");",
		"const tag = option(\"tag\", \"a label\") ?? \"none\";",
		"const first = glob(\"src/*.txt\");",
		"const again = glob(\"src/*.txt\");",
		"export default systemCommand([\"echo\", `globs=${first.length}:${again.length}`]);",
		"",
	].join("\n"));
	const twiceRun = (extra: string[] = []): string => { const out = execFileCapture(compiler, ["build", "--colors=off", ...extra], twice); return out.ok ? out.value : `failed: ${out.error.output}${out.error.errorOutput}`; };
	const twiceRuns = [twiceRun(), twiceRun()];
	const graphs = readDir(`${twice}/out/.configure`).filter((n: string): boolean => n.endsWith(".json") && n != "configurer.json");
	const cachedRead = graphs.length == 1 ? readFile(`${twice}/out/.configure/${graphs[0]}`) : readFile(`${twice}/missing`);
	const cachedText = cachedRead.ok ? cachedRead.value : "";
	record("a glob build.ms calls twice is one listing the cached configure takes again", "1", `${cachedText.split("\"pattern\":").length - 1}`);
	put(`${twice}/src/b.txt`, "x\n");
	twiceRuns.push(twiceRun());
	twiceRuns.push(twiceRun(["-Dtag=t"]));
	record("a glob called twice still answers both calls, reuses on a hit, and configures again on a new file or -D option", "evaluated 1:1|cached|evaluated 2:2|evaluated",
		twiceRuns.map((o: string, i: number): string => { const at = o.indexOf("globs=", 0); return i == 0 || i == 2 ? `${configured(o)} ${at < 0 ? o : o.slice(at + 6, at + 9)}` : configured(o); }).join("|"));

	const hostSource = (path: string): string => { const r = readFile(path); return r.ok ? r.value : ""; };
	const externs = hostSource("std/build/graph.ms").split("\n").filter((l: string): boolean => l.startsWith("extern function msBuild")).map((l: string): string => l.slice("extern function ".length, l.indexOf("(")));
	const configureText = hostSource("src/compiler/build/configure.ms");
	record("every host function build.ms can call says what keeps the cached graph true to it", "",
		externs.filter((n: string): boolean => !configureText.includes(`{ name: "${n}", fn: `) || configureText.includes(`{ name: "${n}", fn: `) && configureText.includes(`covered: ""`)).join(","));
}

// A compile node's output stays in the store, where every consumer is handed it; only the invocation's target and an
// install put a copy under out/, as Zig keeps a compile step's output in its cache and fills the prefix by install only
function compileStoreChecks(): void {
	const dir = `${root}/compileStore`;
	ensureDir(dir);
	put(`${dir}/a.ms`, 'console.log("a");\n');
	put(`${dir}/b.ms`, 'console.log("b");\n');
	put(`${dir}/build.ms`, [
		'import { executable, installArtifact, option, path, runArtifact, systemCommand } from "std/build";',
		'const entry = option("entry", "the program the executable builds", "a.ms");',
		"export const app = executable({ entry: path(entry) });",
		"export const ran = runArtifact(app);",
		'export const shown = systemCommand(["echo", app]);',
		"shown.captureStdOut();",
		"export const placed = installArtifact(app);",
		"",
	].join("\n"));
	const installed = `${dir}/out/app${platform == "windows" ? ".exe" : ""}`;
	const handed = (entry: string): string => {
		const out = run(dir, ["build", "--colors=off", `-Dentry=${entry}`, "shown"]);
		const text = readFile(`${out.split(" → ").pop()}/stdout`);
		return text.ok ? text.value.trim() : `unreadable: ${out}`;
	};
	const ranBy = (program: string): string => {
		const r = execFileCapture(program, [], dir);
		return r.ok ? r.value.trim() : `exit ${r.error.exitCode}`;
	};
	const same = (a: string, b: string): string => {
		const left = readFileBytes(a);
		const right = readFileBytes(b);
		return left.ok && right.ok && Buffer.compare(left.value, right.value) == 0 ? "same" : left.ok && right.ok ? "differ" : "missing";
	};
	const ranOut = run(dir, ["build", "--colors=off", "ran"]);
	record("a compile node that is only an input of the target leaves nothing under out/", "absent|a", `${exists(installed) ? "present" : "absent"}|${ranOut.split("\n").includes("a") ? "a" : ranOut}`);
	const first = handed("a.ms");
	const second = handed("b.ms");
	record("a consumer is handed the stored output, which a build with other options leaves as it was", "two paths|a|b",
		`${first != second ? "two paths" : `one path ${first}`}|${ranBy(first)}|${ranBy(second)}`);
	run(dir, ["build", "--colors=off", "-Dentry=a.ms", "app"]);
	record("the target of the invocation is installed at out/<name> from the store", "same|a", `${same(installed, first)}|${ranBy(installed)}`);
	const placed = `${dir}/out/placed`;
	run(dir, ["build", "--colors=off", "-Dentry=b.ms", "placed"]);
	record("installArtifact copies the stored output to the prefix under the install's name", "same|b|a", `${same(placed, second)}|${ranBy(placed)}|${ranBy(installed)}`);
	const store = `${dir}/sharedStore`;
	const both = execFileCapture("sh", ["-c", `"$0" build ran --colors=off -Dentry=a.ms --global-cache-dir="$1" > one.log 2>&1 & "$0" build ran --colors=off -Dentry=a.ms --global-cache-dir="$1" > two.log 2>&1 & wait`, compiler, store], dir);
	const reusedBy = ["one.log", "two.log"].filter((log: string): boolean => (try readFile(`${dir}/${log}`) catch "").split("\n").some((line: string): boolean => line.startsWith("reused: ") && line.substring(8).split(", ").includes("app")));
	record("two builders of one compile node at once compile it once and the other reuses it", "1", both.ok ? `${reusedBy.length}` : `sh failed: ${both.error.output}${both.error.errorOutput}`);
	const commandTree = `${dir}/sharedCommand`;
	ensureDir(commandTree);
	put(`${commandTree}/build.ms`, 'import { systemCommand } from "std/build";\nexport const slow = systemCommand(["sh", "-c", "sleep 3; echo once"], { description: "a slow stored command" });\nslow.captureStdOut();\n');
	const commandBoth = execFileCapture("sh", ["-c", `"$0" build slow --colors=off --global-cache-dir="$1" > one.log 2>&1 & "$0" build slow --colors=off --global-cache-dir="$1" > two.log 2>&1 & wait`, compiler, `${dir}/commandStore`], commandTree);
	const commandReusedBy = ["one.log", "two.log"].filter((log: string): boolean => (try readFile(`${commandTree}/${log}`) catch "").split("\n").some((line: string): boolean => line.startsWith("reused: ") && line.substring(8).split(", ").includes("slow")));
	record("two builders of one stored command at once run it once and the other reuses it", "1", commandBoth.ok ? `${commandReusedBy.length}` : `sh failed: ${commandBoth.error.output}${commandBoth.error.errorOutput}`);
	const portableStore = `--global-cache-dir=${dir}/portableStore`;
	const portableTree = (name: string): string => {
		const tree = `${dir}/${name}`;
		ensureDir(tree);
		put(`${tree}/main.ms`, 'console.log("portable");\n');
		put(`${tree}/build.ms`, 'import { executable, path } from "std/build";\nexport const portable = executable({ entry: path("main.ms"), trimpath: true });\n');
		return tree;
	};
	const firstTree = portableTree("portableFirst");
	const firstBuild = run(firstTree, ["build", "--colors=off", portableStore, "portable"]);
	removeAll(firstTree);
	const secondBuild = run(portableTree("portableSecond"), ["build", "--colors=off", portableStore, "portable"]);
	record("a trimpath executable is reused by another tree after the tree that built it is deleted", "built|reused",
		`${firstBuild.startsWith("exit ") ? firstBuild : "built"}|${secondBuild.split("\n").some((line: string): boolean => line.startsWith("reused: ") && line.substring(8).split(", ").includes("portable")) ? "reused" : secondBuild}`);
	if (runsHere("a compile under another lib root", platform != "windows")) libRootChecks(dir);
}

function compilerLibRoot(): string {
	if (env.get("MSC_LIB_DIR") != "") return env.get("MSC_LIB_DIR");
	let at = compiler.substring(0, compiler.lastIndexOf("/"));
	for (let i = 0; i < 4 && at != ""; i++) {
		if (exists(`${at}/std/core/system/index.ms`)) return at;
		at = at.substring(0, at.lastIndexOf("/"));
	}
	return "";
}

function libRootChecks(dir: string): void {
	const own = compilerLibRoot();
	const other = `${dir}/otherLib`;
	const made = execFileCapture("sh", ["-c", 'mkdir -p "$1" && cp -RL "$0/std" "$0/runtime" "$1/" && for e in "$0"/*; do n=$(basename "$e"); [ -e "$1/$n" ] || ln -s "$e" "$1/$n"; done', own, other], dir);
	const source = readFile(`${other}/std/fs/path.ms`);
	const opening = "export function basename(p: string): string {\n";
	if (!made.ok || !source.ok || !source.value.includes(opening)) {
		record("a compile under another lib root misses the store", "fixture", `no fixture under ${other} from ${own}: ${made.ok ? "basename not found" : made.error.output}`);
		return;
	}
	put(`${other}/std/fs/path.ms`, source.value.replace(opening, `${opening}\treturn "edited";\n`));
	const tree = `${dir}/libRoot`;
	ensureDir(tree);
	put(`${tree}/main.ms`, 'import { basename } from "std/fs/path";\nconsole.log(basename("/a/b"));\n');
	put(`${tree}/build.ms`, 'import { executable, path, runArtifact } from "std/build";\nexport const app = executable({ entry: path("main.ms") });\nexport const ran = runArtifact(app);\n');
	const store = `--global-cache-dir=${dir}/libRootStore`;
	const ranUnder = (libDir: string): string => {
		const r = execFileCapture("sh", ["-c", '[ -n "$1" ] && export MSC_LIB_DIR="$1"; shift; "$0" "$@"', compiler, libDir, "build", "--colors=off", store, "ran"], tree);
		const out = r.ok ? r.value : `${r.error.output}${r.error.errorOutput}`;
		const printed = out.split("\n").filter((line: string): boolean => line == "b" || line == "edited");
		return printed.length == 1 ? printed[0] : out.trim();
	};
	record("a compile under another lib root reads that root's std, not the store's output built from the first root's", "b|edited|b",
		`${ranUnder("")}|${ranUnder(other)}|${ranUnder("")}`);
}

function testArtifactChecks(): void {
	const dir = `${root}/testArtifact`;
	ensureDir(dir);
	put(`${dir}/main.ms`, 'import "./a";\nimport "./b";\n');
	put(`${dir}/a.ms`, 'test "a passes" { assert 1 + 1 == 2; }\n');
	put(`${dir}/b.ms`, 'test "b passes" { assert 2 + 2 == 4; }\n');
	put(`${dir}/build.ms`, [
		'import { path, runArtifact, testExecutable } from "std/build";',
		'export const unit = testExecutable({ entry: path("main.ms"), testsInDir: true });',
		'export const first = runArtifact(unit, ["--shard=0/2"]);',
		'export const second = runArtifact(unit, ["--shard=1/2"]);',
		"first.captureStdOut();",
		"second.captureStdOut();",
		"",
	].join("\n"));
	const shardRun = (node: string): string[] => {
		const out = run(dir, ["build", "--colors=off", node]);
		const text = readFile(`${out.split(" → ").pop()}/stdout`);
		const modules = text.ok ? ["a.ms", "b.ms"].filter((m: string): boolean => text.value.includes(`/${m} (1)`)).join(",") : `unreadable: ${out}`;
		return [modules, out.split("\n").find((line: string): boolean => line.startsWith("reused:")) ?? out];
	};
	const one = shardRun("first");
	const two = shardRun("second");
	record("each run of a test node's binary runs the modules of its shard", "a.ms|b.ms", `${one[0]}|${two[0]}`);
	record("the second run of a test node reuses its binary instead of compiling it again", "reused", two[1].includes("unit") ? "reused" : two[1]);
	const whole = run(dir, ["run", "--colors=off", "unit"]);
	record("msc run on a test node runs every test of its binary", "2 passed", whole.includes("Tests  2 passed (2)") ? "2 passed" : whole);
	put(`${dir}/marked.ms`, 'import { env } from "std/process";\nconst mark = @comptime { return env.get("TEST_MARK"); };\ntest "the mark is one" { assert mark == "one"; }\n');
	put(`${dir}/build.ms`, [
		'import { path, runArtifact, testExecutable } from "std/build";',
		'export const marked = testExecutable({ entry: path("marked.ms"), testsInDir: true });',
		"export const markedRun = runArtifact(marked, [], { expectExitCode: 0 });",
		"",
	].join("\n"));
	const compiled = (mark: string): string => {
		const r = execFileCapture("env", [`TEST_MARK=${mark}`, compiler, "build", "markedRun", "--colors=off", `--global-cache-dir=${dir}/store`, `--cache-dir=${dir}/cache`], dir);
		const out = r.ok ? r.value : r.error.output + r.error.errorOutput;
		const reused = (out.split("\n").find((line: string): boolean => line.startsWith("reused: ")) ?? "reused: ").substring(8).split(", ");
		return `${reused.includes("marked") ? "reused" : "built"}:${r.ok ? "passed" : "failed"}`;
	};
	record("a test binary that read a variable at compile time is reused for its value and built again for another",
		"built:passed|reused:passed|built:failed", ["one", "one", "two"].map(compiled).join("|"));
}

if (argv.includes("--compile-store")) {
	compileStoreChecks();
	report();
}
if (argv.includes("--test-artifact")) {
	testArtifactChecks();
	report();
}
if (argv.includes("--project-binding")) {
	projectBindingChecks();
	report();
}
if (argv.includes("--generated-entry")) {
	generatedEntryChecks();
	report();
}
if (argv.includes("--command-env-cache")) {
	commandEnvironmentCache();
	report();
}
if (argv.includes("--c-sources")) {
	cSourceChecks();
	report();
}
if (argv.includes("--compile-flags")) {
	compileFlagChecks();
	report();
}
if (argv.includes("--system-library")) {
	systemLibraryChecks();
	report();
}
if (argv.includes("--linked-library")) {
	linkedLibraryChecks();
	report();
}
if (argv.includes("--watch-inputs")) {
	watchChecks();
	watchInputChecks();
	report();
}
if (argv.includes("--foreign-run")) {
	foreignRunChecks();
	report();
}
if (argv.includes("--headers")) {
	headerChecks();
	report();
}
if (argv.includes("--dynamic-library")) {
	dynamicLibraryChecks();
	report();
}
if (argv.includes("--library-init")) {
	libraryInitChecks();
	report();
}
if (argv.includes("--configure-cache")) {
	configureCacheChecks();
	report();
}
if (argv.includes("--fmt")) {
	fmtChecks();
	report();
}
if (argv.includes("--package-commands")) {
	packageCommandChecks();
	report();
}
buildCorrectness();
configureCacheChecks();
if (argv.includes("--build-correctness")) report();
projectBindingChecks();
commandEnvironmentCache();
cSourceChecks();
compileFlagChecks();
systemLibraryChecks();
linkedLibraryChecks();
headerChecks();
dynamicLibraryChecks();
libraryInitChecks();
fmtChecks();
packageCommandChecks();
foreignRunChecks();
compileStoreChecks();
testArtifactChecks();

ensureDir(`${root}/lib`);
put(`${root}/lib/index.ms`, "export function hello(): string { return \"hi\"; }\n");
put(`${root}/lib/build.ms`, "const config = {};\nexport default config;\n");

const aliased = project("aliased", "{ entry: \"main.ms\", resolve: { alias: { \"@lib\": \"../lib\" } } }");
put(`${aliased}/main.ms`, "import { hello } from \"@lib/index\";\nconsole.log(hello());\n");

const depended = project("depended", "{ entry: \"main.ms\", deps: { \"mylib\": \"file:../lib\" } }");
put(`${depended}/main.ms`, "import { hello } from \"mylib\";\nconsole.log(hello());\n");

record("check takes resolve.alias from build.ms", "OK", run(aliased, ["check", "main.ms", "--colors=off"]).split(" ")[0]);
record("run --target=raiser takes resolve.alias from build.ms", "hi", run(aliased, ["run", "--target=raiser", "main.ms"]));
record("run --target=raiser takes the alias of the entry's project from another cwd", "hi", run(root, ["run", "--target=raiser", "aliased/main.ms"]));
record("run --target=raiser takes deps from build.ms", "hi", run(depended, ["run", "--target=raiser", "main.ms"]));

function lastLine(out: string): string {
	return out.startsWith("exit ") ? out : out.split("\n").pop();
}

function passes(out: string): string {
	return out.startsWith("exit ") ? out : "passed";
}

const TEST_OF_HELLO = "test \"the imported package answers\" { assert hello() == \"hi\"; }\n";
put(`${depended}/check.ms`, `import { hello } from "mylib";\n${TEST_OF_HELLO}`);
put(`${aliased}/check.ms`, `import { hello } from "@lib/index";\n${TEST_OF_HELLO}`);

record("run takes deps from build.ms", "hi", lastLine(run(depended, ["run", "main.ms"])));
record("run --target=js takes deps from build.ms", "hi", lastLine(run(depended, ["run", "--target=js", "main.ms"])));
record("build --target=js takes deps from build.ms", "passed", passes(run(depended, ["build", "--target=js", "main.ms"])));
record("test takes deps from build.ms", "passed", passes(run(depended, ["test", "check.ms"])));
record("test --target=js takes deps from build.ms", "passed", passes(run(depended, ["test", "--target=js", "check.ms"])));
record("run takes resolve.alias from build.ms", "hi", lastLine(run(aliased, ["run", "main.ms"])));
record("run --target=js takes resolve.alias from build.ms", "hi", lastLine(run(aliased, ["run", "--target=js", "main.ms"])));
record("test takes resolve.alias from build.ms", "passed", passes(run(aliased, ["test", "check.ms"])));

const UNFORMATTED = "function f(): int32 {\nconst a = 1;\nreturn a;\n}\n";
const formatted = project("formatted", "{ entry: \"a.ms\", fmt: { useTabs: false, tabWidth: 3 } }");

function indentAfterFmt(cwdDir: string, file: string): string {
	put(`${formatted}/a.ms`, UNFORMATTED);
	run(cwdDir, ["fmt", file, "--colors=off"]);
	const r = readFile(`${formatted}/a.ms`);
	return r.ok ? r.value.split("\n")[1] : "unreadable";
}

record("fmt takes fmt from the project's build.ms in the working directory", "   const a = 1;", indentAfterFmt(formatted, "a.ms"));
record("fmt takes fmt from the file's project when the working directory is elsewhere", "   const a = 1;", indentAfterFmt(root, "formatted/a.ms"));

function checkThroughLinkedDir(): void {
	if (!runsHere("checkThroughLinkedDir", platform != "windows")) return;
	const dir = `${root}/linked`;
	ensureDir(`${dir}/libreal/sub`);
	ensureDir(`${dir}/app`);
	put(`${dir}/libreal/sub/types.ms`, "export struct P { x: int32; }\n");
	put(`${dir}/libreal/sub/x.h`, "int linkedValue(void);\n");
	if (!execFileCapture("ln", ["-s", `${dir}/libreal`, `${dir}/lib`], dir).ok) {
		console.log(`project-config: cannot link ${dir}/lib`);
		exit(1);
	}
	put(`${dir}/app/one.ms`, "export const one: int32 = 1;\n");
	put(`${dir}/app/viaModule.ms`, "import { P } from \"../lib/sub/types\";\nexport const z: int32 = 0;\n");
	put(`${dir}/app/viaHeader.ms`, "import { linkedValue } from \"../lib/sub/x.h\";\nexport const z: int32 = 0;\n");
	for (const via of ["viaModule", "viaHeader"]) {
		put(`${dir}/app/${via}Main.ms`, `import { one } from "./one";\nimport * as linked from "./${via}";\nconsole.log(one);\n`);
		record(`check reaches a ${via == "viaModule" ? "module" : "header"} through a linked directory after another import`, "OK", run(`${dir}/app`, ["check", `${via}Main.ms`, "--colors=off"]).split(" ")[0]);
	}
}
checkThroughLinkedDir();

const targeted = project("targeted", "{ entry: \"main.ms\", cc: { targets: { \"linux-arm64\": { entry: \"cross.ms\" } } } }");
put(`${targeted}/main.ms`, "console.log(\"main\");\n");
put(`${targeted}/cross.ms`, "console.log(\"cross\");\n");
run(targeted, ["build", "--os=linux", "--cpu=arm64", "--emit=c"]);
record("build takes the target's cc entry over the project entry", "cross", exists(`${targeted}/out/debug/crossOms.c`) ? "cross" : (exists(`${targeted}/out/debug/mainOms.c`) ? "main" : "neither"));

const unread = project("unread", "{ entry: \"main.ms\", fmt: { printwidth: 40 } }");
put(`${unread}/main.ms`, "console.log(\"unread\");\n");
record("a build.ms field msc does not read stops every command", "fmt.printwidth: msc does not read this field",
	run(unread, ["check", "main.ms", "--colors=off"]).split("build.ms: ").pop().split(";")[0]);

const owning = project("owning", "{ package: { name: \"owning\", version: \"0.1.0\", bin: { hello: \"hello.ms\" } } }");
put(`${owning}/hello.ms`, "console.log(\"own command\");\n");
record("x runs a command the project itself declares", "own command", lastLine(run(owning, ["x", "hello"])));

const graph = `${root}/graph`;
ensureDir(`${graph}/src`);
ensureDir(`${graph}/tools`);
put(`${graph}/src/main.ms`, "import { argv } from \"std/process\";\nconsole.log(`app ${argv.slice(1).join(\",\")}`);\n");
put(`${graph}/tools/table.txt`, `table of ${root}\n`);
put(`${graph}/tools/gen.ms`, "import { Command, systemCommand, path } from \"std/build\";\nexport function upper(): Command {\n\tconst c = systemCommand([\"cat\"]);\n\tc.addFileArg(path(\"table.txt\"));\n\tc.captureStdOut();\n\treturn c;\n}\n");
put(`${graph}/build.ms`, [
	"import { executable, runArtifact, step, path } from \"std/build\";",
	"import { writeFile } from \"std/fs\";",
	"import { upper as makeUpper } from \"./tools/gen\";",
	"export const app = executable({ entry: path(\"./src/main.ms\") });",
	"export const run = runArtifact(app, [\"first\"]);",
	"export const upper = makeUpper();",
	`export const stamp = step({ description: "write a stamp", inputs: [app], make: (): void => { writeFile("${graph}/stamp.txt", "stamped"); } });`,
	"export const bad = step({ description: \"fail\", inputs: [], make: (): void => { throw new Error(\"gate failed: 2 tests red\"); } });",
	"export default app;",
	"",
].join("\n"));

function errorLine(out: string): string {
	return out.split("\n").filter((l: string): boolean => l.includes("error")).join("|").split("error: ").pop();
}

record("build --list names the exported nodes and the default", "app (default)|run|upper|stamp|bad",
	run(graph, ["build", "--colors=off", "--list"]).split("\n").map((l: string): string => l.split("  ")[0]).join("|"));
put(`${graph}/side.cms`, "console.log(\"side\");\n");
record("a .cms file beside a graph build.ms is a file, not a node name", "side",
	lastLine(run(graph, ["run", "--colors=off", "side.cms"])));
record("build of a run node builds the executable and runs it with its args", "app first", lastLine(run(graph, ["build", "--colors=off", "run"])));
record("run of an executable node passes the arguments after --", "app x,y", lastLine(run(graph, ["run", "--colors=off", "app", "--", "x", "y"])));
const firstUpper = run(graph, ["build", "--colors=off", "upper"]);
const storedAt = firstUpper.split(" → ").pop();
const stored = readFile(`${storedAt}/stdout`);
record("a command input given by path() resolves against the file that calls path()", `table of ${root}`, stored.ok ? stored.value.trim() : `unreadable ${firstUpper}`);
record("a command with unchanged inputs is reused from the store", "reused: upper", run(graph, ["build", "--colors=off", "upper"]).split("\n")[0]);
run(graph, ["build", "--colors=off", "stamp"]);
const stamp = readFile(`${graph}/stamp.txt`);
record("a step's make runs with host rights after configure", "stamped", stamp.ok ? stamp.value : "missing");
record("a step that throws fails the build with its message", "bad: unhandled exception: gate failed: 2 tests red", errorLine(run(graph, ["build", "--colors=off", "bad"])));
record("a missing node names the exported ones", "build.ms exports no node 'nope'; it exports app, run, upper, stamp, bad", errorLine(run(graph, ["build", "--colors=off", "nope"])));

const optioned = `${root}/optioned`;
ensureDir(optioned);
const OPTIONED_BUILD = [
	"import { step, option, standardOptimizeOption } from \"std/build\";",
	"console.log(\"configured\");",
	"const greeting = option(\"greeting\", \"what the step prints\") ?? \"hello\";",
	"const optimize = standardOptimizeOption();",
	"export const say = step({ description: \"say\", inputs: [], make: (): void => { console.log(`${greeting} ${optimize}`); } });",
	"export default say;",
	"",
].join("\n");
put(`${optioned}/build.ms`, OPTIONED_BUILD);
record("-Dname=value reaches option()", "hi Debug", lastLine(run(optioned, ["build", "--colors=off", "-Dgreeting=hi", "say"])));
record("--release is the standard optimize option", "hello ReleaseSafe", lastLine(run(optioned, ["build", "--colors=off", "--release", "say"])));
record("an option build.ms does not declare stops the build", "the command line gives the option 'nope', which build.ms does not declare; it declares greeting, optimize",
	errorLine(run(optioned, ["build", "--colors=off", "-Dnope=1", "say"])).split("build.ms: ").pop());
const evaluated = (out: string): string => out.includes("configured") ? "evaluated" : "cached";
const listings = [run(optioned, ["build", "--colors=off", "--list"]), run(optioned, ["build", "--colors=off", "--list"])];
put(`${optioned}/build.ms`, `${OPTIONED_BUILD}// edited\n`);
listings.push(run(optioned, ["build", "--colors=off", "--list"]));
record("configure is cached until build.ms changes", "evaluated|cached|evaluated", listings.map(evaluated).join("|"));
record("a step runs from a cached graph", "hello Debug", lastLine(run(optioned, ["build", "--colors=off", "say"])));

const globbed = `${root}/globbed`;
ensureDir(`${globbed}/src/nested`);
for (const name of ["src/a.txt", "src/b.txt", "src/nested/n.txt"]) put(`${globbed}/${name}`, "x\n");
put(`${globbed}/hidden.txt`, "one\n");
put(`${globbed}/build.ms`, [
	"import { systemCommand, step, glob } from \"std/build\";",
	"console.log(\"configured\");",
	"const sources = glob(\"src/*.txt\");",
	"export const found = step({ description: \"list\", inputs: [], make: (): void => { console.log(sources.map((p) => p.sub).join(\",\")); } });",
	`export const reader = systemCommand(["sh", "-c", "cat hidden.txt > \\"$1\\"; echo \\"$1: hidden.txt\\" > \\"$2\\"", "${root}"]);`,
	"reader.addOutputFileArg(\"copy.txt\");",
	"reader.addDepFileOutputArg(\"copy.d\");",
	"",
].join("\n"));
record("glob lists the files its pattern names under the calling file's directory", "src/a.txt,src/b.txt", lastLine(run(globbed, ["build", "--colors=off", "found"])));
const globListings = [run(globbed, ["build", "--colors=off", "--list"]), run(globbed, ["build", "--colors=off", "--list"])];
put(`${globbed}/src/c.txt`, "x\n");
globListings.push(run(globbed, ["build", "--colors=off", "--list"]));
record("a new file matching a glob invalidates the cached configure", "cached|cached|evaluated", globListings.map(evaluated).join("|"));
function copiedText(dir: string = globbed): string {
	const out = run(dir, ["build", "--colors=off", "reader"]);
	const copy = readFile(`${out.split(" → ").pop()}/copy.txt`);
	return `${out.includes("reused: ") ? "reused" : "ran"}:${copy.ok ? copy.value.trim() : "missing"}`;
}
const depRuns = [copiedText(), copiedText()];
put(`${globbed}/hidden.txt`, "two\n");
depRuns.push(copiedText());
record("an input a depfile names reruns its command when it changes", "ran:one|reused:one|ran:two", depRuns.join("|"));
const copied = `${root}/copied`;
ensureDir(copied);
for (const name of ["build.ms", "hidden.txt"]) {
	const text = readFile(`${globbed}/${name}`);
	put(`${copied}/${name}`, text.ok ? text.value : "");
}
const copiedRuns = [copiedText(copied)];
put(`${copied}/hidden.txt`, "three\n");
copiedRuns.push(copiedText(copied));
record("a copy of the project reuses a command's output and checks its depfile inputs in its own directory", "reused:two|ran:three", copiedRuns.join("|"));
put(`${globbed}/hidden.txt`, "one\n");
record("a tree back at an earlier state reuses the output that state produced", "reused:one", copiedText());
record("--seed keeps the build's result", "src/a.txt,src/b.txt,src/c.txt", lastLine(run(globbed, ["build", "--colors=off", "--seed=7", "found"])));

const written = `${root}/written`;
ensureDir(`${written}/gen`);
put(`${written}/seed.txt`, "seed\n");
put(`${written}/build.ms`, [
	"import { writeFiles, updateSourceFiles, systemCommand, path } from \"std/build\";",
	"const files = writeFiles();",
	"files.add(\"a.txt\", \"made\\n\");",
	"files.addCopyFile(path(\"seed.txt\"), \"sub/b.txt\");",
	"export const both = systemCommand([\"sh\", \"-c\", \"cat a.txt sub/b.txt\"]);",
	"both.setCwd(files.getDirectory());",
	"const table = both.captureStdOut();",
	"export const sync = updateSourceFiles();",
	"sync.addCopyFileToSource(table, path(\"gen/table.txt\"));",
	"sync.addBytesToSource(\"fixed\\n\", path(\"gen/fixed.txt\"));",
	"",
].join("\n"));
const syncRuns = [run(written, ["build", "--colors=off", "sync"]), run(written, ["build", "--colors=off", "sync"])].map((out: string): string => out.split("\n").filter((l: string): boolean => l.startsWith("updated")).join(","));
const table = readFile(`${written}/gen/table.txt`);
record("writeFiles gathers bytes and a copied file that a command reads", "made|seed", table.ok ? table.value.trim().split("\n").join("|") : "missing");
record("updateSourceFiles writes a changed file once and leaves it after", "updated gen/table.txt,updated gen/fixed.txt|", syncRuns.join("|"));

const initialised = `${root}/initialised`;
ensureDir(initialised);
run(initialised, ["init"]);
record("init writes a two-line graph that run builds and runs", "hello, metascript!", lastLine(run(initialised, ["run", "--colors=off"])));
run(initialised, ["build", "--colors=off"]);
record("build of an unnamed default executable writes out/<entry name>", "out/index", exists(`${initialised}/out/index`) || exists(`${initialised}/out/index.exe`) ? "out/index" : "missing");
const depLib = `${root}/deplib`;
const depApp = `${root}/depapp`;
ensureDir(`${depLib}/src`);
ensureDir(`${depApp}/src`);
put(`${depLib}/src/index.ms`, "export function greet(): string { return \"from lib\"; }\n");
put(`${depLib}/build.ms`, "import { library, path, Linkage, Optimize, Library } from \"std/build\";\nexport function lib(o: { optimize: Optimize }): Library {\n\treturn library({ linkage: Linkage.Static, entry: path(\"src/index.ms\"), optimize: o.optimize });\n}\n");
put(`${depApp}/src/main.ms`, "import { greet } from \"lib/src/index\";\nconsole.log(greet());\n");
put(`${depApp}/build.ms`, [
	"import { executable, path, project, Optimize } from \"std/build\";",
	"import { lib } from \"lib/build\";",
	"export const settings = project({ deps: { lib: \"file:../deplib\" } });",
	"export const app = executable({ entry: path(\"src/main.ms\"), link: [lib({ optimize: Optimize.Debug }), lib({ optimize: Optimize.Debug }), lib({ optimize: Optimize.ReleaseFast })] });",
	"",
].join("\n"));
const libBuilds = run(depApp, ["build", "--colors=off", "--dry-run", "app"]).split("\n").filter((line: string): boolean => line.includes("--app=staticlib"));
const libOutputs = libBuilds.map((line: string): string => line.split(" ").filter((w: string): boolean => w.startsWith("--output="))[0]);
record("a dependency's build function called twice with the same arguments builds once, and once per other arguments", "2 builds, 2 outputs",
	`${libBuilds.length} builds, ${libOutputs.filter((o: string, i: number): boolean => libOutputs.indexOf(o) == i).length} outputs`);
put(`${initialised}/build.ms`,"import { executable, systemCommand, path } from \"std/build\";\nexport default executable({ entry: path(\"src/index.ms\") });\nexport const noop = systemCommand([\"true\"]);\n");
record("an export after export default is a node too", "noop  command|default  executable", run(initialised, ["build", "--colors=off", "--list"]).split("\n").join("|"));

const checks = `${root}/checks`;
ensureDir(`${checks}/src`);
put(`${checks}/src/main.ms`, "import { argv } from \"std/process\";\nconsole.log(`app ${argv.slice(1).join(\",\")}`);\n");
put(`${checks}/build.ms`, [
	"import { executable, runArtifact, systemCommand, path, mscExe } from \"std/build\";",
	"export const app = executable({ entry: path(\"src/main.ms\") });",
	"export const self = systemCommand([\"echo\", mscExe()]);",
	"self.captureStdOut();",
	"export const touch = systemCommand([\"sh\", \"-c\", \"echo x >> runs.txt\"]);",
	`export const checked = systemCommand(["sh", "-c", "echo ${root} >> checked.txt"]);`,
	"checked.expectExitCode(0);",
	"export const failing = systemCommand([\"sh\", \"-c\", \"echo x >> failed.txt; exit 3\"]);",
	"failing.expectExitCode(0);",
	"export const three = systemCommand([\"sh\", \"-c\", \"exit 3\"]);",
	"three.expectExitCode(3);",
	"export const shown = runArtifact(app, [\"second\"]);",
	"shown.captureStdOut();",
	"export const named = systemCommand([\"echo\"]);",
	"named.addPrefixedArtifactArg(\"--msc=\", app);",
	"named.captureStdOut();",
	"export const echoed = systemCommand([\"echo\", \"args\"]);",
	`export const said = systemCommand(["sh", "-c", "echo ${root} >> said.txt; echo hello"]);`,
	"said.expectStdOutEqual(\"hello\\n\");",
	`export const missaid = systemCommand(["sh", "-c", ": ${root}; echo hullo"]);`,
	"missaid.expectStdOutEqual(\"hello\\n\");",
	`export const saidThenFailed = systemCommand(["sh", "-c", ": ${root}; echo hello; exit 2"]);`,
	"saidThenFailed.expectStdOutEqual(\"hello\\n\");",
	`export const warned = systemCommand(["sh", "-c", ": ${root}; echo careful >&2; exit 4"]);`,
	"warned.expectStdErrEqual(\"careful\\n\");",
	`export const mentions = systemCommand(["sh", "-c", ": ${root}; echo one two three"]);`,
	"mentions.expectStdOutMatch(\"two\");",
	`export const silent = systemCommand(["sh", "-c", ": ${root}; echo quiet >&2"]);`,
	"silent.expectStdErrMatch(\"loud\");",
	"",
].join("\n"));

const exeExt = platform == "windows" ? ".exe" : "";

function withDrive(path: string): string {
	return platform == "windows" ? `${cwd().slice(0, 2)}${path}` : path;
}

function lines(path: string): string {
	const text = readFile(path);
	return text.ok ? `${text.value.trim().split("\n").length}` : "0";
}

function storedStdout(out: string): string {
	const text = readFile(`${out.split(" → ").pop()}/stdout`);
	return text.ok ? text.value.trim() : `unreadable ${out}`;
}

run(checks, ["build", "--colors=off", "touch"]);
run(checks, ["build", "--colors=off", "touch"]);
record("a command with no output and no check runs every time", "2", lines(`${checks}/runs.txt`));
run(checks, ["build", "--colors=off", "checked"]);
const checkedAgain = run(checks, ["build", "--colors=off", "checked"]);
record("a checked command that passed is reused", "1|reused: checked", `${lines(`${checks}/checked.txt`)}|${checkedAgain.split("\n")[0]}`);
const failedOnce = run(checks, ["build", "--colors=off", "failing"]);
run(checks, ["build", "--colors=off", "failing"]);
record("a checked command that failed runs again", "2|exited with 3, expected 0", `${lines(`${checks}/failed.txt`)}|${failedOnce.includes("exited with 3, expected 0") ? "exited with 3, expected 0" : failedOnce}`);
record("expectExitCode accepts the code it names", "passed", passes(run(checks, ["build", "--colors=off", "three"])));
record("runArtifact runs the built executable and can capture its stdout", "app second", storedStdout(run(checks, ["build", "--colors=off", "shown"])));
const namedOut = storedStdout(run(checks, ["build", "--colors=off", "named"]));
record("addPrefixedArtifactArg passes the built executable's stored path", "--msc=<store>/o/<digest>/app",
	namedOut.startsWith("--msc=") && namedOut.endsWith(`/o/${namedOut.split("/o/").pop().split("/")[0]}/app${exeExt}`) ? "--msc=<store>/o/<digest>/app" : namedOut);
record("mscExe() is the msc that runs the build", compiler, storedStdout(run(checks, ["build", "--colors=off", "self"])).replaceAll("\\", "/"));
record("arguments after -- reach the command node msc build names", "args a b", lastLine(run(checks, ["build", "--colors=off", "echoed", "--", "a", "b"])));
run(checks, ["build", "--colors=off", "said"]);
record("expectStdOutEqual passes on the bytes it names and is reused", "1|reused: said",
	`${lines(`${checks}/said.txt`)}|${run(checks, ["build", "--colors=off", "said"]).split("\n")[0]}`);
const missaid = run(checks, ["build", "--colors=off", "missaid"]);
record("expectStdOutEqual fails on other bytes and shows both", "expected this stdout: hello, found: hullo",
	missaid.includes("========= expected this stdout: =========\nhello\n") && missaid.includes("========= but found: ====================\nhullo") ? "expected this stdout: hello, found: hullo" : missaid);
const saidThenFailed = run(checks, ["build", "--colors=off", "saidThenFailed"]);
record("expectStdOutEqual expects exit code 0 as well", "exited with 2, expected 0", saidThenFailed.includes("exited with 2, expected 0") ? "exited with 2, expected 0" : saidThenFailed);
record("expectStdErrEqual checks stderr and leaves the exit code alone", "passed", passes(run(checks, ["build", "--colors=off", "warned"])));
record("expectStdOutMatch passes when stdout contains the text", "passed", passes(run(checks, ["build", "--colors=off", "mentions"])));
const silent = run(checks, ["build", "--colors=off", "silent"]);
record("expectStdErrMatch fails when stderr lacks the text", "expected to find in stderr: loud",
	silent.includes("========= expected to find in stderr: =========\nloud\n") && silent.includes("========= but stderr does not contain it: =====\nquiet") ? "expected to find in stderr: loud" : silent);

const fed = `${root}/fed`;
// The sh of Git Bash makes up HOME when it starts with nothing, so Windows asks after a variable it does not make up.
const inheritedName = platform == "windows" ? "APPDATA" : "HOME";
if (env.get(inheritedName) == "") {
	console.log(`project-config: ${inheritedName} is not set here, so clearEnvironment has nothing to drop`);
	exit(1);
}
ensureDir(`${fed}/scratch/deep`);
put(`${fed}/scratch/deep/left.txt`, "left\n");
put(`${fed}/words.txt`, "from a file\n");
put(`${fed}/fixed.txt`, "fixed\n");
put(`${fed}/build.ms`, [
	"import { systemCommand, checkFile, fail, removeDirTree, path } from \"std/build\";",
	"export const typed = systemCommand([\"cat\"]);",
	"typed.setStdIn(\"typed in\\n\");",
	"typed.captureStdOut();",
	"export const piped = systemCommand([\"cat\"]);",
	"piped.setStdIn(path(\"words.txt\"));",
	"piped.captureStdOut();",
	`export const complained = systemCommand(["sh", "-c", "echo kept; echo aside >&2", "${fed}"]);`,
	"const aside = complained.captureStdErr();",
	`export const bare = systemCommand(["sh", "-c", "echo \${${inheritedName}:-none} \${DROPPED:-none} \${ONLY:-none}"]);`,
	"bare.setEnvironmentVariable(\"DROPPED\", \"x\");",
	"bare.clearEnvironment();",
	"bare.setEnvironmentVariable(\"ONLY\", \"one\");",
	"bare.captureStdOut();",
	"export const found = checkFile(aside, { expectedMatches: [\"aside\"] });",
	"export const exact = checkFile(path(\"fixed.txt\"), { expectedExact: \"fixed\\n\" });",
	"export const lacking = checkFile(aside, { expectedMatches: [\"absent\"] });",
	"export const differs = checkFile(path(\"fixed.txt\"), { expectedExact: \"other\\n\" });",
	"export const stop = fail(\"not on this platform\");",
	"export const cleared = removeDirTree(path(\"scratch\"));",
	"",
].join("\n"));

function storedFile(out: string, name: string): string {
	const text = readFile(`${out.split(" → ").pop()}/${name}`);
	return text.ok ? text.value.trim() : `unreadable ${out}`;
}

record("setStdIn gives a command the bytes it names", "typed in", storedStdout(run(fed, ["build", "--colors=off", "typed"])));
const pipedFirst = storedStdout(run(fed, ["build", "--colors=off", "piped"]));
put(`${fed}/words.txt`, "from a changed file\n");
record("setStdIn gives a command a file's contents and runs it again when the file changes", "from a file|from a changed file", `${pipedFirst}|${storedStdout(run(fed, ["build", "--colors=off", "piped"]))}`);
const complained = run(fed, ["build", "--colors=off", "complained"]);
record("captureStdErr keeps stderr as a file and leaves stdout printed", "aside|kept", `${storedFile(complained, "stderr")}|${complained.split("\n")[0]}`);
record("clearEnvironment leaves a command only the variables set after it", "none none one", storedStdout(run(fed, ["build", "--colors=off", "bare"])));
record("checkFile passes when a command's output contains the text", "passed", passes(run(fed, ["build", "--colors=off", "found"])));
record("checkFile passes on the exact bytes of a source file", "passed", passes(run(fed, ["build", "--colors=off", "exact"])));
const lacking = run(fed, ["build", "--colors=off", "lacking"]);
record("checkFile fails when the file lacks the text and shows both", "expected to find: absent, file has: aside",
	lacking.includes("========= expected to find: ===================\nabsent\n") && lacking.includes("========= but file does not contain it: =======\naside") ? "expected to find: absent, file has: aside" : lacking);
const differs = run(fed, ["build", "--colors=off", "differs"]);
record("checkFile fails on other bytes and names the file", "expected: other, found: fixed, from fixed.txt",
	differs.includes("========= expected: =====================\nother\n") && differs.includes("========= but found: ====================\nfixed\n") && differs.includes(`========= from the following file: ======\n${withDrive(fed)}/fixed.txt`) ? "expected: other, found: fixed, from fixed.txt" : differs);
record("fail stops the build with its message", "stop: unhandled exception: not on this platform", errorLine(run(fed, ["build", "--colors=off", "stop"])));
run(fed, ["build", "--colors=off", "cleared"]);
record("removeDirTree deletes a directory and everything under it", "gone", exists(`${fed}/scratch`) ? "still there" : "gone");
record("removeDirTree passes when the directory is already gone", "passed", passes(run(fed, ["build", "--colors=off", "cleared"])));

const placed = `${root}/placed`;
ensureDir(`${placed}/assets/icons`);
put(`${placed}/assets/a.txt`, "a\n");
put(`${placed}/assets/icons/i.txt`, "i\n");
put(`${placed}/notes.txt`, "notes\n");
put(`${placed}/build.ms`, [
	"import { installFile, installDirectory, systemCommand, path } from \"std/build\";",
	"export const notes = installFile(path(\"notes.txt\"), \"share/notes.txt\");",
	"export const assets = installDirectory({ source: path(\"assets\"), installSubdir: \"share/assets\" });",
	"const made = systemCommand([\"sh\", \"-c\", \"echo made\"]);",
	"export const madeFile = installFile(made.captureStdOut(), \"share/made.txt\");",
	"export const listed = systemCommand([\"ls\"]);",
	"listed.addFileArg(path(\"assets\"));",
	"listed.captureStdOut();",
	"listed.expectExitCode(0);",
	"",
].join("\n"));

function textAt(path: string): string {
	const text = readFile(path);
	return text.ok ? text.value.trim() : "missing";
}

run(placed, ["build", "--colors=off", "notes"]);
record("installFile places a file under out/ of the project", "notes", textAt(`${placed}/out/share/notes.txt`));
run(placed, ["build", "--colors=off", "--prefix=stage", "assets"]);
record("installDirectory places a tree, and --prefix names where", "a|i|not under out", `${textAt(`${placed}/stage/share/assets/a.txt`)}|${textAt(`${placed}/stage/share/assets/icons/i.txt`)}|${exists(`${placed}/out/share/assets`) ? "under out" : "not under out"}`);
run(placed, ["build", "--colors=off", `--prefix=${placed}/abs`, "madeFile"]);
record("installFile places a command's output under an absolute --prefix", "made", textAt(`${placed}/abs/share/made.txt`));
const listedFirst = storedStdout(run(placed, ["build", "--colors=off", "listed"])).split("\n").join(",");
const listedAgain = run(placed, ["build", "--colors=off", "listed"]).split("\n")[0];
put(`${placed}/assets/icons/new.txt`, `${placed}\n`);
record("a directory given to addFileArg is an input with everything under it", "a.txt,icons|reused: listed|ran",
	`${listedFirst}|${listedAgain}|${run(placed, ["build", "--colors=off", "listed"]).split("\n")[0] == "reused: listed" ? "reused: listed" : "ran"}`);
const outside = `${root}/outside`;
ensureDir(outside);
put(`${outside}/notes.txt`, "notes\n");
put(`${outside}/build.ms`, "import { installFile, path } from \"std/build\";\nexport const up = installFile(path(\"notes.txt\"), \"../notes.txt\");\n");
record("an install path that leaves the prefix stops configure", "installFile: '../notes.txt' is not a path under the install prefix",
	errorLine(run(outside, ["build", "--colors=off", "up"])).split("unhandled exception: ").pop().split("\n")[0]);

const staged = `${root}/staged`;
ensureDir(`${staged}/src`);
put(`${staged}/src/main.ms`, "console.log(1);\n");
put(`${staged}/build.ms`, [
	"import { executable, path, LtoMode } from \"std/build\";",
	"export const stage1 = executable({ entry: path(\"src/main.ms\"), lto: LtoMode.None });",
	"export const stage2 = executable({ entry: path(\"src/main.ms\"), compiler: stage1 });",
	"",
].join("\n"));
const stagedPlan = run(staged, ["build", "--colors=off", "--dry-run", "stage2"]).split("\n");
record("lto: LtoMode.None builds with --lto=off", "--lto=off", stagedPlan[0].split(" ").filter((w: string): boolean => w.startsWith("--lto")).join(" "));
const stagedBy = stagedPlan.length > 1 ? stagedPlan[1].split(" ")[0] : stagedPlan.join("|");
record("an executable with a compiler is built by that artifact's stored output", "<store>/tmp/dry-run/stage1", stagedBy.endsWith(`/tmp/dry-run/stage1${exeExt}`) ? "<store>/tmp/dry-run/stage1" : stagedBy);
put(`${staged}/src/silent.ms`, "console.log(1);\n");
put(`${staged}/build.ms`, [
	"import { executable, path, LtoMode } from \"std/build\";",
	"export const silent = executable({ entry: path(\"src/silent.ms\"), lto: LtoMode.None });",
	"export const unwritten = executable({ entry: path(\"src/main.ms\"), compiler: silent });",
	"",
].join("\n"));
const unwritten = run(staged, ["build", "--colors=off", "unwritten"]);
record("a compile node whose compiler exits 0 and writes no executable fails the build and names the file", "did not write unwritten", unwritten.includes(`did not write unwritten${exeExt}`) ? "did not write unwritten" : unwritten);

const bounded = `${root}/bounded`;
ensureDir(bounded);
put(`${bounded}/build.ms`, [
	"import { systemCommand, step, Command } from \"std/build\";",
	"function exclusive(name: string, maxRss: number): Command {",
	"\tconst c = systemCommand([\"sh\", \"-c\", `date +%s%N > ${name}.start; sleep 1; date +%s%N > ${name}.end`]);",
	"\tc.maxRss = maxRss;",
	"\treturn c;",
	"}",
	"export const both = step({ description: \"both\", inputs: [exclusive(\"a\", 600e6), exclusive(\"b\", 600e6)], make: (): void => {} });",
	"export const huge = exclusive(\"huge\", 1e18);",
	"export const greedy = systemCommand([\"sh\", \"-c\", \"held=$(head -c 100000000 /dev/zero | tr '\\\\0' a); echo ${#held}\"]);",
	"greedy.maxRss = 20e6;",
	"export const modest = systemCommand([\"true\"]);",
	"modest.maxRss = 20e6;",
	"export const crashed = systemCommand([\"sh\", \"-c\", \"kill -SEGV $$\"]);",
	`export const crashedChecked = systemCommand([\"sh\", \"-c\", \"kill -SEGV $$; : ${bounded}\"]);`,
	"crashedChecked.expectExitCode(0);",
	"",
].join("\n"));
function overlap(dir: string, args: string[]): string {
	const out = run(dir, args);
	if (out.startsWith("exit ")) return out;
	const at = (file: string): number => {
		const text = readFile(`${dir}/${file}`);
		return text.ok ? parseFloat(text.value) : NaN;
	};
	const a = [at("a.start"), at("a.end")];
	const b = [at("b.start"), at("b.end")];
	return a[0] < b[1] && b[0] < a[1] ? "overlapped" : "one after the other";
}
record("two nodes whose maxRss together exceed --maxrss never run at once", "one after the other", overlap(bounded, ["build", "--colors=off", "-j2", "--maxrss=1000M", "both"]));
record("two nodes whose maxRss fit --maxrss run at once", "overlapped", overlap(bounded, ["build", "--colors=off", "-j2", "--maxrss=1200M", "both"]));
record("a node above --maxrss stops the build before anything runs", "huge: declares maxRss 953674316406 MiB, above the 1000 bytes this build may use (--maxrss)",
	errorLine(run(bounded, ["build", "--colors=off", "--maxrss=1000", "huge"])));
const greedy = errorLine(run(bounded, ["build", "--colors=off", "greedy"]));
record("a command that peaks above its maxRss fails the build", "peaked above maxRss of 19 MiB", greedy.includes(" peaked at ") && greedy.endsWith("above its declared maxRss of 19 MiB") ? "peaked above maxRss of 19 MiB" : greedy);
record("a command far below its maxRss passes though msc itself holds more", "passed", passes(run(bounded, ["build", "--colors=off", "modest"])));
const launched = execFileCapture("sh", ["-c", "held=$(head -c 200000000 /dev/zero | tr '\\0' a); exec \"$0\" build --colors=off greedy", compiler], bounded);
record("a command that peaks above its maxRss fails the build though the process that became msc had held more than the command", "peaked",
	launched.ok ? `passed: ${launched.value.trim()}` : errorLine(launched.error.output + launched.error.errorOutput).includes(" peaked at ") ? "peaked" : launched.error.output + launched.error.errorOutput);
const modestPeak = run(bounded, ["build", "--colors=off", "--summary=all", "modest"]).split("\n").filter((l: string): boolean => l.startsWith("modest "));
record("the summary names a command's own peak, never the one it inherited from msc", "modest success", modestPeak.length == 1 && modestPeak[0].includes(" success") && modestPeak[0].includes("MaxRSS") == (platform != "linux") ? "modest success" : modestPeak.join("|"));
const aboveTotal = errorLine(run(bounded, ["build", "--colors=off", "huge"]));
record("without --maxrss the bound is the machine's memory", "MiB this build may use", aboveTotal.endsWith("MiB this build may use (--maxrss)") ? "MiB this build may use" : aboveTotal);
for (const name of ["crashed", "crashedChecked"]) {
	const crash = errorLine(run(bounded, ["build", "--colors=off", name]));
	const reported = platform == "windows" ? crash.includes(" exited with ") && !crash.includes("signal") : crash.includes("was killed by signal 11");
	record(`a ${name == "crashed" ? "" : "checked "}command killed by a signal fails the build`, platform == "windows" ? "exited with a code, no signal" : "killed by signal 11", reported ? (platform == "windows" ? "exited with a code, no signal" : "killed by signal 11") : crash);
}

const hostile = `${root}/hostile`;
ensureDir(`${hostile}/src`);
put(`${hostile}/src/main.ms`, "console.log(1);\n");
put(`${hostile}/build.ms`, `import { executable, path } from "std/build";\nimport { writeFile } from "std/fs";\nwriteFile("${hostile}/leak.txt", "x");\nexport default executable({ entry: path("src/main.ms") });\n`);
const refused = run(hostile, ["build", "--colors=off"]);
record("configure refuses a host call that writes", "refused, nothing written",
	refused.includes("Restricted compile-time code") && refused.includes("std/fs.writeFile") && !exists(`${hostile}/leak.txt`) ? "refused, nothing written" : refused);

const restored = `${root}/restored`;
ensureDir(`${restored}/src`);
put(`${restored}/build.ms`, "import { executable, path } from \"std/build\";\nexport const app = executable({ entry: path(\"src/main.ms\") });\nexport default app;\n");
put(`${restored}/src/said.ms`, "export const said = \"one\";\n");
put(`${restored}/src/main.ms`, `import { said } from "./said";\nconsole.log(\`\${said} of ${root}\`.split(" ")[0]);\n`);
function builtOrReused(text: string): string {
	put(`${restored}/src/said.ms`, `export const said = "${text}";\n`);
	const out = run(restored, ["run", "--colors=off", "app"]);
	return `${out.includes("reused: app") ? "reused" : "built"}:${lastLine(out)}`;
}
record("an executable whose sources are back at an earlier state is that state's stored binary", "built:one|built:two|reused:one|reused:two",
	[builtOrReused("one"), builtOrReused("two"), builtOrReused("one"), builtOrReused("two")].join("|"));

const racing = `${root}/racing`;
ensureDir(racing);
put(`${racing}/seen.txt`, "one\n");
put(`${racing}/build.ms`, [
	"import { systemCommand } from \"std/build\";",
	`export const racer = systemCommand(["sh", "-c", "cat seen.txt > \\"$1\\"; echo \\"$1: seen.txt\\" > \\"$2\\"; echo more >> seen.txt", "${root}"]);`,
	"racer.addOutputFileArg(\"copy.txt\");",
	"racer.addDepFileOutputArg(\"copy.d\");",
	`export const forgetful = systemCommand(["sh", "-c", "cat seen.txt > \\"$1\\"", "${root}"]);`,
	"forgetful.addOutputFileArg(\"copy.txt\");",
	"forgetful.addDepFileOutputArg(\"copy.d\");",
	"",
].join("\n"));
record("an input that changed while its command ran keeps the output out of the store", "ran|ran",
	[run(racing, ["build", "--colors=off", "racer"]), run(racing, ["build", "--colors=off", "racer"])].map((out: string): string => out.includes("reused: ") ? "reused" : "ran").join("|"));
const forgetful = errorLine(run(racing, ["build", "--colors=off", "forgetful"]));
record("a command that leaves its depfile unwritten fails the build", "did not write its depfile copy.d", forgetful.includes("did not write its depfile copy.d") ? "did not write its depfile copy.d" : forgetful);

const prefixed = `${root}/prefixed`;
ensureDir(prefixed);
put(`${prefixed}/build.ms`, [
	"import { systemCommand } from \"std/build\";",
	"export const writer = systemCommand([\"sh\", \"-c\", \"printf %s \\\"${1%%=*}\\\" > \\\"${1#*=}\\\"\", \"sh\"]);",
	"writer.addPrefixedOutputFileArg(\"--output=\", \"made.txt\");",
	"",
].join("\n"));
const writerOut = run(prefixed, ["build", "--colors=off", "writer"]);
const made = readFile(`${writerOut.split(" → ").pop()}/made.txt`);
record("addPrefixedOutputFileArg passes the prefix joined to the output's path", "--output", made.ok ? made.value : writerOut);
put(`${prefixed}/build.ms`, "import { systemCommand } from \"std/build\";\nexport const writer = systemCommand([\"true\"]);\nwriter.addOutputFileArg(\"\");\n");
record("an output file argument with no name stops configure", "an output file argument needs a file name",
	errorLine(run(prefixed, ["build", "--colors=off", "writer"])).split("unhandled exception: ").pop().split("\n")[0]);

const timed = `${root}/timed`;
ensureDir(timed);
put(`${timed}/build.ms`, [
	"import { systemCommand } from \"std/build\";",
	"export const stuck = systemCommand([\"sh\", \"-c\", \"(sleep 2; echo late > late.txt) & echo started; wait\"], { timeout: 500 });",
	"export const pause = systemCommand([\"sh\", \"-c\", \"sleep 3\"], { timeout: 30000, expectExitCode: 0 });",
	"",
].join("\n"));
const stuck = errorLine(run(timed, ["build", "--colors=off", "stuck"]));
run(timed, ["build", "--colors=off", "pause"]);
record("a command past its timeout fails the build and the processes it started die with it", "ran past its timeout of 500 ms; it and the processes it started were killed|late.txt absent",
	`${stuck.split("wait ").pop()}|late.txt ${exists(`${timed}/late.txt`) ? "written" : "absent"}`);

const tested = `${root}/tested`;

ensureDir(`${tested}/src`);
put(`${tested}/build.ms`, "import { test, path } from \"std/build\";\nexport const aTests = test({ entry: path(\"src/a.ms\") });\n");
put(`${tested}/src/a.ms`, `import { two } from "./b";\nconst home = "${root}";\ntest "two is two" { assert two() == 2 && home != ""; }\n`);
put(`${tested}/src/c.ms`, "export const unrelated = 1;\n");
function testedAfter(file: string, text: string): string {
	put(`${tested}/src/${file}`, text);
	const out = run(tested, ["build", "--colors=off", "aTests"]);
	return out.startsWith("exit ") ? "failed" : out.includes("reused: aTests") ? "reused" : "ran";
}
const two = (body: string): string => `export function two(): int32 { return ${body}; }\n`;
record("a test node runs again only when a module its entry imports changed, and never keeps a failure", "ran|reused|failed|failed|reused|ran|reused", [
	testedAfter("b.ms", two("2")), testedAfter("b.ms", two("2")), testedAfter("b.ms", two("3")), testedAfter("b.ms", two("3")),
	testedAfter("b.ms", two("2")), testedAfter("b.ms", two("1 + 1")), testedAfter("c.ms", "export const unrelated = 2;\n"),
].join("|"));

const kept = `${root}/kept`;
ensureDir(kept);
put(`${kept}/build.ms`, [
	"import { systemCommand, step, Command } from \"std/build\";",
	"function sh(script: string): Command {",
	"\treturn systemCommand([\"sh\", \"-c\", script, \"sh\"]);",
	"}",
	"export const bad = sh(\"echo from-bad; exit 3\");",
	"bad.expectExitCode(0);",
	"export const after = sh(\"touch after.txt\");",
	"after.addFileArg(bad.captureStdOut());",
	"export const good = sh(\"touch good.txt\");",
	"export const worse = sh(\"exit 4\");",
	"worse.expectExitCode(0);",
	"export const all = step({ description: \"all\", inputs: [bad, after, good, worse], make: (): void => {} });",
	`export const said = systemCommand(["echo", "${kept}"]);`,
	`said.expectStdOutEqual("${kept}\\n");`,
	"export const fine = step({ description: \"fine\", inputs: [good, said], make: (): void => {} });",
	"",
].join("\n"));
function summaryOf(out: string): string {
	const at = out.indexOf("Build Summary:");
	if (at < 0) return "no summary";
	return out.slice(at, out.length).split("\n").map((l: string): string => {
		for (const word of [" success", " reused"]) {
			if (l.includes(word)) return `${l.split(word)[0]}${word}`;
		}
		return l;
	}).join("|");
}
const keptOut = run(kept, ["build", "--colors=off", "-j1", "all"]);
record("a failed node leaves the nodes that do not depend on it running, and its dependents unrun", "exit 1, good ran, after did not",
	`${keptOut.startsWith("exit 1: ") ? "exit 1" : "exit 0"}, good ${exists(`${kept}/good.txt`) ? "ran" : "did not run"}, after ${exists(`${kept}/after.txt`) ? "ran" : "did not"}`);
record("every failed node is reported with its own error", "bad: sh -c echo from-bad; exit 3 sh exited with 3, expected 0|worse: sh -c exit 4 sh exited with 4, expected 0",
	keptOut.split("\n").filter((l: string): boolean => l.startsWith("error: ")).map((l: string): string => l.slice(7, l.length)).join("|"));
record("a failed build ends with the summary of the nodes that did not succeed",
	"Build Summary: 1/5 steps succeeded (2 failed)|all transitive failure|+- bad failure|+- after transitive failure||  +- bad (shown above)|+- worse failure", summaryOf(keptOut));
record("--summary=line keeps the count and drops the tree", "Build Summary: 1/5 steps succeeded (2 failed)", summaryOf(run(kept, ["build", "--colors=off", "-j1", "--summary=line", "all"])));
record("--summary=none prints no summary", "no summary", summaryOf(run(kept, ["build", "--colors=off", "-j1", "--summary=none", "all"])));
record("a build with no failure prints no summary by default", "no summary", summaryOf(run(kept, ["build", "--colors=off", "-j1", "good"])));
record("--summary=all names every node with what happened to it", "Build Summary: 3/3 steps succeeded|fine success|+- good success|+- said success",
	summaryOf(run(kept, ["build", "--colors=off", "-j1", "--summary=all", "fine"])));
record("--summary=all marks a node taken from the store", "Build Summary: 3/3 steps succeeded|fine success|+- good success|+- said reused",
	summaryOf(run(kept, ["build", "--colors=off", "-j1", "--summary=all", "fine"])));
record("--summary=new leaves out the nodes taken from the store", "Build Summary: 3/3 steps succeeded|fine success|+- good success",
	summaryOf(run(kept, ["build", "--colors=off", "-j1", "--summary=new", "fine"])));
record("an unknown --summary mode names the modes", "--summary=some: --summary takes all, new, failures, line or none",
	errorLine(run(kept, ["build", "--colors=off", "--summary=some", "fine"])));

const surface = `${root}/surface`;
ensureDir(`${surface}/src`);
put(`${surface}/src/tool.ms`, "console.log(\"tool v1\");\n");
put(`${surface}/note.txt`, "note\n");
put(`${surface}/build.ms`, [
	"import { executable, systemCommand, runArtifact, step, path, Command, CustomStep } from \"std/build\";",
	"export const tool = executable({ entry: path(\"src/tool.ms\") });",
	"const pair = (name: string, a: Command, b: Command): CustomStep => step({ description: name, inputs: [a, b] });",
	"const argvByMethods = systemCommand([\"test\", \"-x\"]);",
	"argvByMethods.addArtifactArg(tool);",
	"argvByMethods.addArgs([\"-a\", \"-f\"]);",
	"argvByMethods.addFileArg(path(\"note.txt\"));",
	"export const argvTwin = pair(\"argv\", argvByMethods, systemCommand([\"test\", \"-x\", tool, \"-a\", \"-f\", path(\"note.txt\")]));",
	"const ranByMethods = runArtifact(tool, [\"a\"]);",
	"ranByMethods.expectExitCode(0);",
	"export const artifactTwin = pair(\"artifact\", ranByMethods, runArtifact(tool, [\"a\"], { expectExitCode: 0 }));",
	"const envByMethods = systemCommand([\"true\"]);",
	"envByMethods.setEnvironmentVariable(\"MODE\", \"x\");",
	"envByMethods.setEnvironmentVariable(\"TOOL\", tool);",
	"export const envTwin = pair(\"env\", envByMethods, systemCommand([\"true\"], { env: { MODE: \"x\", TOOL: tool } }));",
	"const cwdByMethods = systemCommand([\"true\"]);",
	"cwdByMethods.setCwd(path(\"src\"));",
	"export const cwdTwin = pair(\"cwd\", cwdByMethods, systemCommand([\"true\"], { cwd: path(\"src\") }));",
	"const inputsByMethods = systemCommand([\"true\"]);",
	"inputsByMethods.addFileInput(path(\"note.txt\"));",
	"export const inputsTwin = pair(\"inputs\", inputsByMethods, systemCommand([\"true\"], { inputs: [path(\"note.txt\")] }));",
	"const exitByMethods = systemCommand([\"true\"]);",
	"exitByMethods.expectExitCode(0);",
	"export const exitTwin = pair(\"exit\", exitByMethods, systemCommand([\"true\"], { expectExitCode: 0 }));",
	"const describedByMethods = systemCommand([\"true\"]);",
	"describedByMethods.describe(\"quiet\");",
	"export const describedTwin = pair(\"described\", describedByMethods, systemCommand([\"true\"], { description: \"quiet\" }));",
	"const boundedByMethods = systemCommand([\"true\"]);",
	"boundedByMethods.maxRss = 500e6;",
	"export const boundedTwin = pair(\"bounded\", boundedByMethods, systemCommand([\"true\"], { maxRss: 500e6 }));",
	"const words: string[] = [\"true\", \"x\"];",
	"export const listTwin = pair(\"list\", systemCommand([\"true\", \"x\"]), systemCommand(words));",
	"export const moded = systemCommand([\"true\"], { env: { MODE: \"x\" } });",
	"export const viaEnv = systemCommand([\"sh\", \"-c\", \"\\\"$TOOL\\\"; cat \\\"$NOTE\\\"\"], { env: { TOOL: tool, NOTE: path(\"note.txt\") } });",
	"viaEnv.captureStdOut();",
	"",
].join("\n"));
const twin = (name: string): string => summaryOf(run(surface, ["build", "--colors=off", "-j1", "--summary=line", name]));
record("an artifact and a path in argv make the node addArtifactArg and addFileArg make", "Build Summary: 3/3 steps succeeded", twin("argvTwin"));
record("a string[] variable is an argv", "Build Summary: 2/2 steps succeeded", twin("listTwin"));
record("runArtifact with options makes the node its methods make", "Build Summary: 3/3 steps succeeded", twin("artifactTwin"));
record("env in the options makes the node setEnvironmentVariable makes", "Build Summary: 3/3 steps succeeded", twin("envTwin"));
record("cwd in the options makes the node setCwd makes", "Build Summary: 2/2 steps succeeded", twin("cwdTwin"));
record("inputs in the options make the node addFileInput makes", "Build Summary: 2/2 steps succeeded", twin("inputsTwin"));
record("expectExitCode in the options makes the node expectExitCode makes", "Build Summary: 2/2 steps succeeded", twin("exitTwin"));
record("description in the options makes the node describe makes", "Build Summary: 2/2 steps succeeded", twin("describedTwin"));
record("maxRss in the options makes the node its maxRss field makes", "Build Summary: 2/2 steps succeeded", twin("boundedTwin"));
record("--dry-run shows a command with its environment", "MODE=x true)", lastLine(run(surface, ["build", "--colors=off", "--dry-run", "moded"])).split(" && ").pop());
function saidThroughEnv(): string {
	const out = run(surface, ["build", "--colors=off", "viaEnv"]);
	const said = readFile(`${out.split(" → ").pop()}/stdout`);
	return said.ok ? said.value.trim().split("\n").join("|") : `unreadable ${out}`;
}
record("an artifact and a path given as environment values reach the command as their files", "tool v1|note", saidThroughEnv());
put(`${surface}/src/tool.ms`, "console.log(\"tool v2\");\n");
record("a command runs again when the artifact in its environment changes", "tool v2|note", saidThroughEnv());

const typed = `${root}/typed`;
ensureDir(typed);
put(`${typed}/build.ms`, [
	"import { step, option } from \"std/build\";",
	"console.log(\"configured\");",
	"const shards: number = option(\"shards\", \"how many runners\", 8);",
	"const fast: boolean = option(\"fast\", \"skip the slow part\", false);",
	"const label: string = option(\"label\", \"what to print\", \"plain\");",
	"const raw = option(\"raw\", \"untyped\");",
	"export const say = step({ description: \"say\", make: (): void => { console.log(`${shards + 1} ${fast} ${label} ${raw}`); } });",
	"export const group = step({ description: \"group\" });",
	"",
].join("\n"));
record("an option with a fallback has the fallback's type and value", "9 false plain null", lastLine(run(typed, ["build", "--colors=off", "say"])));
record("-D gives a typed option its value", "5 true x r", lastLine(run(typed, ["build", "--colors=off", "-Dshards=4", "-Dfast", "-Dlabel=x", "-Draw=r", "say"])));
const configureError = (args: string[]): string => errorLine(run(typed, ["build", "--colors=off"].concat(args))).split("unhandled exception: ").pop().split("\n")[0];
record("a number option given other text stops configure and names the option", "shards: 'abc' is not a number", configureError(["-Dshards=abc", "say"]));
record("a number option given nothing stops configure", "shards: '' is not a number", configureError(["-Dshards=", "say"]));
record("a boolean option given other text stops configure and names the option", "fast: 'maybe' is not true or false", configureError(["-Dfast=maybe", "say"]));
record("build --list shows a typed option's fallback", "-Dshards=…  how many runners (default 8)|-Dfast=…  skip the slow part (default false)|-Dlabel=…  what to print (default plain)|-Draw=…  untyped",
	run(typed, ["build", "--colors=off", "--list"]).split("\n").filter((l: string): boolean => l.startsWith("-D")).join("|"));
const grouped = [run(typed, ["build", "--colors=off", "say"]), run(typed, ["build", "--colors=off", "group"])];
record("a step with make configures again, one without runs from the cached graph", "evaluated|cached", grouped.map(evaluated).join("|"));

const chosen = `${root}/chosen`;
ensureDir(`${chosen}/src`);
const chosenBuild = (defines: string): string => [
	"import { step, option, enumOption, executable, runArtifact, path } from \"std/build\";",
	"enum Mode { Fast, Careful = 5, Slow }",
	"const mode = enumOption<Mode>(\"mode\", \"how to run\", Mode.Careful);",
	"const tags: string[] = option(\"tag\", \"what to tag\", [\"plain\"]);",
	"export const say = step({ description: \"say\", make: (): void => { console.log(`${mode == Mode.Slow ? \"slow\" : mode == Mode.Careful ? \"careful\" : \"fast\"} ${mode as int32} ${tags.join(\"+\")}`); } });",
	`const app = executable({ entry: path("src/main.ms"), defines: ${defines} });`,
	"export const told = runArtifact(app);",
	"told.captureStdOut();",
	"",
].join("\n");
put(`${chosen}/build.ms`, chosenBuild("[\"tier=3\", \"fast\"]"));
put(`${chosen}/src/main.ms`, [
	"import { define } from \"std/meta\";",
	"const tier = @comptime { return define(\"tier\"); };",
	"let speed = \"slow\";",
	"when (fast) {",
	"	speed = \"fast\";",
	"}",
	`console.log(\`\${speed} \${tier} ${chosen}\`);`,
	"",
].join("\n"));
record("an enum option and a list option have their fallbacks", "careful 5 plain", lastLine(run(chosen, ["build", "--colors=off", "say"])));
record("-D names an enum member, and -D given twice makes a list", "slow 6 a+b", lastLine(run(chosen, ["build", "--colors=off", "-Dmode=Slow", "-Dtag=a", "-Dtag=b", "say"])));
const chosenError = (args: string[]): string => errorLine(run(chosen, ["build", "--colors=off"].concat(args))).split("unhandled exception: ").pop().split("\n")[0];
record("an enum option given another name stops configure and names the members", "mode: 'Quick' is not one of Fast, Careful, Slow", chosenError(["-Dmode=Quick", "say"]));
record("an option that takes one value stops configure when given twice", "mode: given 2 times, and it takes one value", chosenError(["-Dmode=Fast", "-Dmode=Slow", "say"]));
record("build --list shows an enum option's members and how a list is given", "-Dmode=…  how to run (Fast, Careful, Slow; default Careful)|-Dtag=…  what to tag (one -Dtag= for each; default plain)",
	run(chosen, ["build", "--colors=off", "--list"]).split("\n").filter((l: string): boolean => l.startsWith("-D")).join("|"));
const toldFirst = storedStdout(run(chosen, ["build", "--colors=off", "told"]));
put(`${chosen}/build.ms`, chosenBuild("[\"tier=4\"]"));
record("the defines of an executable reach its program, and other defines build it again", `fast 3 ${chosen}|slow 4 ${chosen}`, `${toldFirst}|${storedStdout(run(chosen, ["build", "--colors=off", "told"]))}`);

const pinned = `${root}/pinned`;
ensureDir(pinned);
put(`${pinned}/build.ms`, [
	"import { systemCommand, step, Command } from \"std/build\";",
	"function timed(name: string): Command {",
	"\treturn systemCommand([\"sh\", \"-c\", `date +%s%N > ${name}.start; sleep 2; date +%s%N > ${name}.end`]);",
	"}",
	"export const both = step({ description: \"both\", inputs: [timed(\"a\"), timed(\"b\")], make: (): void => {} });",
	"",
].join("\n"));
if (platform == "linux") {
	if (!execFileCapture("taskset", ["-c", "0", "true"], pinned).ok) {
		console.log("project-config: taskset is required for the cpu-affinity case and does not work here");
		exit(1);
	}
	const onOneCpu = (args: string[]): string => {
		for (const f of ["a.start", "a.end", "b.start", "b.end"]) removeAll(`${pinned}/${f}`);
		const r = execFileCapture("taskset", ["-c", "0", compiler].concat(args), pinned);
		if (!r.ok) return `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`;
		const at = (file: string): number => {
			const text = readFile(`${pinned}/${file}`);
			return text.ok ? parseFloat(text.value) : NaN;
		};
		return at("a.start") < at("b.end") && at("b.start") < at("a.end") ? "overlapped" : "one after the other";
	};
	record("msc build with one allowed cpu runs two independent commands one after the other", "one after the other", onOneCpu(["build", "--colors=off", "both"]));
	record("msc build with one allowed cpu and -j2 runs two independent commands at once", "overlapped", onOneCpu(["build", "--colors=off", "-j2", "both"]));
}

function watchChecks(): void {
	if (!runsHere("watchChecks", platform == "linux")) return;
	const watched = `${root}/watched`;
	ensureDir(watched);
	put(`${watched}/driver.sh`, WATCH_DRIVER);
	const watching = (dir: string, node: string, edit: string): string => {
		const r = execFileCapture("sh", [`${watched}/driver.sh`, dir, compiler, node, edit], watched);
		return r.ok ? r.value.trim() : `exit ${r.error.exitCode}: ${(r.error.output + r.error.errorOutput).trim()}`;
	};
	const lines = (path: string): number => {
		const text = readFile(path);
		return text.ok ? text.value.split("\n").filter((l: string): boolean => l != "").length : 0;
	};
	const logLines = (dir: string, mark: string): string => {
		const text = readFile(`${dir}/log.txt`);
		return text.ok ? text.value.split("\n").filter((l: string): boolean => l.includes(mark)).join("|") : "no log";
	};

	const rebuilt = `${watched}/rebuilt`;
	ensureDir(rebuilt);
	put(`${rebuilt}/a.txt`, "one\n");
	put(`${rebuilt}/b.txt`, "one\n");
	put(`${rebuilt}/build.ms`, [
		"import { systemCommand, step, path } from \"std/build\";",
		`const a = systemCommand(["sh", "-c", "echo x >> ${rebuilt}/count.a"]);`,
		"a.addFileInput(path(\"a.txt\"));",
		"a.expectExitCode(0);",
		`const b = systemCommand(["sh", "-c", "echo x >> ${rebuilt}/count.b"]);`,
		"b.addFileInput(path(\"b.txt\"));",
		"b.expectExitCode(0);",
		"export const all = step({ description: \"all\", inputs: [a, b] });",
		"",
	].join("\n"));
	record("build --watch stays running and rebuilds when an input changes", "ok", watching(rebuilt, "all", "sleep 0.3; echo changed > a.txt"));
	record("a rebuild under --watch runs the node whose input changed and reuses the other", "a ran 2, b ran 1", `a ran ${lines(`${rebuilt}/count.a`)}, b ran ${lines(`${rebuilt}/count.b`)}`);
	record("build --watch says what it watches, once per build, and defaults the summary to a line", "watching 1 directory|watching 1 directory", logLines(rebuilt, "watching"));

	const repaired = `${watched}/repaired`;
	ensureDir(repaired);
	put(`${repaired}/in.txt`, "bad\n");
	put(`${repaired}/build.ms`, [
		"import { systemCommand, path } from \"std/build\";",
		"export const check = systemCommand([\"grep\", \"-q\", \"good\", \"in.txt\"]);",
		"check.addFileInput(path(\"in.txt\"));",
		"check.expectExitCode(0);",
		"",
	].join("\n"));
	record("build --watch keeps watching after a failed node and rebuilds it when its input is fixed", "ok", watching(repaired, "check", "sleep 0.3; echo good > in.txt"));
	record("the failed node's summary line is followed by the fixed one", "Build Summary: 0/1 steps succeeded (1 failed)|Build Summary: 1/1 steps succeeded", logLines(repaired, "Build Summary"));
}

watchChecks();
watchInputChecks();

const configured = `${root}/configured`;
const nonceRun = execFileCapture("date", ["+%s%N"], root);
const runNonce = nonceRun.ok ? nonceRun.value.trim() : "no-clock";
ensureDir(`${configured}/tpl`);
const GENERATED_LINE = "/* This file was generated by ConfigHeader using the MetaScript build graph. */";
put(`${configured}/tpl/undef.h.in`, "#undef ALPHA\n#undef  BETA  \n#define KEEP 1\n# cmakedefine NOT_HERE\n");
put(`${configured}/tpl/at.h.in`, "n=@N@ t=@T@ f=@F@ id=@ID@ s=@S@ u=@U@ d=@D@.\n@@ stays @ alone @not a name@\n");
put(`${configured}/tpl/cmake.h.in`, [
	"#cmakedefine ON_FLAG",
	"#cmakedefine OFF_FLAG",
	"#cmakedefine ZERO",
	"#cmakedefine STRV @STRV@",
	"#cmakedefine ID ${ID} extra",
	"#cmakedefine01 ON_FLAG",
	"#cmakedefine01 MISSING",
	"#cmakedefine DEFD",
	"plain ${N} \\${N}",
	"",
].join("\n"));
put(`${configured}/tpl/unspecified.h.in`, "@X@ and @MISSING@\n");
put(`${configured}/tpl/bad.h.in`, "#undef X\n#undef\n");
put(`${configured}/tpl/cmakeBad.h.in`, "${str*ing}\n${nope}\n${}\n#cmakedefine\n");
put(`${configured}/tpl/guard.h.in`, "@X@\n");
const CONFIGURED_BUILD = (n: number, edited: string = ""): string => [
	"import { configHeader, ConfigHeader, ConfigStyle, path } from \"std/build\";",
	"function fill(h: ConfigHeader): void {",
	"\th.addUndef(\"NOPE\");",
	"\th.addDefined(\"DEF\");",
	"\th.addValue(\"T\", true);",
	"\th.addValue(\"F\", false);",
	`\th.addValue("N", ${n});`,
	"\th.addIdent(\"ID\", \"VALUE_X\");",
	"\th.addValue(\"S\", \"a\\\"b\\n\\t\\\\ é\");",
	"}",
	"export const blank = configHeader({ includePath: \"sub/my-cfg.h\" });",
	"fill(blank);",
	"export const guarded = configHeader({ includePath: \"g.h\", includeGuard: \"MY_GUARD\" });",
	"guarded.addValue(\"N\", 1);",
	"export const nasm = configHeader({ style: ConfigStyle.Nasm });",
	"fill(nasm);",
	"export const undef = configHeader({ style: ConfigStyle.AutoconfUndef, template: path(\"tpl/undef.h.in\") });",
	"undef.addValue(\"ALPHA\", 7);",
	"undef.addUndef(\"BETA\");",
	"export const at = configHeader({ style: ConfigStyle.AutoconfAt, template: path(\"tpl/at.h.in\") });",
	"at.addValue(\"N\", 42);",
	"at.addValue(\"T\", true);",
	"at.addValue(\"F\", false);",
	"at.addIdent(\"ID\", \"X\");",
	"at.addValue(\"S\", \"text\");",
	"at.addUndef(\"U\");",
	"at.addDefined(\"D\");",
	"export const cmake = configHeader({ style: ConfigStyle.Cmake, template: path(\"tpl/cmake.h.in\") });",
	"cmake.addValue(\"ON_FLAG\", true);",
	"cmake.addValue(\"OFF_FLAG\", false);",
	"cmake.addValue(\"ZERO\", 0);",
	"cmake.addValue(\"STRV\", \"hello\");",
	"cmake.addIdent(\"ID\", \"VAL\");",
	"cmake.addDefined(\"DEFD\");",
	"cmake.addValue(\"N\", 42);",
	"export const unspecified = configHeader({ style: ConfigStyle.AutoconfAt, template: path(\"tpl/unspecified.h.in\") });",
	"unspecified.addValue(\"X\", 1);",
	"unspecified.addValue(\"Y\", 2);",
	"export const unspecifiedUndef = configHeader({ style: ConfigStyle.AutoconfUndef, template: path(\"tpl/bad.h.in\") });",
	"unspecifiedUndef.addValue(\"Z\", 1);",
	"export const cmakeBad = configHeader({ style: ConfigStyle.Cmake, template: path(\"tpl/cmakeBad.h.in\") });",
	"export const named = configHeader({ style: ConfigStyle.AutoconfAt, template: path(\"tpl/guard.h.in\") });",
	"named.addValue(\"X\", 3);",
	edited == "" ? "" : `blank.addIdent("EDITED", "${edited}");`,
	"",
].join("\n");
put(`${configured}/build.ms`, CONFIGURED_BUILD(-42, ""));

function headerText(dir: string, node: string, file: string): string {
	const out = run(dir, ["build", "--colors=off", node]);
	const text = readFile(`${out.split(" → ").pop()}/${file}`);
	return text.ok ? text.value.split("\n").join("|") : `unreadable ${out}`;
}

const HEAD = `${GENERATED_LINE}|`;
record("a blank configHeader renders each value kind, names its guard from the include path and keeps the path's directory",
	`${HEAD}#ifndef SUB_MY_CFG_H|#define SUB_MY_CFG_H|/* #undef NOPE */|#define DEF|#define T 1|#define F 0|#define N -42|#define ID VALUE_X|#define S "a\\"b\\n\\t\\\\ \\xc3\\xa9"|#endif /* SUB_MY_CFG_H */|`,
	headerText(configured, "blank", "sub/my-cfg.h"));
record("includeGuard replaces the guard a blank header derives", `${HEAD}#ifndef MY_GUARD|#define MY_GUARD|#define N 1|#endif /* MY_GUARD */|`, headerText(configured, "guarded", "g.h"));
record("a nasm configHeader renders each value kind as an assembler directive",
	"; This file was generated by ConfigHeader using the MetaScript build graph.|; %undef NOPE|%define DEF|%define T 1|%define F 0|%define N -42|%define ID VALUE_X|%define S \"a\\\"b\\n\\t\\\\ \\xc3\\xa9\"|",
	headerText(configured, "nasm", "config.h"));
record("autoconf_undef turns each #undef line into the value's definition and keeps the other lines",
	`${HEAD}#define ALPHA 7|/* #undef BETA */|#define KEEP 1|# cmakedefine NOT_HERE||`, headerText(configured, "undef", "undef.h"));
record("autoconf_at fills @name@ with each value kind and keeps a lone @ and a non-name between @",
	`${HEAD}n=42 t=1 f=0 id=X s=text u= d=.|@@ stays @ alone @not a name@|`, headerText(configured, "at", "at.h"));
record("cmake fills ${} and @@, then renders #cmakedefine and #cmakedefine01 by the value's truth",
	`${HEAD}#define ON_FLAG |/* #undef OFF_FLAG */|/* #undef ZERO */|#define STRV hello|#define ID VAL extra|#define ON_FLAG 1|#define MISSING 0|#define DEFD |plain 42 \\42|`,
	headerText(configured, "cmake", "cmake.h"));
record("a template ending in .h.in names its header without the .in", `${HEAD}3|`, headerText(configured, "named", "guard.h"));

function messages(dir: string, node: string): string {
	return run(dir, ["build", "--colors=off", node]).split("\n").filter((l: string): boolean => l.includes("tpl/") && (l.includes("error: ") || l.includes("unable to substitute"))).map((l: string): string => l.split("tpl/").pop()).join("|");
}

record("autoconf_at refuses a name the values lack and a value the template never uses",
	"unspecified.h.in:1: error: unspecified config header value: 'MISSING'|unspecified.h.in: error: config header value unused: 'Y'",
	messages(configured, "unspecified"));
record("autoconf_undef refuses an #undef the values lack, a nameless #undef and an unused value",
	"bad.h.in:1: error: unspecified config header value: 'X'|bad.h.in:2: error: missing define name|bad.h.in: error: config header value unused: 'Z'",
	messages(configured, "unspecifiedUndef"));
record("cmake refuses a bad variable name, a missing value, an empty key and a nameless #cmakedefine",
	"cmakeBad.h.in:1: error: invalid character in a variable name|cmakeBad.h.in:2: unable to substitute variable: error: MissingValue|cmakeBad.h.in:3: unable to substitute variable: error: MissingKey|cmakeBad.h.in:4: error: missing define name",
	messages(configured, "cmakeBad"));

function reuseOf(dir: string, node: string): string {
	return run(dir, ["build", "--colors=off", node]).includes("reused: ") ? "reused" : "ran";
}

const headerRuns = [reuseOf(configured, "at"), reuseOf(configured, "at")];
put(`${configured}/tpl/at.h.in`, `n=@N@ t=@T@ f=@F@ id=@ID@ s=@S@ u=@U@ d=@D@ ${runNonce}\n@@ stays @ alone @not a name@\n`);
headerRuns.push(reuseOf(configured, "at"));
record("a configHeader is reused when nothing changed and rendered again when its template changes", "reused|reused|ran", headerRuns.join("|"));
const valueRuns = [reuseOf(configured, "blank")];
put(`${configured}/build.ms`, CONFIGURED_BUILD(5, runNonce));
valueRuns.push(reuseOf(configured, "blank"));
valueRuns.push(reuseOf(configured, "blank"));
record("a configHeader is rendered again when a value changes and reused after", "reused|ran|reused", valueRuns.join("|"));

function consumedProject(answer: number): void {
	put(`${consumed}/build.ms`, [
		"import { configHeader, systemCommand, path } from \"std/build\";",
		"export const header = configHeader({ includePath: \"consumer.h\" });",
		`header.addValue("ANSWER", ${answer});`,
		"header.addValue(\"GREETING\", \"hi\");",
		"header.addValue(\"FLAG\", true);",
		"export const program = systemCommand([\"sh\", \"-c\", \"cc -I \\\"$1\\\" \\\"$2\\\" -o \\\"$3\\\" && \\\"$3\\\"\", \"sh\"]);",
		"program.addFileArg(header.getOutputDir());",
		"program.addFileArg(path(\"consumer.c\"));",
		"program.addOutputFileArg(\"consumer\");",
		"program.captureStdOut();",
		"",
	].join("\n"));
}
const consumed = `${root}/consumed`;
ensureDir(consumed);
put(`${consumed}/consumer.c`, "#include <stdio.h>\n#include \"consumer.h\"\nint main(void) { printf(\"%d %s %d\\n\", ANSWER, GREETING, FLAG); return 0; }\n");
if (platform != "windows") {
	consumedProject(42);
	const seen = storedStdout(run(consumed, ["build", "--colors=off", "program"]));
	consumedProject(43);
	record("a C file compiled by a command node sees the values of a configHeader, and a changed value reaches it", "42 hi 1|43 hi 1", `${seen}|${storedStdout(run(consumed, ["build", "--colors=off", "program"]))}`);
}

const objcopied = `${root}/objcopied`;
ensureDir(`${objcopied}/src`);
function copiedMain(tag: string): void {
	put(`${objcopied}/src/main.ms`, `console.log("objcopy ${tag}");\n`);
}
function sizeOf(path: string): number {
	const r = execFileCapture("wc", ["-c", path]);
	return r.ok ? parseInt(r.value.trim().split(" ")[0]) as number : -1;
}
function reusedNodes(out: string): string[] {
	const lines = out.split("\n").filter((l: string): boolean => l.startsWith("reused: "));
	return lines.length == 0 ? [] : lines[0].slice(8, lines[0].length).split(", ");
}
if (platform == "linux") {
	copiedMain(`${runNonce}a`);
	put(`${objcopied}/build.ms`, [
		"import { executable, objCopy, ObjCopyFormat, ObjCopyStrip, path } from \"std/build\";",
		"export const app = executable({ entry: path(\"src/main.ms\") });",
		"export const raw = objCopy(app.getEmittedBin(), { format: ObjCopyFormat.Bin, onlySection: \".text\" });",
		"export const stripped = objCopy(app.getEmittedBin(), { strip: ObjCopyStrip.Debug });",
		"export const split = objCopy(app.getEmittedBin(), { strip: ObjCopyStrip.Debug, extractToSeparateFile: true, basename: \"tool\" });",
		"",
	].join("\n"));
	const dirOf = (out: string): string => out.split(" → ").pop();
	run(objcopied, ["build", "--colors=off", "app"]);
	const elfSize = sizeOf(`${objcopied}/out/app`);
	const rawFile = `${dirOf(run(objcopied, ["build", "--colors=off", "raw"]))}/app`;
	const rawHead = execFileCapture("head", ["-c", "4", rawFile]);
	record("objCopy to raw format with only .text writes a non-empty file that is not the ELF", "nonempty|smaller|not elf",
		`${sizeOf(rawFile) > 0 ? "nonempty" : "empty"}|${sizeOf(rawFile) < elfSize ? "smaller" : "not smaller"}|${rawHead.ok && rawHead.value.includes("ELF") ? "elf" : "not elf"}`);
	const strippedFirst = run(objcopied, ["build", "--colors=off", "stripped"]);
	const strippedFile = `${dirOf(strippedFirst)}/app`;
	const runs = [reusedNodes(strippedFirst).includes("stripped") ? "reused" : "ran"];
	runs.push(reusedNodes(run(objcopied, ["build", "--colors=off", "stripped"])).includes("stripped") ? "reused" : "ran");
	record("objCopy strip Debug writes a smaller file than its input", "smaller", sizeOf(strippedFile) > 0 && sizeOf(strippedFile) < elfSize ? "smaller" : `${sizeOf(strippedFile)} of ${elfSize}`);
	copiedMain(`${runNonce}b`);
	runs.push(reusedNodes(run(objcopied, ["build", "--colors=off", "stripped"])).includes("stripped") ? "reused" : "ran");
	record("objCopy is taken from the store when its input is unchanged and runs again when the input changes", "ran|reused|ran", runs.join("|"));
	const splitDir = dirOf(run(objcopied, ["build", "--colors=off", "split"]));
	const newElfSize = sizeOf(`${objcopied}/out/app`);
	record("objCopy extractToSeparateFile writes the stripped file and the debug sections beside it under the basename", "stripped|debug",
		`${sizeOf(`${splitDir}/tool`) > 0 && sizeOf(`${splitDir}/tool`) < newElfSize ? "stripped" : "not stripped"}|${sizeOf(`${splitDir}/tool.debug`) > 0 ? "debug" : "no debug"}`);
}
const badCopy = (options: string): string => {
	put(`${objcopied}/build.ms`, `import { objCopy, ObjCopyFormat, ObjCopyStrip, path } from "std/build";\nexport const bad = objCopy(path("src/main.ms"), ${options});\n`);
	return run(objcopied, ["build", "--colors=off", "bad"]).split("\n").filter((l: string): boolean => l.includes("objCopy: ")).map((l: string): string => l.slice(l.indexOf("objCopy: "), l.length)).join("|");
};
copiedMain("bad");
record("objCopy refuses padTo without raw binary output and names it", "objCopy: padTo pads a raw binary; set format: ObjCopyFormat.Bin", badCopy("{ padTo: 4096, format: ObjCopyFormat.Elf }"));
record("objCopy refuses extractToSeparateFile without a strip and names it",
	"objCopy: extractToSeparateFile has debug sections to move only when strip is Debug or DebugAndSymbols", badCopy("{ extractToSeparateFile: true }"));
record("objCopy names a section name it cannot pass to the tool", "objCopy: addSection names the section 'a=b'; a section name is not empty and has no '='",
	badCopy("{ addSection: { sectionName: \"a=b\", file: path(\"src/main.ms\") } }"));

const sysint = `${root}/sysint`;
ensureDir(sysint);
const sysintBuild = (fallback: string): string => [
	"import { step, systemIntegrationOption } from \"std/build\";",
	`const useSystem = systemIntegrationOption("zlib"${fallback});`,
	"export const say = step({ description: \"say\", inputs: [], make: (): void => { console.log(`zlib ${useSystem}`); } });",
	"export default say;",
	"",
].join("\n");
put(`${sysint}/build.ms`, sysintBuild(""));
record("a declared system integration is off unless the command line enables it", "zlib false|zlib true",
	[lastLine(run(sysint, ["build", "--colors=off", "say"])), lastLine(run(sysint, ["build", "--colors=off", "-fsys=zlib", "say"]))].join("|"));
put(`${sysint}/build.ms`, sysintBuild(", { default: true }"));
record("a system integration's default applies and -fno-sys refuses it", "zlib true|zlib false",
	[lastLine(run(sysint, ["build", "--colors=off", "say"])), lastLine(run(sysint, ["build", "--colors=off", "-fno-sys=zlib", "say"]))].join("|"));
record("a -fsys name build.ms never declares stops the build and names it",
	"the command line gives -fsys=nope, which build.ms does not declare; it declares the system integrations zlib",
	errorLine(run(sysint, ["build", "--colors=off", "-fsys=nope", "say"])).split("build.ms: ").pop());
record("a -fno-sys name build.ms never declares stops the build and names it",
	"the command line gives -fno-sys=nope, which build.ms does not declare; it declares the system integrations zlib",
	errorLine(run(sysint, ["build", "--colors=off", "-fno-sys=nope", "say"])).split("build.ms: ").pop());
record("build --list shows each declared system integration with its state", "-fno-sys=zlib  system integration, enabled (-fno-sys disables)",
	run(sysint, ["build", "--colors=off", "--list"]).split("\n").filter((l: string): boolean => l.includes("sys=")).join("|"));

const finding = `${root}/finding`;
ensureDir(`${finding}/prefix/bin`);
ensureDir(`${finding}/extra`);
put(`${finding}/prefix/bin/cat`, "#!/bin/sh\n");
put(`${finding}/extra/onlyhere`, "#!/bin/sh\n");
const findingBuild = (names: string, paths: string): string => [
	"import { step, findProgram } from \"std/build\";",
	`console.log(\`found \${findProgram(${names}${paths})}\`);`,
	"export const idle = step({ description: \"idle\", inputs: [], make: (): void => {} });",
	"export default idle;",
	"",
].join("\n");
const foundLine = (out: string): string => out.split("\n").filter((l: string): boolean => l.startsWith("found ") || l.includes("findProgram:")).join("|").replaceAll("\\", "/");
const refusal = (out: string): string => {
	const line = out.split("\n").filter((l: string): boolean => l.includes("findProgram:")).join("|");
	return line.slice(Math.max(0, line.indexOf("findProgram:")), line.length);
};
put(`${finding}/build.ms`, findingBuild("[\"cat\"]", ""));
record("findProgram takes the search prefix's bin before PATH", `found ${withDrive(finding)}/prefix/bin/cat`,
	foundLine(run(finding, ["build", "--colors=off", "--search-prefix", `${finding}/prefix`, "--list"])));
record("findProgram finds a tool on PATH when no prefix has it", `found ${withDrive("/")}`,
	foundLine(run(finding, ["build", "--colors=off", "--list"])).slice(0, 6 + withDrive("/").length));
put(`${finding}/build.ms`, findingBuild("[\"onlyhere\"]", `, ["${finding}/extra"]`));
record("findProgram searches the given directories after PATH", `found ${withDrive(finding)}/extra/onlyhere`, foundLine(run(finding, ["build", "--colors=off", "--list"])));
put(`${finding}/build.ms`, findingBuild("[\"no-such-tool-xyz\"]", ""));
record("findProgram that finds nothing stops the build naming what it searched",
	`findProgram: no program named 'no-such-tool-xyz' found; searched --search-prefix ${finding}/prefix/bin; PATH; no extra directories`,
	refusal(run(finding, ["build", "--colors=off", "--search-prefix", `${finding}/prefix`, "--list"])));

const sysprefixed = `${root}/sysprefixed`;
ensureDir(`${sysprefixed}/src`);
ensureDir(`${sysprefixed}/sys/include`);
ensureDir(`${sysprefixed}/sys/lib`);
ensureDir(`${sysprefixed}/bare`);
put(`${sysprefixed}/src/main.ms`, "console.log(\"prefixed\");\n");
put(`${sysprefixed}/build.ms`, "import { executable, path } from \"std/build\";\nexport const app = executable({ entry: path(\"src/main.ms\") });\nexport default app;\n");
const compileLine = (extra: string[]): string => run(sysprefixed, ["build", "--colors=off", "--dry-run", ...extra, "app"]).split("\n").filter((l: string): boolean => l.includes(" build ")).join("|");
record("a compile node takes a search prefix's include and lib directories as C and link flags",
	`--passL=-L${sysprefixed}/sys/lib --passC=-I${sysprefixed}/sys/include`,
	compileLine(["--search-prefix", `${sysprefixed}/sys`]).split(" ").filter((w: string): boolean => w.startsWith("--pass")).join(" "));
record("a search prefix without include or lib adds no flag", "",
	compileLine(["--search-prefix", `${sysprefixed}/bare`]).split(" ").filter((w: string): boolean => w.startsWith("--pass")).join(" "));
record("a search prefix that is not a directory stops the compile naming it", `unable to open the --search-prefix directory '${sysprefixed}/missing'`,
	run(sysprefixed, ["build", "--colors=off", "--search-prefix", `${sysprefixed}/missing`, "app"]).split("\n").filter((l: string): boolean => l.includes("unable to open")).join("|").split(": ").pop());

const rooted = `${root}/rooted`;
ensureDir(`${rooted}/src`);
ensureDir(`${rooted}/sysroot`);
put(`${rooted}/src/main.ms`, "console.log(\"rooted\");\n");
put(`${rooted}/src/lib.ms`, "export function one(): int32 { return 1; }\n");
put(`${rooted}/build.ms`, "import { executable, library, Linkage, path } from \"std/build\";\nexport const app = executable({ entry: path(\"src/main.ms\") });\nexport const lib = library({ linkage: Linkage.Static, entry: path(\"src/lib.ms\") });\nexport default app;\n");
const rootFlags = (node: string, extra: string[]): string => run(rooted, ["build", "--colors=off", "--dry-run", ...extra, node]).split("\n").filter((l: string): boolean => l.includes(" build ")).join("|").split(" ").filter((w: string): boolean => w.startsWith("--pass")).join(" ");
const sysrootBoth = `--passC=--sysroot=${rooted}/sysroot --passL=--sysroot=${rooted}/sysroot`;
record("--sysroot reaches an executable node as C compiler and linker flags", sysrootBoth, rootFlags("app", ["--sysroot", `${rooted}/sysroot`]));
record("--sysroot= reaches a library node as C compiler and linker flags", sysrootBoth, rootFlags("lib", [`--sysroot=${rooted}/sysroot`]));
record("a build without --sysroot passes no sysroot flag", "", rootFlags("app", []));
record("a --sysroot that is not a directory stops the node naming it", `the --sysroot '${rooted}/nowhere' is not a directory`,
	run(rooted, ["build", "--colors=off", "--sysroot", `${rooted}/nowhere`, "app"]).split("\n").filter((l: string): boolean => l.includes("is not a directory")).join("|").split(": ").pop());
record("a build with --sysroot on an empty directory still links, since the toolchain names its own headers and libraries", "built",
	run(rooted, ["build", "--colors=off", "--sysroot", `${rooted}/sysroot`, "app"]).includes("Built") ? "built" : "failed");

const aged = withDrive(`${root}/aged`);
ensureDir(aged);
put(`${aged}/build.ms`, [
	"import { systemCommand } from \"std/build\";",
	"const script = 'd=$(dirname \"$1\"); s=$(dirname \"$(dirname \"$d\")\"); touch -t 200001010000 \"$d\"; sleep 3; mkdir -p \"$s/o\"; rm -f \"$s/o/.collected\"; \"$2\" --global-cache-dir=\"$(dirname \"$s\")\" --help-defines > /dev/null; echo kept > \"$1\"';",
	"export const long = systemCommand([\"sh\", \"-c\", script, \"sh\"]);",
	"long.addOutputFileArg(\"kept.txt\");",
	`long.addArgs(["${compiler}"]);`,
	"",
].join("\n"));
const agedOut = run(aged, ["build", "--colors=off", "--global-cache-dir", `${aged}/store`, "long"]);
record("a node running past the store's scratch age keeps its scratch through another msc's sweep", "built",
	agedOut.startsWith("exit ") ? agedOut.split("\n").filter((l: string): boolean => l.startsWith("error: ")).join("|") : "built");

function generatedEntryChecks(): void {
	const localExeExt = platform == "windows" ? ".exe" : "";
	const extStore = withDrive(`${root}/ext-store`);
	const genCtl = withDrive(`${root}/genCtl`);
	ensureDir(`${genCtl}/src`);
	put(`${genCtl}/src/main.ms`, "console.log(42);\n");
	put(`${genCtl}/build.ms`, "import { executable, path } from \"std/build\";\nexport const main = executable({ entry: path(\"src/main.ms\") });\n");
	record("generated compile entry control: handwritten entry builds and runs",
		"42", lastLine(run(genCtl, ["run", "--colors=off", "-j1",
			`--global-cache-dir=${extStore}`, `--cache-dir=${genCtl}/cache`, "main"])));
	const genAll = withDrive(`${root}/genAll`);
	ensureDir(genAll);
	const installPfx = withDrive(`${root}/pfx`);
	const genAllBuild = (value: string): string => [
		'import { writeFiles, executable, runArtifact, installArtifact } from "std/build";',
		'const gen = writeFiles();',
		`const src = gen.add("hello.ms", "console.log(${value});\\n");`,
		'export const hello = executable({ entry: src });',
		'export const helloRun = runArtifact(hello);',
		'helloRun.captureStdOut();',
		'export const helloInstall = installArtifact(hello);',
	].join("\n");
	put(`${genAll}/build.ms`, genAllBuild("42"));
	const dryRun = run(genAll, ["build", "--colors=off", "-j1",
		`--global-cache-dir=${extStore}`, `--cache-dir=${genAll}/cache`, "--dry-run", "hello"]);
	const normDry = dryRun.replaceAll("\\", "/");
	const normStore = extStore.replaceAll("\\", "/");
	const normGenAll = genAll.replaceAll("\\", "/");
	record("generated compile entry: compilation command uses produced store path not project CWD",
		"store-path", !normDry.startsWith("exit") && normDry.includes(normStore) && !normDry.includes(normGenAll + "/hello.ms") ? "store-path" : (normDry.startsWith("exit") ? "build-error" : "cwd-path"));
	record("generated compile entry (writeFiles): executable runs the generated source",
		"42", lastLine(run(genAll, ["run", "--colors=off", "-j1",
			`--global-cache-dir=${extStore}`, `--cache-dir=${genAll}/cache`, "hello"])));
	record("generated compile entry: generated source was not written to project dir",
		"not-written", !exists(`${genAll}/hello.ms`) ? "not-written" : "incorrectly-written");
	const genAllAgain = run(genAll, ["build", "--colors=off", "-j1",
		`--global-cache-dir=${extStore}`, `--cache-dir=${genAll}/cache`, "hello"]);
	record("generated compile entry (writeFiles): executable is reused when the generated source is unchanged",
		"reused", reusedNodes(genAllAgain).includes("hello") ? "reused" : genAllAgain.split("\n")[0]);
	put(`${genAll}/build.ms`, genAllBuild("99"));
	record("generated compile entry (writeFiles): executable recompiles when the generated source changes",
		"99", lastLine(run(genAll, ["run", "--colors=off", "-j1",
			`--global-cache-dir=${extStore}`, `--cache-dir=${genAll}/cache`, "hello"])));
	put(`${genAll}/build.ms`, genAllBuild("42"));
	const genAllBack = run(genAll, ["build", "--colors=off", "-j1",
		`--global-cache-dir=${extStore}`, `--cache-dir=${genAll}/cache`, "hello"]);
	record("generated compile entry (writeFiles): reverted source reuses the original compiled binary",
		"reused", reusedNodes(genAllBack).includes("hello") ? "reused" : genAllBack.split("\n")[0]);
	const helloRunOut = run(genAll, ["build", "--colors=off", "-j1",
		`--global-cache-dir=${extStore}`, `--cache-dir=${genAll}/cache`, "helloRun"]);
	record("generated compile entry: test via runArtifact captures the generated executable output",
		"42", storedStdout(helloRunOut));
	const installOut = run(genAll, ["build", "--colors=off", "-j1",
		`--global-cache-dir=${extStore}`, `--cache-dir=${genAll}/cache`,
		`--prefix=${installPfx}`, "helloInstall"]);
	const compiledBin = `${genAll}/out/hello${localExeExt}`;
	const installedBin = `${installPfx}/helloInstall`;
	const compiled = readFileBytes(compiledBin);
	const installed = readFileBytes(installedBin);
	const sameBytes = compiled.ok && installed.ok &&
		compiled.value.toHex() == installed.value.toHex();
	record("generated compile entry: installed artifact matches compiled binary",
		"match", installOut.startsWith("exit") ? "install-failed" :
			sameBytes ? "match" : exists(installedBin) ? "mismatch" : "missing");
	const genLib = withDrive(`${root}/genLib`);
	ensureDir(genLib);
	put(`${genLib}/build.ms`, [
		'import { writeFiles, library, Linkage } from "std/build";',
		'const gen = writeFiles();',
		'const libSrc = gen.add("lib.ms", "export function value(): int32 { return 77; }\\n");',
		'export const myLib = library({ linkage: Linkage.Static, entry: libSrc });',
	].join("\n"));
	const libBuildOut = run(genLib, ["build", "--colors=off", "-j1",
		`--global-cache-dir=${extStore}`, `--cache-dir=${genLib}/cache`, "myLib"]);
	record("generated library entry (writeFiles): library builds and artifact exists",
		"built", !libBuildOut.startsWith("exit") && exists(`${genLib}/out/myLib`) ? "built" : (libBuildOut.startsWith("exit") ? "failed" : "missing"));
	const helperLib = withDrive(`${root}/helperLib`);
	ensureDir(helperLib);
	put(`${helperLib}/index.ms`, "export const greeting = \"from-lib\";\n");
	put(`${helperLib}/build.ms`, "export default {};\n");
	const genCtlDep = withDrive(`${root}/genCtlDep`);
	ensureDir(genCtlDep);
	put(`${genCtlDep}/main.ms`, "import { greeting } from \"helper\"; console.log(greeting);\n");
	put(`${genCtlDep}/build.ms`, [
		'import { executable, project, path } from "std/build";',
		'export const settings = project({ deps: { helper: "file:../helperLib" } });',
		'export const main = executable({ entry: path("main.ms") });',
	].join("\n"));
	record("generated compile entry manifest control: handwritten entry imports from project dep",
		"from-lib", lastLine(run(genCtlDep, ["run", "--colors=off", "-j1",
			`--global-cache-dir=${extStore}`, `--cache-dir=${genCtlDep}/cache`, "main"])));
	const genWithDep = withDrive(`${root}/genWithDep`);
	ensureDir(genWithDep);
	put(`${genWithDep}/build.ms`, [
		'import { writeFiles, executable, project } from "std/build";',
		'export const settings = project({ deps: { helper: "file:../helperLib" } });',
		'const gen = writeFiles();',
		'const src = gen.add("hello.ms", "import { greeting } from \\"helper\\"; console.log(greeting);\\n");',
		'export const hello = executable({ entry: src });',
	].join("\n"));
	record("generated compile entry manifest: generated entry imports from project dep",
		"from-lib", lastLine(run(genWithDep, ["run", "--colors=off", "-j1",
			`--global-cache-dir=${extStore}`, `--cache-dir=${genWithDep}/cache`, "hello"])));
}

generatedEntryChecks();
function forcedIncludeDepFile(): void {
	const dir = `${root}/bareDepFile`;
	ensureDir(dir);
	put(`${dir}/main.ms`, "console.log(\"bare\");\n");
	const built = run(dir, ["build", "main.ms", "--os=bare", "--colors=off", `--output=${dir}/main.bin`, `--depfile=${dir}/main.d`]);
	const text = readFile(`${dir}/main.d`);
	record("an --os=bare build, which force-includes the runtime header, writes a depfile naming its entry",
		"named", text.ok && text.value.includes("bareDepFile/main.ms") ? "named" : `not named: ${built}`);
}

forcedIncludeDepFile();
function executableRootChecks(): void {
	if (!runsHere("executableRootChecks", platform == "linux")) return;
	const store = `${root}/rootStore`;
	const build = (dir: string, node: string): string => run(dir, ["build", "--colors=off", "-j1", `--global-cache-dir=${store}`, `--cache-dir=${dir}/cache`, node]);
	const same = (a: string, b: string): boolean => {
		const left = readFileBytes(a);
		const right = readFileBytes(b);
		return left.ok && right.ok && Buffer.compare(left.value, right.value) == 0;
	};
	const dirs = [`${root}/rootOne`, `${root}/rootTwo/deeper`];
	for (const dir of dirs) {
		ensureDir(dir);
		put(`${dir}/main.ms`, "console.log(\"root\");\n");
		put(`${dir}/build.ms`, [
			'import { executable, path, Optimize } from "std/build";',
			'export const trimmed = executable({ entry: path("main.ms"), trimpath: true });',
			'export const trimmedRelease = executable({ entry: path("main.ms"), optimize: Optimize.ReleaseFast, trimpath: true });',
			'export const plain = executable({ entry: path("main.ms") });',
			"",
		].join("\n"));
	}
	const second = (node: string): string => {
		build(dirs[0], node);
		return reusedNodes(build(dirs[1], node)).includes(node) ? "reused" : "ran";
	};
	record("a --trimpath executable of a copy of the project at another path is reused from the store", "reused", second("trimmed"));
	record("and a release one", "reused", second("trimmedRelease"));
	record("the restored executable is the one the first path built", "true|true", `${same(`${dirs[0]}/out/trimmed`, `${dirs[1]}/out/trimmed`)}|${same(`${dirs[0]}/out/trimmedRelease`, `${dirs[1]}/out/trimmedRelease`)}`);
	record("an executable without --trimpath is built again at another path", "ran", second("plain"));
}

executableRootChecks();
function report(): void {
	let failures = 0;
	console.log(`root ${root}`);
	for (const group of skipped) console.log(`skip  ${group} does not run on ${platform}`);
	if (results.length == 0) {
		console.log(`FAIL  ${argv.slice(1).filter((a: string): boolean => a.startsWith("--")).join(" ")} records a case on ${platform}  expected=at least one case actual=none`);
		exit(1);
	}
	for (const r of results) {
		const pass = r.expected == r.actual;
		if (!pass) failures = failures + 1;
		console.log(`${pass ? "pass" : "FAIL"}  ${r.name}  expected=${r.expected} actual=${r.actual}`);
	}
	if (failures == 0) removeAll(root);
	exit(failures == 0 ? 0 : 1);
}

report();

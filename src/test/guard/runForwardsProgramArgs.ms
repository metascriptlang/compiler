// `msc run [options] <file> [args]` hands the program everything after the file, flags and
// `--` included; an msc option right after the file is an error that says to move it.
// Its stdout is the program's own: the build status line goes to stderr.
// On Raiser argv[0] is the file as given, and output streams in order with a child's.
// A runtime error, an uncaught throw, an unhandled rejection and the unsettled-await warning go to
// stderr on C and Raiser alike, with the same text and exit status.
// `msc x <cmd>` runs a declared command on Raiser, compiled with the Raiser backend's defines:
// argv[0] is the command name and its exit status is msc's.
//
// WHY A SUBPROCESS: the observable is the built program's own argv, which the option
// parser's unit tests cannot reach. The compiler under test is $MSC, else `./msc`.
//
// RED PRE-FIX: the program saw only its own path; `a` and `b c` were dropped. On Raiser
// argv was msc's own command line, and console.log printed after the child's output.
// `msc x` built the command to C and gave it the cached binary's path as argv[0].
// `msc x` ran the command on Raiser with the C backend's defines, so `when (c)` held in a `.rms` module.
// `msc run` printed "Built N module(s) → …" on stdout ahead of the program's output.
// `msc run --target=raiser` printed the four fatal reports on stdout.
// GREEN POST-FIX: GUARD-OK.

import { execFileResult, cwd, exit, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const dir = `${root}/out/guardRunProgramArgs`;

let failed = 0;

function report(msg: string): void {
	console.log(`GUARD-FAIL ${msg}`);
	failed = failed + 1;
}

removeAll(dir);
ensureDir(dir);
writeFile(`${dir}/echo.ms`, "import { argv } from \"std/process\";\nfor (let i = 1; i < argv.length; i += 1) { console.log(\"arg=\" + argv[i]); }\n");
writeFile(`${dir}/echo0.ms`, "import { argv } from \"std/process\";\nfor (const a of argv) { console.log(\"arg=\" + a); }\n");
writeFile(`${dir}/order.ms`, `import { execFile } from "std/process";\nconsole.log("line=A");\nexecFile("${msc}", ["run", "--target=raiser", "echo.ms", "child"]);\nconsole.log("line=C");\n`);

function runEcho(args: string[]): string {
	const all: string[] = ["run", "echo.ms"];
	for (const a of args) { all.push(a); }
	const r = execFileResult(msc, all, dir);
	if (r.exitCode != 0) return `exit ${r.exitCode}: ${r.output}${r.errorOutput}`;
	return r.output;
}

function lines(out: string): string {
	let kept = "";
	for (const l of out.split("\n")) {
		if (l.startsWith("arg=")) kept = kept + l + "|";
	}
	return kept;
}

const ownStdout = runEcho(["a"]);
if (ownStdout != "arg=a\n") report(`msc run stdout carries more than the program's output: ${ownStdout}`);
const ownJsStdout = execFileResult(msc, ["run", "--target=js", "echo.ms", "a"], dir).output;
if (ownJsStdout != "arg=a\n") report(`msc run --target=js stdout carries more than the program's output: ${ownJsStdout}`);

const positional = lines(runEcho(["a", "b c"]));
if (positional != "arg=a|arg=b c|") report(`positionals after the file: ${positional}`);

const passed = lines(runEcho(["a", "--release", "--", "--foo"]));
if (passed != "arg=a|arg=--release|arg=--|arg=--foo|") report(`flags and -- after a program argument: ${passed}`);

const unknownFirst = lines(runEcho(["--foo", "x"]));
if (unknownFirst != "arg=--foo|arg=x|") report(`a flag msc does not know right after the file: ${unknownFirst}`);

const misplaced = runEcho(["--release", "a"]);
if (!misplaced.includes("exit 1") || !misplaced.includes("put it before the file: msc run --release echo.ms")) {
	report(`an msc option right after the file: ${misplaced}`);
}

function runRaiser(file: string, args: string[]): string {
	const all: string[] = ["run", "--target=raiser", file];
	for (const a of args) { all.push(a); }
	const r = execFileResult(msc, all, dir);
	if (r.exitCode != 0) return `exit ${r.exitCode}: ${r.output}${r.errorOutput}`;
	return r.output;
}

function tagged(out: string): string {
	let kept = "";
	for (const l of out.split("\n")) {
		if (l.startsWith("arg=") || l.startsWith("line=")) kept = kept + l + "|";
	}
	return kept;
}

const raiserArgv = tagged(runRaiser("echo0.ms", ["a", "b c"]));
if (raiserArgv != "arg=echo0.ms|arg=a|arg=b c|") report(`raiser argv: ${raiserArgv}`);

const order = tagged(runRaiser("order.ms", []));
if (order != "line=A|arg=child|line=C|") report(`raiser output order around a child: ${order}`);

ensureDir(`${dir}/pkg/tool`);
ensureDir(`${dir}/app`);
writeFile(`${dir}/pkg/build.ms`, "const config = { package: { name: \"greeter\", version: \"1.0.0\", bin: { \"greet\": \"tool/greet.ms\", \"fail3\": \"tool/fail3.ms\" } } };\nexport default config;\n");
writeFile(`${dir}/pkg/tool/greet.ms`, "import { argv } from \"std/process\";\nfor (const a of argv) { console.log(\"arg=\" + a); }\nwhen (raiser) { console.log(\"backend=raiser\"); } else { console.log(\"backend=other\"); }\n");
writeFile(`${dir}/pkg/tool/fail3.ms`, "import { exit } from \"std/process\";\nexit(3);\n");
writeFile(`${dir}/app/build.ms`, "const config = { package: { name: \"app\", version: \"1.0.0\" }, deps: { \"greeter\": \"file:../pkg\" } };\nexport default config;\n");

const xGreet = execFileResult(msc, ["x", "greet", "a", "b c"], `${dir}/app`);
const xArgs = tagged(xGreet.output);
if (xGreet.exitCode != 0 || xArgs != "arg=greet|arg=a|arg=b c|") report(`msc x argv: exit ${xGreet.exitCode} ${xArgs}`);
if (xGreet.output.includes("Built ")) report(`msc x printed a build line: ${xGreet.output}`);
if (!xGreet.output.includes("backend=raiser\n")) report(`msc x compiled the command for another backend than Raiser: ${xGreet.output}${xGreet.errorOutput}`);

const xFail = execFileResult(msc, ["x", "fail3"], `${dir}/app`);
if (xFail.exitCode != 3) report(`msc x exit status: ${xFail.exitCode}`);

const fatals: string[][] = [
	["runtimeError", "console.log(\"line=A\");\nconst xs: int32[] = [1];\nconsole.log(xs[5]);\n", "Error: index 5 out of bounds (length 1)", "1"],
	["uncaught", "function fail(): void { throw new Error(\"boom\"); }\nconsole.log(\"line=A\");\nfail();\n", "Error: unhandled exception: boom", "1"],
	["rejection", "import { stop, ExitReason } from \"std/actor\";\nactor A { boom(): void { throw new Error(\"boom\"); } }\nconst a = new A();\na.boom();\nawait sleepAsync(5);\nconsole.log(\"line=A\");\nstop(a.pid, ExitReason.Normal);\n", "Error: unhandled rejection: boom", "1"],
	["unsettled", "console.log(\"line=A\");\nconst p = new Promise<int32>((resolve) => {});\nawait p;\n", "Warning: Detected unsettled await: no task, timer, message or I/O is left to settle it", "13"],
];
for (const f of fatals) {
	writeFile(`${dir}/${f[0]}.ms`, f[1]);
	for (const target of ["c", "raiser"]) {
		const r = execFileResult(msc, ["run", `--target=${target}`, `${f[0]}.ms`], dir);
		const where = `${f[0]} [${target}]`;
		if (r.exitCode.toString() != f[3]) report(`${where} exit ${r.exitCode}, want ${f[3]}: ${r.output}${r.errorOutput}`);
		if (r.output != "line=A\n") report(`${where} stdout carries more than the program's output: ${r.output}`);
		if (!r.errorOutput.includes(f[2] + "\n")) report(`${where} stderr lacks '${f[2]}': ${r.errorOutput}`);
	}
}

if (failed != 0) exit(1);
console.log("GUARD-OK");

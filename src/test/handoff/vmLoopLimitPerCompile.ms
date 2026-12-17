import { cmdCheckC, compileRaiser, runRaiser } from "../../compiler/compile";
import { compileHostRoutines } from "../../compiler/meta/hostTable";
import { CliOptions, applyArgs, newCliOptions } from "../../compiler/options";
import { BUILD_STOPPED } from "../../compiler/io";
import { ModuleError } from "../../module/graph";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const FOLDS_200 = "const n = @comptime { let t: int32 = 0; for (let i: int32 = 0; i < 200; i++) { if (i % 3 == 0) t += i; } return t; };\nconsole.log(n.toString());\n";
const RUNS_200 = "let t: int32 = 0;\nfor (let i: int32 = 0; i < 200; i++) { if (i % 3 == 0) t += i; }\nconsole.log(t.toString());\n";

function inFile(source: string, flags: string[], act: (file: string, opts: CliOptions) => string): string {
	const dir = tmpDir() + "/ms-vmLoopLimit-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	const file = dir + "/main.ms";
	if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
	const refusals: string[] = [];
	const opts = newCliOptions();
	if (!applyArgs(opts, ["build", file, ...flags], 0).ok) throw new Error(`cannot parse ${flags.join(" ")}`);
	opts.structuredErrorHook = (path: string, e: ModuleError): void => { refusals.push(e.message); };
	opts.recoverable = true;
	try {
		return act(file, opts);
	} catch (e) {
		if (e.message != BUILD_STOPPED) throw e;
		return refusals.join("; ");
	} finally {
		removeAll(dir);
	}
}

function ran(source: string, flags: string[]): string {
	return inFile(source, flags, (file: string, opts: CliOptions): string => {
		const routines = compileHostRoutines(null);
		const printed: string[] = [];
		const ctx = runRaiser(compileRaiser(file, opts, null, false, false, null, routines), [file], (text: string): void => { printed.push(text); }, false, "", false, null, false, routines);
		return ctx.lastError != "" ? ctx.lastError : printed.join("|");
	});
}

function checkedForC(source: string, flags: string[]): string {
	return inFile(source, flags, (file: string, opts: CliOptions): string => {
		cmdCheckC(file, opts);
		return "clean";
	});
}

test "a compile's --max-vm-iterations bounds its own compile-time code and not the next compile's" {
	const bounded = ran(FOLDS_200, ["--max-vm-iterations=50"]);
	assert bounded.includes("too many iterations (limit 50)"), bounded;
	const next = ran(FOLDS_200, []);
	assert next == "6633", next;
}

test "a compile's --max-vm-iterations bounds the program it runs and not the next one" {
	const bounded = ran(RUNS_200, ["--max-vm-iterations=50"]);
	assert bounded.includes("too many iterations (limit 50)"), bounded;
	const next = ran(RUNS_200, []);
	assert next == "6633", next;
}

test "a check for the C backend bounds its compile-time code by its own --max-vm-iterations" {
	const bounded = checkedForC(FOLDS_200, ["--max-vm-iterations=50"]);
	assert bounded.includes("too many iterations (limit 50)"), bounded;
	const next = checkedForC(FOLDS_200, []);
	assert next == "clean", next;
}

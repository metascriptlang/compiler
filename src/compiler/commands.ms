// MetaScript Compiler CLI — Individual commands (check, dump-*, pipeline, run, test, fmt)

import { exit, execFile } from "std/process";
import { removeAll, readFile, readDir, isDir, isLinkLike, realpath } from "std/fs";
import { basename, join } from "std/fs/path";
import { lex } from "../lexer/lexer";
import { formatToken } from "../lexer/token";
import { parseSource } from "../parser/statements/validation";
import { registerCoreParsers } from "../parser/statements/core"; // Moved to top
import { ProgramData } from "../ast/node";
import { printNode as printAstNode } from "../ast/index";
import { hasErrors, errorCount } from "../checker/context";
import { checkProgram } from "../checker/checkPass";
import { transformProgram } from "../transform/index";
import { analyzeProgram } from "../analyzer/index";
import { createRoutineDecls, createWriteSummaries } from "../analyzer/writeEffects";
import { CliOptions } from "./options";
import { readSource, writeOutput, printTiming, replaceExt, ensureDir, exeSuffix } from "./io";
import { cmdBuildC, cmdCheckC } from "./compile";
import { maybeShowUpdateNotice } from "./upgrade";
import { error, success, bold, cyan, dim, green, red, path } from "../utils/color";

// Formatter imports
import { defaultFormatOptions, applyFmtSection } from "./fmt/options";
import { formatNode } from "./fmt/printer/index";
import { checkLossless } from "./fmt/lossless";
import { FmtSection } from "./buildConfig";
import { DefineTable, createDefineTable } from "./defines";

// -- dump-tokens --

export function cmdDumpTokens(filePath: string): void {
	const source = readSource(filePath);
	const result = lex(source);
	if (!result.ok) {
		console.log(error("lex error") + ": " + result.error);
		exit(1);
	}
	const tokens = result.value;
	for (const tok of tokens) {
		console.log(formatToken(tok));
	}
}

// -- dump-ast --

export function cmdDumpAst(filePath: string, defines: DefineTable): void {
	registerCoreParsers();
	const source = readSource(filePath);
	const result = parseSource(source, defines);
	if (!result.ok) {
		console.log(error("parse error") + ": " + result.error);
		exit(1);
	}
	const program = result.value;
	const pd = program.data as ProgramData;
	for (const stmt of pd.programStmts) {
		printAstNode(stmt, 0);
	}
}

// -- check --

export function cmdCheck(filePath: string, opts: CliOptions): void {
	const t0 = performance.now();
	cmdCheckC(filePath, opts);
	if (opts.showTime) printTiming("checked", t0);
}

// -- pipeline --

export function cmdPipeline(filePath: string, defines: DefineTable): void {
	const source = readSource(filePath);
	console.log(bold("Pipeline") + " " + path(filePath));

	// Phase 1: Parse
	console.log("\n" + cyan("[1/5]") + " Parse...");
	const parseResult = parseSource(source, defines);
	if (!parseResult.ok) {
		console.log("  " + error("FAILED") + ": " + parseResult.error);
		exit(1);
	}
	const program = parseResult.value;
	const pd = program.data as ProgramData;
	console.log("  " + green("OK") + " " + dim(pd.programStmts.length + " top-level statements"));

	// Phase 2: Type Check
	console.log("\n" + cyan("[2/5]") + " Type Check...");
	const checkerCtx = checkProgram(program);
	if (hasErrors(checkerCtx)) {
		const count = errorCount(checkerCtx);
		console.log("  " + red(count + " error(s)") + ":");
		for (const err of checkerCtx.errors) {
			const loc = err.line > 0 ? ":" + err.line + ":" + err.column + " " : " ";
			console.log("    " + loc + err.message);
		}
	} else {
		console.log("  " + green("OK") + " " + dim("no errors"));
	}

	// Phase 3: Transform
	console.log("\n" + cyan("[3/5]") + " Transform...");
	const transformed = transformProgram(program, checkerCtx, false);
	console.log("  " + green("OK"));

	// Phase 4: Analyze (DRC)
	console.log("\n" + cyan("[4/5]") + " Analyze " + dim("(DRC injection)") + "...");
	const analyzed = analyzeProgram(transformed, checkerCtx, createWriteSummaries(createRoutineDecls(), [], checkerCtx.dispatchRegistry));
	console.log("  " + green("OK"));

	// Phase 5: Codegen
	console.log("\n" + cyan("[5/5]") + " Codegen...");
	console.log("  C backend:  " + green("available") + " " + dim("(--target=c)"));
	console.log("  JS backend: " + green("available") + " " + dim("(--target=js)"));

	console.log("\n" + success("Pipeline complete."));
}

// -- run --
// Delegates to cmdBuildC so imports resolve correctly,
// then executes the resulting binary.

export function cmdRun(filePath: string, opts: CliOptions): void {
	const t0 = performance.now();
	// Build to out/debug/<name>[.exe] via the full pipeline. exeSuffix() picks
	// the right extension for the host (Windows needs `.exe` for CreateProcess).
	ensureDir("out/debug");
	const binName = replaceExt(basename(filePath), "");
	const tmpBin = "out/debug/" + binName + exeSuffix();
	opts.outputPath = tmpBin;
	cmdBuildC(filePath, opts);

	if (opts.showTime) printTiming("compiled", t0);
	// execFile bypasses the shell — no cmd.exe path-parsing quirks, forward
	// slashes accepted natively by CreateProcess.
	const runCode = execFile(tmpBin, opts.extraArgs);
	// Show update notice before exit — cmdRun terminates here, bypassing
	// main()'s post-command hook.
	maybeShowUpdateNotice();
	exit(runCode);
}

// -- fmt --

function fmtFile(filePath: string, opts: CliOptions, fmtCfg: FmtSection): boolean {
	const read = readFile(filePath);
	if (!read.ok) {
		console.log(error("error") + ": " + read.error.message);
		return false;
	}
	const source = read.value;
	const result = parseSource(source, createDefineTable());
	if (!result.ok) {
		console.log(error("parse error") + ": " + result.error + " in " + path(filePath));
		return false;
	}
	const options = applyFmtSection(defaultFormatOptions(), fmtCfg);
	options.source = source;

	const printed = formatNode(result.value, options);
	if (!printed.ok) {
		console.log(error("fmt error") + ": " + printed.error + " in " + path(filePath));
		return false;
	}
	const formatted = printed.value;
	const kept = checkLossless(source, formatted);
	if (!kept.ok) {
		console.log(error("fmt refused") + ": " + kept.error + " in " + path(filePath));
		return false;
	}
	if (formatted == source) return true;
	if (opts.fmtCheck) {
		console.log(red("Unformatted") + " " + path(filePath));
		return false;
	}
	writeOutput(opts, filePath, formatted);
	console.log(success("Formatted") + " " + path(filePath));
	return true;
}

function isSourceName(name: string): boolean {
	return name.endsWith(".ms") || name.endsWith(".cms") || name.endsWith(".jms") || name.endsWith(".rms");
}

function fmtPath(target: string, seen: HashSet<string>, opts: CliOptions, fmtCfg: FmtSection): boolean {
	const real = realpath(target);
	if (real != "") {
		if (seen.has(real)) return true;
		seen.add(real);
	}
	if (!isDir(target)) return fmtFile(target, opts, fmtCfg);
	let clean = true;
	for (const entry of readDir(target).sort()) {
		const dir = entry.endsWith("/");
		const name = dir ? entry.slice(0, entry.length - 1) : entry;
		if (name.startsWith(".") || !(dir || isSourceName(name))) continue;
		const child = join(target, name);
		const link = isLinkLike(child);
		if (link.ok && link.value) continue;
		if (!fmtPath(child, seen, opts, fmtCfg)) clean = false;
	}
	return clean;
}

export function cmdFmt(paths: string[], opts: CliOptions, fmtCfg: FmtSection): void {
	registerCoreParsers();
	const seen = new HashSet<string>();
	for (const excluded of opts.fmtExcludes) {
		const real = realpath(excluded);
		if (real != "") seen.add(real);
	}
	let clean = true;
	for (const target of paths) {
		if (!fmtPath(target, seen, opts, fmtCfg)) clean = false;
	}
	if (!clean) exit(1);
}

// -- init --

export function cmdInit(opts: CliOptions, name: string): void {
	if (name == "") name = ".";
	ensureDir(name == "." ? "src" : name + "/src");
	const buildPath = name + "/build.ms";
	const srcPath = name + "/src/index.ms";
	const buildContent = "import { executable, path } from \"std/build\";\nexport default executable({ entry: path(\"src/index.ms\") });\n";
	const srcContent = "function main(): void {\n\tconsole.log(\"hello, metascript!\");\n}\n\nmain();\n";
	writeOutput(opts, buildPath, buildContent);
	writeOutput(opts, srcPath, srcContent);
	console.log(success("Created") + " project in " + bold(name));
	console.log(dim("  " + buildPath));
	console.log(dim("  " + srcPath));
}

// -- clean --

export function cmdClean(): void {
	removeAll("out");
	console.log(success("Cleaned") + " build artifacts");
}

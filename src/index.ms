// MetaScript Compiler CLI — Entry point (dispatch only)

import { CliOptions, Target, parseArgs, applyProjectConfig, projectRootOf, isCompilerToolCommand } from "./compiler/options";
import { defineSymbol, formatDefines } from "./compiler/defines";
import { VERSION, printUsage } from "./compiler/usage";
import { cmdBuildJS, cmdBuildC, cmdWatchC, cmdRunHcr, cmdRunJS, cmdRunRaiser, cmdTest, cmdTestJS, WatchOptions } from "./compiler/compile";
import { cmdCheck, cmdDumpTokens, cmdDumpAst, cmdPipeline, cmdRun, cmdFmt, cmdInit, cmdClean } from "./compiler/commands";
import { lspRunServer } from "./compiler/lsp/server";
import { resolveCcForTarget, BuildConfig } from "./compiler/buildConfig";
import { verboseLog } from "./compiler/io";
import { error, bold, green, cyan } from "./utils/color";
import { namedLibDirProblem } from "./utils/path";
import "./ast/childTableGuard";
import "./ast/childSlotGuard";
import "./ast/cloneDepthGuard";
import "./compiler/lsp/handlers/positionsTest";
import "./compiler/transam/cutoff";
import { exists } from "std/fs";
import { join } from "std/fs/path";
import { runPackageCommand } from "./compiler/package/index";
import { cmdAdd } from "./compiler/package/add";
import { cmdRemove } from "./compiler/package/remove";
import { cmdInstall } from "./compiler/package/install";
import { cmdX, syncShims, projectShimDir, cmdInstallGlobal, globalManifestRoot, globalShimDir } from "./compiler/x";
import { maybeShowUpdateNotice, cmdUpgrade, sweepUpgradeBackups } from "./compiler/upgrade";
import { collectGlobalCache } from "./compiler/cache";
import { configureCachePaths } from "./utils/cachePaths";
import { cmdBuildGraph, namesGraphNode } from "./compiler/build/command";
import { cmdCompilerTool } from "./compiler/compilerTool";

function requireFile(opts: CliOptions): void {
	if (opts.inputFile == "") {
		console.log(`${error("error")}: ${cyan(opts.command)} requires an input file`);
		printUsage();
		process.exit(1);
	}
}

// add, remove and install re-sync the command shims; -g moves remove and install to the global manifest.
function commandArgs(opts: CliOptions): string[] {
	const args: string[] = [];
	if (opts.inputFile != "") args.push(opts.inputFile);
	for (const arg of opts.extraArgs) args.push(arg);
	return args;
}

function runShimCommand(cmd: string, opts: CliOptions, projectRoot: string): boolean {
	const global = opts.extraArgs.includes("-g") || opts.extraArgs.includes("--global");
	if (cmd == "install" && global) return cmdInstallGlobal(opts.inputFile);
	let root = projectRoot;
	let shimDir = projectShimDir(projectRoot);
	if (cmd == "remove" && global) {
		root = globalManifestRoot();
		if (root == "" || !exists(join(root, "build.ms"))) {
			console.log(`${error("error")}: no global manifest — nothing was installed with ${cyan("install -g")}`);
			return false;
		}
		shimDir = globalShimDir();
	}
	const ok = match (cmd) {
		"add" => cmdAdd(root, commandArgs(opts)),
		"remove" => cmdRemove(root, opts.inputFile != "" ? [opts.inputFile] : []),
		_ => cmdInstall(root),
	};
	return ok && syncShims(root, shimDir);
}

// The build.ms steps a build or a run takes after applyProjectConfig. A watch session takes them
// again from a fresh parse when a build.ms changes, so its options are those of a cold build.
function applyBuildEntry(opts: CliOptions, cfg: BuildConfig): void {
	if (!cfg.valid) return;
	const resolved = resolveCcForTarget(cfg.cc, opts.targetOs, opts.cpuTarget, opts.abi);
	if (opts.inputFile == "") opts.inputFile = resolved.entry != "" ? resolved.entry : cfg.entry;
	if (opts.ccBinary == "" && resolved.compiler != "") opts.ccBinary = resolved.compiler;
	if (opts.passC == "" && resolved.flags.length > 0) opts.passC = resolved.flags.join(" ");
	if (opts.passL == "" && resolved.linkFlags.length > 0) opts.passL = resolved.linkFlags.join(" ");
}

function applyCOutFile(opts: CliOptions, cfg: BuildConfig): void {
	if (cfg.valid && opts.outputPath == "" && cfg.build.outFile != "") opts.outputPath = cfg.build.outFile;
}

function applyRunEntry(opts: CliOptions, cfg: BuildConfig): void {
	if (opts.inputFile == "" && cfg.valid && cfg.entry.length > 0) opts.inputFile = cfg.entry;
}

function reloadOptions(entrySteps: (opts: CliOptions, cfg: BuildConfig) => void): WatchOptions {
	return (): Result<CliOptions, string> => {
		const opts = parseArgs();
		const cfg = try applyProjectConfig(opts, projectRootOf(opts));
		entrySteps(opts, cfg);
		configureCachePaths(opts.cacheDir, opts.globalCacheDir, opts.globalCache);
		return Result.ok(opts);
	};
}

export function main(): int32 {
	// Windows-only: delete stale msc.exe.bak-* files left by previous upgrades.
	// No-op on Unix. Must run before any network/heavy work.
	sweepUpgradeBackups();

	const opts = parseArgs();
	const cmd = opts.command;
	const libDirProblem = namedLibDirProblem();
	if (libDirProblem != "") {
		console.log(`${error("error")}: ${libDirProblem}`);
		process.exit(1);
	}
	if (isCompilerToolCommand(cmd)) process.exit(cmdCompilerTool(opts));
	const hcrNative = opts.isHcr && opts.target != Target.JS && opts.target != Target.Raiser;
	if (opts.eventsPath != "" && !(hcrNative && (cmd == "run" || (cmd == "build" && opts.watch)))) {
		console.log(`${error("error")}: --events works only with msc run --hcr and msc build --hcr --watch`);
		process.exit(1);
	}

	// Find project root by walking up from the entry file (or CWD) looking for
	// build.ms. Go/Rust convention: the manifest defines the project root, and the
	// wasm half of a mixed build takes its parent's, wherever its output sits.
	// All manifest operations (build.ms, msc.lock) are relative to this directory.
	const entryArg = opts.inputFile;
	const projectRoot = projectRootOf(opts);
	const applied = applyProjectConfig(opts, projectRoot);
	if (!applied.ok) {
		console.log(`${error("error")}: ${applied.error}`);
		process.exit(1);
	}
	const cfg = applied.value;
	if (opts.jsEntries.length > 0 && (cmd != "build" || opts.target != Target.JS || !opts.splitModules)) {
		console.log(`${error("error")}: --js-entry requires build --target=js --split`);
		process.exit(1);
	}
	if (opts.declarationSourceRoot != "" && (cmd != "build" || opts.target != Target.JS || !opts.declaration || !opts.splitModules)) {
		console.log(`${error("error")}: --declaration-source-root requires build --target=js --declaration --split`);
		process.exit(1);
	}
	if (opts.checkFull && (cmd != "check" || opts.target == Target.Raiser)) {
		console.log(`${error("error")}: --full requires check --target=c or --target=js`);
		process.exit(1);
	}
	if (opts.declaration && (cmd != "build" || opts.target != Target.JS)) {
		console.log(`${error("error")}: --declaration requires build --target=js (ES modules)`);
		process.exit(1);
	}
	if (opts.declaration && !opts.splitModules && opts.outputPath != ""
		&& !opts.outputPath.endsWith(".js") && !opts.outputPath.endsWith(".mjs")) {
		console.log(`${error("error")}: --declaration requires an ESM .js or .mjs output`);
		process.exit(1);
	}
	configureCachePaths(opts.cacheDir, opts.globalCacheDir, opts.globalCache);
	collectGlobalCache();
	if (opts.showDefines) {
		console.log(formatDefines(opts.defines));
		process.exit(0);
	}

	match (cmd) {
		"" | "help" => printUsage(),
		"clean" => cmdClean(),
		"lsp" => lspRunServer(opts.vmIterations),
		"init" => cmdInit(opts, opts.inputFile),
		"version" => console.log(`${bold("Metascript")} ${green(`v${VERSION}`)}`),
		"check" => {
			requireFile(opts);
			cmdCheck(opts.inputFile, opts);
		},
		"dump-tokens" => { requireFile(opts); cmdDumpTokens(opts.inputFile); },
		"dump-ast" => { requireFile(opts); cmdDumpAst(opts.inputFile, opts.defines); },
		"pipeline" => { requireFile(opts); cmdPipeline(opts.inputFile, opts.defines); },
		"fmt" => { requireFile(opts); cmdFmt([opts.inputFile].concat(opts.extraArgs), opts, cfg.fmt); },
		"run" => {
			if (cfg.graph && namesGraphNode(opts.inputFile)) process.exit(cmdBuildGraph(`${projectRoot}/build.ms`, projectRoot, opts, opts.inputFile, true));
			// argv path overrides build.ms root; fallback to build.ms when no argv
			applyRunEntry(opts, cfg);
			requireFile(opts);
			if (opts.target == Target.JS) {
				cmdRunJS(opts.inputFile, opts);
			} else if (opts.target == Target.Raiser) {
				cmdRunRaiser(opts.inputFile, opts);
			} else if (opts.isHcr) {
				cmdRunHcr(opts.inputFile, opts, reloadOptions(applyRunEntry), entryArg);
			} else {
				cmdRun(opts.inputFile, opts);
			}
		},
		"test" => {
			defineSymbol(opts.defines, "testBuild", "true");
			requireFile(opts);
			if (opts.target == Target.JS) {
				cmdTestJS(opts.inputFile, opts);
			} else {
				cmdTest(opts.inputFile, opts);
			}
		},
		"build" => {
			if (cfg.graph && namesGraphNode(opts.inputFile)) process.exit(cmdBuildGraph(`${projectRoot}/build.ms`, projectRoot, opts, opts.inputFile, false));
			if (opts.extraArgs.length > 0) {
				console.log(`${error("error")}: the arguments after -- go to a build.ms node; msc build ${opts.inputFile} builds a file`);
				process.exit(1);
			}
			// argv path overrides build.ms root
			applyBuildEntry(opts, cfg);
			requireFile(opts);
			if (cfg.valid && opts.verbose) {
				verboseLog(`build.ms: root=${opts.inputFile} target=${cfg.build.target}`);
			}
			if (opts.target == Target.JS) {
				const outDir = (cfg.valid && cfg.build.outDir != "") ? cfg.build.outDir : opts.outputPath;
				cmdBuildJS(opts.inputFile, outDir, opts);
			} else {
				applyCOutFile(opts, cfg);
				const watchSteps = (next: CliOptions, nextCfg: BuildConfig): void => {
					applyBuildEntry(next, nextCfg);
					applyCOutFile(next, nextCfg);
				};
				if (opts.watch) cmdWatchC(opts.inputFile, opts, reloadOptions(watchSteps), entryArg);
				else cmdBuildC(opts.inputFile, opts);
			}
		},
		"add" | "remove" | "install" => {
			if (!runShimCommand(cmd, opts, projectRoot)) process.exit(1);
		},
		"login" | "logout" | "whoami" | "publish" | "org" => {
			if (!await runPackageCommand(cmd, opts.inputFile, opts.extraArgs, opts.dryRun, projectRoot)) process.exit(1);
		},
		"x" => {
			if (!cmdX(projectRoot, commandArgs(opts), opts)) process.exit(1);
		},
		"upgrade" => { process.exit(cmdUpgrade(opts)); },
		_ => {
			console.log(`${error("error")}: unknown command '${bold(cmd)}'`);
			printUsage();
			process.exit(1);
		},
	};

	// Update-check hook — fires only for user-facing commands (not lsp/fmt/check
	// or developer tooling). Cached for 24h, silent on failure, opt-out via
	// MSC_NO_UPDATE_CHECK / CI. Runs AFTER the command so user output comes first.
	match (cmd) {
		"build" | "run" | "test" | "version"
			| "add" | "install" | "publish" | "login" | "whoami"
			=> { maybeShowUpdateNotice(); },
		_ => {},
	};

	return 0;
}

when (!testBuild) {
	process.exit(main());
}

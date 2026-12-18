// MetaScript Compiler CLI — Argument parsing and option types

import { argv, cwd, exit, platform, arch, env } from "std/process";
import { ensureDir, writeFile, removeAll, readFile } from "std/fs";
import { dirname, isAbsolute, join, normalize } from "std/fs/path";
import { findProjectRoot } from "../utils/path";
import { error, bold, setColorEnabled } from "../utils/color";
import { parseWholeNumber } from "../utils/string";
import {
	DefineTable,
	createDefineTable,
	applyDefineSwitch,
	initDefines,
	cpuOfBackend,
	memoryModeOnTarget,
	cpuPointerBytes,
	defineSymbol,
	applyConfigDefines,
	seedProjectDir,
	isDefined,
	definedValue,
} from "./defines";
import {
	BuildConfig, BuildSection, DefinesSection, ResolveSection, defaultBuildSection, defaultResolveSection, loadBuildConfig, validateCacheDirectory,
} from "./buildConfig";
import { ProjectConfig, newProjectConfig, installProjectConfig, addGlobalImport, addModulePass, hasModulePass, extraGlobalImports, setExtraGlobalImports } from "../checker/prelude";
import { TargetInfo, hostTargetInfo, floatInt64Align } from "../checker/types";
import { ModuleError } from "../module/graph";
import { System } from "../utils/system";

// -- Types --

export enum SummaryMode {
	All,
	New,
	Failures,
	Line,
	None,
}

export enum Target {
	C,
	JS,
	Raiser,
}

// Build mode: 0=debug, 1=release, 2=danger
export const MODE_DEBUG = 0;
export const MODE_RELEASE = 1;
export const MODE_DANGER = 2;
export const CC_PREPARED = 3;

export class FileHashes {
	byStamp: HashMap<string, string> = new HashMap<string, string>();
	writes: int32 = 0;
}

export class BuildCacheState {
	cacheDir: string = "";
	cacheListing: string[] | null = null;
	forceRebuild: boolean = false;
	startMark: number = 0;
	envReads: HashSet<string> = new HashSet<string>();
	absentReads: HashSet<string> = new HashSet<string>();
	presentReads: HashSet<string> = new HashSet<string>();
	processRan: boolean = false;
	nativeDeps: string[] = [];
	nativeDepSet: HashSet<string> = new HashSet<string>();
	queryRecordDeps: string[] = [];
	queryRecordDepSet: HashSet<string> = new HashSet<string>();
	absentLinkInputs: HashSet<string> = new HashSet<string>();
	lookupRecord: string = "";
	lookupHashes: string[] = [];
	fileHashes: FileHashes = new FileHashes();
	compilerStamp: string = "";
	objectStamp: string = "";
	toolchainStamp: string = "";
}

export class DiagnosticSink {
	eventsPath: string = "";
	eventDiagnostics: string[] = [];
	verifyCollecting: boolean = false;
	verifyDiagnostics: string[] = [];
	verifyFile: string = "";
}

export interface CliOptions {
	command: string;
	inputFile: string;
	target: Target;
	targetExplicit: boolean;   // --target= was passed, so build.ms `build.target` yields to it
	outputPath: string;
	showTime: boolean;
	verbose: boolean;
	errorMax: int32;
	vmIterations: int64;     // --max-vm-iterations=<n>: Raiser VM loop budget (0 = VM default, 10M iterations)
	viaChunks: boolean;      // --via-chunks: the Raiser compile emits one chunk per module and links them into the module it runs
	viaArtifact: boolean;    // --via-artifact: as --via-chunks, then the run loads the module back from the saved artifact bytes
	mode: number;
	ccCompiler: number;
	ccBinary: string;          // --cc=<path>: explicit C compiler binary (cross-compile)
	ccConfigOwnsTarget: boolean;
	targetOs: string;          // Target OS. Always set; defaults to host platform.
	                           // Values: "linux"|"macos"|"windows"|"freebsd"|"bare"|"solana"|"wasm"|"emcc".
	                           // Cross-compile detected by callsites via `targetOs !== platform`.
	cpuTarget: string;         // --cpu=<x86_64|arm64|...>: target CPU (cross-compile)
	abi: string;               // --abi=<gnu|musl>: libc of a linux target; "" = gnu
	targetInfo: TargetInfo;
	genDeps: boolean;
	depFile: string;           // --depfile=<path>: write the files this build read, as a make rule
	forceRebuild: boolean;
	cacheDir: string;
	globalCacheDir: string;
	globalCache: boolean;
	globalCacheExplicit: boolean;
	trimpath: boolean;
	trimpathExplicit: boolean;
	strip: boolean;
	sanitize: string;
	passC: string;
	passL: string;
	link: string[];
	compileEntries: string[];
	emitC: boolean;
	checkFull: boolean;        // check --full: also run the build's transform, analysis and DCE for the target, emitting nothing
	emitJobs: int32;
	splitModules: boolean;     // --split: js target emits one ES module per source module instead of a bundle
	declaration: boolean;
	jsEntries: string[];
	declarationSourceRoot: string;
	sourcemap: boolean;        // --sourcemap: js target writes a .map beside each output and links it
	fmtCheck: boolean;
	fmtExcludes: string[];
	isHcr: boolean;
	hcrHost: boolean;          // msc run --hcr: the std host starts the program, so it must import std/hcr
	watch: boolean;
	watchReplay: string;
	eventsPath: string;        // msc run --hcr --events=<path>|-: JSON Lines of the watch session
	cacheState: BuildCacheState;
	emitSubdir: string;
	appMode: string;           // --app=console|lib|staticlib: executable vs shared/static library
	mainPrefix: string;        // --main-prefix=<p>: a library's exported MsMain and MsDestroyGlobals become <p>MsMain and <p>MsDestroyGlobals
	wasmPlacement: boolean;    // --wasm-placement=on|off: a js build sends `@wasm` functions to wasm; off builds them as js
	wasmHalf: boolean;         // --wasm-half: the child build of a placed program's wasm half, whose user modules' top-level code runs on the JS side
	wasmInits: string;         // --wasm-half=<file>: the initializers the JS build moved into wasm thunks, one line each
	strictNullChecks: boolean; // --strict-nil: warn on unguarded class deref
	testsInDir: boolean;       // --tests-in-dir: test runs only modules under the entry's directory
	testsShard: int32;         // --tests-shard=<i>/<n>: test runs the tested modules whose position mod n is i
	testsShards: int32;
	testsSkipFrom: string;     // --tests-skip-from=<file>: test leaves out the tests the file lists, one "<path> > <name>" a line
	testsFilters: string[];    // --tests-filter=<text>, repeatable: test keeps only the tests whose "<path> > <name>" contains a text
	testsIsolated: boolean;    // --tests-isolated: test links one binary and runs it once per tested module, each in its own process
	testsTimeoutSecs: number;  // --tests-timeout=<s>: a test running longer fails as timed out and the rest still run; 0 waits forever
	testsNoExec: boolean;      // --tests-no-exec: test links its binary (at --output= when given) and does not run it
	gcMode: string;            // --mm=drc|manual|none: memory management mode
	gcExplicit: boolean;       // true when --mm= was passed. Distinguishes an explicit
	                           // --mm=drc from the default, so target-implied modes
	                           // (--os=bare/solana => manual) never override the user.
	lto: string;               // --lto=off|thin|full: link-time optimization strategy (empty = mode default)
	autoYes: boolean;          // --yes: auto-accept managed toolchain install (also MSC_AUTO_INSTALL_CC=1)
	defines: DefineTable;      // -d:name[=value] conditional symbols (Nim condsyms.nim)
	showDefines: boolean;      // --help-defines: list every define, then exit
	listNodes: boolean;        // build --list: print the nodes build.ms exports, then exit
	dryRun: boolean;           // build --dry-run: print every command the build graph would run, run none
	graphOptions: string[];    // -Dname=value: an option build.ms declares with option()
	graphSystemLibs: string[]; // -fsys=name / -fno-sys=name, each "on:name" or "off:name", in command-line order
	graphSysroot: string;      // --sysroot <dir>: absolute; compile nodes pass it to the C compiler and linker
	graphQemu: boolean;        // -fqemu: run a binary built for another linux cpu under qemu-<arch>
	graphWine: boolean;        // -fwine: run a windows binary under wine
	graphWasmtime: boolean;    // -fwasmtime: run a wasm binary under wasmtime
	graphDarling: boolean;     // -fdarling: run a macOS binary under darling
	graphLibcRuntimes: string; // --libc-runtimes <dir>: absolute; holds one <arch>-linux-<abi> directory per dynamically linked linux target qemu runs
	graphSearchPrefixes: string[];   // --search-prefix <dir>: absolute; findProgram looks in each bin/, compile nodes add each include/ and lib/
	graphJobs: int32;          // -j<n>: build graph processes at once; 0 = one per cpu
	graphSeed: int32;          // --seed=<n>: start ready graph nodes in a shuffled order
	graphMaxRss: number;
	graphPrefix: string;
	graphSummary: SummaryMode;
	graphSummaryGiven: boolean;
	debounceMs: int32;         // build <node> --watch: quiet time after a change before rebuilding
	projectRoot: string;       // set by CLI main from findProjectRoot() — dir containing build.ms
	resolve: ResolveSection;   // build.ms resolve section of projectRoot, set by applyProjectConfig
	project: ProjectConfig;    // build.ms globalImports and module passes of projectRoot, with a host's overlay, set by applyProjectConfig
	structuredErrorHook: ((file: string, e: ModuleError) => void) | null;  // a host that takes each diagnostic instead of the printed report
	diagnostics: DiagnosticSink; // where a watch session's events and an incremental verify collect each reported diagnostic, set by their driver
	recoverable: boolean;      // a stop throws BUILD_STOPPED to the host instead of exiting the process
	system: System | null;     // the file system and environment the compile reads: an embedder's sandbox, or null for the machine
	runtimeRoot: string;       // the directory holding the std and runtime the compile reads: an embedder's, or "" for this msc's own (resolveRuntimeDir)
	extraArgs: string[];       // remaining args passed through for package manager commands (add, remove, etc.)
}

// -- Argument parsing --

function cpuFloatBytes(cpu: string): int32 {
	if (cpu == "avr" || cpu == "msp430") return 4;
	return 8;
}

export function namesTarget(opts: CliOptions): boolean {
	return (opts.targetOs != platform && opts.targetOs != "bare") || opts.cpuTarget != "" || opts.abi == "musl";
}

export function buildCpu(targetOs: string, cpuTarget: string): string {
	if (cpuTarget != "") return cpuTarget;
	if (targetOs == "wasm" || targetOs == "emcc") return "wasm32";
	if (targetOs == "solana") return "sbf";
	if (targetOs == platform || targetOs == "bare" || (platform == "darwin" && targetOs == "macos")) return arch;
	return "amd64";
}

// The checks zig cc turns on by itself in a debug build (the "undefined" group less function and
// vptr, which C programs with cast function pointers would trip).
export const DEBUG_UB_CHECKS = "alignment,array-bounds,bool,builtin,enum,float-cast-overflow,integer-divide-by-zero,nonnull-attribute,null,pointer-overflow,return,returns-nonnull-attribute,shift-base,shift-exponent,signed-integer-overflow,unreachable,vla-bound";

// A prepared debug executable reports the same overflows zig cc does; an explicit --sanitize= replaces this.
// A library does not take it: clang links no sanitizer runtime into a shared library, so its handlers stay
// undefined at load. Upgrade when the libraries link the minimal runtime archive into themselves.
export function debugUbChecks(opts: CliOptions): boolean {
	if (opts.mode != MODE_DEBUG || opts.sanitize != "" || opts.appMode != "console") return false;
	return opts.targetOs == "linux" || opts.targetOs == "windows" || opts.targetOs == "macos" || opts.targetOs == "darwin";
}

function targetCpuName(targetOs: string, cpuTarget: string): string {
	if (cpuTarget != "") return cpuTarget;
	if (targetOs == "wasm" || targetOs == "emcc") return "wasm32";
	return "";
}

export function resolveTargetSizes(targetOs: string, cpuTarget: string): TargetInfo {
	const cpu = targetCpuName(targetOs, cpuTarget);
	if (cpu == "") return hostTargetInfo();
	const bytes = cpuPointerBytes(cpu);
	if (bytes == 0) {
		console.log(`${error("error")}: unknown --cpu target: ${bold(cpu)}`);
		console.log(`  Valid: amd64, arm64, i386, arm, wasm32, riscv32, riscv64, mips, mips64, powerpc, powerpc64, sparc, sparc64, s390x, loongarch64, avr, msp430`);
		exit(1);
	}
	const t: TargetInfo = { ptrSize: bytes, floatSize: cpuFloatBytes(cpu), cpu: cpu, os: targetOs };
	return t;
}

export function newCliOptions(): CliOptions {
	return {
		command: "",
		inputFile: "",
		target: Target.C,
		targetExplicit: false,
		outputPath: "",
		showTime: false,
		verbose: false,
		errorMax: 0,
		vmIterations: 0,
		viaChunks: false,
		viaArtifact: false,
		mode: MODE_DEBUG,
		ccCompiler: 0,
		ccBinary: "",
		ccConfigOwnsTarget: false,
		targetOs: platform,
		cpuTarget: "",
		abi: "",
		targetInfo: hostTargetInfo(),
		genDeps: false,
		depFile: "",
		forceRebuild: false,
		cacheDir: "",
		globalCacheDir: "",
		globalCache: true,
		globalCacheExplicit: false,
		trimpath: false,
		trimpathExplicit: false,
		strip: false,
		sanitize: "",
		passC: "",
		passL: "",
		link: [],
		compileEntries: [],
		emitC: false,
		checkFull: false,
		emitJobs: 0,
		splitModules: false,
		declaration: false,
		jsEntries: [],
		declarationSourceRoot: "",
		sourcemap: false,
		fmtCheck: false,
		fmtExcludes: [],
		isHcr: false,
		hcrHost: false,
		watch: false,
		watchReplay: "",
		eventsPath: "",
		cacheState: new BuildCacheState(),
		emitSubdir: "",
		appMode: "console",
		mainPrefix: "",
		wasmPlacement: true,
		wasmHalf: false,
		wasmInits: "",
		strictNullChecks: false,
		testsInDir: false,
		testsShard: 0,
		testsShards: 1,
		testsSkipFrom: "",
		testsFilters: [],
		testsIsolated: false,
		testsTimeoutSecs: 0,
		testsNoExec: false,
		gcMode: "drc",
		gcExplicit: false,
		lto: "",
		autoYes: false,
		defines: createDefineTable(),
		showDefines: false,
		listNodes: false,
		dryRun: false,
		graphOptions: [],
		graphSystemLibs: [],
		graphSysroot: "",
		graphQemu: false,
		graphWine: false,
		graphWasmtime: false,
		graphDarling: false,
		graphLibcRuntimes: "",
		graphSearchPrefixes: [],
		graphJobs: 0,
		graphSeed: 0,
		graphMaxRss: 0,
		graphPrefix: "",
		graphSummary: SummaryMode.Failures,
		graphSummaryGiven: false,
		debounceMs: 50,
		projectRoot: "",
		resolve: defaultResolveSection(),
		project: newProjectConfig(),
		structuredErrorHook: null,
		diagnostics: new DiagnosticSink(),
		recoverable: false,
		system: null,
		runtimeRoot: "",
		extraArgs: [],
	};
}

function isCIdentifier(name: string): boolean {
	if (name == "") return false;
	for (let i = 0; i < name.length; i += 1) {
		const c = name.charCodeAt(i);
		const letter = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
		if (!letter && !(i > 0 && c >= 48 && c <= 57)) return false;
	}
	return true;
}

export function parseArgs(): CliOptions {
	// argv[0] = executable, argv[1] = script (or command when self-hosted binary)
	// When run via `msc run src/compiler/main.ms compile foo.ms`:
	//   argv[0]=msc, argv[1]=src/compiler/main.ms, argv[2]=compile, argv[3]=foo.ms
	// When compiled to binary `msc compile foo.ms`:
	//   argv[0]=msc, argv[1]=compile, argv[2]=foo.ms

	const opts = newCliOptions();

	if (argv.length < 2) return opts;

	// Determine argument offset: if argv[1] ends with .ms, it's the script path
	let argStart = 1;
	if (argv.length > 1 && argv[1].endsWith(".ms")) {
		argStart = 2;
	}

	if (argv.length <= argStart) return opts;

	const parsed = applyArgs(opts, argv, argStart);
	if (!parsed.ok) {
		console.log(error("error") + ": " + parsed.error);
		exit(1);
	}

	// opts.lto stays "" here when no --lto= was given: the default depends on
	// which compiler resolves (LTO capability is a compiler/target property),
	// and the compiler is not known until resolveCC runs. resolveLto (cc.ms),
	// called right after resolveCC, turns "" into thin/off per capability.

	opts.targetInfo = resolveTargetSizes(opts.targetOs, opts.cpuTarget);

	return opts;
}

const INT32_HIGH: int64 = 2147483647;
const INT64_HIGH: int64 = 9223372036854775807;
const MAX_SAFE_WHOLE: int64 = 9007199254740991;

function wholeNumberFlag(arg: string, flag: string, unit: string, least: int64, most: int64): Result<int64, string> {
	const n = parseWholeNumber(arg.slice(flag.length, arg.length), most);
	if (n >= least) return Result.ok(n);
	const name = flag.endsWith("=") ? flag.slice(0, flag.length - 1) : flag;
	return Result.err(`${arg}: ${name} takes a whole number${unit} from ${least} to ${most}`);
}

function summaryNamed(arg: string): Result<SummaryMode, string> {
	return match (arg.slice(10, arg.length)) {
		"all" => Result.ok(SummaryMode.All),
		"new" => Result.ok(SummaryMode.New),
		"failures" => Result.ok(SummaryMode.Failures),
		"line" => Result.ok(SummaryMode.Line),
		"none" => Result.ok(SummaryMode.None),
		_ => Result.err(`${arg}: --summary takes all, new, failures, line or none`),
	};
}

function targetNamed(name: string): Result<Target, string> {
	return match (name) {
		"c" => Result.ok(Target.C),
		"js" | "javascript" => Result.ok(Target.JS),
		"raiser" | "vm" => Result.ok(Target.Raiser),
		_ => Result.err(`unknown target '${name}'. Valid: c, js, raiser`),
	};
}

export function targetOsNamed(name: string): Result<string, string> {
	return match (name) {
		"bare" | "solana" | "wasm" | "emcc" | "linux" | "macos" | "windows" | "darwin" | "freebsd" | "ios" | "android" => Result.ok(name),
		_ => Result.err(`unknown --os target: "${name}"\n  Valid targets: bare, solana, wasm, emcc, linux, macos, windows, ios, android`),
	};
}

export function applyBuildTarget(opts: CliOptions, name: string): Result<void, string> {
	if (opts.targetExplicit) return Result.ok(null);
	opts.target = try targetNamed(name);
	return Result.ok(null);
}

export function seedOptionDefines(opts: CliOptions): void {
	const backendName = opts.target == Target.JS ? "js" : (opts.target == Target.Raiser ? "raiser" : "c");
	initDefines(opts.defines, backendName, opts.targetOs, buildCpu(opts.targetOs, opts.cpuTarget), memoryModeOnTarget(opts.targetOs, opts.gcMode), opts.mode);
	opts.targetInfo = resolveTargetSizes(opts.targetOs, cpuOfBackend(backendName, opts.cpuTarget));
	if (backendName == "js" && runsUnderNode(opts.command)) defineSymbol(opts.defines, "nodejs", "true");
	if (opts.wasmHalf) defineSymbol(opts.defines, "wasmHalf", "true");
	if (backendName == "c") {
		for (const sanitizer of opts.sanitize.split(",")) {
			const name = sanitizerDefine(sanitizer);
			if (name != "") defineSymbol(opts.defines, name, "true");
		}
	}
}

function sanitizerDefine(sanitizer: string): string {
	return match (sanitizer) {
		"address" => "asan",
		"thread" => "tsan",
		"undefined" => "ubsan",
		_ => "",
	};
}

/** `msc run` and `msc test` run a JS build under node, so the build is a node build; any other JS build defines `nodejs` only by `-d:nodejs` or build.ms. */
function runsUnderNode(command: string): boolean {
	return command == "run" || command == "test";
}

function globalImportEntry(projectRoot: string, gi: string): string {
	if (gi.length > 4 && gi.slice(0, 4) == "std/") return gi;
	if (isAbsolute(gi)) return normalize(gi);
	return normalize(join(projectRoot, gi));
}

function selectedCacheDirectory(
	cli: string,
	envName: string,
	manifest: string,
	projectRoot: string,
): Result<string, string> {
	let path = cli;
	let base = cwd();
	if (path == "") path = env.get(envName);
	if (path == "") {
		path = manifest;
		base = isAbsolute(projectRoot) ? projectRoot : join(cwd(), projectRoot);
	}
	if (path == "") return Result.ok("");
	const checked = validateCacheDirectory(path);
	if (!checked.ok) return Result.err(`${envName}: ${checked.error}`);
	return Result.ok(normalize(isAbsolute(path) ? path : join(base, path)));
}

function applyCacheConfig(
	opts: CliOptions,
	build: BuildSection,
	projectRoot: string,
): Result<void, string> {
	if (build.cacheError != "") {
		return Result.err(`${join(projectRoot, "build.ms")}: ${build.cacheError}`);
	}
	opts.cacheDir = try selectedCacheDirectory(
		opts.cacheDir, "MSC_CACHE_DIR", build.cacheDir, projectRoot,
	);
	opts.globalCacheDir = try selectedCacheDirectory(
		opts.globalCacheDir, "MSC_GLOBAL_CACHE_DIR", build.globalCacheDir, projectRoot,
	);
	if (!opts.globalCacheExplicit) opts.globalCache = build.globalCache;
	if (env.get("MSC_NO_GLOBAL_CACHE") != "") opts.globalCache = false;
	if (!opts.trimpathExplicit) opts.trimpath = env.get("MSC_TRIMPATH") != "" || build.trimpath;
	return Result.ok(null);
}

export interface ModulePassEntry {
	from: string;
	modulePass: string;
}

export interface ProjectOverlay {
	defines?: DefinesSection;
	modulePasses?: ModulePassEntry[];
}

const OVERLAY_ORIGIN = "the host's project overlay";

export function projectRootOf(opts: CliOptions): string {
	if (!opts.wasmHalf) return findProjectRoot(opts.inputFile);
	const parent = definedValue(opts.defines, "projectDir");
	return parent != "" ? parent : dirname(opts.inputFile);
}

// The project's build.ms goes in before any source is parsed: target, defines under the
// command line's -d: switches, then globalImports and their module passes.
export function applyProjectConfig(opts: CliOptions, root: string, overlay: ProjectOverlay | null = null): Result<BuildConfig, string> {
	const projectRoot = root == "" || isAbsolute(root) ? root : normalize(join(cwd(), root));
	opts.projectRoot = projectRoot;
	const buildMsPath = join(projectRoot, "build.ms");
	const config = loadBuildConfig(projectRoot != "" ? buildMsPath : "", false);
	opts.resolve = config.resolve;
	try applyCacheConfig(opts, config.build, projectRoot);
	if (opts.command == "x") {
		opts.target = Target.Raiser;
		opts.targetExplicit = true;
	}
	if (config.valid) {
		const targeted = applyBuildTarget(opts, config.build.target);
		if (!targeted.ok) return Result.err(`${buildMsPath}: build.target: ${targeted.error}`);
		if (opts.command == "build" && opts.mode == MODE_DEBUG && config.build.optimize == "release") opts.mode = MODE_RELEASE;
	}
	seedOptionDefines(opts);
	if (config.valid) {
		seedProjectDir(opts.defines, projectRoot);
		const reserved = applyConfigDefines(opts.defines, config.defines.keys, config.defines.values);
		if (reserved != "") {
			return Result.err(`${buildMsPath}: define '${reserved}' is a name msc sets from its own options (backend, --os, --cpu, --mm, the build mode); give the project's define another name`);
		}
	}
	const project = newProjectConfig();
	opts.project = project;
	installProjectConfig(project);
	const giCfg = loadBuildConfig(projectRoot != "" ? buildMsPath : "", false);
	if (giCfg.valid && giCfg.globalImports.length > 0) {
		for (const gi of giCfg.globalImports) addGlobalImport(project, globalImportEntry(projectRoot, gi), buildMsPath);
		for (let i = 0; i < giCfg.modulePassFrom.length; i += 1) addModulePass(project, globalImportEntry(projectRoot, giCfg.modulePassFrom[i]), giCfg.modulePassMacro[i]);
	}
	if (overlay != null) try applyOverlay(opts, projectRoot, overlay);
	return Result.ok(config);
}

function applyOverlay(opts: CliOptions, projectRoot: string, overlay: ProjectOverlay): Result<void, string> {
	const defines = overlay.defines;
	if (defines != null) {
		if (defines.keys.length != defines.values.length) return Result.err(`${OVERLAY_ORIGIN}: defines has ${defines.keys.length} names and ${defines.values.length} values`);
		const reserved = applyConfigDefines(opts.defines, defines.keys, defines.values);
		if (reserved != "") return Result.err(`${OVERLAY_ORIGIN}: define '${reserved}' is a name msc sets from its own options (backend, --os, --cpu, --mm, the build mode)`);
	}
	const passes = overlay.modulePasses;
	if (passes == null) return Result.ok(null);
	for (const pass of passes) {
		if (pass.from == "" || pass.modulePass == "") return Result.err(`${OVERLAY_ORIGIN}: a module pass needs both from and modulePass, got from '${pass.from}' and modulePass '${pass.modulePass}'`);
		const entry = globalImportEntry(projectRoot, pass.from);
		if (!opts.project.globalImports.includes(entry)) addGlobalImport(opts.project, entry, OVERLAY_ORIGIN);
		if (!hasModulePass(opts.project, entry, pass.modulePass)) addModulePass(opts.project, entry, pass.modulePass);
	}
	return Result.ok(null);
}

export function isCompilerToolCommand(command: string): boolean {
	return command == "cc" || command == "c++" || command == "ar";
}

function namesTargetOption(arg: string): boolean {
	return arg.startsWith("--os=") || arg.startsWith("--cpu=") || arg.startsWith("--abi=");
}

test "a compiler tool command keeps msc's target options and passes every other argument through" {
	const cxx = newCliOptions();
	assert applyArgs(cxx, ["msc", "c++", "--os=windows", "--cpu=x86_64", "-std=c++20", "-O2", "-c", "a.cpp", "-o", "a.o"], 1).ok;
	assert cxx.command == "c++" && cxx.targetOs == "windows" && cxx.cpuTarget == "x86_64";
	assert cxx.extraArgs.join(" ") == "-std=c++20 -O2 -c a.cpp -o a.o" && cxx.inputFile == "";
	const cc = newCliOptions();
	assert applyArgs(cc, ["msc", "cc", "--os=linux", "--abi=musl", "--version", "-v", "--help"], 1).ok;
	assert cc.command == "cc" && cc.targetOs == "linux" && cc.abi == "musl" && cc.extraArgs.join(" ") == "--version -v --help";
	const ar = newCliOptions();
	assert applyArgs(ar, ["msc", "ar", "rcs", "lib.a", "--os=linux", "a.o"], 1).ok;
	assert ar.command == "ar" && ar.extraArgs.join(" ") == "rcs lib.a --os=linux a.o";
}

function isPackageCommand(command: string): boolean {
	return command == "add" || command == "remove" || command == "install" || command == "publish" || command == "login" || command == "logout" || command == "whoami" || command == "org";
}

function checkPackageArgs(opts: CliOptions): Result<void, string> {
	const command = opts.command;
	if (opts.dryRun && command != "publish") return Result.err(`msc ${command} has no dry run; drop --dry-run`);
	const global = opts.extraArgs.includes("-g") || opts.extraArgs.includes("--global");
	const options: string[] = match (command) {
		"add" => ["-D", "--dev"],
		"remove" | "install" => ["-g", "--global"],
		"whoami" => ["--json"],
		_ => [],
	};
	const operands: string[] = opts.inputFile == "" ? [] : [opts.inputFile];
	for (const arg of opts.extraArgs) {
		if (!arg.startsWith("-")) operands.push(arg);
		else if (!options.includes(arg)) return Result.err(`unknown option '${arg}' for msc ${command}`);
	}
	if (command == "org") return Result.ok(null);
	const takes = match (command) {
		"add" => "one package specifier",
		"remove" => "one package name",
		"install" => global ? "one package specifier after -g" : "no package; msc add <spec> adds one to the project, msc install -g <spec> installs one globally",
		_ => "no argument",
	};
	const limit = command == "add" || command == "remove" || (command == "install" && global) ? 1 : 0;
	if (operands.length > limit) return Result.err(`unexpected argument '${operands[limit]}': msc ${command} takes ${takes}`);
	return Result.ok(null);
}

export function applyArgs(opts: CliOptions, args: string[], argStart: int32): Result<void, string> {
	let positionalIdx = 0;
	let cflags = "";
	let i = argStart;
	while (i < args.length) {
		const arg = args[i];
		if (opts.command == "run" && opts.inputFile != "") {
			if (opts.extraArgs.length == 0 && arg.startsWith("-")) {
				const own = applyArgs(newCliOptions(), [arg], 0);
				if (own.ok) return Result.err(`'${arg}' after ${opts.inputFile} is an msc option; put it before the file: msc run ${arg} ${opts.inputFile}`);
				if (own.error != `unknown option '${arg}'`) return own;
			}
			opts.extraArgs.push(arg);
			i += 1;
			continue;
		}
		if (isCompilerToolCommand(opts.command) && (opts.command == "ar" || !namesTargetOption(arg))) {
			opts.extraArgs.push(arg);
			i += 1;
			continue;
		}
		if (opts.command == "build" && arg == "--") {
			for (let rest = i + 1; rest < args.length; rest += 1) opts.extraArgs.push(args[rest]);
			break;
		}
		if (opts.command == "x" && positionalIdx >= 1) {
			if (opts.inputFile == "") {
				opts.inputFile = arg;
			} else {
				opts.extraArgs.push(arg);
			}
			positionalIdx += 1;
			i += 1;
			continue;
		}
		if (arg == "--help" || arg == "-h") {
			opts.command = "help";
		} else if (arg == "--version" || arg == "-v") {
			opts.command = "version";
		} else if (arg.startsWith("--target=")) {
			opts.target = try targetNamed(arg.slice(9, arg.length));
			opts.targetExplicit = true;
		} else if (arg.startsWith("--output=")) {
			opts.outputPath = arg.slice(9, arg.length);
		} else if (arg.startsWith("-o=")) {
			opts.outputPath = arg.slice(3, arg.length);
		} else if (arg == "--time" || arg == "-t") {
			opts.showTime = true;
		} else if (arg == "--verbose") {
			opts.verbose = true;
		} else if (arg.startsWith("--error-max=")) {
			opts.errorMax = (try wholeNumberFlag(arg, "--error-max=", " of errors", 0, INT32_HIGH)) as int32;
		} else if (arg.startsWith("--max-vm-iterations=")) {
			opts.vmIterations = try wholeNumberFlag(arg, "--max-vm-iterations=", " of loop back-edges", 1, INT64_HIGH);
		} else if (arg == "--via-chunks") {
			opts.viaChunks = true;
		} else if (arg == "--via-artifact") {
			opts.viaChunks = true;
			opts.viaArtifact = true;
		} else if (arg == "--release") {
			opts.mode = MODE_RELEASE;
		} else if (arg == "--danger") {
			opts.mode = MODE_DANGER;
		} else if (arg.startsWith("--cc=")) {
			const ccVal = arg.slice(5, arg.length);
			if (ccVal == "clang") { opts.ccCompiler = 1; }
			else if (ccVal == "gcc") { opts.ccCompiler = 2; }
			else { opts.ccBinary = ccVal; }
		} else if (arg.startsWith("--os=")) {
			opts.targetOs = try targetOsNamed(arg.slice(5, arg.length));
		} else if (arg.startsWith("--cpu=")) {
			opts.cpuTarget = arg.slice(6, arg.length);
		} else if (arg.startsWith("--abi=")) {
			opts.abi = arg.slice(6, arg.length);
			if (opts.abi != "gnu" && opts.abi != "musl") {
				return Result.err(`unknown --abi: "${opts.abi}"\n  Valid values: gnu, musl`);
			}
		} else if (arg == "--gendeps") {
			opts.genDeps = true;
		} else if (arg.startsWith("--depfile=")) {
			opts.depFile = arg.slice(10, arg.length);
		} else if (arg == "--force" || arg == "-f") {
			opts.forceRebuild = true;
		} else if (arg == "--cache-dir" || arg.startsWith("--cache-dir=") ||
			arg == "--global-cache-dir" || arg.startsWith("--global-cache-dir=")) {
			const local = arg == "--cache-dir" || arg.startsWith("--cache-dir=");
			const flag = local ? "--cache-dir" : "--global-cache-dir";
			let value = "";
			if (arg == flag) {
				if (i + 1 >= args.length || args[i + 1].startsWith("-")) {
					return Result.err(`${flag}: expected a non-empty path`);
				}
				i += 1;
				value = args[i];
			} else {
				value = arg.slice(flag.length + 1);
			}
			const checked = validateCacheDirectory(value);
			if (!checked.ok) return Result.err(`${flag}: ${checked.error}`);
			if (local) opts.cacheDir = value;
			else opts.globalCacheDir = value;
		} else if (arg == "--global-cache" || arg == "--no-global-cache") {
			opts.globalCache = arg == "--global-cache";
			opts.globalCacheExplicit = true;
		} else if (arg == "--trimpath" || arg == "--no-trimpath") {
			opts.trimpath = arg == "--trimpath";
			opts.trimpathExplicit = true;
		} else if (arg == "--strip") {
			opts.strip = true;
		} else if (arg.startsWith("--sanitize=")) {
			opts.sanitize = arg.slice(11, arg.length);
		} else if (arg.startsWith("--passC=")) {
			if (opts.passC.length > 0) opts.passC = opts.passC + " ";
			opts.passC = opts.passC + arg.slice(8, arg.length);
		} else if (arg.startsWith("--passL=")) {
			if (opts.passL.length > 0) opts.passL = opts.passL + " ";
			opts.passL = opts.passL + arg.slice(8, arg.length);
		} else if (arg.startsWith("--link=")) {
			const file = arg.slice(7, arg.length);
			opts.link.push(isAbsolute(file) ? normalize(file) : normalize(join(cwd(), file)));
		} else if (arg.startsWith("--cflags=")) {
			cflags = arg.slice(9, arg.length);
		} else if (arg.startsWith("--compile=")) {
			const file = arg.slice(10, arg.length);
			const source = isAbsolute(file) ? normalize(file) : normalize(join(cwd(), file));
			opts.compileEntries.push(cflags == "" ? source : `${source}\t${cflags}`);
		} else if (arg == "--check") {
			opts.fmtCheck = true;
		} else if (arg == "--exclude" || arg.startsWith("--exclude=")) {
			let value = "";
			if (arg == "--exclude") {
				if (i + 1 >= args.length) return Result.err("--exclude: expected a path");
				i += 1;
				value = args[i];
			} else {
				value = arg.slice(10, arg.length);
			}
			if (value == "") return Result.err("--exclude: expected a path");
			opts.fmtExcludes.push(value);
		} else if (arg == "--hcr") {
			opts.isHcr = true;
			defineSymbol(opts.defines, "hcr", "true");
		} else if (arg == "--watch") {
			opts.watch = true;
		} else if (arg.startsWith("--watch-replay=")) {
			opts.watch = true;
			opts.watchReplay = arg.slice(15, arg.length);
		} else if (arg.startsWith("--events=")) {
			opts.eventsPath = arg.slice(9, arg.length);
		} else if (arg.startsWith("--app=")) {
			const appVal = arg.slice(6, arg.length);
			if (appVal != "console" && appVal != "lib" && appVal != "staticlib") return Result.err(`unknown --app mode '${appVal}'. Valid: console, lib, staticlib`);
			opts.appMode = appVal;
		} else if (arg.startsWith("--main-prefix=")) {
			opts.mainPrefix = arg.slice(14, arg.length);
			if (!isCIdentifier(opts.mainPrefix)) return Result.err(`--main-prefix=${opts.mainPrefix} is not a C identifier prefix`);
		} else if (arg.startsWith("--wasm-placement=")) {
			const placement = arg.slice(17, arg.length);
			if (placement != "on" && placement != "off") {
				return Result.err(`unknown --wasm-placement value: "${placement}"; valid values: on, off`);
			}
			opts.wasmPlacement = placement == "on";
		} else if (arg == "--wasm-half" || arg.startsWith("--wasm-half=")) {
			opts.wasmHalf = true;
			opts.wasmInits = arg.slice("--wasm-half".length + 1);
		} else if (arg == "--strict-nil") {
			opts.strictNullChecks = true;
		} else if (arg == "--tests-in-dir") {
			opts.testsInDir = true;
		} else if (arg.startsWith("--tests-shard=")) {
			const spec = arg.slice(14, arg.length);
			const shard = testsShardOf(spec);
			if (shard.length == 0) return Result.err(`--tests-shard wants <index>/<count> with 0 <= index < count, got '${spec}'`);
			opts.testsShard = shard[0];
			opts.testsShards = shard[1];
		} else if (arg == "--tests-isolated") {
			opts.testsIsolated = true;
		} else if (arg.startsWith("--tests-timeout=")) {
			const text = arg.slice(16, arg.length);
			const secs = parseInt(text);
			if (`${secs}` != text || secs <= 0) return Result.err(`--tests-timeout wants a whole number of seconds above 0, got '${text}'`);
			opts.testsTimeoutSecs = secs as number;
		} else if (arg == "--tests-no-exec") {
			opts.testsNoExec = true;
		} else if (arg.startsWith("--tests-skip-from=")) {
			opts.testsSkipFrom = arg.slice(18, arg.length);
			if (opts.testsSkipFrom == "") return Result.err("--tests-skip-from wants a file: --tests-skip-from=<file>");
		} else if (arg.startsWith("--tests-filter=")) {
			const text = arg.slice(15, arg.length);
			if (text == "") return Result.err("--tests-filter wants a text: --tests-filter=<text>");
			opts.testsFilters.push(text);
		} else if (arg.startsWith("--mm=")) {
			const mm = arg.slice(5, arg.length);
			if (mm != "drc" && mm != "manual" && mm != "none") return Result.err(`unknown memory management '${mm}'. Valid: --mm=drc|manual|none`);
			opts.gcMode = mm;
			opts.gcExplicit = true;
		} else if (arg == "--gc" || arg.startsWith("--gc=")) {
			return Result.err(`'${arg}' is gone: memory management is --mm=drc|manual|none, and drc always collects cycles`);
		} else if (arg.startsWith("--lto=")) {
			const ltoVal = arg.slice(6, arg.length);
			if (ltoVal != "off" && ltoVal != "thin" && ltoVal != "full") return Result.err(`unknown --lto strategy '${ltoVal}'. Valid: off, thin, full`);
			opts.lto = ltoVal;
		} else if (arg == "--yes" || arg == "-y") {
			opts.autoYes = true;
		} else if (arg == "--emit=c") {
			opts.emitC = true;
		} else if (arg == "--full") {
			opts.checkFull = true;
		} else if (arg.startsWith("--emit-jobs=")) {
			opts.emitJobs = (try wholeNumberFlag(arg, "--emit-jobs=", " of emission workers", 1, INT32_HIGH)) as int32;
		} else if (arg == "--split") {
			opts.splitModules = true;
		} else if (arg.startsWith("--js-entry=")) {
			const path = arg.slice(11, arg.length);
			if (path == "") return Result.err("--js-entry requires a path");
			opts.jsEntries.push(path);
		} else if (arg.startsWith("--declaration-source-root=")) {
			const path = arg.slice(26, arg.length);
			if (path == "") return Result.err("--declaration-source-root requires a directory");
			opts.declarationSourceRoot = path;
		} else if (arg == "--declaration") {
			opts.declaration = true;
		} else if (arg == "--sourcemap") {
			opts.sourcemap = true;
		} else if (arg.startsWith("-d:") || arg.startsWith("-d=") || arg.startsWith("--define:") || arg.startsWith("--define=")) {
			applyDefineSwitch(opts.defines, arg);
		} else if (arg == "--help-defines") {
			opts.showDefines = true;
		} else if (arg == "--list") {
			opts.listNodes = true;
		} else if (arg == "--dry-run") {
			opts.dryRun = true;
		} else if (arg.startsWith("--seed=")) {
			opts.graphSeed = (try wholeNumberFlag(arg, "--seed=", "", 1, INT32_HIGH)) as int32;
		} else if (arg.startsWith("--maxrss=")) {
			opts.graphMaxRss = parseSize(arg.slice(9, arg.length));
			if (opts.graphMaxRss < 1) return Result.err(`${arg}: --maxrss takes a byte count, at least 1, with an optional K, M, G or T (Ki, Mi, Gi, Ti for powers of 1024)`);
		} else if (arg.startsWith("--prefix=")) {
			opts.graphPrefix = arg.slice(9, arg.length);
			if (opts.graphPrefix == "") return Result.err("--prefix takes the directory install nodes place their files in");
		} else if (arg.startsWith("--summary=")) {
			opts.graphSummary = try summaryNamed(arg);
			opts.graphSummaryGiven = true;
		} else if (arg.startsWith("--debounce=")) {
			opts.debounceMs = (try wholeNumberFlag(arg, "--debounce=", " of milliseconds", 0, INT32_HIGH)) as int32;
		} else if (arg.startsWith("-j") && arg.length > 2) {
			opts.graphJobs = (try wholeNumberFlag(arg, "-j", " of processes", 1, INT32_HIGH)) as int32;
		} else if (arg.startsWith("-fsys=") || arg.startsWith("-fno-sys=")) {
			const on = arg.startsWith("-fsys=");
			const name = arg.slice(on ? 6 : 9, arg.length);
			if (name == "" || name.includes("\n")) return Result.err(`${on ? "-fsys" : "-fno-sys"}: expected the name of a system integration build.ms declares`);
			opts.graphSystemLibs.push(`${on ? "on" : "off"}:${name}`);
		} else if (arg == "-fqemu" || arg == "-fno-qemu") {
			opts.graphQemu = arg == "-fqemu";
		} else if (arg == "-fwine" || arg == "-fno-wine") {
			opts.graphWine = arg == "-fwine";
		} else if (arg == "-fwasmtime" || arg == "-fno-wasmtime") {
			opts.graphWasmtime = arg == "-fwasmtime";
		} else if (arg == "-fdarling" || arg == "-fno-darling") {
			opts.graphDarling = arg == "-fdarling";
		} else if (arg == "--libc-runtimes" || arg.startsWith("--libc-runtimes=")) {
			let value = "";
			if (arg == "--libc-runtimes") {
				if (i + 1 >= args.length || args[i + 1].startsWith("-")) return Result.err("--libc-runtimes: expected a non-empty directory");
				i += 1;
				value = args[i];
			} else {
				value = arg.slice(16, arg.length);
			}
			if (value == "") return Result.err("--libc-runtimes: expected a non-empty directory");
			opts.graphLibcRuntimes = isAbsolute(value) ? value : join(cwd(), value);
		} else if (arg == "--sysroot" || arg.startsWith("--sysroot=")) {
			let value = "";
			if (arg == "--sysroot") {
				if (i + 1 >= args.length || args[i + 1].startsWith("-")) return Result.err("--sysroot: expected a non-empty directory");
				i += 1;
				value = args[i];
			} else {
				value = arg.slice(10, arg.length);
			}
			if (value == "") return Result.err("--sysroot: expected a non-empty directory");
			opts.graphSysroot = isAbsolute(value) ? value : join(cwd(), value);
		} else if (arg == "--search-prefix" || arg.startsWith("--search-prefix=")) {
			let value = "";
			if (arg == "--search-prefix") {
				if (i + 1 >= args.length || args[i + 1].startsWith("-")) return Result.err("--search-prefix: expected a non-empty directory");
				i += 1;
				value = args[i];
			} else {
				value = arg.slice(16, arg.length);
			}
			if (value == "") return Result.err("--search-prefix: expected a non-empty directory");
			opts.graphSearchPrefixes.push(isAbsolute(value) ? value : join(cwd(), value));
		} else if (arg.startsWith("-D") && arg.length > 2) {
			if (arg.includes("\n")) return Result.err(`-D${arg.slice(2, arg.length).split("=")[0]}: a value takes no line break, since a line break separates the values of an option given more than once`);
			opts.graphOptions.push(arg.includes("=") ? arg.slice(2, arg.length) : `${arg.slice(2, arg.length)}=true`);
		} else if (arg == "--colors=on") {
			setColorEnabled(true);
		} else if (arg == "--colors=off" || arg == "--no-color") {
			setColorEnabled(false);
		} else if (!arg.startsWith("-")) {
			if (positionalIdx == 0) {
				opts.command = arg;
			} else if (positionalIdx == 1) {
				opts.inputFile = arg;
			} else if (isPackageCommand(opts.command) || opts.command == "fmt") {
				opts.extraArgs.push(arg);
			} else {
				return Result.err(`unexpected argument '${arg}' after ${opts.inputFile}: msc ${opts.command} takes one file`);
			}
			positionalIdx += 1;
		} else if (isPackageCommand(opts.command)) {
			// Package manager commands: pass unknown flags through
			opts.extraArgs.push(arg);
		} else {
			return Result.err(`unknown option '${arg}'`);
		}
		i += 1;
	}
	if (opts.abi != "" && opts.targetOs != "linux") {
		return Result.err(`--abi=${opts.abi} is refused with --os=${opts.targetOs}: --abi picks the libc of a linux target\n  → add --os=linux, or drop --abi`);
	}
	if (opts.targetOs == "solana" && opts.mode == MODE_DANGER) {
		return Result.err("--danger is refused on --os=solana: it drops the bound, range, object and division checks that guard a program fed adversarial input\n  → use --release, which links with LTO on this target");
	}
	if (opts.mainPrefix != "" && opts.appMode == "console") {
		return Result.err(`--main-prefix=${opts.mainPrefix} names a library's init, and this build is an executable\n  → add --app=lib or --app=staticlib, or drop --main-prefix`);
	}
	if (opts.target == Target.Raiser && (opts.command == "build" || opts.command == "test")) {
		return Result.err(`msc ${opts.command} has no Raiser output; --target=raiser runs a program: msc run --target=raiser ${opts.inputFile}`);
	}
	if (opts.target == Target.Raiser && opts.gcMode != "drc") {
		return Result.err(`--mm=${opts.gcMode} has no Raiser memory model; --target=raiser runs drc only`);
	}
	if (isPackageCommand(opts.command)) try checkPackageArgs(opts);
	return Result.ok(null);
}

export function testsShardOf(spec: string): int32[] {
	const parts = spec.split("/");
	if (parts.length != 2) return [];
	const shard = parts[0].parseInt();
	const shards = parts[1].parseInt();
	if (shard.toString() != parts[0] || shards.toString() != parts[1]) return [];
	if (shards < 1 || shard < 0 || shard >= shards) return [];
	return [shard as int32, shards as int32];
}

// ===== Tests =====

test "a tests shard is <index>/<count> with the index below the count" {
	const ok = testsShardOf("2/3");
	assert ok.length == 2 && ok[0] == 2 && ok[1] == 3;
	assert testsShardOf("0/1").length == 2;
	for (const bad of ["3/3", "x/2", "1", "-1/2", "01/2", "0/0", "1/2/3", "/2", "1/"]) {
		assert testsShardOf(bad).length == 0;
	}
}

test "--tests-skip-from names the list file, and an empty name is refused" {
	const opts = parseForTest(["test", "a.ms", "--tests-skip-from=slow.txt"]);
	assert opts.testsSkipFrom == "slow.txt";
	assert !applyArgs(newCliOptions(), ["test", "a.ms", "--tests-skip-from="], 0).ok;
}

test "--tests-filter collects each text, and an empty one is refused" {
	const opts = parseForTest(["test", "a.ms", "--tests-filter=adds", "--tests-filter=b.ms > "]);
	assert opts.testsFilters.length == 2;
	assert opts.testsFilters[0] == "adds" && opts.testsFilters[1] == "b.ms > ";
	assert !applyArgs(newCliOptions(), ["test", "a.ms", "--tests-filter="], 0).ok;
}

test "--tests-timeout takes whole seconds above 0 and refuses anything else" {
	assert parseForTest(["test", "a.ms", "--tests-timeout=600"]).testsTimeoutSecs == 600;
	assert parseForTest(["test", "a.ms"]).testsTimeoutSecs == 0;
	for (const bad of ["0", "-5", "1.5", "ten", ""]) assert !applyArgs(newCliOptions(), ["test", "a.ms", `--tests-timeout=${bad}`], 0).ok;
}

test "--tests-isolated asks for one process per tested module" {
	assert !parseForTest(["test", "a.ms"]).testsIsolated;
	assert parseForTest(["test", "a.ms", "--tests-isolated"]).testsIsolated;
}

test "pointer width follows the target cpu, not the host" {
	assert resolveTargetSizes("macos", "").ptrSize == 8;
	assert resolveTargetSizes("wasm", "").ptrSize == 4;
	assert resolveTargetSizes("emcc", "").ptrSize == 4;
	assert resolveTargetSizes("bare", "i386").ptrSize == 4;
	assert resolveTargetSizes("linux", "arm64").ptrSize == 8;
}

test "float width follows the target cpu too" {
	assert resolveTargetSizes("macos", "").floatSize == 8;
	assert resolveTargetSizes("wasm", "").floatSize == 8;
	assert resolveTargetSizes("bare", "avr").floatSize == 4;
	assert resolveTargetSizes("bare", "msp430").floatSize == 4;
}

test "a JS build's pointer width comes from the js cpu, whichever cpu or os is asked" {
	for (const args of [["build", "--target=js", "a.ms"], ["build", "--target=js", "--cpu=arm64", "a.ms"], ["build", "--target=js", "--os=wasm", "a.ms"]]) {
		const opts = parseForTest(args);
		seedOptionDefines(opts);
		assert opts.targetInfo.ptrSize == 4 && opts.targetInfo.cpu == "js" && isDefined(opts.defines, "cpu32"), args.join(" ");
	}
	const c = parseForTest(["build", "a.ms"]);
	seedOptionDefines(c);
	assert c.targetInfo.ptrSize == 8 && isDefined(c.defines, "cpu64");
}

test "an explicit cpu outranks the os-implied one" {
	assert resolveTargetSizes("wasm", "amd64").ptrSize == 8;
}

test "int64 alignment packs to 4 only on i386 outside windows" {
	assert floatInt64Align(resolveTargetSizes("linux", "i386")) == 4;
	assert floatInt64Align(resolveTargetSizes("windows", "i386")) == 8;
	assert floatInt64Align(resolveTargetSizes("wasm", "")) == 8;
	assert floatInt64Align(resolveTargetSizes("bare", "arm")) == 8;
	assert floatInt64Align(resolveTargetSizes("macos", "")) == 8;
}

test "buildCpu: a host build and a bare build take the compiler's own cpu" {
	assert buildCpu(platform, "") == arch;
	assert buildCpu("bare", "") == arch;
}

test "buildCpu: the documented spelling of the host os keeps the host cpu" {
	assert buildCpu(platform == "darwin" ? "macos" : platform, "") == arch;
	assert buildCpu(platform == "darwin" ? "macos" : platform, "i386") == "i386";
}

test "buildCpu: a cross build without --cpu takes amd64, as the C compiler is told" {
	assert buildCpu(platform == "linux" ? "windows" : "linux", "") == "amd64";
}

test "buildCpu: --cpu wins, wasm and emcc are wasm32, solana is sbf" {
	assert buildCpu("linux", "arm64") == "arm64";
	assert buildCpu(platform, "i386") == "i386";
	assert buildCpu("wasm", "") == "wasm32";
	assert buildCpu("emcc", "") == "wasm32";
	assert buildCpu("solana", "") == "sbf";
}

function parseForTest(args: string[]): CliOptions {
	const opts = newCliOptions();
	applyArgs(opts, args, 0);
	return opts;
}

test "run: positionals after the file are the program's arguments" {
	const opts = parseForTest(["run", "cli.ms", "a", "b c"]);
	assert opts.command == "run";
	assert opts.inputFile == "cli.ms";
	assert opts.extraArgs.length == 2;
	assert opts.extraArgs[0] == "a" && opts.extraArgs[1] == "b c";
}

test "run: msc options go before the file and stay msc's" {
	const opts = parseForTest(["run", "--target=js", "--release", "cli.ms", "a"]);
	assert opts.target == Target.JS;
	assert opts.mode == MODE_RELEASE;
	assert opts.extraArgs.length == 1 && opts.extraArgs[0] == "a";
}

test "run: everything after the first program argument is the program's, flags and -- included" {
	const opts = parseForTest(["run", "cli.ms", "a", "--release", "--target=js", "--", "-x"]);
	assert opts.target == Target.C;
	assert opts.mode != MODE_RELEASE;
	assert opts.extraArgs.length == 5;
	assert opts.extraArgs[1] == "--release" && opts.extraArgs[2] == "--target=js";
	assert opts.extraArgs[3] == "--" && opts.extraArgs[4] == "-x";
}

export function parseSize(text: string): number {
	let digits = text.endsWith("B") ? text.slice(0, text.length - 1) : text;
	let base = 1000;
	if (digits.endsWith("i")) {
		digits = digits.slice(0, digits.length - 1);
		base = 1024;
	}
	const last = digits == "" ? "" : digits.charAt(digits.length - 1);
	const order = last == "" ? -1 : last == "k" ? 0 : "KMGT".indexOf(last);
	if (order >= 0) digits = digits.slice(0, digits.length - 1);
	else if (base == 1024) return -1;
	const count = parseWholeNumber(digits, MAX_SAFE_WHOLE);
	if (count < 1) return -1;
	return (count as number) * Math.pow(base, order + 1);
}

test "build: --maxrss reads a byte count with Zig's size suffixes" {
	assert parseSize("2048") == 2048;
	assert parseSize("8G") == 8000000000;
	assert parseSize("8GiB") == 8 * 1024 * 1024 * 1024;
	assert parseSize("512Mi") == 512 * 1024 * 1024;
	assert parseSize("Gi") == -1;
	assert parseSize("8X") == -1;
	assert parseSize("8m") == -1;
	assert parseSize("4k") == 4000;
	assert parseSize("0") == -1;
}

test "build: everything after -- is the node's, flags included" {
	const opts = parseForTest(["build", "test", "--danger", "--", "src/a.ms", "--tests-in-dir"]);
	assert opts.inputFile == "test";
	assert opts.mode == MODE_DANGER;
	assert opts.extraArgs.length == 2;
	assert opts.extraArgs[0] == "src/a.ms" && opts.extraArgs[1] == "--tests-in-dir";
}

test "run: a flag msc does not know goes to the program even right after the file" {
	const opts = parseForTest(["run", "cli.ms", "--foo", "b"]);
	assert opts.extraArgs.length == 2 && opts.extraArgs[0] == "--foo";
}

test "run: an msc option right after the file is an error that says to move it before the file" {
	const opts = newCliOptions();
	const r = applyArgs(opts, ["run", "cli.ms", "--target=raiser", "a"], 0);
	assert !r.ok;
	if (!r.ok) {
		assert r.error == "'--target=raiser' after cli.ms is an msc option; put it before the file: msc run --target=raiser cli.ms";
	}
	assert opts.target == Target.C;
	assert opts.extraArgs.length == 0;
}

test "a JS build run or tested under node defines nodejs, and no other build does" {
	for (const command of ["run", "test"]) {
		const opts = parseForTest([command, "--target=js", "a.ms"]);
		seedOptionDefines(opts);
		assert isDefined(opts.defines, "nodejs");
	}
	for (const args of [["build", "--target=js", "a.ms"], ["run", "a.ms"], ["test", "a.ms"], ["run", "--target=raiser", "a.ms"]]) {
		const opts = parseForTest(args);
		seedOptionDefines(opts);
		assert !isDefined(opts.defines, "nodejs");
	}
	const asked = parseForTest(["build", "--target=js", "-d:nodejs", "a.ms"]);
	seedOptionDefines(asked);
	assert isDefined(asked.defines, "nodejs");
}

test "a native build with --sanitize defines the name of each sanitizer it links, and no other build does" {
	const both = parseForTest(["build", "--sanitize=address,undefined", "a.ms"]);
	seedOptionDefines(both);
	assert isDefined(both.defines, "asan") && isDefined(both.defines, "ubsan") && !isDefined(both.defines, "tsan");
	const thread = parseForTest(["build", "--sanitize=thread", "a.ms"]);
	seedOptionDefines(thread);
	assert isDefined(thread.defines, "tsan") && !isDefined(thread.defines, "asan");
	for (const args of [["build", "a.ms"], ["build", "--target=js", "--sanitize=address", "a.ms"], ["run", "--target=raiser", "--sanitize=address", "a.ms"]]) {
		const opts = parseForTest(args);
		seedOptionDefines(opts);
		assert !isDefined(opts.defines, "asan") && !isDefined(opts.defines, "tsan") && !isDefined(opts.defines, "ubsan");
	}
	const named = parseForTest(["build", "-d:asan", "a.ms"]);
	seedOptionDefines(named);
	assert isDefined(named.defines, "asan");
}

test "only the wasm half child build of a mixed program defines wasmHalf" {
	const child = parseForTest(["build", "--os=emcc", "--app=lib", "--wasm-half=a", "a.ms"]);
	seedOptionDefines(child);
	assert isDefined(child.defines, "wasmHalf");
	for (const args of [["build", "--os=emcc", "--app=lib", "a.ms"], ["build", "a.ms"], ["build", "--target=js", "a.ms"], ["run", "a.ms"]]) {
		const opts = parseForTest(args);
		seedOptionDefines(opts);
		assert !isDefined(opts.defines, "wasmHalf");
	}
}

test "the wasm half takes its parent's projectDir, and its own source's directory when the parent has no project" {
	const child = parseForTest(["build", "--os=emcc", "--app=lib", "--wasm-half=a", "-d:projectDir=/p/app", "/s/stage/main.ms"]);
	assert projectRootOf(child) == "/p/app";
	const alone = parseForTest(["build", "--os=emcc", "--app=lib", "--wasm-half=a", "/s/stage/main.ms"]);
	assert projectRootOf(alone) == "/s/stage";
}

test "build and test refuse --target=raiser instead of building C, whichever order the flags come in" {
	for (const command of ["build", "test"]) {
		const r = applyArgs(newCliOptions(), [command, "--target=raiser", "a.ms"], 0);
		assert !r.ok;
		if (!r.ok) { assert r.error == `msc ${command} has no Raiser output; --target=raiser runs a program: msc run --target=raiser a.ms`; }
		assert !applyArgs(newCliOptions(), ["--target=vm", command, "a.ms"], 0).ok;
	}
	assert applyArgs(newCliOptions(), ["run", "--target=raiser", "a.ms"], 0).ok;
	assert applyArgs(newCliOptions(), ["check", "--target=raiser", "a.ms"], 0).ok;
}

test "run: a refused msc option right after the file reports its own error instead of reaching the program" {
	const opts = newCliOptions();
	const r = applyArgs(opts, ["run", "cli.ms", "--gc=drc"], 0);
	assert !r.ok;
	if (!r.ok) { assert r.error == "'--gc=drc' is gone: memory management is --mm=drc|manual|none, and drc always collects cycles"; }
	assert opts.extraArgs.length == 0;
	assert applyArgs(newCliOptions(), ["run", "cli.ms", "--foo"], 0).ok;
}

test "run: -d: right after the file is an msc option too" {
	const r = applyArgs(newCliOptions(), ["run", "cli.ms", "-d:foo"], 0);
	assert !r.ok;
}

test "--mm picks the memory management, and --gc is refused with the --mm spelling" {
	for (const mm of ["drc", "manual", "none"]) {
		const opts = newCliOptions();
		assert applyArgs(opts, ["build", "a.ms", "--mm=" + mm], 0).ok;
		assert opts.gcMode == mm;
		assert opts.gcExplicit;
	}
	assert newCliOptions().gcMode == "drc";
	const orc = applyArgs(newCliOptions(), ["build", "a.ms", "--mm=orc"], 0);
	assert !orc.ok;
	if (!orc.ok) { assert orc.error == "unknown memory management 'orc'. Valid: --mm=drc|manual|none"; }
	for (const old of ["--gc=drc", "--gc=orc", "--gc=manual", "--gc"]) {
		const r = applyArgs(newCliOptions(), ["build", "a.ms", old], 0);
		assert !r.ok;
		if (!r.ok) { assert r.error == `'${old}' is gone: memory management is --mm=drc|manual|none, and drc always collects cycles`; }
	}
}

test "an unknown flag outside run is an error" {
	const opts = newCliOptions();
	const r = applyArgs(opts, ["build", "cli.ms", "--foo"], 0);
	assert !r.ok;
	if (!r.ok) { assert r.error == "unknown option '--foo'"; }
}

test "an argument after the file is an error for a command that takes one file" {
	const opts = newCliOptions();
	const r = applyArgs(opts, ["build", "a.ms", "--os=solana", " --danger"], 0);
	assert !r.ok;
	if (!r.ok) { assert r.error == "unexpected argument ' --danger' after a.ms: msc build takes one file"; }
	assert opts.mode != MODE_DANGER;
	for (const command of ["build", "test", "check"]) {
		assert !applyArgs(newCliOptions(), [command, "a.ms", "b.ms"], 0).ok;
		assert !applyArgs(newCliOptions(), ["--release", command, "a.ms", "--danger", "b.ms"], 0).ok;
	}
}

test "fmt takes several paths and the paths it leaves out" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["fmt", "--check", "src", "build.ms", "--exclude", "src/vendor", "--exclude=out"], 0).ok;
	assert opts.inputFile == "src" && opts.extraArgs.join("|") == "build.ms";
	assert opts.fmtCheck && opts.fmtExcludes.join("|") == "src/vendor|out";
	for (const args of [["fmt", "src", "--exclude"], ["fmt", "src", "--exclude="]]) assert !applyArgs(newCliOptions(), args, 0).ok;
}

test "--danger is an error on --os=solana whichever order the flags come in" {
	assert !applyArgs(newCliOptions(), ["build", "a.ms", "--os=solana", "--danger"], 0).ok;
	assert !applyArgs(newCliOptions(), ["build", "a.ms", "--danger", "--os=solana"], 0).ok;
	assert applyArgs(newCliOptions(), ["build", "a.ms", "--os=solana", "--release"], 0).ok;
	assert applyArgs(newCliOptions(), ["build", "a.ms", "--os=bare", "--danger"], 0).ok;
}

function refusal(args: string[]): string {
	const parsed = applyArgs(newCliOptions(), args, 0);
	return parsed.ok ? "" : parsed.error;
}

test "a package command takes the arguments docs/PACKAGE.md lists" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["add", "pkg", "--dev"], 0).ok;
	assert opts.extraArgs.length == 1 && opts.extraArgs[0] == "--dev";
	for (const args of [
		["add", "a", "-D"], ["remove", "-g", "a"], ["remove", "a", "--global"],
		["install"], ["install", "-g"], ["install", "-g", "a"],
		["publish", "--dry-run"], ["--dry-run", "publish"], ["login"], ["logout"],
		["whoami", "--json"], ["org", "role", "acme", "son", "admin"],
	]) {
		assert refusal(args) == "", args.join(" ");
	}
}

test "a package command refuses an argument it would drop, naming it" {
	assert refusal(["install", "foo"]) == "unexpected argument 'foo': msc install takes no package; msc add <spec> adds one to the project, msc install -g <spec> installs one globally";
	assert refusal(["install", "-g", "a", "b"]) == "unexpected argument 'b': msc install takes one package specifier after -g";
	assert refusal(["remove", "a", "b"]) == "unexpected argument 'b': msc remove takes one package name";
	assert refusal(["add", "a", "b"]) == "unexpected argument 'b': msc add takes one package specifier";
	for (const command of ["publish", "login", "logout", "whoami"]) {
		assert refusal([command, "x"]) == `unexpected argument 'x': msc ${command} takes no argument`;
	}
	assert refusal(["add", "-g", "a"]) == "unknown option '-g' for msc add";
	assert refusal(["install", "--frozen"]) == "unknown option '--frozen' for msc install";
	assert refusal(["org", "list", "--json"]) == "unknown option '--json' for msc org";
	assert refusal(["add", "--dry-run", "a"]) == "msc add has no dry run; drop --dry-run";
}

test "update is no command, so it takes no package option or argument" {
	assert refusal(["update", "--latest"]) == "unknown option '--latest'";
	assert refusal(["update", "a", "b"]) != "";
}

test "a refused --target, --app, --tests-shard, --lto or --emit-jobs is an error result, before or after a run's file" {
	const refused: string[][] = [
		["--target=x", "unknown target 'x'. Valid: c, js, raiser"],
		["--app=x", "unknown --app mode 'x'. Valid: console, lib, staticlib"],
		["--tests-shard=2/2", "--tests-shard wants <index>/<count> with 0 <= index < count, got '2/2'"],
		["--lto=x", "unknown --lto strategy 'x'. Valid: off, thin, full"],
		["--emit-jobs=0", "--emit-jobs=0: --emit-jobs takes a whole number of emission workers from 1 to 2147483647"],
	];
	for (const pair of refused) {
		assert refusal(["build", pair[0], "a.ms"]) == pair[1], pair[0];
		assert refusal(["run", "a.ms", pair[0]]) == pair[1], pair[0];
	}
}

test "a numeric flag takes the whole numbers its consumer holds and refuses any other value, naming the flag and the value" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["build", "a.ms", "--max-vm-iterations=4000000000"], 0).ok;
	assert opts.vmIterations == 4000000000;
	assert applyArgs(opts, ["build", "a.ms", "--max-vm-iterations=9223372036854775807"], 0).ok;
	assert opts.vmIterations == 9223372036854775807;
	assert applyArgs(opts, ["build", "a.ms", "--error-max=0", "--emit-jobs=2147483647", "--seed=7", "--debounce=0", "-j3"], 0).ok;
	assert opts.errorMax == 0 && opts.emitJobs == 2147483647 && opts.graphSeed == 7 && opts.debounceMs == 0 && opts.graphJobs == 3;
	for (const flag of ["--max-vm-iterations=", "--error-max=", "--emit-jobs=", "--seed=", "--debounce=", "-j"]) {
		for (const bad of ["abc", "-1", "+1", " 1", "1x", "01", "99999999999999999999"]) {
			assert refusal(["build", "a.ms", flag + bad]).startsWith(`${flag}${bad}: `), flag + bad;
		}
	}
	for (const bad of ["--max-vm-iterations=", "--error-max=", "--emit-jobs=", "--seed=", "--debounce="]) {
		assert refusal(["build", "a.ms", bad]).startsWith(`${bad}: `), bad;
	}
	assert refusal(["build", "a.ms", "--max-vm-iterations=0"]) == "--max-vm-iterations=0: --max-vm-iterations takes a whole number of loop back-edges from 1 to 9223372036854775807";
	assert refusal(["build", "a.ms", "--max-vm-iterations=9223372036854775808"]) != "";
	assert refusal(["build", "a.ms", "--error-max=2147483648"]) == "--error-max=2147483648: --error-max takes a whole number of errors from 0 to 2147483647";
	assert refusal(["build", "a.ms", "--emit-jobs=0"]) != "" && refusal(["build", "a.ms", "--seed=0"]) != "" && refusal(["build", "a.ms", "-j0"]) != "";
	assert parseSize("8000000000") == 8000000000;
	assert parseSize("99999999999999999999") == -1;
}

const HIDDEN_OPTIONS = ["--via-chunks", "--via-artifact", "--watch-replay", "--wasm-half", "--emit-jobs", "--gc"];

function parsedOptions(parser: string): string[] {
	const names: string[] = [];
	for (const opener of ['arg == "', 'arg.startsWith("']) {
		let at = parser.indexOf(opener);
		while (at >= 0) {
			const start = at + opener.length;
			const spelled = parser.slice(start, parser.indexOf('"', start));
			let end = 1;
			while (end < spelled.length && spelled.charAt(end) != "=" && spelled.charAt(end) != ":") end += 1;
			const name = spelled.slice(0, end);
			if (name.length > 1 && name != "--" && !names.includes(name)) names.push(name);
			at = parser.indexOf(opener, start);
		}
	}
	return names;
}

function namedIn(help: string, name: string): boolean {
	let at = help.indexOf(name);
	while (at >= 0) {
		const before = at == 0 ? "" : help.charAt(at - 1);
		const after = at + name.length < help.length ? help.charAt(at + name.length) : "";
		const continues = after != "" && (after == "-" || after == "_" || after.toLowerCase() != after.toUpperCase() || (after >= "0" && after <= "9"));
		if (before != "-" && !continues) return true;
		at = help.indexOf(name, at + 1);
	}
	return false;
}

test "the help names every option applyArgs parses, but the hidden ones" {
	const source = try readFile("src/compiler/options.ms") catch "";
	const help = try readFile("src/compiler/usage.ms") catch "";
	const parser = source.slice(source.indexOf("export function applyArgs("), source.indexOf("export function testsShardOf("));
	assert parser != "" && help != "";
	const missing = parsedOptions(parser).filter((name: string): boolean =>
		!HIDDEN_OPTIONS.includes(name) && !namedIn(help, name.startsWith("-fno-") ? `-f${name.slice(5, name.length)}` : name));
	assert missing.length == 0, missing.join(" ");
}

test "x forwards everything after the tool name, flags included" {
	const opts = parseForTest(["x", "tool", "--foo", "a", "--"]);
	assert opts.inputFile == "tool";
	assert opts.extraArgs.length == 3 && opts.extraArgs[0] == "--foo" && opts.extraArgs[2] == "--";
}

test "an unknown --os target is an error result, not a silent stop" {
	const opts = newCliOptions();
	const r = applyArgs(opts, ["build", "a.ms", "--os=plan9"], 0);
	assert !r.ok;
}

test "--abi picks the libc of a linux target and is refused on every other os" {
	for (const os of ["linux", "windows", "macos", "freebsd", "android", "wasm", "bare"]) {
		for (const abi of ["gnu", "musl"]) {
			const parsed = applyArgs(newCliOptions(), ["build", "a.ms", `--os=${os}`, `--abi=${abi}`], 0);
			assert parsed.ok == (os == "linux");
			if (!parsed.ok) assert parsed.error.contains(`--abi=${abi} is refused with --os=${os}`);
		}
	}
	const unknown = applyArgs(newCliOptions(), ["build", "a.ms", "--os=linux", "--abi=uclibc"], 0);
	assert !unknown.ok && unknown.error.contains("uclibc");
	const opts = newCliOptions();
	assert applyArgs(opts, ["build", "a.ms", "--abi=musl", "--os=linux"], 0).ok && opts.abi == "musl";
	assert newCliOptions().abi == "";
}

test "--wasm-placement takes on or off and refuses anything else" {
	assert newCliOptions().wasmPlacement;
	const off = newCliOptions();
	assert applyArgs(off, ["build", "a.ms", "--target=js", "--wasm-placement=off"], 0).ok;
	assert !off.wasmPlacement;
	const on = newCliOptions();
	assert applyArgs(on, ["build", "a.ms", "--wasm-placement=off", "--wasm-placement=on"], 0).ok;
	assert on.wasmPlacement;
	assert !applyArgs(newCliOptions(), ["build", "a.ms", "--wasm-placement=maybe"], 0).ok;
}

test "cache directory switches accept equals and separate path forms" {
	for (const args of [
		["build", "--cache-dir=local", "--global-cache-dir=shared"],
		["build", "--cache-dir", "local", "--global-cache-dir", "shared"],
	]) {
		const opts = newCliOptions();
		assert applyArgs(opts, args, 0).ok;
		assert opts.cacheDir == "local";
		assert opts.globalCacheDir == "shared";
	}
}

test "cache directory switches refuse missing empty and flag arguments" {
	for (const flag of ["--cache-dir", "--global-cache-dir"]) {
		for (const args of [[flag], [flag + "="], [flag, ""], [flag, "--release"]]) {
			const parsed = applyArgs(newCliOptions(), args, 0);
			assert !parsed.ok;
			if (!parsed.ok) assert parsed.error.startsWith(flag + ":");
		}
		for (const path of ["a\0b", "a\nb", "a\rb", "a\tb"]) {
			assert !applyArgs(newCliOptions(), [flag + "=" + path], 0).ok;
		}
	}
}

test "system integration and search prefix switches are collected in order" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["build", "-fsys=zlib", "-fno-sys=png", "--search-prefix=/opt/a", "--search-prefix", "/opt/b"], 0).ok;
	assert opts.graphSystemLibs.join(",") == "on:zlib,off:png";
	assert opts.graphSearchPrefixes.join(",") == "/opt/a,/opt/b";
	for (const args of [["-fsys="], ["-fno-sys="], ["--search-prefix"], ["--search-prefix="], ["--search-prefix", "--release"]]) assert !applyArgs(newCliOptions(), args, 0).ok;
}

test "sysroot takes a directory in either form and refuses none" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["build", "--sysroot=/opt/root"], 0).ok;
	assert opts.graphSysroot == "/opt/root";
	assert applyArgs(opts, ["--sysroot", "/opt/other"], 0).ok;
	assert opts.graphSysroot == "/opt/other";
	for (const args of [["--sysroot"], ["--sysroot="], ["--sysroot", "--release"]]) assert !applyArgs(newCliOptions(), args, 0).ok;
}

test "emulator switches turn on and off, and --libc-runtimes takes a directory in either form" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["build", "-fqemu", "-fwine", "-fwasmtime", "-fdarling", "--libc-runtimes=/opt/libc"], 0).ok;
	assert opts.graphQemu && opts.graphWine && opts.graphWasmtime && opts.graphDarling && opts.graphLibcRuntimes == "/opt/libc";
	assert applyArgs(opts, ["-fno-qemu", "-fno-wine", "-fno-wasmtime", "-fno-darling", "--libc-runtimes", "/opt/other"], 0).ok;
	assert !opts.graphQemu && !opts.graphWine && !opts.graphWasmtime && !opts.graphDarling && opts.graphLibcRuntimes == "/opt/other";
	for (const args of [["--libc-runtimes"], ["--libc-runtimes="], ["--libc-runtimes", "--release"]]) assert !applyArgs(newCliOptions(), args, 0).ok;
}

test "the last explicit global cache toggle wins" {
	const opts = newCliOptions();
	assert opts.globalCache && !opts.globalCacheExplicit;
	assert applyArgs(opts, ["--no-global-cache", "--global-cache"], 0).ok;
	assert opts.globalCache && opts.globalCacheExplicit;
	assert applyArgs(opts, ["--global-cache", "--no-global-cache"], 0).ok;
	assert !opts.globalCache && opts.globalCacheExplicit;
}

test "the last explicit trimpath toggle wins and is off by default" {
	const opts = newCliOptions();
	assert !opts.trimpath && !opts.trimpathExplicit;
	assert applyArgs(opts, ["--trimpath", "--no-trimpath"], 0).ok;
	assert !opts.trimpath && opts.trimpathExplicit;
	assert applyArgs(opts, ["--trimpath"], 0).ok;
	assert opts.trimpath;
}

test "trimpath takes the command line, then the environment, then build.ms" {
	withCacheEnvironment(() => {
		const saved = env.get("MSC_TRIMPATH");
		const build = defaultBuildSection();
		env.delete("MSC_TRIMPATH");
		const off = newCliOptions();
		assert applyCacheConfig(off, build, "").ok && !off.trimpath;
		build.trimpath = true;
		const manifest = newCliOptions();
		assert applyCacheConfig(manifest, build, "").ok && manifest.trimpath;
		build.trimpath = false;
		env.set("MSC_TRIMPATH", "1");
		const fromEnv = newCliOptions();
		assert applyCacheConfig(fromEnv, build, "").ok && fromEnv.trimpath;
		const cli = newCliOptions();
		assert applyArgs(cli, ["--no-trimpath"], 0).ok;
		assert applyCacheConfig(cli, build, "").ok && !cli.trimpath;
		if (saved == "") env.delete("MSC_TRIMPATH"); else env.set("MSC_TRIMPATH", saved);
	});
}

test "run cache options obey the existing file argument boundary" {
	for (const flag of ["--cache-dir=local", "--global-cache-dir=shared", "--no-global-cache"]) {
		assert !applyArgs(newCliOptions(), ["run", "app.ms", flag], 0).ok;
		const opts = newCliOptions();
		assert applyArgs(opts, ["run", "app.ms", "argument", flag], 0).ok;
		assert opts.extraArgs[1] == flag;
		assert opts.cacheDir == "" && opts.globalCacheDir == "" && opts.globalCache;
	}
	const before = newCliOptions();
	assert applyArgs(before, ["run", "--cache-dir", "local", "app.ms"], 0).ok;
	assert before.cacheDir == "local" && before.inputFile == "app.ms";
}

function withCacheEnvironment(run: () => void): void {
	const names = ["MSC_CACHE_DIR", "MSC_GLOBAL_CACHE_DIR", "MSC_NO_GLOBAL_CACHE"];
	const saved: string[] = [];
	for (const name of names) saved.push(env.get(name));
	try {
		for (const name of names) env.delete(name);
		run();
	} finally {
		for (let i: int32 = 0; i < names.length; i += 1) {
			if (saved[i] == "") env.delete(names[i]);
			else env.set(names[i], saved[i]);
		}
	}
}

test "cache paths use CLI then environment then manifest with their respective bases" {
	withCacheEnvironment(() => {
		const project = normalize(join(cwd(), "out/test/cacheProject"));
		const build = defaultBuildSection();
		build.cacheDir = "manifest/../local";
		build.globalCacheDir = "manifest/../shared";
		const manifest = newCliOptions();
		assert applyCacheConfig(manifest, build, project).ok;
		assert manifest.cacheDir == normalize(join(project, "local"));
		assert manifest.globalCacheDir == normalize(join(project, "shared"));
		env.set("MSC_CACHE_DIR", "environment/../envLocal");
		env.set("MSC_GLOBAL_CACHE_DIR", "environment/../envShared");
		const environment = newCliOptions();
		assert applyCacheConfig(environment, build, project).ok;
		assert environment.cacheDir == normalize(join(cwd(), "envLocal"));
		assert environment.globalCacheDir == normalize(join(cwd(), "envShared"));
		const cli = newCliOptions();
		cli.cacheDir = "command/../cliLocal";
		cli.globalCacheDir = "command/../cliShared";
		assert applyCacheConfig(cli, build, project).ok;
		assert cli.cacheDir == normalize(join(cwd(), "cliLocal"));
		assert cli.globalCacheDir == normalize(join(cwd(), "cliShared"));
		assert env.get("MSC_CACHE_DIR") == "environment/../envLocal";
		assert env.get("MSC_GLOBAL_CACHE_DIR") == "environment/../envShared";
	});
}

test "absolute cache paths stay absolute for every source" {
	withCacheEnvironment(() => {
		const project = normalize(join(cwd(), "out/test/cacheProject"));
		const local = normalize(join(cwd(), "absoluteLocal"));
		const shared = normalize(join(cwd(), "absoluteShared"));
		const build = defaultBuildSection();
		build.cacheDir = local;
		build.globalCacheDir = shared;
		for (let source: int32 = 0; source < 3; source += 1) {
			const opts = newCliOptions();
			if (source == 1) {
				env.set("MSC_CACHE_DIR", local);
				env.set("MSC_GLOBAL_CACHE_DIR", shared);
			}
			if (source == 2) {
				opts.cacheDir = local;
				opts.globalCacheDir = shared;
			}
			assert applyCacheConfig(opts, build, project).ok;
			assert opts.cacheDir == local && opts.globalCacheDir == shared;
		}
	});
}

test "unset and empty environment cache paths preserve provider defaults" {
	withCacheEnvironment(() => {
		for (let source: int32 = 0; source < 2; source += 1) {
			if (source == 1) {
				env.set("MSC_CACHE_DIR", "");
				env.set("MSC_GLOBAL_CACHE_DIR", "");
			}
			const opts = newCliOptions();
			assert applyCacheConfig(opts, defaultBuildSection(), "").ok;
			assert opts.cacheDir == "" && opts.globalCacheDir == "";
			assert opts.globalCache;
		}
	});
}

test "cache path selection does not interpolate tilde or environment references" {
	withCacheEnvironment(() => {
		const opts = newCliOptions();
		opts.cacheDir = "~/local";
		opts.globalCacheDir = "$HOME/shared";
		assert applyCacheConfig(opts, defaultBuildSection(), "").ok;
		assert opts.cacheDir == normalize(join(cwd(), "~/local"));
		assert opts.globalCacheDir == normalize(join(cwd(), "$HOME/shared"));
	});
}

test "global cache sharing policy is independent of every directory source" {
	withCacheEnvironment(() => {
		const build = defaultBuildSection();
		build.globalCacheDir = "manifestShared";
		build.globalCache = false;
		for (let source: int32 = 0; source < 3; source += 1) {
			const opts = newCliOptions();
			if (source == 1) env.set("MSC_GLOBAL_CACHE_DIR", "envShared");
			if (source == 2) opts.globalCacheDir = "cliShared";
			assert applyCacheConfig(opts, build, cwd()).ok;
			assert opts.globalCacheDir != "";
			assert !opts.globalCache;
		}
		const enabled = newCliOptions();
		assert applyArgs(enabled, ["--global-cache"], 0).ok;
		assert applyCacheConfig(enabled, build, cwd()).ok;
		assert enabled.globalCache;
		build.globalCache = true;
		const disabled = newCliOptions();
		assert applyArgs(disabled, ["--no-global-cache"], 0).ok;
		assert applyCacheConfig(disabled, build, cwd()).ok;
		assert !disabled.globalCache;
		env.set("MSC_NO_GLOBAL_CACHE", "1");
		assert applyCacheConfig(enabled, build, cwd()).ok;
		assert !enabled.globalCache && enabled.globalCacheDir != "";
	});
}

test "unsafe selected environment cache paths fail with the variable name" {
	withCacheEnvironment(() => {
		for (const name of ["MSC_CACHE_DIR", "MSC_GLOBAL_CACHE_DIR"]) {
			env.set(name, "unsafe\npath");
			const resolved = applyCacheConfig(newCliOptions(), defaultBuildSection(), "");
			assert !resolved.ok;
			if (!resolved.ok) assert resolved.error.startsWith(name + ":");
			env.delete(name);
		}
	});
}

test "invalid project cache declarations fail even under CLI and environment overrides" {
	withCacheEnvironment(() => {
		const project = normalize(join(cwd(), `out/test/cacheConfig${Date.now()}`));
		try {
			const made = ensureDir(project);
			assert made.ok;
			env.set("MSC_CACHE_DIR", "envLocal");
			env.set("MSC_GLOBAL_CACHE_DIR", "envShared");
			const declarations = ['cacheDir: ""', "globalCacheDir: path", 'globalCache: "no"'];
			for (const declaration of declarations) {
				const written = writeFile(
					join(project, "build.ms"), `const config = { build: { ${declaration} } };`,
				);
				assert written.ok;
				const opts = newCliOptions();
				opts.cacheDir = "cliLocal";
				opts.globalCacheDir = "cliShared";
				assert applyArgs(opts, ["--global-cache"], 0).ok;
				const configured = applyProjectConfig(opts, project);
				assert !configured.ok;
				if (!configured.ok) {
					assert configured.error.startsWith(join(project, "build.ms") + ": build.");
				}
			}
		} finally {
			removeAll(project);
		}
	});
}

test "a relative project root reads its globalImports and projectDir from the working directory" {
	const rel = `out/test/relativeRoot${Date.now()}`;
	const project = normalize(join(cwd(), rel));
	try {
		assert ensureDir(join(project, "src")).ok;
		assert writeFile(join(project, "build.ms"), 'const config = { globalImports: ["./src/prelude"] };').ok;
		const opts = newCliOptions();
		assert applyProjectConfig(opts, rel).ok;
		assert opts.projectRoot == project;
		assert extraGlobalImports().length == 1 && extraGlobalImports()[0] == join(project, "src/prelude");
		assert definedValue(opts.defines, "projectDir") == project;
	} finally {
		setExtraGlobalImports([]);
		removeAll(project);
	}
}

test "a host overlay adds its module passes after build.ms's and its defines under them, and refuses a define msc owns" {
	const project = normalize(join(cwd(), `out/test/overlay${Date.now()}`));
	try {
		assert ensureDir(project).ok;
		assert writeFile(join(project, "build.ms"), 'const config = { globalImports: [{ from: "./pass", modulePass: "tag" }], defines: { shared: "project" } };').ok;
		const opts = newCliOptions();
		const overlay: ProjectOverlay = {
			defines: { keys: ["shared", "refresh"], values: ["host", "true"] },
			modulePasses: [{ from: "./pass", modulePass: "tag" }, { from: "/neon/src/converters", modulePass: "refreshPass" }],
		};
		assert applyProjectConfig(opts, project, overlay).ok;
		assert opts.project.globalImports.join(",") == `${join(project, "pass")},/neon/src/converters`;
		assert opts.project.globalImportOrigins.join(",") == `${join(project, "build.ms")},the host's project overlay`;
		const passes: string[] = [];
		for (const pass of opts.project.modulePasses) passes.push(`${pass.entry}#${pass.macro}`);
		assert passes.join(",") == `${join(project, "pass")}#tag,/neon/src/converters#refreshPass`;
		assert definedValue(opts.defines, "shared") == "project";
		assert definedValue(opts.defines, "refresh") == "true";
		const owned = applyProjectConfig(newCliOptions(), project, { defines: { keys: ["os"], values: ["linux"] } });
		assert !owned.ok;
		if (!owned.ok) assert owned.error.startsWith("the host's project overlay: define 'os'"), owned.error;
	} finally {
		installProjectConfig(newProjectConfig());
		removeAll(project);
	}
}

test "a relative project root still produces absolute manifest cache paths" {
	withCacheEnvironment(() => {
		const build = defaultBuildSection();
		build.cacheDir = "local";
		build.globalCacheDir = "shared";
		const opts = newCliOptions();
		assert applyCacheConfig(opts, build, "out/test/cacheProject").ok;
		assert opts.cacheDir == normalize(join(cwd(), "out/test/cacheProject/local"));
		assert opts.globalCacheDir == normalize(join(cwd(), "out/test/cacheProject/shared"));
	});
}

test "source declaration options retain repeated explicit JS roots" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["build", "main.ms", "--target=js", "--split",
		"--js-entry=base.jms", "--js-entry=other.ms", "--declaration",
		"--declaration-source-root=src"], 0).ok;
	assert opts.jsEntries.length == 2;
	assert opts.jsEntries[0] == "base.jms";
	assert opts.jsEntries[1] == "other.ms";
	assert opts.declarationSourceRoot == "src";
}

test "source declaration options refuse empty path values" {
	assert !applyArgs(newCliOptions(), ["--js-entry="], 0).ok;
	assert !applyArgs(newCliOptions(), ["--declaration-source-root="], 0).ok;
}

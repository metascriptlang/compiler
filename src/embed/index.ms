import { compileRaiser, compileRaiserChunks, runRaiser } from "../compiler/compile";
import { linkRaiserChunks } from "../codegen/raiser/chunks";
import { flowStart, flowStop } from "../compiler/flows";
import { encodeRaiserArtifact, readRaiserArtifact } from "../raiser/artifact";
import { RaiserOpcode } from "../raiser/bytecode";
import { RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS } from "../raiser/fingerprint";
import { LoadError, LoadErrorKind, LoadedArtifact, LoadedRun, runSavedProgram, rerunSavedProgram, swapSavedProgram, spawnSavedRun, leaveSavedProgram, _setRuntimeOsForTests } from "./load";
import { RaiserRegistry } from "../raiser/registry";
import { compileHostRoutines } from "../compiler/meta/hostTable";
import { runtimeHostRoutines } from "../raiser/hostTable";
import { Uint8Array } from "std/core/typed/core";
import { BUILD_STOPPED } from "../compiler/io";
import { CliOptions, ProjectOverlay, Target, applyProjectConfig, newCliOptions, seedOptionDefines, targetOsNamed } from "../compiler/options";
import { DefineTable, defineIdentity, defineSymbol, definedValue, seedProjectDir } from "../compiler/defines";
import { unboundProjectConfig, installedProjectConfig, installProjectConfig } from "../checker/prelude";
import { BuildSession, createBuildSession, heldCounts } from "../compiler/buildSession";
import { CheckSession } from "../checker/orchestrator";
import { ModuleError, ErrorSeverity } from "../module/graph";
import { RaiserModule } from "../raiser/module";
import { RaiserContext } from "../raiser/context";
import { RaiserValue, RaiserValueKind, rcIncref, rcDecref } from "../raiser/value";
import { RaiserHostFn, RaiserHostValue, RaiserPrintSink, boxVoid, unboxString, copyToHost, copyToVm, returnToVm } from "../raiser/marshal";
import { HostCapability, HostRoutines, declareHostRoutine, registerHostFn, routeHostFnThroughSystem, raiseFromHost, createHostRoutines, addHostRoutine, fallBackToProcessRoutines } from "../raiser/hostRegistry";
import { RaiserVM, HostCall, RaiserInPlaceHostFn, registerInPlaceHostFn, addInPlaceHostRoutine, vmCallHeld, vmDumpStack, vmReleaseRun, vmRunDueTimers, vmRunReadyWork, vmNextTimerDelayMs, vmNextTimerDueMs, vmDropPendingWork } from "../raiser/vm";
import { liveCellBlocks } from "../raiser/memory";
import { canonicalRootDir, resolveRuntimeDir } from "../utils/path";
import { System, machineSystem } from "../utils/system";
import { writeFile, ensureDir, removeAll, exists, readDir, isDir, copyFile } from "std/fs";
import { tmpDir } from "std/os";
import { writeStderr } from "std/io";
import { cwd, platform } from "std/process";
import { IoError, notFound } from "std/io/errors";
import { Buffer } from "std/core/buffer";
import { isAbsolute, join } from "std/fs/path";
import { processSymbolCount } from "../checker/symbol";
import { processTypeCount } from "../checker/types";
import { installCompileTimeReadSink } from "../compiler/meta/compileTimeReads";

export interface Diagnostic {
	file: string;
	line: int32;
	column: int32;
	message: string;
	severity: ErrorSeverity;
}

export interface Evaluation {
	output: string;
	exitCode: int32;
	warnings: Diagnostic[];
	inputs: string[];   // every file the build read: the entry, its imports, package and std files, and compile-time reads
}

// The stream a guest line went to: `console.log` writes Out, `console.error` and `console.warn` write Err.
export enum PrintStream {
	Out,
	Err,
}

export type PrintSink = (text: string, stream: PrintStream) => void;

export interface Interpreter {
	opts: CliOptions;
	session: BuildSession;
	run: RaiserContext | null;
	output: string[];
	system: System | null;
	routines: HostRoutines;
	artifact: LoadedArtifact | null;   // the saved program loadProgram or reloadProgram ran last
	registry: RaiserRegistry | null;   // its symbols, which an in-place reload keeps
	printSink?: PrintSink;   // each line the guest prints, as it prints it, in every later call, timer and reload; while set, no output keeps the line and Err lines leave stderr alone
	hearing: HostHearing;
	inputs: string[];   // the files the last evalModule or saveProgram read
	savers: HashMap<string, Interpreter>;   // by OS: the interpreter that compiles a program saved for another OS, kept so the next save there is warm
	stopRequested?: () => boolean;   // read at each module boundary of a build; true ends it with STOPPED_AT_REQUEST and keeps the session for the next build
}

export const STOPPED_AT_REQUEST = "the build stopped because the host asked it to";
export const SESSION_REPLACED = "the build session was replaced after an internal error, so the next build compiles cold";

interface StopHeard {
	asked: boolean;
}

interface HostHearing {
	sink: PrintSink | null;
}

export interface Reload {
	output: string[];
	reloaded: string[];   // the chunks this reload read and checked; the others came from the running program
	reset: string[];      // module variables an in-place reload gave new storage because their type changed
}

export interface Routine {
	name: string;
	mod: RaiserModule;
	funcIdx: int32;
	arity: int32;
}

export { RaiserValue, RaiserValueKind } from "../raiser/value";
export { LoadError, LoadErrorKind } from "./load";
export { System, machineSystem } from "../utils/system";
export {
	RaiserVM,
	HostCall,
	RaiserInPlaceHostFn,
	hostArgCount,
	hostArgInt,
	hostArgFloat,
	hostArgBool,
	hostArgString,
	hostArg,
	hostReturnInt,
	hostReturnFloat,
	hostReturnBool,
	hostReturnString,
	hostReturn,
	HostPromise,
	hostPromise,
	hostPromiseValue,
	resolveHostPromise,
	rejectHostPromise,
} from "../raiser/vm";
export {
	RaiserHostFn,
	RaiserHostValue,
	RaiserPrintSink,
	boxInt,
	boxFloat,
	boxString,
	boxBool,
	boxVoid,
	unboxInt,
	unboxFloat,
	unboxString,
	unboxBool,
	hostValue,
	hostString,
	hostObject,
	hostArray,
	field,
	length,
	at,
	text,
} from "../raiser/marshal";

function insideRoot(path: string, roots: string[]): boolean {
	const spelled = path.replaceAll("\\", "/");
	for (const root of roots) {
		if (spelled == root || spelled.startsWith(`${root}/`)) return true;
	}
	return false;
}

function readingRuntimeFromMachine(system: System, runtimeRoots: string[]): System {
	const machine = machineSystem();
	const roots: string[] = [];
	for (const root of runtimeRoots) roots.push(root.replaceAll("\\", "/"));
	const fromMachine = (path: string): boolean => insideRoot(path, roots);
	return {
		readFile: (path: string): Result<string, IoError> => fromMachine(path) ? machine.readFile(path) : system.readFile(path),
		readFileBytes: (path: string): Result<Buffer, IoError> => fromMachine(path) ? machine.readFileBytes(path) : system.readFileBytes(path),
		writeFile: system.writeFile,
		appendFile: system.appendFile,
		exists: (path: string): boolean => fromMachine(path) ? machine.exists(path) : system.exists(path),
		isFile: (path: string): boolean => fromMachine(path) ? machine.isFile(path) : system.isFile(path),
		isDir: (path: string): boolean => fromMachine(path) ? machine.isDir(path) : system.isDir(path),
		isExecutable: (path: string): boolean => fromMachine(path) ? machine.isExecutable(path) : system.isExecutable(path),
		readDir: (path: string): string[] => fromMachine(path) ? machine.readDir(path) : system.readDir(path),
		realpath: (path: string): string => fromMachine(path) ? machine.realpath(path) : system.realpath(path),
		ensureDir: system.ensureDir,
		mkdir: system.mkdir,
		remove: system.remove,
		removeAll: system.removeAll,
		rmdir: system.rmdir,
		rename: system.rename,
		symlink: system.symlink,
		copyFile: system.copyFile,
		fileSize: (path: string): number => fromMachine(path) ? machine.fileSize(path) : system.fileSize(path),
		modifiedTime: (path: string): number => fromMachine(path) ? machine.modifiedTime(path) : system.modifiedTime(path),
		changedTime: (path: string): number => fromMachine(path) ? machine.changedTime(path) : system.changedTime(path),
		changeStamp: (path: string): string => fromMachine(path) ? machine.changeStamp(path) : system.changeStamp(path),
		getEnv: system.getEnv,
		cwd: system.cwd,
		execPath: system.execPath,
	};
}

// Options for a guest compiled for `targetOs` ("" for the OS this runtime was compiled for), keeping the defines `carried` holds beyond the ones msc seeds.
function raiserOptions(system: System | null, targetOs: string = "", carried: DefineTable | null = null): CliOptions {
	const opts = newCliOptions();
	opts.system = system;
	opts.target = Target.Raiser;
	opts.targetExplicit = true;
	opts.targetOs = targetOs != "" ? targetOs : RAISER_RUNTIME_OS;
	if (carried != null) for (const name of carried.names) if (!carried.seeded.includes(name)) defineSymbol(opts.defines, name, definedValue(carried, name));
	seedOptionDefines(opts);
	return opts;
}

// The interpreter that compiles a program saved for `targetOs`: `interp` for its own OS, else the one `interp` keeps for that OS, of the same project
// and with defines that answer for that OS.
function savingFor(interp: Interpreter, targetOs: string): Result<Interpreter, string> {
	if (targetOs == "") return Result.ok(interp);
	const opts = raiserOptions(interp.system, try targetOsNamed(targetOs), interp.opts.defines);
	const os = definedValue(opts.defines, "os");
	if (os == definedValue(interp.opts.defines, "os")) return Result.ok(interp);
	opts.projectRoot = interp.opts.projectRoot;
	opts.runtimeRoot = interp.opts.runtimeRoot;
	opts.resolve = interp.opts.resolve;
	const projectDirDefine = definedValue(interp.opts.defines, "projectDir");
	if (projectDirDefine != "") seedProjectDir(opts.defines, projectDirDefine);
	opts.project = unboundProjectConfig(interp.opts.project);
	const kept = interp.savers.get(os);
	if (kept != null) {
		kept.opts = opts;
		return Result.ok(kept);
	}
	const saver: Interpreter = { opts, session: createBuildSession(true, interp.routines), run: null, output: [], system: interp.system, routines: interp.routines, artifact: null, registry: null, hearing: interp.hearing, inputs: [], savers: new HashMap<string, Interpreter>() };
	interp.savers.set(os, saver);
	return Result.ok(saver);
}

function underStopRequest<T>(interp: Interpreter, requested: (() => boolean) | null, heard: StopHeard, compile: () => T): T {
	const check = interp.session.check;
	check.stopRequested = requested == null ? null : (): boolean => {
		heard.asked = requested();
		return heard.asked;
	};
	try {
		return compile();
	} finally {
		check.stopRequested = null;
	}
}

function endedBuild(interp: Interpreter, file: string, e: Error, heard: StopHeard, diagnostics: Diagnostic[]): void {
	if (e.message == BUILD_STOPPED) {
		if (heard.asked) diagnostics.push(errorAt(file, STOPPED_AT_REQUEST));
		return;
	}
	diagnostics.push(errorAt(file, `internal: ${e.message}`));
	diagnostics.push({ file, line: 0, column: 0, message: SESSION_REPLACED, severity: ErrorSeverity.Warning });
	interp.session = createBuildSession(true, interp.routines);
}

function underGuestConfig<T>(interp: Interpreter, compile: () => T): T {
	const hostProject = installedProjectConfig();
	installProjectConfig(interp.opts.project);
	try {
		return compile();
	} finally {
		installProjectConfig(hostProject);
	}
}

export function createInterpreter(runtimeRoot: string, searchPaths: string[] = [], system: System | null = null): Result<Interpreter, string> {
	if (!exists(join(runtimeRoot, "std/core/system/index.ms"))) {
		return Result.err(`no MetaScript std under ${runtimeRoot}: expected ${runtimeRoot}/std/core/system/index.ms`);
	}
	const opts = raiserOptions(null);
	for (const dir of searchPaths) {
		const present = system != null ? system.isDir(dir) : exists(dir);
		if (!present) return Result.err(`no search path ${dir}: the directory does not exist`);
		opts.resolve.searchPaths.push(dir);
	}
	opts.runtimeRoot = canonicalRootDir(runtimeRoot);
	const sandbox = system != null ? readingRuntimeFromMachine(system, [runtimeRoot, opts.runtimeRoot]) : null;
	opts.system = sandbox;
	const routines = compileHostRoutines(sandbox);
	return Result.ok(hearingStderr({ opts, session: createBuildSession(true, routines), run: null, output: [], system: sandbox, routines, artifact: null, registry: null, hearing: { sink: null }, inputs: [], savers: new HashMap<string, Interpreter>() }));
}

function printingTo(hearing: HostHearing, lines: string[]): RaiserPrintSink {
	return (text: string): void => {
		const sink = hearing.sink;
		if (sink != null) sink(text, PrintStream.Out);
		else lines.push(text);
	};
}

// `console.error` and `console.warn` both reach the host as `msEprintln`.
function hearingStderr(interp: Interpreter): Interpreter {
	const hearing = interp.hearing;
	addHostRoutine(interp.routines, "msEprintln", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const text = unboxString(call, args[0]);
		const sink = hearing.sink;
		if (sink != null) sink(text, PrintStream.Err);
		else writeStderr(`${text}\n`);
		return boxVoid();
	}, "");
	return interp;
}

function asHost<T>(interp: Interpreter, work: () => T): T {
	const hearing = interp.hearing;
	const outer = hearing.sink;
	const sink = interp.printSink;
	hearing.sink = sink != null ? sink : null;
	try {
		return work();
	} finally {
		hearing.sink = outer;
	}
}

function errorAt(file: string, message: string): Diagnostic {
	return { file, line: 0, column: 0, message, severity: ErrorSeverity.Error };
}

export function evalModule(interp: Interpreter, path: string): Result<Evaluation, Diagnostic[]> {
	return asHost(interp, () => evaluate(interp, path));
}

function evaluate(interp: Interpreter, path: string): Result<Evaluation, Diagnostic[]> {
	const diagnostics: Diagnostic[] = [];
	interp.opts.structuredErrorHook = (file: string, e: ModuleError): void => {
		diagnostics.push({ file, line: e.line, column: e.column, message: e.message, severity: e.severity });
	};
	interp.opts.recoverable = true;
	let compiled: RaiserModule | null = null;
	const loaded: string[] = [];
	const reads: string[] = [];
	const heard: StopHeard = { asked: false };
	try {
		compiled = underStopRequest(interp, interp.stopRequested ?? null, heard, (): RaiserModule => readingInputs(reads, (): RaiserModule => underGuestConfig(interp, (): RaiserModule => compileRaiser(path, interp.opts, interp.session, true, false, loaded))));
	} catch (e) {
		endedBuild(interp, path, e, heard, diagnostics);
	}
	interp.opts.recoverable = false;
	interp.opts.structuredErrorHook = null;
	if (compiled == null) return Result.err(diagnostics);

	const lines: string[] = [];
	const ctx = runRaiser(compiled, [path], printingTo(interp.hearing, lines), true, "", true, null, true, interp.routines);
	if (ctx.lastError != "") return Result.err([errorAt(path, `raiser runtime error: ${ctx.lastError}`)]);
	if (ctx.orphanFailures.length > 0) {
		const failures: Diagnostic[] = [];
		for (const msg of ctx.orphanFailures) failures.push(errorAt(path, `unhandled rejection: ${msg}`));
		return Result.err(failures);
	}
	let output = "";
	for (const line of lines) output = output + line + "\n";
	const exitCode = ctx.lastResult.kind == RaiserValueKind.Int ? ctx.lastResult.intVal as int32 : 0;
	interp.run = ctx;
	interp.artifact = null;
	interp.registry = null;
	interp.output = lines;
	interp.inputs = buildInputs(interp, loaded, reads);
	return Result.ok({ output, exitCode, warnings: diagnostics, inputs: interp.inputs });
}

// The program `entryPath` starts, compiled from source for `targetOs` (an `--os=` name; "" for the interpreter's OS) and saved
// as one artifact: a manifest naming that OS, the defines, each module chunk by its SHA-256, the runtime fingerprint and the
// host routines it calls, then the chunks. `loadProgram` takes the bytes back on a runtime compiled for that OS.
export function saveProgram(interp: Interpreter, entryPath: string, targetOs: string = ""): Result<Uint8Array, Diagnostic[]> {
	const saver = savingFor(interp, targetOs);
	if (!saver.ok) return Result.err([errorAt(entryPath, saver.error)]);
	const saved = saveFrom(saver.value, entryPath, interp.stopRequested ?? null);
	interp.inputs = saver.value.inputs;
	return saved;
}

function saveFrom(interp: Interpreter, entryPath: string, stopRequested: (() => boolean) | null): Result<Uint8Array, Diagnostic[]> {
	const diagnostics: Diagnostic[] = [];
	interp.opts.structuredErrorHook = (file: string, e: ModuleError): void => {
		diagnostics.push({ file, line: e.line, column: e.column, message: e.message, severity: e.severity });
	};
	interp.opts.recoverable = true;
	let bytes: uint8[] | null = null;
	const viaChunks = interp.opts.viaChunks;
	const loaded: string[] = [];
	const reads: string[] = [];
	const heard: StopHeard = { asked: false };
	try {
		const built = underStopRequest(interp, stopRequested, heard, () => readingInputs(reads, () => underGuestConfig(interp, () => compileRaiserChunks(entryPath, interp.opts, interp.session, true, loaded))));
		const fLink = flowStart();
		const linked = linkRaiserChunks(built, true);
		flowStop("r.link", fLink);
		for (const e of linked.diagnostics) {
			diagnostics.push({ file: entryPath, line: e.line, column: e.column, message: e.message, severity: e.fatal ? ErrorSeverity.Error : ErrorSeverity.Warning });
		}
		if (linked.nativeDemands.length > 0) diagnostics.push(errorAt(entryPath, `the program builds its own C (${linked.nativeDemands[0].name}), which a saved program cannot carry`));
		const fEncode = flowStart();
		if (!diagnostics.some((d: Diagnostic): boolean => d.severity == ErrorSeverity.Error)) bytes = encodeRaiserArtifact(built.set, RAISER_RUNTIME_FINGERPRINT, definedValue(interp.opts.defines, "os"), defineIdentity(interp.opts.defines), interp.session.raiserBodies);
		flowStop("r.encode", fEncode);
	} catch (e) {
		endedBuild(interp, entryPath, e, heard, diagnostics);
	}
	interp.opts.viaChunks = viaChunks;
	interp.opts.recoverable = false;
	interp.opts.structuredErrorHook = null;
	if (bytes == null) return Result.err(diagnostics);
	interp.inputs = buildInputs(interp, loaded, reads);
	return Result.ok(new Uint8Array(bytes!));
}

function readingInputs<T>(into: string[], compile: () => T): T {
	let outer: ((key: string, isValue: boolean) => void) | null = null;
	outer = installCompileTimeReadSink((key: string, isValue: boolean): void => {
		if (outer != null) outer(key, isValue);
		if (!isValue) into.push(key);
	});
	try {
		return compile();
	} finally {
		installCompileTimeReadSink(outer);
	}
}

function buildInputs(interp: Interpreter, loaded: string[], reads: string[]): string[] {
	const inputs: string[] = [];
	const seen = new HashSet<string>();
	const db = interp.session.check.db;
	const recorded = db != null ? db.externalReads.paths : [];
	for (const paths of [loaded, recorded, reads]) {
		for (const read of paths) {
			const path = isAbsolute(read) ? read : join(cwd(), read);
			if (seen.has(path)) continue;
			seen.add(path);
			inputs.push(path);
		}
	}
	return inputs;
}

function startedRun(loaded: LoadedRun): Result<RaiserContext, LoadError> {
	const run = loaded.run;
	if (run.lastError != "") return Result.err({ kind: LoadErrorKind.Init, message: `raiser runtime error: ${run.lastError}` });
	if (run.orphanFailures.length > 0) return Result.err({ kind: LoadErrorKind.Init, message: `unhandled rejection: ${run.orphanFailures[0]}` });
	return Result.ok(run);
}

function unloadedInterpreter(system: System | null, given: HostRoutine[]): Interpreter {
	const routines = fallBackToProcessRoutines(runtimeHostRoutines(system));
	const made = hearingStderr({ opts: raiserOptions(system), session: createBuildSession(true, routines), run: null, output: [], system, routines, artifact: null, registry: null, hearing: { sink: null }, inputs: [], savers: new HashMap<string, Interpreter>() });
	for (const r of given) implementRoutine(made, r.name, r.routine, r.signature);
	return made;
}

// A program `saveProgram` wrote, checked and run as `evalModule` runs one; `routines` holds the host routines it calls, since its module bodies run before this returns.
// `printSink` hears what its module bodies print, as `Interpreter.printSink` does later.
export function loadProgram(bytes: Uint8Array, system: System | null = null, printSink: PrintSink | null = null, routines: HostRoutine[] = []): Result<Interpreter, LoadError> {
	const made = unloadedInterpreter(system, routines);
	if (printSink != null) made.printSink = printSink;
	return asHost(made, (): Result<Interpreter, LoadError> => {
		const loaded = runSavedProgram(rawBytes(bytes), ["program"], printingTo(made.hearing, made.output), made.routines);
		if (!loaded.ok) return Result.err(loaded.error);
		const run = startedRun(loaded.value);
		if (!run.ok) return Result.err(run.error);
		made.run = run.value;
		made.artifact = loaded.value.artifact;
		made.registry = loaded.value.registry;
		return Result.ok(made);
	});
}

// A changed program for the one `interp` runs, in a fresh VM: its module state starts over. A refusal leaves the running program as it was.
export function reloadProgram(interp: Interpreter, bytes: Uint8Array): Result<Reload, LoadError> {
	if (interp.artifact == null) return Result.err({ kind: LoadErrorKind.Init, message: "the interpreter runs no loaded program; loadProgram starts one" });
	return asHost(interp, (): Result<Reload, LoadError> => {
		const lines: string[] = [];
		const base = interp.registry != null ? interp.registry!.artifact : interp.artifact!;
		const loaded = rerunSavedProgram(rawBytes(bytes), ["program"], base, printingTo(interp.hearing, lines), interp.routines);
		if (!loaded.ok) return Result.err(loaded.error);
		const run = startedRun(loaded.value);
		if (!run.ok) return Result.err(run.error);
		const read = loaded.value.artifact;
		const reloaded: string[] = [];
		for (let i = 0; i < read.ids.length; i += 1) if (read.fresh[i]) reloaded.push(read.ids[i]);
		if (interp.registry != null && interp.run != null) leaveSavedProgram(interp.registry!, interp.run!);
		interp.run = run.value;
		interp.output = lines;
		interp.artifact = read;
		interp.registry = loaded.value.registry;
		return Result.ok({ output: lines, reloaded, reset: [] });
	});
}

export function spawnProgram(interp: Interpreter, printSink: PrintSink | null = null, routines: HostRoutine[] = []): Result<Interpreter, LoadError> {
	if (interp.run == null || interp.registry == null || interp.artifact == null) return Result.err({ kind: LoadErrorKind.Init, message: "the interpreter runs no loaded program; loadProgram starts one" });
	const made = unloadedInterpreter(interp.system, routines);
	if (printSink != null) made.printSink = printSink;
	return asHost(made, (): Result<Interpreter, LoadError> => {
		const from: LoadedRun = { run: interp.run!, artifact: interp.artifact!, registry: interp.registry! };
		const loaded = spawnSavedRun(from, ["program"], printingTo(made.hearing, made.output), made.routines);
		if (!loaded.ok) return Result.err(loaded.error);
		const run = startedRun(loaded.value);
		if (!run.ok) {
			leaveSavedProgram(loaded.value.registry, loaded.value.run);
			return Result.err(run.error);
		}
		made.run = run.value;
		made.artifact = loaded.value.artifact;
		made.registry = loaded.value.registry;
		return Result.ok(made);
	});
}

export function closeInterpreter(interp: Interpreter): void {
	const run = interp.run;
	if (run != null && run.vm != null) {
		vmDropPendingWork(run.vm!);
		if (interp.registry != null) leaveSavedProgram(interp.registry!, run);
	}
	interp.run = null;
}

// A changed program for the one `interp` runs, swapped into its VM in place (docs/HCR.md): module variables keep their
// values, routines already selected or held reach the new code, and `@beforeReload` / `@afterReload` handlers run around
// the swap. A changed class layout or library chunk is refused as needing a restart; a refusal, or a handler or
// initializer that throws, leaves the running program and its state as they were.
export function reloadProgramInPlace(interp: Interpreter, bytes: Uint8Array): Result<Reload, LoadError> {
	if (interp.artifact == null || interp.registry == null || interp.run == null) return Result.err({ kind: LoadErrorKind.Init, message: "the interpreter runs no loaded program; loadProgram starts one" });
	return asHost(interp, (): Result<Reload, LoadError> => {
		const running: LoadedRun = { run: interp.run!, artifact: interp.artifact!, registry: interp.registry! };
		const lines: string[] = [];
		const hearing = interp.hearing;
		const toInterp = printingTo(hearing, interp.output);
		const swapped = swapSavedProgram(rawBytes(bytes), running, (text: string): void => {
			if (hearing.sink == null) lines.push(text);
			toInterp(text);
		});
		if (!swapped.ok) return Result.err(swapped.error);
		interp.artifact = running.artifact;
		return Result.ok({ output: lines, reloaded: swapped.value.reloaded, reset: swapped.value.reset });
	});
}

function rawBytes(bytes: Uint8Array): uint8[] {
	const raw: uint8[] = [];
	for (let i = 0; i < bytes.length; i += 1) raw.push(bytes[i]);
	return raw;
}

export function selectRoutine(interp: Interpreter, name: string): Result<Routine, string> {
	const run = interp.run;
	if (run == null) return Result.err(`no evaluated module to select '${name}' from: no evalModule has succeeded`);
	let found: Routine | null = null;
	for (const exported of run.mod.exports) {
		if (exported.name != name || exported.global >= 0) continue;
		if (found != null) return Result.err(`'${name}' is overloaded in the evaluated module; a host selects only a unique routine`);
		found = { name, mod: run.mod, funcIdx: exported.funcIdx, arity: exported.arity };
	}
	if (found == null) return Result.err(`the evaluated module exports no function '${name}'`);
	return Result.ok(found);
}

function sinkParams(routine: Routine): boolean[] {
	for (const exported of routine.mod.exports) {
		if (exported.funcIdx == routine.funcIdx) return exported.sinks;
	}
	throw new Error(`internal: '${routine.name}' is not an export of its module`);
}

export function callRoutine(interp: Interpreter, routine: Routine, args: RaiserHostValue[]): Result<RaiserHostValue, string> {
	return asHost(interp, () => invoke(interp, routine, args));
}

function invoke(interp: Interpreter, routine: Routine, args: RaiserHostValue[]): Result<RaiserHostValue, string> {
	const run = interp.run;
	if (run == null || run.mod != routine.mod) return Result.err(`'${routine.name}' was selected before the last evalModule; select it again`);
	if (args.length != routine.arity) return Result.err(`'${routine.name}' takes ${routine.arity} argument(s), got ${args.length}`);
	const vm = run.vm!;
	const passed: RaiserValue[] = [];
	try {
		for (const arg of args) passed.push(copyToVm(vm.arrayHeap, vm.objectHeap, arg));
	} catch (e) {
		for (const placed of passed) {
			rcIncref(vm.arrayHeap, vm.objectHeap, placed);
			rcDecref(vm.arrayHeap, vm.objectHeap, placed);
		}
		return Result.err(`argument ${passed.length + 1} of '${routine.name}': ${e.message}`);
	}
	const result = vmCallHeld(vm, routine.funcIdx, passed, sinkParams(routine));
	if (vm.error != "") {
		const failure = `raiser runtime error in '${routine.name}': ${vm.error}\n${vmDumpStack(vm)}`;
		vmReleaseRun(vm);
		return Result.err(failure);
	}
	try {
		const copied = copyToHost(vm.arrayHeap, vm.objectHeap, result);
		vmReleaseRun(vm);
		return Result.ok(copied);
	} catch (e) {
		vmReleaseRun(vm);
		return Result.err(`the result of '${routine.name}': ${e.message}`);
	}
}

// A host call returns once its routine and the promise jobs it queued ran; a timer it armed, or a host promise it
// awaits, waits for the host. The host's loop runs one turn per wake: the guest strands its settled promises woke run,
// the timers already due fire, with the jobs they queue, nothing sleeps,
// and the result is the milliseconds until the next timer is due (-1 when none is armed), for the host's own wait.
export function runDueTimers(interp: Interpreter): Result<number, string> {
	return hostTurn(interp, vmRunDueTimers, "a timer");
}

export function runReadyWork(interp: Interpreter): Result<number, string> {
	return hostTurn(interp, vmRunReadyWork, "a settled promise's continuation");
}

function hostTurn(interp: Interpreter, turn: (vm: RaiserVM) => number, where: string): Result<number, string> {
	const run = interp.run;
	if (run == null || run.vm == null) return Result.err("no evaluated module to run a host turn in: no evalModule has succeeded");
	const vm = run.vm!;
	return asHost(interp, (): Result<number, string> => {
		const next = turn(vm);
		if (vm.error != "") {
			const failure = `raiser runtime error in ${where}: ${vm.error}\n${vmDumpStack(vm)}`;
			vmReleaseRun(vm);
			return Result.err(failure);
		}
		vmReleaseRun(vm);
		return Result.ok(next);
	});
}

// A remount in place: the timers and strands earlier calls left pending never run against the new mount.
// A new evalModule needs no call, because it replaces the whole program and its event loop.
export function dropPendingWork(interp: Interpreter): void {
	const run = interp.run;
	if (run == null || run.vm == null) return;
	vmDropPendingWork(run.vm!);
}

export function nextTimerDelayMs(interp: Interpreter): number {
	const run = interp.run;
	return run == null || run.vm == null ? -1 : vmNextTimerDelayMs(run.vm!);
}

export function nextTimerDueMs(interp: Interpreter): number {
	const run = interp.run;
	return run == null || run.vm == null ? -1 : vmNextTimerDueMs(run.vm!);
}

export function pendingHostPromises(interp: Interpreter): number {
	const run = interp.run;
	return run == null || run.vm == null ? 0 : run.vm!.sched.hostHeld.length;
}

// `signature` is the extern's type as a loaded program records it, `(int32, string) => int32`; a loaded program refuses a routine whose signature differs or was not declared.
// A routine a compile may call and the interpreter running the program implements: plain data, so it copies into a task that compiles.
export interface HostDeclaration {
	name: string;
	signature: string;
}

export interface HostRoutine {
	name: string;
	signature: string;
	routine: RaiserHostFn;
}

// The compile resolves the call and records `signature`; running it in this interpreter, or loading a program that calls it into this interpreter, is refused by name.
export function declareRoutine(interp: Interpreter, name: string, signature: string = ""): void {
	declareHostRoutine(interp.routines, name, signature);
}

// Deprecated: process-wide, and read only by loaded programs; a compile sees a routine only when its interpreter has it, so declare it there with `declareRoutine`. Use `implementRoutine(interp, …)` where the program runs.
export function implementRoutine(nativeName: string, impl: RaiserHostFn, signature: string = ""): void {
	registerHostFn(nativeName, raisingFromHost(impl), HostCapability.Unsafe, signature);
	routeHostFnThroughSystem(nativeName);
}

export function implementRoutine(interp: Interpreter, nativeName: string, impl: RaiserHostFn, signature: string = ""): void {
	addHostRoutine(interp.routines, nativeName, raisingFromHost(impl), signature);
}

// Deprecated: process-wide and read only by loaded programs, as the overload of implementRoutine without an interpreter.
export function implementRoutineInPlace(nativeName: string, impl: RaiserInPlaceHostFn, signature: string = ""): void {
	registerInPlaceHostFn(nativeName, raisingInPlace(impl), HostCapability.Unsafe, signature);
	routeHostFnThroughSystem(nativeName);
}

export function implementRoutineInPlace(interp: Interpreter, nativeName: string, impl: RaiserInPlaceHostFn, signature: string = ""): void {
	addInPlaceHostRoutine(interp.routines, nativeName, raisingInPlace(impl), signature);
}

function raisingFromHost(impl: RaiserHostFn): RaiserHostFn {
	return (call: HostCall, args: RaiserValue[]): RaiserValue => {
		try {
			return impl(call, args);
		} catch (e) {
			raiseFromHost(call, e.message, false);
			return boxVoid();
		}
	};
}

function raisingInPlace(impl: RaiserInPlaceHostFn): RaiserInPlaceHostFn {
	return (call: HostCall): void => {
		try {
			impl(call);
		} catch (e) {
			raiseFromHost(call, e.message, false);
		}
	};
}

export function unboxValue(call: HostCall, v: RaiserValue): RaiserHostValue {
	return copyToHost(call.arrayHeap, call.objectHeap, v);
}

export function boxValue(call: HostCall, v: RaiserHostValue): RaiserValue {
	return returnToVm(call.arrayHeap, call.objectHeap, v);
}

function scratchDir(): string {
	const dir = `out/test/embed.${performance.now()}`;
	ensureDir(dir);
	return dir;
}

function testInterpreter(searchPaths: string[] = []): Interpreter {
	const created = createInterpreter(resolveRuntimeDir(), searchPaths);
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

function outputOf(interp: Interpreter, path: string): string {
	const r = evalModule(interp, path);
	if (r.ok) return r.value.output;
	return `error: ${r.error[0].message}`;
}

test "createInterpreter refuses a root without std" {
	const dir = scratchDir();
	const created = createInterpreter(dir);
	assert !created.ok;
	if (!created.ok) assert created.error.includes("no MetaScript std");
	removeAll(dir);
}

function copyTree(from: string, to: string): void {
	ensureDir(to);
	for (const name of readDir(from)) {
		if (isDir(`${from}/${name}`)) copyTree(`${from}/${name}`, `${to}/${name}`);
		else copyFile(`${from}/${name}`, `${to}/${name}`);
	}
}

test "two interpreters with different runtime roots in one process each compile against their own std, for their own OS and for another" {
	const dir = scratchDir();
	const otherRoot = `${dir}/root`;
	copyTree(`${resolveRuntimeDir()}/std`, `${otherRoot}/std`);
	ensureDir(`${otherRoot}/std/rootMark`);
	writeFile(`${otherRoot}/std/rootMark/index.ms`, `export function rootMark(): string { return "other root"; }\n`);
	writeFile(`${dir}/main.ms`, `import { rootMark } from "std/rootMark";\nconsole.log(rootMark());\n`);
	const own = testInterpreter();
	const otherMade = createInterpreter(otherRoot);
	if (!otherMade.ok) throw new Error(otherMade.error);
	const other = otherMade.value;
	assert outputOf(other, `${dir}/main.ms`) == "other root\n";
	const ownOut = outputOf(own, `${dir}/main.ms`);
	assert ownOut.startsWith("error:") && ownOut.includes("std/rootMark"), ownOut;
	const forIos = saveProgram(other, `${dir}/main.ms`, "ios");
	assert forIos.ok, forIos.ok ? "" : forIos.error[0].message;
	assert !saveProgram(own, `${dir}/main.ms`, "ios").ok;
	removeAll(dir);
}

test "evalModule runs a module that imports a sibling and std" {
	const dir = scratchDir();
	writeFile(`${dir}/config.ms`, `export const config = { fontFamily: ["OperatorMonoLig Nerd Font Mono"], size: 14 };\n`);
	writeFile(`${dir}/main.ms`, `import { config } from "./config";\nconsole.log(JSON.stringify(config));\n`);
	assert outputOf(testInterpreter(), `${dir}/main.ms`) == `{"fontFamily":["OperatorMonoLig Nerd Font Mono"],"size":14}\n`;
	removeAll(dir);
}

test "evalModule takes a value a macro computed" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `import { Node, NodeKind } from "std/meta";\n`
		+ `macro sameTag(): Node { const a: string[] = ["m", "n"]; return { kind: NodeKind.BooleanLiteral, line: 1, column: 1, boolValue: a[0] + a[1] == "mn" }; }\n`
		+ `console.log(\`\${sameTag()}\`);\n`);
	assert outputOf(testInterpreter(), `${dir}/main.ms`) == "true\n";
	removeAll(dir);
}

test "a guest's macros see the raiser backend as its when blocks do, compiled in place and saved then loaded" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `import { Node, NodeKind, define } from "std/meta";\n`
		+ `macro backendAtMacro(): Node { return { kind: NodeKind.StringLiteral, line: 1, column: 1, value: define("backend") }; }\n`
		+ `let atWhen = "";\nwhen (raiser) { atWhen = "raiser"; } else { atWhen = "other"; }\n`
		+ `export function seen(): string { return \`when=\${atWhen} macro=\${backendAtMacro()}\`; }\n`
		+ `console.log(seen());\n`);
	assert outputOf(testInterpreter(), `${dir}/main.ms`) == "when=raiser macro=raiser\n", outputOf(testInterpreter(), `${dir}/main.ms`);
	const loaded = loadProgram(savedBytes(testInterpreter(), `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	assert textCall(loaded.value, "seen") == "when=raiser macro=raiser", textCall(loaded.value, "seen");
	removeAll(dir);
}

test "evalModule returns a type error as a diagnostic and the host keeps running" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `const size: int32 = "big";\nconsole.log(size);\n`);
	const interp = testInterpreter();
	const r = evalModule(interp, `${dir}/main.ms`);
	assert !r.ok;
	if (!r.ok) {
		assert r.error.length == 1;
		assert r.error[0].file.endsWith("/main.ms");
		assert r.error[0].line == 1;
		assert r.error[0].severity == ErrorSeverity.Error;
		assert r.error[0].message.includes("not assignable");
	}
	writeFile(`${dir}/main.ms`, `const size: int32 = 3;\nconsole.log(size);\n`);
	assert outputOf(interp, `${dir}/main.ms`) == "3\n";
	removeAll(dir);
}

test "evalModule reloads an edited import in one interpreter" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `import { size } from "./config";\nconsole.log(size * 2);\n`);
	const interp = testInterpreter();
	writeFile(`${dir}/config.ms`, `export const size: int32 = 7;\n`);
	assert outputOf(interp, `${dir}/main.ms`) == "14\n";
	writeFile(`${dir}/config.ms`, `export const size: int32 = 21;\n`);
	assert outputOf(interp, `${dir}/main.ms`) == "42\n";
	removeAll(dir);
}

test "evalModule recompiles an edited entry whose import has a subclass constructor calling super, at one and two levels" {
	const shapes = [
		`export class Base {\n\tvalue(): int32 { return 0; }\n}\nexport class Sub extends Base {\n\tconstructor() { super(); }\n\tvalue(): int32 { return 7; }\n}\n`,
		`export class Base {\n\tvalue(): int32 { return 0; }\n}\nexport class Mid extends Base {\n\tconstructor() { super(); }\n\tvalue(): int32 { return 3; }\n}\nexport class Sub extends Mid {\n\tconstructor() { super(); }\n\tvalue(): int32 { return 7; }\n}\n`,
	];
	for (const shape of shapes) {
		const dir = scratchDir();
		writeFile(`${dir}/shape.ms`, shape);
		const interp = testInterpreter();
		for (const marker of ["one", "two"]) {
			writeFile(`${dir}/main.ms`, `import { Sub } from "./shape";\nconst made = new Sub();\nconsole.log(\`${marker} \${made.value()}\`);\n`);
			assert outputOf(interp, `${dir}/main.ms`) == `${marker} 7\n`;
		}
		removeAll(dir);
	}
}

test "evalModule reloads an edited macro in an imported module" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `import { flag } from "./flags";\nconsole.log(\`\${flag()}\`);\n`);
	const interp = testInterpreter();
	writeFile(`${dir}/flags.ms`, `import { Node, NodeKind } from "std/meta";\n`
		+ `export macro flag(): Node { return { kind: NodeKind.BooleanLiteral, line: 1, column: 1, boolValue: 1 + 1 == 2 }; }\n`);
	assert outputOf(interp, `${dir}/main.ms`) == "true\n";
	writeFile(`${dir}/flags.ms`, `import { Node, NodeKind } from "std/meta";\n`
		+ `export macro flag(): Node { return { kind: NodeKind.BooleanLiteral, line: 1, column: 1, boolValue: 1 + 1 == 3 }; }\n`);
	assert outputOf(interp, `${dir}/main.ms`) == "false\n";
	removeAll(dir);
}

function subclassEntryOutputs(dir: string, shape: string): string {
	writeFile(`${dir}/shape.ms`, shape);
	const interp = testInterpreter();
	let out = "";
	for (const marker of ["one", "two"]) {
		writeFile(`${dir}/first.ms`, `import { Sub } from "./shape";\nconst made = new Sub();\nconsole.log(\`${marker} \${made.value()}\`);\n`);
		out += outputOf(interp, `${dir}/first.ms`);
	}
	return out;
}

test "a fresh interpreter builds and reloads a macro entry after other interpreters built other entries in the process and were dropped" {
	const dir = scratchDir();
	const shapes = [
		`export class Base {\n\tvalue(): int32 { return 0; }\n}\nexport class Sub extends Base {\n\tconstructor() { super(); }\n\tvalue(): int32 { return 7; }\n}\n`,
		`export class Base {\n\tvalue(): int32 { return 0; }\n}\nexport class Mid extends Base {\n\tconstructor() { super(); }\n\tvalue(): int32 { return 3; }\n}\nexport class Sub extends Mid {\n\tconstructor() { super(); }\n\tvalue(): int32 { return 7; }\n}\n`,
	];
	for (const shape of shapes) assert subclassEntryOutputs(dir, shape) == "one 7\ntwo 7\n";
	writeFile(`${dir}/second.ms`, `import { flag } from "./flags";\nconsole.log(\`\${flag()}\`);\n`);
	const interp = testInterpreter();
	writeFile(`${dir}/flags.ms`, `import { Node, NodeKind } from "std/meta";\n`
		+ `export macro flag(): Node { return { kind: NodeKind.BooleanLiteral, line: 1, column: 1, boolValue: 1 + 1 == 2 }; }\n`);
	assert outputOf(interp, `${dir}/second.ms`) == "true\n";
	writeFile(`${dir}/flags.ms`, `import { Node, NodeKind } from "std/meta";\n`
		+ `export macro flag(): Node { return { kind: NodeKind.BooleanLiteral, line: 1, column: 1, boolValue: 1 + 1 == 3 }; }\n`);
	assert outputOf(interp, `${dir}/second.ms`) == "false\n";
	removeAll(dir);
}

test "evalModule returns a runtime error and an exit code without leaving the host" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `const xs: int32[] = [1];\nconsole.log(xs[5]);\n`);
	const interp = testInterpreter();
	const thrown = evalModule(interp, `${dir}/main.ms`);
	assert !thrown.ok;
	if (!thrown.ok) assert thrown.error[0].message.startsWith("raiser runtime error");
	writeFile(`${dir}/main.ms`, `console.log("bye");\nprocess.exit(3);\n`);
	const exited = evalModule(interp, `${dir}/main.ms`);
	assert exited.ok;
	if (exited.ok) {
		assert exited.value.output == "bye\n";
		assert exited.value.exitCode == 3;
	}
	removeAll(dir);
}

function writePackageShape(dir: string, fontField: string): void {
	ensureDir(`${dir}/pkgs/haro`);
	ensureDir(`${dir}/cfg`);
	ensureDir(`${dir}/run`);
	writeFile(`${dir}/pkgs/haro/index.ms`, `export interface HaroConfig {\n\tfontFamily?: string[];\n\tfontSize?: number;\n}\n`);
	writeFile(`${dir}/pkgs/theme.ms`, `export const accent = "teal";\n`);
	writeFile(`${dir}/cfg/config.ms`, `import { HaroConfig } from "haro";\nexport const config: HaroConfig = { fontFamily: ["Menlo"], ${fontField}: 13 };\n`);
	writeFile(`${dir}/run/main.ms`, `import { config } from "../cfg/config";\nimport { accent } from "theme";\nconsole.log(\`\${JSON.stringify(config)} \${accent}\`);\n`);
}

test "evalModule resolves a bare import in the entry and in a nested module through a search path the host names" {
	const dir = scratchDir();
	writePackageShape(dir, "fontSize");
	const interp = testInterpreter([`${dir}/pkgs`]);
	assert outputOf(interp, `${dir}/run/main.ms`) == `{"fontFamily":["Menlo"],"fontSize":13} teal\n`;
	removeAll(dir);
}

test "a misspelt field of a package's interface comes back with its file, line and column" {
	const dir = scratchDir();
	writePackageShape(dir, "fontSiz");
	const r = evalModule(testInterpreter([`${dir}/pkgs`]), `${dir}/run/main.ms`);
	assert !r.ok;
	if (!r.ok) {
		assert r.error.length == 1;
		assert r.error[0].file.endsWith("/cfg/config.ms");
		assert r.error[0].line == 2;
		assert r.error[0].column > 0;
		assert r.error[0].message.includes("'fontSiz' does not exist in type 'HaroConfig'");
	}
	removeAll(dir);
}

test "a package no search path holds is a diagnostic, and a search path that does not exist is refused" {
	const dir = scratchDir();
	writePackageShape(dir, "fontSize");
	const interp = testInterpreter();
	const r = evalModule(interp, `${dir}/run/main.ms`);
	assert !r.ok;
	if (!r.ok) assert r.error[0].message.includes("Cannot resolve module");
	writeFile(`${dir}/run/main.ms`, `console.log("still here");\n`);
	assert outputOf(interp, `${dir}/run/main.ms`) == "still here\n";
	const missing = createInterpreter(resolveRuntimeDir(), [`${dir}/nowhere`]);
	assert !missing.ok;
	if (!missing.ok) assert missing.error.includes("no search path");
	removeAll(dir);
}

function evaluatedInterpreter(path: string, interp: Interpreter = testInterpreter()): Interpreter {
	const r = evalModule(interp, path);
	if (!r.ok) throw new Error(r.error[0].message);
	return interp;
}

function routineOf(interp: Interpreter, name: string): Routine {
	const selected = selectRoutine(interp, name);
	if (!selected.ok) throw new Error(selected.error);
	return selected.value;
}

function intCall(interp: Interpreter, routine: Routine, args: RaiserHostValue[]): number {
	const r = callRoutine(interp, routine, args);
	if (!r.ok) throw new Error(r.error);
	return unboxInt(r.value.root);
}

test "callRoutine calls an exported function again and again over the module's state" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `let total: int32 = 100;\nexport function add(n: int32): int32 { total += n; return total; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const add = routineOf(interp, "add");
	assert intCall(interp, add, [hostValue(boxInt(2))]) == 102;
	assert intCall(interp, add, [hostValue(boxInt(3))]) == 105;
	for (let i = 0; i < 1000; i += 1) intCall(interp, add, [hostValue(boxInt(1))]);
	assert intCall(interp, add, [hostValue(boxInt(0))]) == 1105;
	removeAll(dir);
}

test "a routine that arms a timer keeps its locals after an earlier call's timer ran" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `class Box { v: int32 = 7; }\n`
		+ `export function arm(): void { setTimeout((): void => {}, 0); }\n`
		+ `export function use(): int32 { const b = new Box(); setTimeout((): void => {}, 0); return b.v; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const armed = callRoutine(interp, routineOf(interp, "arm"), []);
	if (!armed.ok) throw new Error(armed.error);
	assert intCall(interp, routineOf(interp, "use"), []) == 7;
	assert intCall(interp, routineOf(interp, "use"), []) == 7;
	removeAll(dir);
}

test "a routine that arms a timer keeps a local array after its own earlier call's timer ran" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `export function count(): int32 { const xs: int32[] = [1, 2, 3]; setTimeout((): void => {}, 0); return xs.length as int32; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const count = routineOf(interp, "count");
	assert intCall(interp, count, []) == 3;
	assert intCall(interp, count, []) == 3;
	removeAll(dir);
}

const TIMER_GUEST = `let fired: int32 = 0;\nlet micro: int32 = 0;\nlet pending: int32 = -1;\n`
	+ `export function arm(ms: int32): void { const step: int32 = 2; setTimeout((): void => { fired += step; }, ms); }\n`
	+ `export function armMicro(): void { Promise.resolve(0).then((v: int32): void => { micro += 1; }); }\n`
	+ `export function armCancelled(): void { pending = setTimeout((): void => { fired += 100; }, 30) as int32; }\n`
	+ `export function cancel(): void { clearTimeout(pending); }\n`
	+ `export function armFailing(ms: int32): void { setTimeout((): void => { throw new Error("tick failed"); }, ms); }\n`
	+ `export function firedCount(): int32 { return fired; }\n`
	+ `export function microCount(): int32 { return micro; }\n`;

function waitMs(ms: number): void {
	const until = performance.now() + ms;
	while (performance.now() < until) {}
}

test "a host call returns before a timer it armed is due, with its promise jobs run" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, TIMER_GUEST);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const t0 = performance.now();
	const armed = callRoutine(interp, routineOf(interp, "arm"), [hostValue(boxInt(300))]);
	const took = performance.now() - t0;
	if (!armed.ok) throw new Error(armed.error);
	assert took < 150;
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 0;
	const d = nextTimerDelayMs(interp);
	assert d > 100 && d <= 300;
	const m = callRoutine(interp, routineOf(interp, "armMicro"), []);
	if (!m.ok) throw new Error(m.error);
	assert intCall(interp, routineOf(interp, "microCount"), []) == 1;
	removeAll(dir);
}

test "a host turn fires a due timer once, with the closure it captured, across later calls" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, TIMER_GUEST);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const armed = callRoutine(interp, routineOf(interp, "arm"), [hostValue(boxInt(20))]);
	if (!armed.ok) throw new Error(armed.error);
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 0;
	const early = runDueTimers(interp);
	if (!early.ok) throw new Error(early.error);
	assert early.value >= 0;
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 0;
	waitMs(30);
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert turn.value == -1;
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 2;
	const again = runDueTimers(interp);
	if (!again.ok) throw new Error(again.error);
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 2;
	removeAll(dir);
}

const PRINTING_GUEST = `console.log("ready");\n`
	+ `export function poke(): void { console.log("a"); setTimeout((): void => { console.log("b"); }, 10); }\n`;

test "a host reads each line its guest prints, in a later call and a timer, and another interpreter reads none of them" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, PRINTING_GUEST);
	const heard: string[] = [];
	const interp = testInterpreter();
	interp.printSink = (text: string): void => { heard.push(text); };
	const evaluated = evalModule(interp, `${dir}/main.ms`);
	assert evaluated.ok && evaluated.value.output == "";
	const overheard: string[] = [];
	const bystander = testInterpreter();
	bystander.printSink = (text: string): void => { overheard.push(text); };
	assert evalModule(bystander, `${dir}/main.ms`).ok;
	const poked = callRoutine(interp, routineOf(interp, "poke"), []);
	if (!poked.ok) throw new Error(poked.error);
	assert heard.join("|") == "ready|a", heard.join("|");
	waitMs(20);
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert heard.join("|") == "ready|a|b", heard.join("|");
	assert overheard.join("|") == "ready", overheard.join("|");
	removeAll(dir);
}

test "a later host call cancels a pending timer an earlier call armed" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, TIMER_GUEST);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const armed = callRoutine(interp, routineOf(interp, "armCancelled"), []);
	if (!armed.ok) throw new Error(armed.error);
	const cancelled = callRoutine(interp, routineOf(interp, "cancel"), []);
	if (!cancelled.ok) throw new Error(cancelled.error);
	assert nextTimerDelayMs(interp) == -1;
	waitMs(40);
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 0;
	removeAll(dir);
}

test "a timer that throws ends its turn with the error and the timers still due run on the next turn" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, TIMER_GUEST);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const failing = callRoutine(interp, routineOf(interp, "armFailing"), [hostValue(boxInt(5))]);
	if (!failing.ok) throw new Error(failing.error);
	const armed = callRoutine(interp, routineOf(interp, "arm"), [hostValue(boxInt(10))]);
	if (!armed.ok) throw new Error(armed.error);
	waitMs(20);
	const first = runDueTimers(interp);
	assert !first.ok && first.error.indexOf("tick failed") >= 0;
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 0;
	const second = runDueTimers(interp);
	if (!second.ok) throw new Error(second.error);
	assert second.value == -1;
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 2;
	removeAll(dir);
}

test "dropping pending work leaves no timer of an earlier mount to run" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, TIMER_GUEST);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const armed = callRoutine(interp, routineOf(interp, "arm"), [hostValue(boxInt(5))]);
	if (!armed.ok) throw new Error(armed.error);
	dropPendingWork(interp);
	assert nextTimerDelayMs(interp) == -1;
	waitMs(10);
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 0;
	const rearmed = callRoutine(interp, routineOf(interp, "arm"), [hostValue(boxInt(5))]);
	if (!rearmed.ok) throw new Error(rearmed.error);
	waitMs(10);
	const after = runDueTimers(interp);
	if (!after.ok) throw new Error(after.error);
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 2;
	removeAll(dir);
}

test "a new evalModule leaves no timer of the program it replaces" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, TIMER_GUEST);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const armed = callRoutine(interp, routineOf(interp, "arm"), [hostValue(boxInt(5))]);
	if (!armed.ok) throw new Error(armed.error);
	const again = evalModule(interp, `${dir}/main.ms`);
	if (!again.ok) throw new Error(again.error[0].message);
	assert nextTimerDelayMs(interp) == -1;
	waitMs(10);
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert intCall(interp, routineOf(interp, "firedCount"), []) == 0;
	removeAll(dir);
}

test "callRoutine passes floats and strings and returns them" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `export function step(x: number, dt: number): number { return x + 2.5 * dt; }\n`
		+ `export function greet(who: string): string { return \`hi \${who}\`; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const step = callRoutine(interp, routineOf(interp, "step"), [hostValue(boxFloat(1.0)), hostValue(boxFloat(0.5))]);
	assert step.ok;
	if (step.ok) assert unboxFloat(step.value.root) == 2.25;
	const greet = callRoutine(interp, routineOf(interp, "greet"), [hostString("haro")]);
	assert greet.ok;
	if (greet.ok) assert greet.value.text() == "hi haro";
	removeAll(dir);
}

import { RaiserHeapKind, handleHeapKind } from "../raiser/value";

test "a string constant a routine returns stays the host's once a new evalModule drops its program" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `export function title(): string { return "kept by the host after its program"; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const kept = callRoutine(interp, routineOf(interp, "title"), []);
	assert kept.ok;
	writeFile(`${dir}/main.ms`, `export function title(): string { return "the next program's own title text"; }\n`);
	assert evalModule(interp, `${dir}/main.ms`).ok;
	assert textCall(interp, "title") == "the next program's own title text";
	if (kept.ok) assert kept.value.text() == "kept by the host after its program" && handleHeapKind(kept.value.root.intVal) == RaiserHeapKind.String;
	removeAll(dir);
}

test "callRoutine returns the JSON of a typed config that spreads an imported theme" {
	const dir = scratchDir();
	writeFile(`${dir}/theme.ms`, `export interface Config { fontSize: int32; background: string; }\nexport const night: Config = { fontSize: 11, background: "#16161e" };\n`);
	writeFile(`${dir}/config.ms`, `import { Config, night } from "./theme";\nexport const config: Config = { ...night, fontSize: 13 };\n`);
	writeFile(`${dir}/main.ms`, `import { config } from "./config";\nexport function configJson(): string { return JSON.stringify(config); }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const got = callRoutine(interp, routineOf(interp, "configJson"), []);
	assert got.ok;
	if (got.ok) assert got.value.text() == `{"fontSize":13,"background":"#16161e"}`, got.value.text();
	removeAll(dir);
}

test "a guest stringifies a tagged struct it built whose arm holds a nullable scalar, through a closure of an interface" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `type HostId = distinct int32;\nenum Kind { Move, Open }\n`
		+ `struct Command = match (kind: Kind) { Kind.Move => { host: HostId, by: int32 }, Kind.Open => { host: HostId | null } };\n`
		+ `interface Surface { run: (command: Command) => string; }\n`
		+ `const surface: Surface = { run: (command: Command): string => JSON.stringify(command) };\n`
		+ `export function opened(): string { return \`\${surface.run({ kind: Kind.Open, host: null })} \${surface.run({ kind: Kind.Open, host: 0 as HostId })}\`; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const got = callRoutine(interp, routineOf(interp, "opened"), []);
	assert got.ok, got.ok ? "" : got.error;
	if (got.ok) assert got.value.text() == `{"kind":"Open","host":null} {"kind":"Open","host":0}`, got.value.text();
	removeAll(dir);
}

test "selectRoutine finds only an exported function of the evaluated module" {
	const dir = scratchDir();
	writeFile(`${dir}/lib.ms`, `export function fromLib(): int32 { return 1; }\n`);
	writeFile(`${dir}/main.ms`, `import { fromLib } from "./lib";\nfunction hidden(): int32 { return fromLib(); }\nexport function shown(): int32 { return hidden(); }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	assert intCall(interp, routineOf(interp, "shown"), []) == 1;
	const hidden = selectRoutine(interp, "hidden");
	assert !hidden.ok;
	if (!hidden.ok) assert hidden.error.includes("exports no function 'hidden'");
	assert !selectRoutine(interp, "fromLib").ok;
	removeAll(dir);
}

test "selectRoutine finds a function the evaluated module re-exports" {
	const dir = scratchDir();
	writeFile(`${dir}/user.ms`, `export function onKey(code: int32): int32 { return code + 1; }\n`);
	writeFile(`${dir}/named.ms`, `export { onKey } from "./user";\nexport function own(): int32 { return 7; }\n`);
	writeFile(`${dir}/star.ms`, `export * from "./user";\n`);
	writeFile(`${dir}/renamed.ms`, `export { onKey as press } from "./user";\n`);
	writeFile(`${dir}/chain.ms`, `export * from "./star";\n`);
	for (const entry of ["named", "star", "chain"]) {
		const interp = evaluatedInterpreter(`${dir}/${entry}.ms`);
		assert intCall(interp, routineOf(interp, "onKey"), [hostValue(boxInt(4))]) == 5, entry;
	}
	const renamed = evaluatedInterpreter(`${dir}/renamed.ms`);
	assert intCall(renamed, routineOf(renamed, "press"), [hostValue(boxInt(1))]) == 2;
	assert !selectRoutine(renamed, "onKey").ok;
	removeAll(dir);
}

test "selectRoutine refuses an overloaded name" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `export function f(a: int32): int32 { return a; }\nexport function f(a: string): string { return a; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const f = selectRoutine(interp, "f");
	assert !f.ok;
	if (!f.ok) assert f.error.includes("'f' is overloaded");
	removeAll(dir);
}

test "callRoutine refuses a wrong arity and a routine selected before a reload" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `export function twice(n: int32): int32 { return n * 2; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const twice = routineOf(interp, "twice");
	const wrong = callRoutine(interp, twice, []);
	assert !wrong.ok;
	if (!wrong.ok) assert wrong.error.includes("takes 1 argument(s), got 0");
	writeFile(`${dir}/main.ms`, `export function twice(n: int32): int32 { return n * 3; }\n`);
	assert evalModule(interp, `${dir}/main.ms`).ok;
	const stale = callRoutine(interp, twice, [hostValue(boxInt(5))]);
	assert !stale.ok;
	if (!stale.ok) assert stale.error.includes("select it again");
	assert intCall(interp, routineOf(interp, "twice"), [hostValue(boxInt(5))]) == 15;
	removeAll(dir);
}

test "each build session holds the symbols and types its compiles make, so none outlive a replaced session, after a good and after a failed compile" {
	const dir = scratchDir();
	writeFile(`${dir}/shapes.ms`, `export class Box<T> { items: T[] = []; add(x: T): void { this.items.push(x); } }\n`);
	writeFile(`${dir}/main.ms`, `import { Box } from "./shapes";\nconst b = new Box<string>();\nb.add("a");\nconsole.log(b.items.length);\n`);
	assert outputOf(testInterpreter(), `${dir}/main.ms`) == "1\n";
	const symbols = processSymbolCount();
	const types = processTypeCount();
	const good = testInterpreter();
	assert outputOf(good, `${dir}/main.ms`) == "1\n";
	assert good.session.arena.symbols.length > 0 && good.session.arena.types.types.length > 0;
	writeFile(`${dir}/main.ms`, `import { Box } from "./shapes";\nconst b = new Box<string>();\nb.add(1);\n`);
	const failed = testInterpreter();
	assert !evalModule(failed, `${dir}/main.ms`).ok;
	assert heldCounts(failed.session)[4] > 0;
	writeFile(`${dir}/main.ms`, `import { Box } from "./shapes";\nconst b = new Box<int32>();\nb.add(2);\nconsole.log(b.items[0]);\n`);
	assert outputOf(failed, `${dir}/main.ms`) == "2\n";
	assert outputOf(testInterpreter(), `${dir}/main.ms`) == "2\n";
	assert processSymbolCount() == symbols, `${processSymbolCount() - symbols} symbols outlive their session`;
	assert processTypeCount() == types, `${processTypeCount() - types} types outlive their session`;
	removeAll(dir);
}

test "a failed evalModule keeps the running program and its state" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `let total: int32 = 100;\nexport function add(n: int32): int32 { total += n; return total; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const add = routineOf(interp, "add");
	assert intCall(interp, add, [hostValue(boxInt(1))]) == 101;
	writeFile(`${dir}/main.ms`, `let total: int32 = 100;\nexport function add(n: int32): int32 { total += n; return "typo"; }\n`);
	assert !evalModule(interp, `${dir}/main.ms`).ok;
	assert intCall(interp, add, [hostValue(boxInt(1))]) == 102;
	writeFile(`${dir}/main.ms`, `throw new Error("init refused");\nexport function add(n: int32): int32 { return n; }\n`);
	const thrown = evalModule(interp, `${dir}/main.ms`);
	assert !thrown.ok;
	if (!thrown.ok) assert thrown.error[0].message.includes("init refused");
	assert intCall(interp, add, [hostValue(boxInt(1))]) == 103;
	writeFile(`${dir}/main.ms`, `let total: int32 = 0;\nexport function add(n: int32): int32 { total += n * 10; return total; }\n`);
	assert evalModule(interp, `${dir}/main.ms`).ok;
	const stale = callRoutine(interp, add, [hostValue(boxInt(1))]);
	assert !stale.ok;
	assert intCall(interp, routineOf(interp, "add"), [hostValue(boxInt(1))]) == 10;
	removeAll(dir);
}

test "callRoutine returns a runtime error of the routine and the host keeps calling" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `const xs: int32[] = [1, 2];\nexport function at(i: int32): int32 { return xs[i]; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const at = routineOf(interp, "at");
	const bad = callRoutine(interp, at, [hostValue(boxInt(7))]);
	assert !bad.ok;
	if (!bad.ok) assert bad.error.startsWith("raiser runtime error in 'at'");
	assert intCall(interp, at, [hostValue(boxInt(1))]) == 2;
	removeAll(dir);
}

test "a script calls a function the host implements" {
	const interp = testInterpreter();
	const seen: number[] = [];
	implementRoutine(interp, "embedTest.record", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		seen.push(unboxInt(args[0]));
		return boxVoid();
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function record(n: int32): void from "embedTest.record";\nrecord(1);\nexport function tick(n: int32): void { record(n * 10); }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	const r = callRoutine(interp, routineOf(interp, "tick"), [hostValue(boxInt(4))]);
	assert r.ok;
	assert seen.length == 2;
	assert seen[0] == 1;
	assert seen[1] == 40;
	removeAll(dir);
}

test "a host call, a ref argument and a host call nested in one audit no heap, keep the module's state and leave its heap as they found it" {
	const interp = testInterpreter();
	const nested: Interpreter[] = [];
	implementRoutine(interp, "embedTest.reenter", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const inner = callRoutine(nested[0], routineOf(nested[0], "size"), [hostString(unboxValue(call, args[0]).text())]);
		if (!inner.ok) throw new Error(inner.error);
		return boxInt(unboxInt(inner.value.root) * 10);
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `interface Cell { n: int32; tag: string; }\n`
		+ `const cells: Cell[] = [];\n`
		+ `for (let i: int32 = 0; i < 1000; i += 1) cells.push({ n: i, tag: \`cell \${i}\` });\n`
		+ `let calls: int32 = 0;\n`
		+ `export function noop(): void {}\n`
		+ `export function count(): int32 { calls += 1; return calls; }\n`
		+ `export function size(s: string): int32 { return s.length; }\n`
		+ `extern function reenter(s: string): int32 from "embedTest.reenter";\n`
		+ `export function outer(s: string): int32 { return reenter(s) + cells.length; }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	nested.push(interp);
	const vm = interp.run!.vm!;
	const audits = vm.ledgerAudits;
	assert audits > 0;
	let objects = 0;
	let cells = 0;
	for (let round = 0; round < 100; round += 1) {
		routineValue(interp, "noop", []);
		assert unboxInt(routineValue(interp, "count", []).root) == round + 1;
		assert unboxInt(routineValue(interp, "size", [hostString(`round ${round}`)]).root) == `round ${round}`.length;
		assert unboxInt(routineValue(interp, "outer", [hostString("hey")]).root) == 1030;
		if (round == 0) {
			objects = vm.objectHeap.objects.length;
			cells = liveCellBlocks(vm.arrayHeap.mem).length;
		}
	}
	assert vm.ledgerAudits == audits, `${vm.ledgerAudits - audits} heap audits ran in 400 host calls`;
	assert vm.objectHeap.objects.length == objects;
	assert liveCellBlocks(vm.arrayHeap.mem).length == cells;
	removeAll(dir);
}

test "a host routine that throws raises into the script's catch" {
	const interp = testInterpreter();
	implementRoutine(interp, "embedTest.fail", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		throw new Error("host refused");
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function fail(): void from "embedTest.fail";\nexport function guarded(): string { try { fail(); } catch (e) { return "caught: " + e.message; } return "missed"; }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	const r = callRoutine(interp, routineOf(interp, "guarded"), []);
	assert r.ok, r.ok ? "" : r.error;
	if (r.ok) assert r.value.text() == "caught: host refused";
	removeAll(dir);
}

test "an in-place host routine reads int, float, bool and string arguments where the VM keeps them and writes its result there" {
	const interp = testInterpreter();
	implementRoutineInPlace(interp, "embedTest.mix", (call: HostCall): void => {
		hostReturnString(call, `${hostArgInt(call, 0)} ${hostArgFloat(call, 1)} ${hostArgBool(call, 2)} ${hostArgString(call, 3)} ${hostArgCount(call)}`);
	});
	implementRoutineInPlace(interp, "embedTest.scale", (call: HostCall): void => {
		hostReturnFloat(call, hostArgFloat(call, 0) * (hostArgInt(call, 1) as number));
	});
	implementRoutineInPlace(interp, "embedTest.odd", (call: HostCall): void => {
		hostReturnBool(call, hostArgInt(call, 0) % 2 == 1);
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function mix(n: int64, x: number, b: boolean, s: string): string from "embedTest.mix";\n`
		+ `extern function scale(x: number, k: int32): number from "embedTest.scale";\n`
		+ `extern function odd(n: int32): boolean from "embedTest.odd";\n`
		+ `export function run(n: int32): string { return mix(n * 2, scale(1.5, n), odd(n), "s" + n.toString()); }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	assert routineValue(interp, "run", [hostValue(boxInt(3))]).text() == "6 4.5 true s3 4";
	assert routineValue(interp, "run", [hostValue(boxInt(4))]).text() == "8 6 false s4 4";
	removeAll(dir);
}

test "an in-place host routine that throws raises into the script's catch, and the next call runs" {
	const interp = testInterpreter();
	implementRoutineInPlace(interp, "embedTest.failInPlace", (call: HostCall): void => {
		if (hostArgInt(call, 0) < 0) throw new Error(`in-place refused ${hostArgInt(call, 0)}`);
		hostReturnInt(call, hostArgInt(call, 0) + 1);
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function step(n: int32): int32 from "embedTest.failInPlace";\n`
		+ `export function guarded(n: int32): string { try { return "got " + step(n).toString(); } catch (e) { return "caught: " + e.message; } }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	assert routineValue(interp, "guarded", [hostValue(boxInt(-2))]).text() == "caught: in-place refused -2";
	assert routineValue(interp, "guarded", [hostValue(boxInt(6))]).text() == "got 7";
	removeAll(dir);
}

test "a host routine's throw, uncaught two script frames deep, comes back as Result.err and the host keeps calling" {
	const interp = testInterpreter();
	implementRoutine(interp, "embedTest.failDeep", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		throw new Error("deep refusal");
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function failDeep(): void from "embedTest.failDeep";\nfunction inner(): void { failDeep(); }\nfunction outer(): void { inner(); }\nexport function run(): void { outer(); }\nexport function ok(): int32 { return 7; }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	const bad = callRoutine(interp, routineOf(interp, "run"), []);
	assert !bad.ok;
	if (!bad.ok) assert bad.error.includes("deep refusal"), bad.error;
	assert intCall(interp, routineOf(interp, "ok"), []) == 7;
	removeAll(dir);
}

test "an uncaught throw of the script, of a host routine or of a module's error leaves the heap as it found it" {
	const interp = testInterpreter();
	implementRoutine(interp, "embedTest.refuse", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		throw new Error("host refusal");
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function refuse(): void from "embedTest.refuse";\n`
		+ `const shared = new Error("shared refusal");\n`
		+ `export function hostThrow(): void { refuse(); }\n`
		+ `export function scriptThrow(): void { throw new Error("script refusal"); }\n`
		+ `export function sharedThrow(): void { throw shared; }\n`
		+ `export function sharedMessage(): string { return shared.message; }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	const vm = interp.run!.vm!;
	let objects = 0;
	let cells = 0;
	for (let round = 0; round < 200; round += 1) {
		for (const name of ["hostThrow", "scriptThrow", "sharedThrow"]) {
			const r = callRoutine(interp, routineOf(interp, name), []);
			assert !r.ok, name;
			if (!r.ok) assert r.error.includes("refusal"), r.error;
		}
		if (round == 0) {
			objects = vm.objectHeap.objects.length;
			cells = liveCellBlocks(vm.arrayHeap.mem).length;
		}
	}
	assert vm.objectHeap.objects.length == objects;
	assert liveCellBlocks(vm.arrayHeap.mem).length == cells;
	assert routineValue(interp, "sharedMessage", []).text() == "shared refusal";
	removeAll(dir);
}

test "a routine that keeps a struct the host passed holds it after the call, and the host's copy is released" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `export interface Key { code: string; mods: int32; }\n`
		+ `let kept: Key = { code: "none", mods: 0 };\n`
		+ `export function keep(e: Key): void { kept = e; }\n`
		+ `export function keptCode(): string { return kept.code; }\n`);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	routineValue(interp, "keep", [keyEvent("KeyA", 2)]);
	routineValue(interp, "keep", [keyEvent("KeyB", 0)]);
	assert routineValue(interp, "keptCode", []).text() == "KeyB";
	const vm = interp.run!.vm!;
	const objects = vm.objectHeap.objects.length;
	const cells = liveCellBlocks(vm.arrayHeap.mem).length;
	for (let i = 0; i < 500; i += 1) routineValue(interp, "keep", [keyEvent(`Key${i}`, i)]);
	assert routineValue(interp, "keptCode", []).text() == "Key499";
	assert vm.objectHeap.objects.length == objects;
	assert liveCellBlocks(vm.arrayHeap.mem).length == cells;
	removeAll(dir);
}

function routineValue(interp: Interpreter, name: string, args: RaiserHostValue[]): RaiserHostValue {
	const r = callRoutine(interp, routineOf(interp, name), args);
	if (!r.ok) throw new Error(r.error);
	return r.value;
}

function keyEvent(code: string, mods: number): RaiserHostValue {
	return hostObject(["code", "mods"], [hostString(code), hostValue(boxInt(mods))]);
}

const HARO_SCRIPT = `export interface Bind { keys: string; text: string; }\n`
	+ `export interface HaroConfig { fontFamily: string[]; fontSize?: number; mode?: "alt" | "~alt"; binds: Bind[]; }\n`
	+ `export const config: HaroConfig = { fontFamily: ["Operator Mono", "Menlo"], mode: "alt", `
	+ `binds: [{ keys: "ctrl+a", text: "home" }, { keys: "ctrl+e", text: "end" }] };\n`
	+ `export function current(): HaroConfig { return config; }\n`
	+ `export function onKey(e: { code: string; mods: int32 }): { handled: boolean; send: string } {\n`
	+ `\treturn { handled: e.mods == 2, send: \`\${e.code}:\${e.mods}\` };\n}\n`;

test "callRoutine returns a struct whose array of structs, absent optional and literal-union field the host reads" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, HARO_SCRIPT);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const config = routineValue(interp, "current", []);
	const fonts = config.field("fontFamily");
	assert fonts.length() == 2;
	assert fonts.at(1).text() == "Menlo";
	assert config.field("fontSize").root.kind == RaiserValueKind.Nil;
	assert config.field("mode").text() == "alt";
	const binds = config.field("binds");
	assert binds.length() == 2;
	assert binds.at(1).field("keys").text() == "ctrl+e";
	assert binds.at(1).field("text").text() == "end";
	removeAll(dir);
}

test "callRoutine passes a struct the host built and the struct it returns outlives the next call" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, HARO_SCRIPT);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	const key = keyEvent("KeyA", 2);
	const first = routineValue(interp, "onKey", [key]);
	assert unboxBool(first.field("handled").root);
	assert first.field("send").text() == "KeyA:2";
	const second = routineValue(interp, "onKey", [keyEvent("KeyB", 0)]);
	assert !unboxBool(second.field("handled").root);
	assert first.field("send").text() == "KeyA:2";
	assert routineValue(interp, "onKey", [key]).field("send").text() == "KeyA:2";
	const vm = interp.run!.vm!;
	const objects = vm.objectHeap.objects.length;
	const arrays = liveCellBlocks(vm.arrayHeap.mem).length;
	for (let i = 0; i < 2000; i += 1) {
		routineValue(interp, "onKey", [key]);
		routineValue(interp, "current", []);
	}
	assert vm.objectHeap.objects.length == objects;
	assert liveCellBlocks(vm.arrayHeap.mem).length == arrays;
	removeAll(dir);
}

function memorySystem(files: Map<string, string>, home: string): System {
	const holds = (path: string): boolean => files.has(path);
	const holdsDir = (path: string): boolean => {
		for (const key of files.keys()) if (key.startsWith(`${path}/`)) return true;
		return false;
	};
	const refused = (path: string): Result<void, IoError> => Result.err(notFound(path));
	return {
		readFile: (path: string): Result<string, IoError> => holds(path) ? Result.ok(files.get(path)!) : Result.err(notFound(path)),
		readFileBytes: (path: string): Result<Buffer, IoError> => Result.err(notFound(path)),
		writeFile: (path: string, content: string): Result<void, IoError> => { files.set(path, content); return Result.ok(null); },
		appendFile: (path: string, content: string): Result<void, IoError> => refused(path),
		exists: (path: string): boolean => holds(path) || holdsDir(path),
		isFile: holds,
		isDir: holdsDir,
		isExecutable: (path: string): boolean => false,
		readDir: (path: string): string[] => [],
		realpath: (path: string): string => holds(path) || holdsDir(path) ? path : "",
		ensureDir: refused,
		mkdir: refused,
		remove: refused,
		removeAll: refused,
		rmdir: refused,
		rename: (oldPath: string, newPath: string): Result<void, IoError> => refused(oldPath),
		symlink: (target: string, path: string): Result<void, IoError> => refused(path),
		copyFile: (src: string, dst: string): Result<void, IoError> => refused(src),
		fileSize: (path: string): number => holds(path) ? files.get(path)!.length : -1,
		modifiedTime: (path: string): number => 0,
		changedTime: (path: string): number => 0,
		changeStamp: (path: string): string => holds(path) ? files.get(path)! : "",
		getEnv: (name: string): string => name == "HOME" ? home : "",
		cwd: (): string => "/virtual/app",
		execPath: (): string => "/virtual/bin/editor",
	};
}

function stringCall(interp: Interpreter, name: string): string {
	const r = callRoutine(interp, routineOf(interp, name), []);
	if (!r.ok) return `error: ${r.error}`;
	return r.value.text();
}

const VIRTUAL_MAIN = `import { twice } from "./lib";
import { readFile, readLines } from "std/fs";
import { env } from "std/process";
const atCompile = @comptime { return readFile("/virtual/app/data.txt").ok ? "compile-read" : "compile-none"; };
export function note(): string { const r = readFile("/virtual/app/data.txt"); return r.ok ? r.value : "missing"; }
export function home(): string { return env.get("HOME"); }
export function seen(): string { return atCompile; }
export function doubled(n: int32): int32 { return twice(n); }
export function lines(): string { const r = readLines("/virtual/app/data.txt"); return r.ok ? "read lines" : "no lines"; }
`;

test "an interpreter given a system compiles an import only that system holds, and its program and macros read that system" {
	const files = new Map<string, string>();
	files.set("/virtual/app/main.ms", VIRTUAL_MAIN);
	files.set("/virtual/app/lib.ms", `export function twice(n: int32): int32 { return n * 2; }\n`);
	files.set("/virtual/app/data.txt", "from the embedder");
	const created = createInterpreter(resolveRuntimeDir(), [], memorySystem(files, "/home/guest"));
	if (!created.ok) throw new Error(created.error);
	const interp = created.value;
	const r = evalModule(interp, "/virtual/app/main.ms");
	assert r.ok, r.ok ? "" : r.error[0].message;
	assert stringCall(interp, "note") == "from the embedder";
	assert stringCall(interp, "home") == "/home/guest";
	assert stringCall(interp, "seen") == "compile-read";
	assert intCall(interp, routineOf(interp, "doubled"), [hostValue(boxInt(21))]) == 42;
	const refused = stringCall(interp, "lines");
	assert refused.includes("a sandboxed interpreter cannot call host function 'std/fs.readLines'"), refused;
	files.set("/virtual/app/lib.ms", `export function twice(n: int32): int32 { return n * 3; }\n`);
	assert evalModule(interp, "/virtual/app/main.ms").ok;
	assert intCall(interp, routineOf(interp, "doubled"), [hostValue(boxInt(21))]) == 63;
}

test "saveProgram compiles through the interpreter's system, for its own OS and for another" {
	const files = new Map<string, string>();
	files.set("/virtual/app/main.ms", `import { twice } from "./lib";\nexport function doubled(n: int32): int32 { return twice(n); }\n`);
	files.set("/virtual/app/lib.ms", `export function twice(n: int32): int32 { return n * 2; }\n`);
	const created = createInterpreter(resolveRuntimeDir(), [], memorySystem(files, "/home/guest"));
	if (!created.ok) throw new Error(created.error);
	const saved = saveProgram(created.value, "/virtual/app/main.ms");
	assert saved.ok, saved.ok ? "" : saved.error[0].message;
	const loaded = loadProgram(saved.value);
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	assert intCall(loaded.value, routineOf(loaded.value, "doubled"), [hostValue(boxInt(21))]) == 42;
	const forIos = saveProgram(created.value, "/virtual/app/main.ms", "ios");
	assert forIos.ok, forIos.ok ? "" : forIos.error[0].message;
}

test "a save that meets an internal error says its session was replaced, and the next save compiles cold to a fresh save's bytes" {
	const files = new Map<string, string>();
	files.set("/virtual/app/main.ms", `export function seven(): int32 { return 7; }\n`);
	const failing = { on: false };
	const system = memorySystem(files, "/home/guest");
	const read = system.readFile;
	system.readFile = (path: string): Result<string, IoError> => {
		if (failing.on && path == "/virtual/app/main.ms") throw new Error("injected");
		return read(path);
	};
	const created = createInterpreter(resolveRuntimeDir(), [], system);
	if (!created.ok) throw new Error(created.error);
	const interp = created.value;
	assert saveProgram(interp, "/virtual/app/main.ms").ok;
	const before = interp.session;
	files.set("/virtual/app/main.ms", `export function seven(): int32 { return 3 + 4; }\n`);
	failing.on = true;
	const failed = saveProgram(interp, "/virtual/app/main.ms");
	failing.on = false;
	assert !failed.ok;
	if (!failed.ok) {
		const messages = failed.error.map((d: Diagnostic): string => d.message).join(" | ");
		assert messages.includes("internal: injected") && failed.error.some((d: Diagnostic): boolean => d.message == SESSION_REPLACED), messages;
	}
	assert interp.session !== before;
	const after = saveProgram(interp, "/virtual/app/main.ms");
	const freshMade = createInterpreter(resolveRuntimeDir(), [], memorySystem(files, "/home/guest"));
	if (!freshMade.ok) throw new Error(freshMade.error);
	const fresh = saveProgram(freshMade.value, "/virtual/app/main.ms");
	assert after.ok && fresh.ok;
	if (after.ok && fresh.ok) assert sameSaved(after.value, fresh.value), "the replaced session saved other bytes than a fresh one";
}

test "a sandboxed guest calls the routines its embedder implements" {
	const files = new Map<string, string>();
	files.set("/virtual/app/main.ms", `extern function ping(n: int32): int32 from "embedTest.sandboxPing";\n`
		+ `extern function pong(n: int32): int32 from "embedTest.sandboxPong";\n`
		+ `export function both(n: int32): int32 { return ping(n) + pong(n); }\n`);
	const created = createInterpreter(resolveRuntimeDir(), [], memorySystem(files, "/home/guest"));
	if (!created.ok) throw new Error(created.error);
	const interp = created.value;
	implementRoutine(interp, "embedTest.sandboxPing", (call: HostCall, args: RaiserValue[]): RaiserValue => boxInt(unboxInt(args[0]) + 1));
	implementRoutineInPlace(interp, "embedTest.sandboxPong", (call: HostCall): void => { hostReturnInt(call, hostArgInt(call, 0) * 2); });
	const r = evalModule(interp, "/virtual/app/main.ms");
	assert r.ok, r.ok ? "" : r.error[0].message;
	assert intCall(interp, routineOf(interp, "both"), [hostValue(boxInt(20))]) == 61;
}

test "an interpreter created without a system reads the real disk beside one given a system" {
	const files = new Map<string, string>();
	files.set("/virtual/app/main.ms", VIRTUAL_MAIN);
	files.set("/virtual/app/lib.ms", `export function twice(n: int32): int32 { return n * 2; }\n`);
	files.set("/virtual/app/data.txt", "from the embedder");
	const created = createInterpreter(resolveRuntimeDir(), [], memorySystem(files, "/home/guest"));
	if (!created.ok) throw new Error(created.error);
	const sandboxed = created.value;
	assert evalModule(sandboxed, "/virtual/app/main.ms").ok;
	const dir = scratchDir();
	writeFile(`${dir}/data.txt`, "from the disk");
	writeFile(`${dir}/main.ms`, `import { readFile } from "std/fs";\nexport function note(): string { const r = readFile("${dir}/data.txt"); return r.ok ? r.value : "missing"; }\n`
		+ `export function virtual(): string { return readFile("/virtual/app/data.txt").ok ? "leaked" : "absent"; }\n`);
	const machine = testInterpreter();
	const m = evalModule(machine, `${dir}/main.ms`);
	assert m.ok, m.ok ? "" : m.error[0].message;
	assert stringCall(machine, "note") == "from the disk";
	assert stringCall(machine, "virtual") == "absent";
	assert stringCall(sandboxed, "note") == "from the embedder";
	assert stringCall(machine, "note") == "from the disk";
	removeAll(dir);
}

test "outside a host routine a host passes a string it built" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `console.log(JSON.stringify({ ran: [1] }));\n` + HARO_SCRIPT);
	const interp = evaluatedInterpreter(`${dir}/main.ms`);
	assert interp.output[0] == `{"ran":[1]}`;
	const got = routineValue(interp, "onKey", [keyEvent("KeyA", 2)]);
	assert got.field("send").text() == "KeyA:2";
	removeAll(dir);
}

test "a host routine receives a nested struct with a nullable field and returns a struct" {
	const interp = testInterpreter();
	implementRoutine(interp, "embedTest.decorate", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const d = unboxValue(call, args[0]);
		const color = d.field("style").field("color");
		const shown = color.root.kind == RaiserValueKind.Nil ? "none" : color.text();
		const echo = `${unboxInt(d.field("row").root)} ${unboxBool(d.field("style").field("bold").root)} ${shown}`;
		return boxValue(call, hostObject(["accepted", "echo"], [hostValue(boxBool(true)), hostString(echo)]));
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function decorate(d: { row: int32; style: { bold: boolean; color: string | null } }): `
		+ `{ accepted: boolean; echo: string } from "embedTest.decorate";\n`
		+ `export function paint(row: int32, color: string | null): string {\n`
		+ `\tconst r = decorate({ row, style: { bold: row > 1, color } });\n\treturn \`\${r.accepted} \${r.echo}\`;\n}\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	const teal = routineValue(interp, "paint", [hostValue(boxInt(3)), hostString("teal")]);
	assert teal.text() == "true 3 true teal";
	const plain = routineValue(interp, "paint", [hostValue(boxInt(1)), hostValue(boxVoid())]);
	assert plain.text() == "true 1 false none";
	removeAll(dir);
}

test "a guest reads and writes a nullable scalar field of a struct the host built" {
	const interp = testInterpreter();
	implementRoutine(interp, "embedTest.counted", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		return boxValue(call, hostObject(["count", "none"], [hostValue(boxInt(0)), hostValue(boxVoid())]));
	});
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function counted(): { count: int32 | null; none: int32 | null } from "embedTest.counted";\n`
		+ `function text(n: int32 | null): string { return n == null ? "null" : \`\${n}\`; }\n`
		+ `export function read(): string { const r = counted(); return \`\${text(r.count)} \${text(r.none)}\`; }\n`
		+ `export function written(): string { const r = counted(); r.none = 7; r.count = null; return \`\${text(r.count)} \${text(r.none)}\`; }\n`);
	evaluatedInterpreter(`${dir}/main.ms`, interp);
	const read = callRoutine(interp, routineOf(interp, "read"), []);
	assert read.ok && read.value.text() == "0 null", read.ok ? read.value.text() : read.error;
	const written = callRoutine(interp, routineOf(interp, "written"), []);
	assert written.ok && written.value.text() == "null 7", written.ok ? written.value.text() : written.error;
	removeAll(dir);
}

test "two interpreters in one process each recompile after the other compiled" {
	const dir = scratchDir();
	const kinds = (names: string): string => `import { JsonKind } from "std/serialize/json/types";\nconst kinds: JsonKind[] = [${names}];\n`;
	writeFile(`${dir}/editor.ms`, kinds("JsonKind.Array, JsonKind.Bool") + "console.log(`editor ${kinds[0]} ${kinds.length}`);\n");
	writeFile(`${dir}/app.ms`, "enum Tone { Low, High }\n" + kinds("JsonKind.Bool") + "console.log(`app ${Tone.High} ${kinds[0]}`);\n");
	const editor = testInterpreter();
	const app = testInterpreter();
	assert outputOf(editor, `${dir}/editor.ms`) == "editor Array 2\n";
	assert outputOf(app, `${dir}/app.ms`) == "app High Bool\n";
	writeFile(`${dir}/editor.ms`, kinds("JsonKind.Object") + "console.log(`editor ${kinds[0]} ${kinds.length}`);\n");
	const edited = outputOf(editor, `${dir}/editor.ms`);
	assert edited == "editor Object 1\n", edited;
	writeFile(`${dir}/app.ms`, "enum Tone { Low, High }\n" + kinds("JsonKind.Null") + "console.log(`app ${Tone.Low} ${kinds[0]}`);\n");
	const again = outputOf(app, `${dir}/app.ms`);
	assert again == "app Low Null\n", again;
	removeAll(dir);
}

const TAG_PASS = `import { Node } from "std/meta";\n\nexport macro tagModule(mod: Node): Node {\n\tmod.programStmts.push(quote { console.log("tagged"); });\n\treturn mod;\n}\n`;
const STYLED = `let style = "plain";\nwhen (fancy) { style = "fancy"; }\nconsole.log(style);\n`;

function configuredInterpreter(root: string, overlay: ProjectOverlay | null = null): Interpreter {
	const interp = testInterpreter();
	const applied = applyProjectConfig(interp.opts, root, overlay);
	if (!applied.ok) throw new Error(applied.error);
	return interp;
}

function errorsOf(interp: Interpreter, path: string): string {
	const r = evalModule(interp, path);
	if (r.ok) return `no error: ${r.value.output}`;
	return r.error.map((d: Diagnostic): string => d.message).join("\n");
}

function passedProject(): string {
	const dir = scratchDir();
	writeFile(`${dir}/build.ms`, `const config = { globalImports: [{ from: "./pass", modulePass: "tagModule" }] };\nexport default config;\n`);
	writeFile(`${dir}/pass.ms`, TAG_PASS);
	writeFile(`${dir}/main.ms`, `console.log("main");\n`);
	return dir;
}

function plainProject(): string {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `console.log("main");\n`);
	return dir;
}

test "two interpreters in one process each compile with their own project's module passes, whichever was configured or compiled last" {
	const passedDir = passedProject();
	const plainDir = plainProject();
	const passed = configuredInterpreter(passedDir);
	const plain = configuredInterpreter(plainDir);
	assert outputOf(passed, `${passedDir}/main.ms`) == "main\ntagged\n";
	assert outputOf(plain, `${plainDir}/main.ms`) == "main\n";
	assert outputOf(passed, `${passedDir}/main.ms`) == "main\ntagged\n";
	const plainFirst = configuredInterpreter(plainDir);
	const passedSecond = configuredInterpreter(passedDir);
	assert outputOf(plainFirst, `${plainDir}/main.ms`) == "main\n";
	assert outputOf(passedSecond, `${passedDir}/main.ms`) == "main\ntagged\n";
	assert outputOf(plainFirst, `${plainDir}/main.ms`) == "main\n";
	removeAll(passedDir);
	removeAll(plainDir);
}

test "a host overlay adds a module pass and a define to one interpreter, beside one without it" {
	const dir = scratchDir();
	writeFile(`${dir}/pass.ms`, TAG_PASS);
	writeFile(`${dir}/main.ms`, STYLED);
	const overlaid = configuredInterpreter(dir, { defines: { keys: ["fancy"], values: ["true"] }, modulePasses: [{ from: "./pass", modulePass: "tagModule" }] });
	const plain = configuredInterpreter(dir);
	assert outputOf(overlaid, `${dir}/main.ms`) == "fancy\ntagged\n";
	assert outputOf(plain, `${dir}/main.ms`) == "plain\n";
	assert outputOf(overlaid, `${dir}/main.ms`) == "fancy\ntagged\n";
	removeAll(dir);
}

test "an overlay module pass that resolves to no module, or names no macro, is an error naming it" {
	const dir = plainProject();
	writeFile(`${dir}/pass.ms`, TAG_PASS);
	const missing = configuredInterpreter(dir, { modulePasses: [{ from: "./absent", modulePass: "tagModule" }] });
	const lost = errorsOf(missing, `${dir}/main.ms`);
	assert lost.includes("absent' in the host's project overlay resolves to no module"), lost;
	const misnamed = configuredInterpreter(dir, { modulePasses: [{ from: "./pass", modulePass: "untagged" }] });
	const unnamed = errorsOf(misnamed, `${dir}/main.ms`);
	assert unnamed.includes("exports no macro 'untagged'"), unnamed;
	const empty = applyProjectConfig(testInterpreter().opts, dir, { modulePasses: [{ from: "./pass", modulePass: "" }] });
	assert !empty.ok;
	if (!empty.ok) assert empty.error.includes("the host's project overlay: a module pass needs both from and modulePass"), empty.error;
	removeAll(dir);
}

test "a compile is refused a routine registered only process-wide, by its name, and compiles it once its interpreter declares it" {
	implementRoutine("embedTest.processOnly", (call: HostCall, args: RaiserValue[]): RaiserValue => boxInt(unboxInt(args[0]) + 1), "(int32) => int32");
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function next(n: int32): int32 from "embedTest.processOnly";\nexport function after(n: int32): int32 { return next(n); }\n`);
	const unseen = saveProgram(testInterpreter(), `${dir}/main.ms`);
	assert !unseen.ok && unseen.error[0].message.includes("no host bridge for 'embedTest.processOnly'"), unseen.ok ? "saved" : unseen.error[0].message;
	const evaluated = evalModule(testInterpreter(), `${dir}/main.ms`);
	assert !evaluated.ok && evaluated.error[0].message.includes("no host bridge for 'embedTest.processOnly'"), evaluated.ok ? "evaluated" : evaluated.error[0].message;
	const compiler = testInterpreter();
	declareRoutine(compiler, "embedTest.processOnly", "(int32) => int32");
	const saved = saveProgram(compiler, `${dir}/main.ms`);
	assert saved.ok, saved.ok ? "" : saved.error[0].message;
	removeAll(dir);
}

test "a saved program loads without its sources, runs its module bodies and serves its routines" {
	const twice = (call: HostCall, args: RaiserValue[]): RaiserValue => boxInt(unboxInt(args[0]) * 2);
	implementRoutine("embedTest.savedTwice", twice, "(int32) => int32");
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `extern function twice(n: int32): int32 from "embedTest.savedTwice";\n`
		+ `console.log(\`loaded \${twice(3)}\`);\n`
		+ `export function four(n: int32): int32 { return twice(twice(n)); }\n`);
	const compiler = testInterpreter();
	declareRoutine(compiler, "embedTest.savedTwice", "(int32) => int32");
	const saved = saveProgram(compiler, `${dir}/main.ms`);
	assert saved.ok, saved.ok ? "" : saved.error[0].message;
	removeAll(dir);
	const loaded = loadProgram(saved.value);
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	assert loaded.value.output.join("|") == "loaded 6", loaded.value.output.join("|");
	assert intCall(loaded.value, routineOf(loaded.value, "four"), [hostValue(boxInt(5))]) == 20;
	implementRoutine("embedTest.savedTwice", twice, "(string) => int32");
	const refused = loadProgram(saved.value);
	assert !refused.ok && refused.error.kind == LoadErrorKind.UnknownHost, refused.ok ? "loaded" : refused.error.message;
	implementRoutine("embedTest.savedTwice", twice, "(int32) => int32");
}

test "a declared routine compiles with the guest's macro and comptime block, and runs or passes the load check only where it is implemented" {
	const dir = projectDir();
	const macroed = `import { Node, NodeKind } from "std/meta";\n`
		+ `macro sameTag(): Node { return { kind: NodeKind.BooleanLiteral, line: 1, column: 1, boolValue: 1 + 1 == 2 }; }\n`;
	writeFile(`${dir}/main.ms`, macroed + `console.log(\`plain \${sameTag()}\`);\n`);
	const plain = saveProgram(testInterpreter(), `${dir}/main.ms`);
	assert plain.ok, plain.ok ? "" : plain.error[0].message;
	writeFile(`${dir}/main.ms`, `import { Node, NodeKind } from "std/meta";\n`
		+ `extern function setStyle(n: int32): int32 from "embedTest.declaredStyle";\n`
		+ `macro sameTag(): Node { return { kind: NodeKind.BooleanLiteral, line: 1, column: 1, boolValue: 1 + 1 == 2 }; }\n`
		+ `const atCompile = @comptime { return 6 * 7; };\n`
		+ `console.log(\`\${sameTag()} \${atCompile} \${setStyle(3)}\`);\n`);
	const compiler = testInterpreter();
	declareRoutine(compiler, "embedTest.declaredStyle", "(int32) => int32");
	const saved = saveProgram(compiler, `${dir}/main.ms`);
	assert saved.ok, saved.ok ? "" : saved.error[0].message;
	const ran = outputOf(compiler, `${dir}/main.ms`);
	assert ran.includes("host routine 'embedTest.declaredStyle' is declared for compile only"), ran;
	const drifted = testInterpreter();
	declareRoutine(drifted, "embedTest.declaredStyle", "(string) => int32");
	const refused = saveProgram(drifted, `${dir}/main.ms`);
	assert !refused.ok && refused.error[0].message.includes("the program declares host routine 'embedTest.declaredStyle' as (int32) => int32; the host declared it as (string) => int32"), refused.ok ? "saved" : refused.error[0].message;
	const ui = loadProgram(plain.value);
	assert ui.ok, ui.ok ? "" : ui.error.message;
	declareRoutine(ui.value, "embedTest.declaredStyle", "(int32) => int32");
	const declaredOnly = reloadProgram(ui.value, saved.value);
	assert !declaredOnly.ok && declaredOnly.error.message.includes("host routine 'embedTest.declaredStyle' is declared for compile only"), declaredOnly.ok ? "reloaded" : declaredOnly.error.message;
	implementRoutine(ui.value, "embedTest.declaredStyle", (call: HostCall, args: RaiserValue[]): RaiserValue => boxInt(unboxInt(args[0]) * 2), "(int32) => int32");
	const implemented = reloadProgram(ui.value, saved.value);
	assert implemented.ok, implemented.ok ? "" : implemented.error.message;
	removeAll(dir);
}

function scaledBy(name: string, factor: int32, signature: string = "(int32) => int32"): HostRoutine {
	return { name, signature, routine: (call: HostCall, args: RaiserValue[]): RaiserValue => boxInt(unboxInt(args[0]) * factor) };
}

function savedCalling(compiler: Interpreter, dir: string, name: string, label: string): Uint8Array {
	declareRoutine(compiler, name, "(int32) => int32");
	writeFile(`${dir}/main.ms`, `extern function scaled(n: int32): int32 from "${name}";\n`
		+ `console.log(\`${label} \${scaled(3)}\`);\n`
		+ `export function scale(n: int32): int32 { return scaled(n); }\n`);
	return savedBytes(compiler, `${dir}/main.ms`);
}

test "a saved program's module body calls the routine its own load was given, and no other load sees it" {
	const dir = projectDir();
	const bytes = savedCalling(testInterpreter(), dir, "embedTest.givenAtLoad", "loaded");
	removeAll(dir);
	const doubling = loadProgram(bytes, null, null, [scaledBy("embedTest.givenAtLoad", 2)]);
	assert doubling.ok, doubling.ok ? "" : doubling.error.message;
	const tripling = loadProgram(bytes, null, null, [scaledBy("embedTest.givenAtLoad", 3)]);
	assert tripling.ok, tripling.ok ? "" : tripling.error.message;
	assert doubling.value.output.join("|") == "loaded 6", doubling.value.output.join("|");
	assert tripling.value.output.join("|") == "loaded 9", tripling.value.output.join("|");
	assert intCall(doubling.value, routineOf(doubling.value, "scale"), [hostValue(boxInt(5))]) == 10;
	assert intCall(tripling.value, routineOf(tripling.value, "scale"), [hostValue(boxInt(5))]) == 15;
	const ungiven = loadProgram(bytes);
	assert !ungiven.ok && ungiven.error.kind == LoadErrorKind.UnknownHost, ungiven.ok ? "loaded" : ungiven.error.message;
	assert ungiven.error.message.includes("the program calls host routine 'embedTest.givenAtLoad' (int32) => int32, which this runtime does not register"), ungiven.error.message;
}

test "a routine given to a load without a signature is refused by name when the program records one" {
	const dir = projectDir();
	const bytes = savedCalling(testInterpreter(), dir, "embedTest.givenUnsigned", "loaded");
	removeAll(dir);
	const refused = loadProgram(bytes, null, null, [scaledBy("embedTest.givenUnsigned", 2, "")]);
	assert !refused.ok && refused.error.kind == LoadErrorKind.UnknownHost, refused.ok ? "loaded" : refused.error.message;
	assert refused.error.message.includes("the program calls host routine 'embedTest.givenUnsigned' as (int32) => int32; it is registered without a signature"), refused.error.message;
}

test "a reload and an in-place reload keep the routines the load was given" {
	const dir = projectDir();
	const compiler = testInterpreter();
	const given = [scaledBy("embedTest.givenKept", 2)];
	const loaded = loadProgram(savedCalling(compiler, dir, "embedTest.givenKept", "v1"), null, null, given);
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	const reloaded = reloadProgram(app, savedCalling(compiler, dir, "embedTest.givenKept", "v2"));
	assert reloaded.ok, reloaded.ok ? "" : reloaded.error.message;
	assert reloaded.value.output.join("|") == "v2 6", reloaded.value.output.join("|");
	writeFile(`${dir}/main.ms`, `extern function scaled(n: int32): int32 from "embedTest.givenKept";\n`
		+ `export function scale(n: int32): int32 { return scaled(n) + 1; }\n`);
	const swapped = reloadProgramInPlace(app, savedBytes(compiler, `${dir}/main.ms`));
	assert swapped.ok, swapped.ok ? "" : swapped.error.message;
	assert intCall(app, routineOf(app, "scale"), [hostValue(boxInt(5))]) == 11;
	removeAll(dir);
}

test "an interpreter that loaded a program evaluates a module whose macro reads a literal's value" {
	const dir = projectDir();
	writeFile(`${dir}/main.ms`, `console.log("plain");\n`);
	const loaded = loadProgram(savedBytes(testInterpreter(), `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	writeFile(`${dir}/main.ms`, `import { Node, NodeKind, intValue } from "std/meta";\n`
		+ `macro doubled(n: Node): Node { return { kind: NodeKind.NumberLiteral, line: n.line, column: n.column, value: (intValue(n) * 2) as number }; }\n`
		+ `const atCompile = @comptime { return 6 * 7; };\n`
		+ `console.log(\`\${doubled(4)} \${atCompile}\`);\n`);
	const ran = outputOf(loaded.value, `${dir}/main.ms`);
	assert ran == "8 42\n", ran;
	removeAll(dir);
}

test "a saved program that declares a macro-only bridge itself is refused by the bridge's name" {
	const dir = projectDir();
	writeFile(`${dir}/main.ms`, `extern function peek(n: int32): int64 from "msNodeIntValue";\nconsole.log(\`read \${peek(7)}\`);\n`);
	const loaded = loadProgram(savedBytes(testInterpreter(), `${dir}/main.ms`));
	removeAll(dir);
	assert !loaded.ok && loaded.error.message.includes("Unknown host function: msNodeIntValue"), loaded.ok ? loaded.value.output.join("|") : loaded.error.message;
}

const LAYOUTS_GUEST = `class Shape {\n\tconstructor(public sides: int32) {}\n\tarea(): int32 { return this.sides; }\n}\n`
	+ `class Square extends Shape {\n\tconstructor() { super(4); }\n}\n`
	+ `interface Point { x: int32; label: string; }\n`
	+ `type Answer = { kind: "num"; n: int32 } | { kind: "text"; s: string };\n`
	+ `const kept: Shape[] = [new Square()];\n`
	+ `export function run(n: int32): int32 {\n`
	+ `\tconst p: Point = { x: n, label: "p" };\n`
	+ `\tconst a: Answer = n > 1 ? { kind: "num", n } : { kind: "text", s: "t" };\n`
	+ `\tconst add = (k: int32): int32 => k + p.x + kept.length;\n`
	+ `\treturn add(new Shape(3).area()) + (a.kind == "num" ? a.n : 0);\n`
	+ `}\n`;

function classTypesApart(first: RaiserModule, second: RaiserModule): string {
	if (first.classTypes.length == 0 || first.classTypes.length != second.classTypes.length) return `${first.classTypes.length} class types, then ${second.classTypes.length}`;
	for (let i = 0; i < first.classTypes.length; i += 1) {
		const a = first.classTypes[i];
		const b = second.classTypes[i];
		if (a == b || a.name != b.name || a.tableIndex != i || b.tableIndex != i) return `class type ${i} is '${a.name}' at ${a.tableIndex}, then '${b.name}' at ${b.tableIndex}${a == b ? ", one object" : ""}`;
	}
	return "";
}

test "a host that loads a saved program and drops it, again and again, places each load's class types in that load's own image, as many as the first's" {
	const dir = projectDir();
	writeFile(`${dir}/main.ms`, LAYOUTS_GUEST);
	const bytes = savedBytes(testInterpreter(), `${dir}/main.ms`);
	removeAll(dir);
	const loadAndDrop = (): RaiserModule => {
		const loaded = loadProgram(bytes);
		assert loaded.ok, loaded.ok ? "" : loaded.error.message;
		assert intCall(loaded.value, routineOf(loaded.value, "run"), [hostValue(boxInt(2))]) == 8;
		return loaded.value.run!.mod;
	};
	const first = loadAndDrop();
	for (let i = 0; i < 3; i += 1) {
		const apart = classTypesApart(first, loadAndDrop());
		assert apart == "", `load ${i + 2}: ${apart}`;
	}
}

test "a host that evaluates a module in a fresh interpreter and drops it, again and again, places each evaluation's class types in that evaluation's own image" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, LAYOUTS_GUEST);
	const evalAndDrop = (): RaiserModule => {
		const interp = testInterpreter();
		assert evalModule(interp, `${dir}/main.ms`).ok;
		assert intCall(interp, routineOf(interp, "run"), [hostValue(boxInt(2))]) == 8;
		return interp.run!.mod;
	};
	const first = evalAndDrop();
	for (let i = 0; i < 3; i += 1) {
		const apart = classTypesApart(first, evalAndDrop());
		assert apart == "", `evaluation ${i + 2}: ${apart}`;
	}
	removeAll(dir);
}

function sameSaved(a: Uint8Array, b: Uint8Array): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) if (a[i] != b[i]) return false;
	return true;
}

function editedEntry(edit: int32): string {
	return `import { readFile } from "std/fs";\nimport { dirname } from "std/fs/path";\n// leaf edit ${edit}\nexport function shown(): string { return "edit ${edit}" + dirname("/a/b"); }\n`;
}

test "a kept interpreter saves an edited entry as a fresh interpreter does, adding only the symbols the entry's own build makes" {
	const dir = scratchDir();
	const entry = `${dir}/main.ms`;
	writeFile(entry, editedEntry(0));
	const interp = testInterpreter();
	const symbolsHeld = (): int32 => {
		const counts = heldCounts(interp.session);
		return counts[0] + counts[2] + counts[4];
	};
	assert saveProgram(interp, entry).ok;
	const program = symbolsHeld();
	writeFile(entry, editedEntry(1));
	assert saveProgram(interp, entry).ok;
	const afterOne = symbolsHeld();
	writeFile(entry, editedEntry(2));
	const kept = saveProgram(interp, entry);
	const perEdit = symbolsHeld() - afterOne;
	const fresh = saveProgram(testInterpreter(), entry);
	removeAll(dir);
	assert kept.ok && fresh.ok;
	if (kept.ok && fresh.ok) assert sameSaved(kept.value, fresh.value), "the kept interpreter saved other bytes than a fresh one";
	assert perEdit * 20 < program, `${perEdit} symbols per entry edit against ${program} for the program`;
}

const SCALED = (factor: int32): string => `export function scaled(xs: int32[]): int32[] { return xs.map((x: int32): int32 => x * ${factor}).filter((x: int32): boolean => x > 0); }\n`;

test "a kept interpreter saving an edited library again and again holds no more of its lowering's symbols and types after the eighth save than after the fourth" {
	const dir = scratchDir();
	const entry = `${dir}/main.ms`;
	writeFile(`${dir}/lib.ms`, SCALED(2));
	writeFile(entry, `import { scaled } from "./lib";\nexport function total(): int32 { let n = 0; for (const x of scaled([1, 2, 3])) n += x; return n; }\n`);
	const interp = testInterpreter();
	const held: int32[][] = [];
	for (let edit = 0; edit <= 8; edit += 1) {
		writeFile(`${dir}/lib.ms`, SCALED(edit + 2));
		assert saveProgram(interp, entry).ok;
		held.push(heldCounts(interp.session));
	}
	const fresh = saveProgram(testInterpreter(), entry);
	const kept = saveProgram(interp, entry);
	removeAll(dir);
	assert held[8][2] == held[4][2] && held[8][3] == held[4][3], `the lowering held ${held[4][2]} symbols and ${held[4][3]} types after the fourth save, ${held[8][2]} and ${held[8][3]} after the eighth`;
	assert fresh.ok && kept.ok;
	if (fresh.ok && kept.ok) assert sameSaved(kept.value, fresh.value), "the kept interpreter saved other bytes than a fresh one";
}

const ONE_EDITED = (edit: int32): string => `export function one(): int32 { return 1; }\nconst edit${edit}: int32 = ${edit};\n`;

test "a kept interpreter keeps one reading of a module whose lowering reads a module saved again and again, so it holds no more after the sixth save than after the second" {
	const dir = scratchDir();
	const entry = `${dir}/main.ms`;
	writeFile(`${dir}/one.ms`, ONE_EDITED(0));
	writeFile(`${dir}/x.ms`, `import { one } from "./one";\nexport function x(): int32 { return one() + 1; }\n`);
	writeFile(entry, `import { x } from "./x";\nconsole.log(x());\n`);
	const interp = testInterpreter();
	const readings: string[] = [];
	const held: int32[][] = [];
	for (let edit = 0; edit <= 6; edit += 1) {
		writeFile(`${dir}/one.ms`, ONE_EDITED(edit));
		assert saveProgram(interp, entry).ok;
		let kept = 0;
		for (const [path, memos] of interp.session.raiserVariants) if (path.endsWith(`${dir}/x.ms`)) kept = memos.length as int32;
		readings.push(`${kept}`);
		held.push(heldCounts(interp.session));
	}
	const fresh = saveProgram(testInterpreter(), entry);
	const kept = saveProgram(interp, entry);
	removeAll(dir);
	assert readings.join(",") == "1,1,1,1,1,1,1", `readings of x.ms kept per save: ${readings.join(",")}`;
	assert held[6][2] == held[2][2] && held[6][3] == held[2][3], `the lowering held ${held[2][2]} symbols and ${held[2][3]} types after the second save, ${held[6][2]} and ${held[6][3]} after the sixth`;
	assert fresh.ok && kept.ok;
	if (fresh.ok && kept.ok) assert sameSaved(kept.value, fresh.value), "the kept interpreter saved other bytes than a fresh one";
}

function checkedAgain(check: CheckSession, name: string): boolean {
	for (const path of check.rechecked) if (path.endsWith(name)) return true;
	return false;
}

function stoppedAtRequest(saved: Result<Uint8Array, Diagnostic[]>): boolean {
	return !saved.ok && saved.error.some((d: Diagnostic): boolean => d.message == STOPPED_AT_REQUEST);
}

const TWICE = (factor: int32): string => `export function twice(n: int32): int32 { return n * ${factor}; }\n`;
const DOUBLED = (edit: int32): string => `import { twice } from "./lib";\n// edit ${edit}\nexport function doubled(n: int32): int32 { return twice(n); }\n`;

test "a stop the host asks for ends a save at a module boundary in check and in lowering, and the next save equals a fresh one" {
	const dir = scratchDir();
	const entry = `${dir}/main.ms`;
	writeFile(`${dir}/lib.ms`, TWICE(2));
	writeFile(entry, DOUBLED(0));
	const interp = testInterpreter();
	interp.stopRequested = (): boolean => false;
	assert saveProgram(interp, entry).ok;
	const check = interp.session.check;
	const lowerings = interp.session.raiserBuilds;
	writeFile(`${dir}/lib.ms`, TWICE(3));
	interp.stopRequested = (): boolean => checkedAgain(check, "/lib.ms");
	assert stoppedAtRequest(saveProgram(interp, entry)), "no stop in check";
	assert interp.session.raiserBuilds == lowerings, "the stop in check reached lowering";
	interp.stopRequested = (): boolean => false;
	const afterCheck = saveProgram(interp, entry);
	const freshAfterCheck = saveProgram(testInterpreter(), entry);
	writeFile(entry, DOUBLED(1));
	const lowered = interp.session.raiserBuilds;
	interp.stopRequested = (): boolean => checkedAgain(check, "/main.ms");
	assert stoppedAtRequest(saveProgram(interp, entry)), "no stop in lowering";
	assert interp.session.raiserBuilds == lowered + 1, "the stop came before lowering";
	interp.stopRequested = (): boolean => false;
	const afterLowering = saveProgram(interp, entry);
	const freshAfterLowering = saveProgram(testInterpreter(), entry);
	removeAll(dir);
	assert afterCheck.ok && freshAfterCheck.ok && afterLowering.ok && freshAfterLowering.ok;
	if (afterCheck.ok && freshAfterCheck.ok) assert sameSaved(afterCheck.value, freshAfterCheck.value), "the save after a stop in check differs from a fresh one";
	if (afterLowering.ok && freshAfterLowering.ok) assert sameSaved(afterLowering.value, freshAfterLowering.value), "the save after a stop in lowering differs from a fresh one";
}

function projectInputs(dir: string, inputs: string[]): string {
	const project = `${join(cwd(), dir)}/`;
	const names: string[] = [];
	for (const path of inputs) if (path.startsWith(project)) names.push(path.slice(project.length));
	names.sort();
	return names.join(",");
}

function stdInputCount(inputs: string[]): int32 {
	const std = `${resolveRuntimeDir()}/std/`;
	let n: int32 = 0;
	for (const path of inputs) if (path.startsWith(std)) n += 1;
	return n;
}

test "evalModule and saveProgram report the files their build read, and an added import adds its file" {
	const dir = scratchDir();
	writeFile(`${dir}/theme.ms`, `export const t: string = "dark";\n`);
	writeFile(`${dir}/config.ms`, `import { t } from "./theme";\nexport const c: string = t;\n`);
	writeFile(`${dir}/views.ms`, `export function view(): string { return "v"; }\n`);
	writeFile(`${dir}/evaluate.ms`, `import { c } from "./config";\nconsole.log(c);\n`);
	writeFile(`${dir}/save.ms`, `import { view } from "./views";\nconsole.log(view());\n`);
	const interp = testInterpreter();
	const ran = evalModule(interp, `${dir}/evaluate.ms`);
	assert ran.ok, ran.ok ? "" : ran.error[0].message;
	if (ran.ok) {
		assert projectInputs(dir, ran.value.inputs) == "config.ms,evaluate.ms,theme.ms", projectInputs(dir, ran.value.inputs);
		assert stdInputCount(ran.value.inputs) > 0;
	}
	assert saveProgram(interp, `${dir}/save.ms`).ok;
	assert projectInputs(dir, interp.inputs) == "save.ms,views.ms", projectInputs(dir, interp.inputs);
	writeFile(`${dir}/save.ms`, `import { view } from "./views";\nimport { t } from "./theme";\nconsole.log(view() + t);\n`);
	assert saveProgram(interp, `${dir}/save.ms`).ok;
	assert projectInputs(dir, interp.inputs) == "save.ms,theme.ms,views.ms", projectInputs(dir, interp.inputs);
	removeAll(dir);
}

test "a kept interpreter's later builds still report and read again the files compile-time code read" {
	const dir = scratchDir();
	const text = `${dir}/theme.txt`;
	writeFile(text, "dark");
	writeFile(`${dir}/data.ms`, `import { readFile } from "std/fs";\nexport const T: string = @comptime {\n\tconst r = readFile(${JSON.stringify(text)});\n\tif (!r.ok) return "missing";\n\treturn r.value;\n};\n`);
	const interp = testInterpreter();
	const reported: string[] = [];
	for (const edit of ["a", "b"]) {
		writeFile(`${dir}/main.ms`, `import { T } from "./data";\nconsole.log(T + "${edit}");\n`);
		const ran = evalModule(interp, `${dir}/main.ms`);
		assert ran.ok, ran.ok ? "" : ran.error[0].message;
		if (ran.ok) reported.push(projectInputs(dir, ran.value.inputs));
		assert saveProgram(interp, `${dir}/main.ms`).ok;
		reported.push(projectInputs(dir, interp.inputs));
	}
	writeFile(text, "light");
	const saved = saveProgram(interp, `${dir}/main.ms`);
	removeAll(dir);
	assert reported.join(" | ") == "data.ms,main.ms,theme.txt | data.ms,main.ms,theme.txt | data.ms,main.ms,theme.txt | data.ms,main.ms,theme.txt", reported.join(" | ");
	assert saved.ok;
	if (saved.ok) {
		const loaded = loadProgram(saved.value);
		assert loaded.ok && loaded.value.output.join("|") == "lightb", loaded.ok ? loaded.value.output.join("|") : loaded.error.message;
	}
}

test "saveProgram returns a type error as a diagnostic and writes nothing" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, `const n: int32 = "text";\n`);
	const saved = saveProgram(testInterpreter(), `${dir}/main.ms`);
	assert !saved.ok;
	if (!saved.ok) assert saved.error.some((d: Diagnostic): boolean => d.severity == ErrorSeverity.Error);
	removeAll(dir);
}

function savedBytes(interp: Interpreter, path: string): Uint8Array {
	const saved = saveProgram(interp, path);
	if (!saved.ok) throw new Error(saved.error[0].message);
	return saved.value;
}

function savedBytesFor(interp: Interpreter, path: string, targetOs: string): Uint8Array {
	const saved = saveProgram(interp, path, targetOs);
	if (!saved.ok) throw new Error(saved.error[0].message);
	return saved.value;
}

function textCall(interp: Interpreter, name: string): string {
	const r = callRoutine(interp, routineOf(interp, name), []);
	if (!r.ok) throw new Error(r.error);
	return r.value.text();
}

const STEPPER = `import { label } from "./logic";\nlet count: int32 = 0;\n`
	+ `export function step(): string {\n\tcount += 1;\n\treturn \`\${label()} \${count}\`;\n}\n`;

// A project under the runtime root is part of the library, so the reload pins work outside it.
function projectDir(): string {
	const dir = `${tmpDir()}/ms-reload-${performance.now()}`;
	ensureDir(dir);
	return dir;
}

test "a saved program elides the moved-from destroy after a std call, and keeps it after a call into a chunk that reloads apart" {
	const dir = projectDir();
	writeFile(`${dir}/logic.ms`, `export function label(): string { return "abc"; }\n`);
	writeFile(`${dir}/main.ms`, `import { label } from "./logic";\n`
		+ `struct R { id: int32; }\nlet seen: int32 = 0;\nlet dies: int32 = 0;\nlet empties: int32 = 0;\n`
		+ `function onDestroy(this ref r: R): void { dies += 1; if (r.id == 0) empties += 1; }\n`
		+ `function sinkR(sink r: R): void { seen += r.id; }\n`
		+ `function counts(): string { const c = \`seen=\${seen} dies=\${dies} empties=\${empties}\`; seen = 0; dies = 0; empties = 0; return c; }\n`
		+ `function stdBefore(): void { const x: R = { id: "x".repeat(3).length }; sinkR(x); }\n`
		+ `function appBefore(): void { const x: R = { id: label().length }; sinkR(x); }\n`
		+ `export function aroundStd(): string { stdBefore(); return counts(); }\n`
		+ `export function aroundApp(): string { appBefore(); return counts(); }\n`);
	const loaded = loadProgram(savedBytes(testInterpreter(), `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const std = textCall(loaded.value, "aroundStd");
	const apart = textCall(loaded.value, "aroundApp");
	assert std == "seen=3 dies=1 empties=0", std;
	assert apart == "seen=3 dies=2 empties=1", apart;
	removeAll(dir);
}

test "a reloaded program runs its edited chunk in a fresh VM and reads no unchanged chunk again" {
	const dir = projectDir();
	writeFile(`${dir}/logic.ms`, `export function label(): string { return "v1"; }\n`);
	writeFile(`${dir}/main.ms`, STEPPER);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textCall(app, "step") == "v1 1";
	assert textCall(app, "step") == "v1 2";
	writeFile(`${dir}/logic.ms`, `export function label(): string { return "v2"; }\n`);
	const reloaded = reloadProgram(app, savedBytes(editor, `${dir}/main.ms`));
	assert reloaded.ok, reloaded.ok ? "" : reloaded.error.message;
	const read = reloaded.value.reloaded.join(",");
	assert read.includes("logic.ms") && !read.includes("main.ms") && !read.includes("//"), read;
	assert textCall(app, "step") == "v2 1";
	removeAll(dir);
}

test "a reloaded program reads the text constants of a chunk it did not read again, and they equal the edited chunk's" {
	const dir = projectDir();
	writeFile(`${dir}/logic.ms`, `export function label(): string { return "v1"; }\n`);
	writeFile(`${dir}/words.ms`, `export function word(): string { return "unchanged text"; }\n`);
	writeFile(`${dir}/main.ms`, `import { label } from "./logic";\nimport { word } from "./words";\n`
		+ `export function same(): string { return \`\${word() == label()} \${word()}\`; }\n`);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textCall(app, "same") == "false unchanged text";
	writeFile(`${dir}/logic.ms`, `export function label(): string { return "unchanged text"; }\n`);
	const reloaded = reloadProgram(app, savedBytes(editor, `${dir}/main.ms`));
	assert reloaded.ok, reloaded.ok ? "" : reloaded.error.message;
	const read = reloaded.value.reloaded.join(",");
	assert read.includes("logic.ms") && !read.includes("words.ms") && !read.includes("main.ms"), read;
	assert textCall(app, "same") == "true unchanged text";
	removeAll(dir);
}

test "a reload whose changed chunk does not verify is refused and the running program keeps running" {
	const dir = projectDir();
	writeFile(`${dir}/logic.ms`, `export function label(): string { return "v1"; }\n`);
	writeFile(`${dir}/main.ms`, STEPPER);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textCall(app, "step") == "v1 1";
	writeFile(`${dir}/logic.ms`, `export function label(): string { return "v2"; }\nexport function other(): int32 { return 1; }\n`);
	const read = readRaiserArtifact(rawBytes(savedBytes(editor, `${dir}/main.ms`)), RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, editor.routines);
	assert read.ok, read.ok ? "" : read.error.message;
	let broken = 0;
	for (const c of read.value.chunks) {
		if (!c.id.endsWith("logic.ms")) continue;
		for (const fn of c.functions) for (const inst of fn.source.code) {
			if (broken == 0 && inst.op == RaiserOpcode.LoadConst) {
				inst.b = 255;
				inst.c = 255;
				broken += 1;
			}
		}
	}
	assert broken == 1;
	const refused = reloadProgram(app, new Uint8Array(encodeRaiserArtifact(read.value, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, app.artifact!.defines)));
	assert !refused.ok && refused.error.kind == LoadErrorKind.Malformed, refused.ok ? "reloaded" : refused.error.message;
	assert textCall(app, "step") == "v1 2";
	removeAll(dir);
}

const PER_OS = `when (ios) {\n\tconst OS_NAME = "ios";\n} else when (macos) {\n\tconst OS_NAME = "macos";\n} else {\n\tconst OS_NAME = "native";\n}\n`
	+ `export function os(): string { return OS_NAME; }\n`;

function loadedOn(os: string, bytes: Uint8Array): Result<Interpreter, LoadError> {
	const was = _setRuntimeOsForTests(os);
	try {
		return loadProgram(bytes);
	} finally {
		_setRuntimeOsForTests(was);
	}
}

test "a runtime compiles guests for, and checks saved programs against, the OS it was compiled for" {
	assert RAISER_RUNTIME_OS == (platform == "darwin" ? "macos" : platform), RAISER_RUNTIME_OS;
	assert definedValue(testInterpreter().opts.defines, "os") == RAISER_RUNTIME_OS;
}

test "a program saved for ios takes its ios branches and loads on a runtime compiled for ios" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, PER_OS);
	const saved = saveProgram(testInterpreter(), `${dir}/main.ms`, "ios");
	assert saved.ok, saved.ok ? "" : saved.error[0].message;
	const loaded = loadedOn("ios", saved.value);
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	assert textCall(loaded.value, "os") == "ios", textCall(loaded.value, "os");
	removeAll(dir);
}

test "a program saved for ios is refused on a runtime compiled for macos, naming both" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, PER_OS);
	const refused = loadedOn("macos", savedBytesFor(testInterpreter(), `${dir}/main.ms`, "ios"));
	assert !refused.ok && refused.error.kind == LoadErrorKind.Fingerprint, refused.ok ? "loaded" : refused.error.message;
	if (!refused.ok) assert refused.error.message == "this program was saved for ios; this interpreter runs macos", refused.error.message;
	removeAll(dir);
}

test "saveProgram refuses an OS --os does not name, listing the ones it does" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, PER_OS);
	const saved = saveProgram(testInterpreter(), `${dir}/main.ms`, "plan9");
	assert !saved.ok;
	if (!saved.ok) assert saved.error[0].message.includes(`unknown --os target: "plan9"`) && saved.error[0].message.includes("ios, android"), saved.error[0].message;
	removeAll(dir);
}

test "a save for another OS twice in a row, with a save for the interpreter's own OS between, is warm the second time" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, PER_OS);
	const interp = testInterpreter();
	const first = saveProgram(interp, `${dir}/main.ms`, "ios");
	const saver = interp.savers.get("ios");
	assert first.ok && saver != null;
	assert saver!.session.check.rechecked.size > 0;
	assert saveProgram(interp, `${dir}/main.ms`).ok;
	const second = saveProgram(interp, `${dir}/main.ms`, "ios");
	removeAll(dir);
	assert interp.savers.get("ios") === saver;
	assert saver!.session.check.rechecked.size == 0, `${saver!.session.check.rechecked.size} modules checked again`;
	assert second.ok;
	if (first.ok && second.ok) assert sameSaved(first.value, second.value), "the warm save for ios differs from the first";
}

const PER_DEFINE = `let style = "plain";\nwhen (fancy) { style = "fancy"; }\nexport function step(): string { return style; }\n`;

test "a saved program records the defines it was compiled under, and saving for another OS keeps them" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, PER_DEFINE);
	const fancy = testInterpreter();
	defineSymbol(fancy.opts.defines, "fancy", "true");
	const loaded = loadProgram(savedBytes(fancy, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	assert textCall(loaded.value, "step") == "fancy";
	assert loaded.value.artifact!.defines.includes(" -d:fancy=true"), loaded.value.artifact!.defines;
	const forIos = loadedOn("ios", savedBytesFor(fancy, `${dir}/main.ms`, "ios"));
	assert forIos.ok, forIos.ok ? "" : forIos.error.message;
	const defines = forIos.value.artifact!.defines;
	assert forIos.value.artifact!.os == "ios" && defines.includes(" -d:fancy=true") && defines.includes(" -d:os=ios") && defines.includes(" -d:ios=true"), defines;
	removeAll(dir);
}

function appChunkId(bytes: Uint8Array, os: string): string {
	const read = readRaiserArtifact(rawBytes(bytes), RAISER_RUNTIME_FINGERPRINT, os, compileHostRoutines(null));
	if (!read.ok) return `unreadable: ${read.error.message}`;
	for (const c of read.value.chunks) if (c.id.endsWith("app.ms")) return c.id;
	return "no app chunk";
}

// A project whose generated entry imports an app module beside its own directory.
function generatedEntryProject(buildMs: string, entry: string): string {
	const dir = projectDir();
	for (const sub of ["src", "gen", "kit"]) ensureDir(`${dir}/${sub}`);
	writeFile(`${dir}/build.ms`, buildMs);
	writeFile(`${dir}/kit/index.ms`, `export function kitName(): string { return "kit"; }\n`);
	writeFile(`${dir}/src/app.ms`, `export function label(): string { return "app"; }\n`);
	writeFile(`${dir}/gen/main.ms`, entry);
	return dir;
}

test "a program saved for another OS keys the project's modules as app chunks, as a save for its own OS does" {
	const dir = generatedEntryProject(`const config = {};\nexport default config;\n`, `import { label } from "../src/app";\nexport function where(): string { return label(); }\n`);
	const editor = configuredInterpreter(dir);
	const own = appChunkId(savedBytes(editor, `${dir}/gen/main.ms`), RAISER_RUNTIME_OS);
	const forIos = appChunkId(savedBytesFor(editor, `${dir}/gen/main.ms`, "ios"), "ios");
	assert own == "src/app.ms" && forIos == "src/app.ms", `${own} | ${forIos}`;
	removeAll(dir);
}

test "a program saved for another OS resolves the project's deps and reads its projectDir, as a save for its own OS does" {
	const dir = generatedEntryProject(`const config = { deps: { "kit": "file:./kit" } };\nexport default config;\n`,
		`import { label } from "../src/app";\nimport { kitName } from "kit";\nimport { define } from "std/meta";\n`
		+ `const project = @comptime { return define("projectDir"); };\n`
		+ `export function where(): string { return \`\${label()} \${kitName()} \${project}\`; }\n`);
	const editor = configuredInterpreter(dir);
	const forIos = saveProgram(editor, `${dir}/gen/main.ms`, "ios");
	assert forIos.ok, forIos.ok ? "" : forIos.error[0].message;
	const here = loadProgram(savedBytes(editor, `${dir}/gen/main.ms`));
	const there = loadedOn("ios", forIos.value);
	assert here.ok && there.ok, here.ok ? (there.ok ? "" : there.error.message) : here.error.message;
	const expected = textCall(here.value, "where");
	assert expected.startsWith("app kit ") && expected.length > "app kit ".length && textCall(there.value, "where") == expected, `${expected} | ${textCall(there.value, "where")}`;
	removeAll(dir);
}

test "a reload compiled under other defines than the running program needs a restart, naming the define" {
	const dir = projectDir();
	writeFile(`${dir}/main.ms`, PER_DEFINE);
	const loaded = loadProgram(savedBytes(testInterpreter(), `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	const fancy = testInterpreter();
	defineSymbol(fancy.opts.defines, "fancy", "true");
	for (const inPlace of [false, true]) {
		const bytes = savedBytes(fancy, `${dir}/main.ms`);
		const refused = inPlace ? reloadProgramInPlace(app, bytes) : reloadProgram(app, bytes);
		assert !refused.ok && refused.error.kind == LoadErrorKind.RestartRequired, refused.ok ? "reloaded" : refused.error.message;
		if (!refused.ok) assert refused.error.message.includes("-d:fancy=true added"), refused.error.message;
	}
	assert textCall(app, "step") == "plain";
	removeAll(dir);
}

test "a program saved in the format before the target OS was recorded is refused by its format" {
	const dir = scratchDir();
	writeFile(`${dir}/main.ms`, PER_OS);
	const bytes = rawBytes(savedBytes(testInterpreter(), `${dir}/main.ms`));
	bytes[4] = 2;
	const refused = loadProgram(new Uint8Array(bytes));
	assert !refused.ok && refused.error.kind == LoadErrorKind.Format, refused.ok ? "loaded" : refused.error.message;
	if (!refused.ok) assert refused.error.message == "the program is format 1; this runtime reads format 2", refused.error.message;
	removeAll(dir);
}

test "a changed library chunk needs a restart, and the running program keeps running" {
	const dir = projectDir();
	ensureDir(`${dir}/lib`);
	ensureDir(`${dir}/app`);
	writeFile(`${dir}/lib/logic.ms`, `export function label(): string { return "v1"; }\n`);
	writeFile(`${dir}/app/main.ms`, STEPPER.replace("./logic", "../lib/logic"));
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/app/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textCall(app, "step") == "v1 1";
	writeFile(`${dir}/lib/logic.ms`, `export function label(): string { return "v2"; }\n`);
	const refused = reloadProgram(app, savedBytes(editor, `${dir}/app/main.ms`));
	assert !refused.ok && refused.error.kind == LoadErrorKind.RestartRequired && refused.error.message.includes("logic.ms"), refused.ok ? "reloaded" : refused.error.message;
	assert textCall(app, "step") == "v1 2";
	removeAll(dir);
}

function refusal(r: Result<Reload, LoadError>): string {
	return r.ok ? "" : `refused (${r.error.kind}): ${r.error.message}`;
}

// The text a routine returns, or its failure, so an assertion shows which.
function textOf(interp: Interpreter, name: string): string {
	const r = callRoutine(interp, routineOf(interp, name), []);
	return r.ok ? r.value.text() : `failed: ${r.error}`;
}

function intOf(interp: Interpreter, routine: Routine): string {
	const r = callRoutine(interp, routine, []);
	return r.ok ? `${unboxInt(r.value.root)}` : `failed: ${r.error}`;
}

function appChunks(reload: Result<Reload, LoadError>): string {
	return reload.ok ? reload.value.reloaded.filter((id: string): boolean => id != "").join(",") : refusal(reload);
}

const INDIRECT_LOGIC = `export struct Pair {\n\tfirst: int32;\n\tsecond: int32;\n}\n\nlet calls: int32 = 0;\n\n`
	+ `export function base(): int32 { return 7; }\n\nexport function tick(): int32 {\n\tcalls += 1;\n\treturn calls;\n}\n\n`
	+ `function offset(): int32 { return 3; }\n\nexport function value(): int32 { return base() + offset(); }\n\n`
	+ `export function pair(scale: int32): Pair { return { first: scale, second: scale * 2 }; }\n`;

test "an in-place reload runs an edited body, keeps each module variable's value, and a held routine reaches the new body" {
	const dir = projectDir();
	writeFile(`${dir}/logic.ms`, INDIRECT_LOGIC);
	writeFile(`${dir}/main.ms`, `import { base, pair, tick, value } from "./logic";\nconst held: () => int32 = base;\n`
		+ `export function indirect(): int32 { return value() + pair(10).second + held(); }\nexport function ticks(): int32 { return tick(); }\n`);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	const indirect = routineOf(app, "indirect");
	const ticks = routineOf(app, "ticks");
	assert intOf(app, indirect) == "37", intOf(app, indirect);
	assert intOf(app, ticks) == "1", intOf(app, ticks);
	assert intOf(app, ticks) == "2", intOf(app, ticks);
	writeFile(`${dir}/logic.ms`, INDIRECT_LOGIC.replace("return 7;", "return 70;").replace("calls += 1;", "calls += 10;"));
	const swapped = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert appChunks(swapped) == "logic.ms", appChunks(swapped);
	assert intOf(app, indirect) == "163", intOf(app, indirect);
	assert intOf(app, ticks) == "12", intOf(app, ticks);
	removeAll(dir);
}

test "a string constant a module variable holds across an in-place reload equals the same text in the new body" {
	const dir = projectDir();
	const logic = `let kept: string = "";\nexport function keep(): void { kept = "held across the reload"; }\n`
		+ `export function check(): string { return \`\${kept == "held across the reload"} v1\`; }\n`;
	writeFile(`${dir}/logic.ms`, logic);
	writeFile(`${dir}/main.ms`, `import { keep, check } from "./logic";\nexport function hold(): string { keep(); return check(); }\nexport function compare(): string { return check(); }\n`);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textCall(app, "hold") == "true v1";
	writeFile(`${dir}/logic.ms`, logic.replace("} v1", "} v2"));
	const swapped = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert appChunks(swapped) == "logic.ms", appChunks(swapped);
	assert textCall(app, "compare") == "true v2";
	removeAll(dir);
}

const CELL = `let hits: int32 = 0;\n\nexport class Cell<T> {\n\tprivate value: T;\n\n\tconstructor(value: T) {\n\t\tthis.value = value;\n\t}\n\n`
	+ `\tget(): T {\n\t\thits += 1;\n\t\treturn this.value;\n\t}\n}\n\nexport function hitCount(): int32 { return hits; }\n\n`
	+ `export function wrap<T>(value: T): Cell<T> {\n\thits += 1;\n\treturn new Cell<T>(value);\n}\n`;

test "an in-place reload adds an instance of another module's generic over the app's own type" {
	const dir = projectDir();
		ensureDir(`${dir}/app`);
	writeFile(`${dir}/app/cell.ms`, CELL);
	const before = `import { Cell, wrap, hitCount } from "./cell";\n\nclass Item {\n\tname: string = "i";\n}\n\n`;
	writeFile(`${dir}/app/logic.ms`, before + `export function run(): int32 {\n\tconst items = new Map<string, Item>();\n\titems.set("a", new Item());\n`
		+ `\tconst c = wrap(new Cell<int32>(5).get());\n\treturn (c.get() + hitCount() + items.size) as int32;\n}\n`);
	writeFile(`${dir}/app/main.ms`, `import { run } from "./logic";\nexport function runs(): int32 { return run(); }\n`);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/app/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	const runs = routineOf(app, "runs");
	assert intOf(app, runs) == "9", intOf(app, runs);
	writeFile(`${dir}/app/logic.ms`, before + `class Tag {\n\tlabel: string = "tag";\n}\n\n`
		+ `export function run(): int32 {\n\tconst items = new Map<string, Item>();\n\titems.set("a", new Item());\n\tconst tag = wrap(new Tag());\n`
		+ `\tconst c = wrap(new Cell<int32>(5).get());\n\treturn (c.get() + hitCount() + items.size + tag.get().label.length) as int32;\n}\n`);
	const swapped = reloadProgramInPlace(app, savedBytes(editor, `${dir}/app/main.ms`));
	assert appChunks(swapped).includes("logic.ms") && !appChunks(swapped).includes("main.ms") && !appChunks(swapped).includes("refused"), appChunks(swapped);
	assert intOf(app, runs) == "16", intOf(app, runs);
	removeAll(dir);
}

test "an in-place reload of an app edit that instantiates a library generic over new app types reloads only the app chunk" {
	const dir = projectDir();
	ensureDir(`${dir}/lib`);
	ensureDir(`${dir}/app`);
	writeFile(`${dir}/lib/cell.ms`, CELL);
	const before = `import { Cell, wrap, hitCount } from "../lib/cell";\n\nclass Item {\n\tname: string = "i";\n}\n\n`;
	writeFile(`${dir}/app/logic.ms`, before + `export function run(): int32 {\n\tconst items = new Map<string, Item>();\n\titems.set("a", new Item());\n`
		+ `\tconst c = wrap(new Cell<int32>(5).get());\n\treturn (c.get() + hitCount() + items.size) as int32;\n}\n`);
	writeFile(`${dir}/app/main.ms`, `import { run } from "./logic";\nexport function runs(): int32 { return run(); }\n`);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/app/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	const runs = routineOf(app, "runs");
	assert intOf(app, runs) == "9", intOf(app, runs);
	writeFile(`${dir}/app/logic.ms`, before + `class Tag {\n\tlabel: string = "tag";\n}\n\n`
		+ `export function run(): int32 {\n\tconst items = new Map<string, Item>();\n\titems.set("a", new Item());\n\tconst tags = new Map<string, Tag>();\n\ttags.set("t", new Tag());\n`
		+ `\tconst tag = wrap(new Tag());\n\tconst c = wrap(new Cell<int32>(5).get());\n\treturn (c.get() + hitCount() + items.size + tags.size + tag.get().label.length) as int32;\n}\n`);
	const swapped = reloadProgramInPlace(app, savedBytes(editor, `${dir}/app/main.ms`));
	assert appChunks(swapped) == "logic.ms", appChunks(swapped);
	assert intOf(app, runs) == "17", intOf(app, runs);
	removeAll(dir);
}

test "an in-place reload keeps a generic's state across new instances and an edit of its private helper" {
	const dir = projectDir();
	const cell = `let hits: int32 = 0;\n\nfunction advance(n: int32): int32 { return n + 1; }\n\n`
		+ `export function echo<T>(value: T): T {\n\thits = advance(hits);\n\treturn value;\n}\n\nexport function hitCount(): int32 { return hits; }\n`;
	writeFile(`${dir}/cell.ms`, cell);
	writeFile(`${dir}/a.ms`, `import { echo } from "./cell";\nexport function runA(): string { return echo<int32>(5).toString(); }\n`);
	writeFile(`${dir}/b.ms`, `import { echo } from "./cell";\nexport function runB(): string { return echo<int32>(7).toString(); }\n`);
	writeFile(`${dir}/main.ms`, `import { runA } from "./a";\nimport { runB } from "./b";\nimport { hitCount } from "./cell";\n`
		+ "export function show(): string { const a = runA(); const b = runB(); return `${a} ${b} hits ${hitCount()}`; }\n");
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textOf(app, "show") == "5 7 hits 2", textOf(app, "show");
	writeFile(`${dir}/a.ms`, `import { echo } from "./cell";\nexport function runA(): string {\n\tconst text = echo<string>("new");\n\treturn text + echo<int64>(9).toString();\n}\n`);
	writeFile(`${dir}/b.ms`, `import { echo } from "./cell";\nexport function runB(): string {\n\tconst text = echo<string>("b");\n\treturn text + echo<int32>(8).toString();\n}\n`);
	const generics = appChunks(reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`)));
	assert generics == "a.ms,b.ms", generics;
	assert textOf(app, "show") == "new9 b8 hits 6", textOf(app, "show");
	writeFile(`${dir}/cell.ms`, cell.replace("let hits: int32 = 0;", "let hits: int32 = 999;").replace("n + 1", "n + 10"));
	const helper = appChunks(reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`)));
	assert helper == "cell.ms", helper;
	assert textOf(app, "show") == "new9 b8 hits 46", textOf(app, "show");
	removeAll(dir);
}

const SHAPES = `export class Shape {\n\tside: int32;\n\n\tconstructor(side: int32) {\n\t\tthis.side = side;\n\t}\n\n\tarea(): int32 { return 0; }\n}\n\n`
	+ `export class Square extends Shape {\n\tarea(): int32 { return this.side * this.side; }\n}\n\n`
	+ `export function makeSquare(side: int32): Shape { return new Square(side); }\n`;

test "an in-place reload that changes a class layout is refused as needing a restart, and the program keeps its state" {
	const dir = projectDir();
	writeFile(`${dir}/shapes.ms`, SHAPES);
	writeFile(`${dir}/main.ms`, `import { Shape, makeSquare } from "./shapes";\nconst kept: Shape = makeSquare(3);\nlet count: int32 = 0;\n`
		+ "export function step(): string { count += 1; return `${kept.area()} ${count}`; }\n");
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textOf(app, "step") == "9 1", textOf(app, "step");
	writeFile(`${dir}/shapes.ms`, SHAPES.replace("\tside: int32;\n", "\tside: int32;\n\tlabel: string = \"s\";\n"));
	const refused = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert !refused.ok && refused.error.kind == LoadErrorKind.RestartRequired, refused.ok ? "reloaded" : refused.error.message;
	if (!refused.ok) assert refused.error.message.includes("'Shape'") && refused.error.message.includes("shapes.ms"), refused.error.message;
	assert textOf(app, "step") == "9 2", textOf(app, "step");
	writeFile(`${dir}/shapes.ms`, SHAPES.replace("this.side * this.side", "this.side * this.side * 2"));
	const edited = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert edited.ok, refusal(edited);
	assert textOf(app, "step") == "18 3", textOf(app, "step");
	removeAll(dir);
}

const LIFECYCLE = `@beforeReload\nfunction quiesce(): void { console.log("before v1"); }\n\n@afterReload\nfunction resume(): void { console.log("after v1"); }\n\n`
	+ `export function label(): string { return "v1"; }\n`;

test "an in-place reload quiesces the old generation and resumes the new one, and a throwing handler rolls it back" {
	const dir = projectDir();
	writeFile(`${dir}/lifecycle.ms`, LIFECYCLE);
	writeFile(`${dir}/main.ms`, `import { label } from "./lifecycle";\nlet count: int32 = 0;\n`
		+ "export function step(): string { count += 1; return `${label()} ${count}`; }\n");
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	assert textOf(app, "step") == "v1 1", textOf(app, "step");
	writeFile(`${dir}/lifecycle.ms`, LIFECYCLE.replaceAll("v1", "v2"));
	const swapped = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert swapped.ok, refusal(swapped);
	const printed = (swapped.ok ? swapped.value.output : []).map((line: string): string => line.trim()).join("|");
	assert printed == "before v1|after v2", printed;
	assert textOf(app, "step") == "v2 2", textOf(app, "step");
	writeFile(`${dir}/lifecycle.ms`, LIFECYCLE.replaceAll("v1", "v3").replace(`console.log("after v3");`, `throw new Error("cannot resume");`));
	const refused = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert !refused.ok && refused.error.kind == LoadErrorKind.Rejected, refused.ok ? "reloaded" : refused.error.message;
	if (!refused.ok) assert refused.error.message.includes("after-reload handler") && refused.error.message.includes("rolled back lifecycle.ms"), refused.error.message;
	if (!refused.ok) assert refused.error.message.includes("cannot resume"), refused.error.message;
	assert textOf(app, "step") == "v2 3", textOf(app, "step");
	removeAll(dir);
}

test "a host reads what a loaded program prints in later calls, through a reload and an in-place reload" {
	const dir = projectDir();
	writeFile(`${dir}/lifecycle.ms`, LIFECYCLE);
	writeFile(`${dir}/main.ms`, `import { label } from "./lifecycle";\nconsole.log("loaded");\nexport function step(): void { console.log(label()); }\n`);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	const heard: string[] = [];
	app.printSink = (text: string): void => { heard.push(text.trim()); };
	const step = (): void => {
		const r = callRoutine(app, routineOf(app, "step"), []);
		if (!r.ok) throw new Error(r.error);
	};
	step();
	writeFile(`${dir}/lifecycle.ms`, LIFECYCLE.replaceAll("v1", "v2"));
	const reloaded = reloadProgram(app, savedBytes(editor, `${dir}/main.ms`));
	assert reloaded.ok, refusal(reloaded);
	step();
	writeFile(`${dir}/lifecycle.ms`, LIFECYCLE.replaceAll("v1", "v3"));
	const swapped = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert swapped.ok, refusal(swapped);
	step();
	assert heard.join("|") == "v1|loaded|v2|before v2|after v3|v3", heard.join("|");
	removeAll(dir);
}

test "a refused in-place reload names what its before-reload handler or a new initializer threw" {
	const dir = projectDir();
	writeFile(`${dir}/lifecycle.ms`, `@beforeReload\nfunction quiesce(): void { throw new Error("cannot quiesce"); }\n\nexport function label(): string { return "v1"; }\n`);
	writeFile(`${dir}/main.ms`, `import { label } from "./lifecycle";\nexport function step(): string { return label(); }\n`);
	const editor = testInterpreter();
	const loaded = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert loaded.ok, loaded.ok ? "" : loaded.error.message;
	const app = loaded.value;
	writeFile(`${dir}/lifecycle.ms`, `export function label(): string { return "v2"; }\n`);
	const quiesce = reloadProgramInPlace(app, savedBytes(editor, `${dir}/main.ms`));
	assert !quiesce.ok, "reloaded past a throwing before-reload handler";
	if (!quiesce.ok) assert quiesce.error.message.includes("before-reload handler") && quiesce.error.message.includes("cannot quiesce"), quiesce.error.message;
	const fresh = loadProgram(savedBytes(editor, `${dir}/main.ms`));
	assert fresh.ok, fresh.ok ? "" : fresh.error.message;
	writeFile(`${dir}/lifecycle.ms`, `function fail(): string { throw new Error("cannot init"); }\nconst first: string = fail();\nexport function label(): string { return first; }\n`);
	const init = reloadProgramInPlace(fresh.value, savedBytes(editor, `${dir}/main.ms`));
	assert !init.ok, "reloaded past a throwing initializer";
	if (!init.ok) assert init.error.message.includes("initializer") && init.error.message.includes("cannot init"), init.error.message;
	removeAll(dir);
}

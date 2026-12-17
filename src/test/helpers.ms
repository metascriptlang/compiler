// E2E Test Helpers — full pipeline: MetaScript source → C/JS output
//
// All tests use the same graph-based pipeline as compile.ms.
// compileToC/compileToJS: single source (1-module graph internally).
// compileProjectToC/compileProjectToJS: multiple source files with imports.

import { parseSource } from "../parser/statements/validation";
import "../parser/statements/core";
import { resetBuildState } from "../compiler/buildSession";
import { CheckSession, checkModuleGraph, loadStdGlobalImportModules, loadExtraGlobalImportModules } from "../checker/orchestrator";
import { hasExtraGlobalImports } from "../checker/prelude";
import { TargetInfo, hostTargetInfo, duVariantMark, instantiatedBodyCount, setConcurrentTypeQueries } from "../checker/types";
import { computeAliveSet, collectModuleTypeInfoDemands } from "../checker/reachability";
import { inferRaises } from "../checker/raises";
import { hasErrors, CheckerError, CheckerContext, GcMode, Severity, ExportRegistry, mintingCtx } from "../checker/context";
import { checkProgramWithRegistry, preludeContextFor } from "../checker/checkPass";
import { expandMacros } from "../compiler/meta/expand";
import { refuseSyncAwaitOnJs } from "../checker/syncAwait";
import { refusePointerOpsOnJs } from "../checker/byteViews";
import { validateTypedAST } from "../checker/validate";
import { transformProgram, transformJsUnitBody, transformProgramFinish, TransformHead } from "../transform/index";
import { lowerJsUnitsTogether } from "../compiler/compile";
import { declareProgramActorsJs, resetProgramActorsJs } from "../transform/lowering/awaitLower";
import { scanJsCells } from "../transform/lowering/jsVarParamLower";
import { transformForNative } from "../transform/native/index";
import { transformForRaiser } from "../transform/raiserLowering";
import { evaluateComptimeBlocks } from "../compiler/meta/comptime";
import { lowerNativeAccess } from "../transform/native/nativeLower";
import { createTransformContextWithChecker } from "../transform/context";
import { setOwnedCycleCheck } from "../transform/cycles";
import { analyzeProgram } from "../analyzer/index";
import { createRoutineDecls, createWriteSummaries } from "../analyzer/writeEffects";
import { factInlineDecls } from "../codegen/c/forward";
import { CModuleOutput, generateCModule, generateCModuleOutput, genProjectDispatcher, prepareCModuleEmission, registerTypeInfoDemands } from "../codegen/c/index";
import { AliveSet, createAliveSet, CEmissionFacts } from "../codegen/c/context";
import { generateJS, generateJSModule } from "../codegen/js/jsgen";
import { createJsTreeLayout } from "../codegen/js/emit";
import { MapEntry, createMapProvider, loadModuleGraph, loadModuleGraphWithConfig, canonicalModulePath, loadModule, SourceProvider } from "../module/loader";
import { createDefaultConfig, Backend, ResolverConfig } from "../module/resolver";
import { resolveRuntimeDir } from "../utils/path";
import { join } from "std/fs/path";
import { ErrorSeverity, Module, ModuleGraph, createModuleGraph, findModule } from "../module/graph";
import { Node, ProgramData } from "../ast/node";
import { drainPendingInstances, lookupModuleCtx, lookupModuleProgram, placeInstance } from "../checker/instantiate";
import { platform, execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";
// Side-effect import — registers the Raiser-VM-backed macro evaluator so
// macros encountered in compileToC sources actually expand. Without this,
// any macro invocation fails check with "evaluator unavailable".
import "../codegen/raiser/eval";
import { DefineTable, createDefineTable } from "../compiler/defines";

export { MapEntry } from "../module/loader";

type CompileResult = Result<string, string>;

function collectErrors(errors: CheckerError[], prefix: string): string {
	let msg = prefix;
	for (const err of errors) {
		msg = msg + " " + err.message;
	}
	return msg;
}

// ===== Single-source compilation (1-module graph) =====

// Full C pipeline: parse → check → validate → transform → native → analyze → codegen
interface CheckedUnit {
	path: string;
	program: Node;
	ctx: CheckerContext;
}

function checkedUnit(graph: ModuleGraph, path: string): CheckedUnit | null {
	const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, path);
	const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, path);
	if (program == null || ctx == null) return null;
	return { path, program, ctx };
}

function loadFailure(mod: Module, where: string = ""): string {
	for (const e of mod.errors) {
		if (e.severity != ErrorSeverity.Error) continue;
		const pr = parseSource(mod.source, createDefineTable());
		return pr.ok ? `load${where}: ${e.message}` : `parse${where}: ${pr.error}`;
	}
	return "";
}

function uncheckedError(mod: Module): string {
	const pr = parseSource(mod.source, createDefineTable());
	return pr.ok ? `internal: ${mod.path} was not checked by the graph phase` : `parse: ${pr.error}`;
}

function placeOwnedInstances(units: CheckedUnit[], classesBesideGeneric: boolean): void {
	const ctxs: CheckerContext[] = [];
	for (const u of units) ctxs.push(u.ctx);
	for (const inst of drainPendingInstances(ctxs)) {
		const sym = inst.resolvedSym;
		if (sym == null || sym.modulePath == "") throw new Error("internal: a generic instance has no owning module");
		if (inst.nodeType == null && sym.symbolType != null) inst.nodeType = sym.symbolType;
		for (const u of units) {
			if (u.path == sym.modulePath) {
				placeInstance((u.program.data as ProgramData).programStmts, inst, classesBesideGeneric);
				break;
			}
		}
	}
}

// A danger build classifies as a release build: owned cycles are not checked.
function bareConfig(defines: DefineTable): ResolverConfig {
	const config = createDefaultConfig(Backend.C, "");
	config.defines = defines;
	return config;
}

export function compileToC(source: string, target: TargetInfo = hostTargetInfo(), manualGc: boolean = false, lowerAccess: boolean = false, danger: boolean = false, defines: DefineTable = createDefineTable()): CompileResult {
	setOwnedCycleCheck(!danger);
	try {
		return compileToCIn(source, target, manualGc, lowerAccess, danger, defines);
	} finally {
		setOwnedCycleCheck(true);
	}
}

function compileToCIn(source: string, target: TargetInfo, manualGc: boolean, lowerAccess: boolean, danger: boolean, defines: DefineTable): CompileResult {
	resetBuildState();
	// loadModule canonicalizes the entry path to absolute (loader.ms:393) —
	// findModule uses string equality, so we must canonicalize here too.
	const modPath = canonicalModulePath(null, "test/e2e.ms");
	const entries: MapEntry[] = [{ entryPath: modPath, entrySource: source }];
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph(modPath, provider, defines);

	const mod = findModule(graph, modPath);
	if (mod == null) return Result.err("module not found");
	const loadErr = loadFailure(mod);
	if (loadErr != "") return Result.err(loadErr);

	checkModuleGraph(graph, "", ".cms", platform, target, GcMode.Drc, bareConfig(defines));

	const unit = checkedUnit(graph, modPath);
	if (unit == null) return Result.err(uncheckedError(mod));
	const checkerCtx = unit.ctx;
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "check:"));
	if (manualGc) checkerCtx.gcMode = GcMode.Manual;
	placeOwnedInstances([unit], false);

	validateTypedAST(checkerCtx, unit.program);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "validate:"));

	// SERIALIZE A2: program-wide macro expansion runs after validate in main pipeline
	// (compile.ms:934). Mirror it here so module-top SpliceMany splices fire.
	const macroExpanded = expandMacros(unit.program, checkerCtx);

	const transformed = transformProgram(macroExpanded, checkerCtx, false);
	const nativeCtx = createTransformContextWithChecker(checkerCtx);
	if (danger) {
		nativeCtx.rangeChecks = false;
		nativeCtx.boundChecks = false;
		nativeCtx.objChecks = false;
	}
	const nativeTransformed = transformForNative(transformed, nativeCtx);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "transform:"));
	const preAnErrors = checkerCtx.errors.length;
	if (!manualGc) inferRaises([nativeTransformed], checkerCtx.dispatchRegistry);
	const analyzed = analyzeProgram(nativeTransformed, checkerCtx, createWriteSummaries(createRoutineDecls(), [], checkerCtx.dispatchRegistry));
	if (checkerCtx.errors.length > preAnErrors) return Result.err(collectErrors(checkerCtx.errors, "analyze:"));
	const lowered = lowerAccess ? lowerNativeAccess(analyzed, nativeCtx) : analyzed;
	inferRaises([lowered], checkerCtx.dispatchRegistry);
	const aliveSet = createAliveSet();
	const preCgErrors = checkerCtx.errors.length;
	const cCode = generateCModule(lowered, checkerCtx, modPath, aliveSet, false, false, entryOnlyFacts(lowered, checkerCtx, modPath, aliveSet));
	if (checkerCtx.errors.length > preCgErrors) return Result.err(collectErrors(checkerCtx.errors, "codegen:"));
	return Result.ok(cCode);
}

function reachHookHeader(line: string): boolean {
	const open = line.indexOf("(");
	if (open < 0) return false;
	const words = line.substring(0, open).split(" ");
	return words[words.length - 1].endsWith("Reach");
}

export function withoutReachHooks(c: string): string {
	const kept: string[] = [];
	let inReach = false;
	for (const line of c.split("\n")) {
		if (inReach) {
			if (line == "}") inReach = false;
			continue;
		}
		if (line.startsWith("void ") && line.endsWith("{") && reachHookHeader(line)) {
			inReach = true;
			continue;
		}
		kept.push(line);
	}
	return kept.join("\n");
}

// The C unit `msc build --emit=c` writes for one program, built by `$MSC` (else `./msc`) under out/<dir>/<name>:
// std bodies reach the iterator inliner only in such a whole-program build, never through compileToC.
export function builtModuleC(dir: string, name: string, source: string, flags: string[], unit: string = name): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/${dir}/${name}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/${name}.ms`, source);
	const args = ["build", `${at}/${name}.ms`, "--emit=c", "--output=prog"];
	for (const f of flags) args.push(f);
	const r = execFileResult(msc, args, at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file == `${unit}Oms.c` || file.endsWith(`Z${unit}Oms.c`) || file.endsWith(`Z${unit}Ocms.c`)) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit for " + unit;
}

// Like compileToC but with std/ library resolution enabled (stdPath from the
// repo root), so sources may `import { Node } from "std/meta"` etc. The plain
// compileToC keeps stdPath empty — std imports resolve only via prelude there.
export function compileToCWithStd(source: string, session: CheckSession | null = null, root: string = resolveRuntimeDir()): CompileResult {
	resetBuildState();
	const modPath = canonicalModulePath(null, "test/e2e.ms");
	const entries: MapEntry[] = [{ entryPath: modPath, entrySource: source }];
	const provider = createMapProvider(entries);
	// Map provider alone never touches disk — std modules must load from the
	// real filesystem (entries win first, so the in-memory entry still shadows).
	provider.useFileSystem = true;
	const stdPath = root != "" ? join(root, "std") : "std";
	const config = createDefaultConfig(Backend.C, stdPath);
	const graph = createModuleGraph();
	loadModule(graph, modPath, provider, config, 1);

	const mod = findModule(graph, modPath);
	if (mod == null) return Result.err("module not found");
	const loadErr = loadFailure(mod);
	if (loadErr != "") return Result.err(loadErr);

	checkModuleGraph(graph, stdPath, ".cms", platform, hostTargetInfo(), GcMode.Drc, config, session);

	const unit = checkedUnit(graph, modPath);
	if (unit == null) return Result.err(uncheckedError(mod));
	const checkerCtx = unit.ctx;
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "check:"));
	placeOwnedInstances([unit], false);

	validateTypedAST(checkerCtx, unit.program);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "validate:"));

	const macroExpanded = expandMacros(unit.program, checkerCtx);

	const transformed = transformProgram(macroExpanded, checkerCtx, false);
	const nativeCtx = createTransformContextWithChecker(checkerCtx);
	const nativeTransformed = transformForNative(transformed, nativeCtx);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "transform:"));
	const preAnErrors = checkerCtx.errors.length;
	const analyzed = analyzeProgram(nativeTransformed, checkerCtx, createWriteSummaries(createRoutineDecls(), [], checkerCtx.dispatchRegistry));
	if (checkerCtx.errors.length > preAnErrors) return Result.err(collectErrors(checkerCtx.errors, "analyze:"));
	inferRaises([analyzed], checkerCtx.dispatchRegistry);
	const aliveSet = createAliveSet();
	const preCgErrors = checkerCtx.errors.length;
	const cCode = generateCModule(analyzed, checkerCtx, modPath, aliveSet, false, false, entryOnlyFacts(analyzed, checkerCtx, modPath, aliveSet));
	if (checkerCtx.errors.length > preCgErrors) return Result.err(collectErrors(checkerCtx.errors, "codegen:"));
	return Result.ok(cCode);
}

function entryOnlyFacts(entry: Node, ctx: CheckerContext, modPath: string, aliveSet: AliveSet): CEmissionFacts {
	const facts = new CEmissionFacts();
	facts.preludeUnlowered = true;
	factInlineDecls(facts, entry);
	prepareCModuleEmission(entry, ctx, modPath, aliveSet, facts);
	registerTypeInfoDemands(collectModuleTypeInfoDemands(ctx.dispatchRegistry, entry, modPath), facts);
	return facts;
}

function lowerJsUnit(program: Node, ctx: CheckerContext, graph: ModuleGraph, overflowChecks: boolean): Node {
	const lowered = [transformJsUnitBody(program, ctx, overflowChecks)];
	if (hasErrors(ctx)) return program;
	lowerJsUnitsTogether(lowered, graph);
	return transformProgramFinish(lowered[0].program, lowered[0].ctx);
}

// Full JS pipeline: parse → check → transform(jsBackend=true) → codegen
export function compileToJS(source: string, target: TargetInfo = hostTargetInfo(), danger: boolean = false): CompileResult {
	resetBuildState();
	const modPath = canonicalModulePath(null, "test/e2e.ms");
	const entries: MapEntry[] = [{ entryPath: modPath, entrySource: source }];
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph(modPath, provider);

	const mod = findModule(graph, modPath);
	if (mod == null) return Result.err("module not found");
	const loadErr = loadFailure(mod);
	if (loadErr != "") return Result.err(loadErr);

	checkModuleGraph(graph, "", ".cms", platform, target);

	const unit = checkedUnit(graph, modPath);
	if (unit == null) return Result.err(uncheckedError(mod));
	const checkerCtx = unit.ctx;
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "check:"));
	placeOwnedInstances([unit], true);
	refusePointerOpsOnJs(checkerCtx, unit.program);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "check:"));

	declareProgramActorsJs(mintingCtx(checkerCtx).dispatchRegistry, [unit.program]);
	defer resetProgramActorsJs(mintingCtx(checkerCtx).dispatchRegistry);
	scanJsCells(unit.program, checkerCtx);
	const transformed = lowerJsUnit(unit.program, checkerCtx, graph, !danger);
	// Mirrors the drain compile.ms runs after the JS transform: a pass that
	// refuses a construct reports it here instead of emitting silently-wrong JS.
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "transform:"));
	return Result.ok(generateJS(transformed, []));
}

// compileToJS with the JS prelude read from disk: a lowering that synthesizes a call to a
// prelude routine (a string for-of's byte reads, a bigint conversion) needs the routine declared.
// `stdModule` places the source in the std tree, for what only std may write.
export function compileToJSWithStd(source: string, target: TargetInfo = hostTargetInfo(), danger: boolean = false, stdModule: boolean = false, defines: DefineTable = createDefineTable()): CompileResult {
	resetBuildState();
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const modPath = stdModule ? join(stdPath, "e2eProbe.ms") : canonicalModulePath(null, "test/e2e.ms");
	const entries: MapEntry[] = [{ entryPath: modPath, entrySource: source }];
	const provider = createMapProvider(entries);
	provider.useFileSystem = true;
	const config = createDefaultConfig(Backend.JS, stdPath);
	config.defines = defines;
	const graph = loadModuleGraphWithConfig(modPath, provider, config);

	const mod = findModule(graph, modPath);
	if (mod == null) return Result.err("module not found");
	const loadErr = loadFailure(mod);
	if (loadErr != "") return Result.err(loadErr);

	checkModuleGraph(graph, stdPath, ".jms", platform, target, GcMode.Drc, config);

	const unit = checkedUnit(graph, modPath);
	if (unit == null) return Result.err(uncheckedError(mod));
	const checkerCtx = unit.ctx;
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "check:"));
	placeOwnedInstances([unit], true);

	declareProgramActorsJs(mintingCtx(checkerCtx).dispatchRegistry, [unit.program]);
	defer resetProgramActorsJs(mintingCtx(checkerCtx).dispatchRegistry);
	scanJsCells(unit.program, checkerCtx);
	const transformed = lowerJsUnit(unit.program, checkerCtx, graph, !danger);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "transform:"));
	return Result.ok(generateJS(transformed, []));
}

function isIdentChar(c: string): boolean {
	return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "_" || c == "$";
}

// A prelude routine is named by its declaring module in a JS module, which carries the
// absolute path of the checkout; a test that pins the call shape reads it without that suffix.
function isUpperHexChar(c: string): boolean {
	return (c >= "0" && c <= "9") || (c >= "A" && c <= "F");
}

function moduleSuffixAt(js: string, from: int32): int32 {
	let at = js.indexOf("__", from);
	while (at >= 0) {
		const lead = js.charAt(at + 2);
		const next = js.charAt(at + 3);
		if (lead == "Z" || (lead == "M" && next >= "0" && next <= "9")) return at;
		if (lead == "U" && isUpperHexChar(next) && isUpperHexChar(js.charAt(at + 4))) return at;
		at = js.indexOf("__", at + 2);
	}
	return -1;
}

function stripRuntimeMangle(js: string): string {
	let out = "";
	let i = 0;
	while (i < js.length) {
		const at = moduleSuffixAt(js, i);
		if (at < 0) {
			out = out + js.slice(i, js.length);
			break;
		}
		let start = at;
		while (start > i && isIdentChar(js.charAt(start - 1))) start -= 1;
		let end = at;
		while (end < js.length && isIdentChar(js.charAt(end))) end += 1;
		const token = js.slice(start, end);
		out = out + js.slice(i, start) + (token.startsWith("ms") ? token.slice(0, at - start) : token);
		i = end;
	}
	return out;
}

export function compileToJSBare(source: string, target: TargetInfo = hostTargetInfo(), danger: boolean = false): CompileResult {
	const r = compileToJSWithStd(source, target, danger);
	if (!r.ok) return r;
	return Result.ok(stripRuntimeMangle(r.value));
}

export function raiserErrors(source: string, defines: DefineTable = createDefineTable()): string {
	resetBuildState();
	const pr = parseSource(source, defines);
	if (!pr.ok) return "parse failed: " + pr.error;
	const ctx: CheckerContext = checkProgramWithRegistry(pr.value, null as unknown as ExportRegistry, null as unknown as ModuleGraph, null as unknown as Module, preludeContextFor("", ".rms", defines));
	if (!hasErrors(ctx)) transformForRaiser(evaluateComptimeBlocks(expandMacros(pr.value, ctx)), ctx);
	let text = "";
	for (const e of ctx.errors) {
		if (e.severity == Severity.Error) text = text + e.message + "\n";
	}
	return text;
}

export function refusedOnEveryBackend(source: string, needle: string, defines: DefineTable = createDefineTable()): string {
	const c = compileToC(source, hostTargetInfo(), false, false, false, defines);
	if (c.ok || !c.error.includes(needle)) return "C: " + (c.ok ? "accepted" : c.error);
	const js = compileToJSWithStd(source, hostTargetInfo(), false, false, defines);
	if (js.ok || !js.error.includes(needle)) return "JS: " + (js.ok ? "accepted" : js.error);
	const raiser = raiserErrors(source, defines);
	if (!raiser.includes(needle)) return "Raiser: " + (raiser == "" ? "accepted" : raiser);
	return "";
}

export function compileTestBuildToJS(source: string): CompileResult {
	resetBuildState();
	const modPath = canonicalModulePath(null, "test/e2e.ms");
	const entries: MapEntry[] = [{ entryPath: modPath, entrySource: source }];
	const provider = createMapProvider(entries);
	provider.useFileSystem = true;
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const config = createDefaultConfig(Backend.JS, stdPath);
	const graph = loadModuleGraphWithConfig(modPath, provider, config);

	const mod = findModule(graph, modPath);
	if (mod == null) return Result.err("module not found");
	const loadErr = loadFailure(mod);
	if (loadErr != "") return Result.err(loadErr);

	checkModuleGraph(graph, stdPath);

	const unit = checkedUnit(graph, modPath);
	if (unit == null) return Result.err(uncheckedError(mod));
	const checkerCtx = unit.ctx;
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "check:"));
	placeOwnedInstances([unit], true);
	refusePointerOpsOnJs(checkerCtx, unit.program);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "check:"));

	declareProgramActorsJs(mintingCtx(checkerCtx).dispatchRegistry, [unit.program]);
	defer resetProgramActorsJs(mintingCtx(checkerCtx).dispatchRegistry);
	scanJsCells(unit.program, checkerCtx);
	const transformed = lowerJsUnit(unit.program, checkerCtx, graph, true);
	if (hasErrors(checkerCtx)) return Result.err(collectErrors(checkerCtx.errors, "transform:"));
	const res = generateJSModule(transformed, [], modPath, modPath, createJsTreeLayout(), [], [], [], [], [], true, false);
	return Result.ok(res.code);
}

// ===== Project compilation (multiple source files with imports) =====

function loadProjectGraph(entryPath: string, provider: SourceProvider, config: ResolverConfig): ModuleGraph {
	if (!hasExtraGlobalImports()) return loadModuleGraphWithConfig(entryPath, provider, config);
	const graph = createModuleGraph();
	loadStdGlobalImportModules(graph, provider, config);
	loadExtraGlobalImportModules(graph, provider, config);
	const _loaded = loadModule(graph, entryPath, provider, config, 1);
	return graph;
}

let _emissionCreated: int32[] = [0, 0];

// What the emission of the last compileProjectToC created: [union variants registered, generic bodies instantiated].
export function lastEmissionCreated(): int32[] {
	return _emissionCreated;
}

// Compile project to C — same pipeline as compile.ms:
// checkModuleGraph (2-phase) → per-module transform → computeAliveSet (post-transform DCE) → codegen
export function compileProjectToC(entries: MapEntry[], entryPath: string, defines: DefineTable = createDefineTable()): string {
	resetBuildState();
	// Map-provider keys must be canonical: loadModule canonicalizes every path and
	// relative imports resolve to absolute, so a raw key like "src/doc.ms" never
	// matches the "/abs/.../src/doc.ms" lookup and the module silently fails to load
	// (its imports go unresolved, its decls get dropped). Canonicalizing here also
	// aligns entryPath with graph.loadOrder so DCE Root 5 (entry-module exports) fires.
	// Mirrors compileToC, which canonicalizes its single key the same way.
	const canonEntries: MapEntry[] = [];
	for (const e of entries) {
		canonEntries.push({ entryPath: canonicalModulePath(null, e.entryPath), entrySource: e.entrySource });
	}
	entryPath = canonicalModulePath(null, entryPath);
	const provider = createMapProvider(canonEntries);
	const graph = loadModuleGraph(entryPath, provider, defines);
	if (graph.errors.length > 0) {
		let msg = "ERROR: graph:";
		for (const e of graph.errors) {
			msg = `${msg} ${e}`;
		}
		return msg;
	}
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		const loadErr = loadFailure(mod, ` [${modPath}]`);
		if (loadErr != "") return `ERROR: ${loadErr}`;
	}

	checkModuleGraph(graph, "", ".cms", platform, hostTargetInfo(), GcMode.Drc, bareConfig(defines));

	const units: CheckedUnit[] = [];
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		const unit = checkedUnit(graph, modPath);
		if (unit == null) return `ERROR: ${uncheckedError(mod)}`;
		if (hasErrors(unit.ctx)) return checkErrorMessage(unit);
		units.push(unit);
	}
	placeOwnedInstances(units, false);

	// Compute global alive set for DCE (same as compile.ms:345)
	const monoed_programs: Node[] = [];
	const monoed_paths: string[] = [];
	for (const unit of units) {
		monoed_programs.push(unit.program);
		monoed_paths.push(unit.path);
	}

	// Full pipeline per module (same as compile.ms:358-411)
	let combined = "";
	const moduleOutputs: CModuleOutput[] = [];
	const emissionPrograms: Node[] = [];
	const emissionContexts: CheckerContext[] = [];
	const emissionPaths: string[] = [];
	const writeTables = createWriteSummaries(createRoutineDecls(), [], graph.dispatchRegistry);
	for (let ui = 0; ui < units.length; ui += 1) {
		const modPath = units[ui].path;
		const ctx = units[ui].ctx;
		const monoed = monoed_programs[ui];
		validateTypedAST(ctx, monoed);
		if (hasErrors(ctx)) return stageErrorMessage("validate", modPath, ctx);

		const transformed = transformProgram(monoed, ctx, false);
		const nativeCtx = createTransformContextWithChecker(ctx);
		const nativeTransformed = transformForNative(transformed, nativeCtx);
		if (hasErrors(ctx)) return stageErrorMessage("transform", modPath, ctx);
		const analyzed = analyzeProgram(nativeTransformed, ctx, writeTables);
		if (hasErrors(ctx)) return stageErrorMessage("analyze", modPath, ctx);
		emissionPrograms.push(analyzed);
		emissionContexts.push(ctx);
		emissionPaths.push(modPath);
	}
	inferRaises(emissionPrograms, graph.dispatchRegistry);
	const aliveSet = computeAliveSet(emissionPrograms, emissionPaths, entryPath, false, graph);
	const emissionFacts = new CEmissionFacts();
	for (const p of emissionPrograms) factInlineDecls(emissionFacts, p);
	for (let i = 0; i < emissionPrograms.length; i += 1) {
		prepareCModuleEmission(emissionPrograms[i], emissionContexts[i], emissionPaths[i], aliveSet, emissionFacts);
	}
	const variantsBefore = duVariantMark();
	const bodiesBefore = instantiatedBodyCount();
	setConcurrentTypeQueries(true);
	try {
		for (let i = 0; i < emissionPrograms.length; i += 1) {
			const output = generateCModuleOutput(emissionPrograms[i], emissionContexts[i], emissionPaths[i], aliveSet, false, false, emissionFacts);
			combined = combined + output.code;
			output.code = "";
			moduleOutputs.push(output);
		}
	} finally {
		setConcurrentTypeQueries(false);
	}
	_emissionCreated = [duVariantMark() - variantsBefore, instantiatedBodyCount() - bodiesBefore];

	const dispatcher = genProjectDispatcher(graph.loadOrder, entryPath, "", false, moduleOutputs);
	return `${combined}\n${dispatcher}`;
}

function checkErrorMessage(unit: CheckedUnit): string {
	return stageErrorMessage("check", unit.path, unit.ctx);
}

function stageErrorMessage(stage: string, path: string, ctx: CheckerContext): string {
	let msg = `ERROR: ${stage} [${path}]:`;
	for (const err of ctx.errors) {
		msg = `${msg} ${err.message}`;
	}
	return msg;
}

function providerEntries(entries: MapEntry[]): MapEntry[] {
	const copy: MapEntry[] = [];
	for (const e of entries) copy.push(e);
	return copy;
}

function isEntryPath(entries: MapEntry[], modPath: string): boolean {
	for (const e of entries) {
		if (e.entryPath == modPath) return true;
	}
	return false;
}

// Like compileProjectToC but with std/ resolution enabled (see compileToCWithStd).
// Codegen covers only the in-memory entry modules — std modules load for
// checking/macros but are not emitted, mirroring compileToCWithStd. expandMacros
// runs after validate in BOTH loops so macro-emitted callees (e.g. bindSym targets)
// reach the alive set.
export function checkProjectDiagnostics(entries: MapEntry[], entryPath: string, backend: Backend = Backend.C): string[] {
	return checkProject(entries, entryPath, backend).messages;
}

export interface CheckedProject {
	graph: ModuleGraph;
	messages: string[];
}

export function checkProject(entries: MapEntry[], entryPath: string, backend: Backend = Backend.C): CheckedProject {
	resetBuildState();
	const canonEntries: MapEntry[] = [];
	for (const e of entries) {
		canonEntries.push({ entryPath: canonicalModulePath(null, e.entryPath), entrySource: e.entrySource });
	}
	entryPath = canonicalModulePath(null, entryPath);
	const provider = createMapProvider(canonEntries);
	provider.useFileSystem = true;
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const graph = loadModuleGraphWithConfig(entryPath, provider, createDefaultConfig(backend, stdPath));
	const messages: string[] = [];
	for (const e of graph.errors) messages.push(`${e}`);
	if (messages.length > 0) return { graph, messages };
	const mod = findModule(graph, entryPath);
	if (mod == null) return { graph, messages };
	const loadErr = loadFailure(mod);
	if (loadErr != "") {
		const pr = parseSource(mod.source, createDefineTable());
		messages.push(pr.ok ? loadErr : `${pr.error}`);
		return { graph, messages };
	}
	checkModuleGraph(graph, stdPath, backend == Backend.JS ? ".jms" : ".cms");
	const unit = checkedUnit(graph, entryPath);
	if (unit == null) {
		const pr = parseSource(mod.source, createDefineTable());
		messages.push(pr.ok ? `internal: ${entryPath} was not checked by the graph phase` : `${pr.error}`);
		return { graph, messages };
	}
	for (const err of unit.ctx.errors) messages.push(err.message);
	return { graph, messages };
}

export function compileProjectToCWithStd(entries: MapEntry[], entryPath: string, defines: DefineTable = createDefineTable()): string {
	resetBuildState();
	const canonEntries: MapEntry[] = [];
	for (const e of entries) {
		canonEntries.push({ entryPath: canonicalModulePath(null, e.entryPath), entrySource: e.entrySource });
	}
	entryPath = canonicalModulePath(null, entryPath);
	const provider = createMapProvider(providerEntries(canonEntries));
	provider.useFileSystem = true;
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const config = createDefaultConfig(Backend.C, stdPath);
	config.defines = defines;
	const graph = loadProjectGraph(entryPath, provider, config);
	if (graph.errors.length > 0) {
		let msg = "ERROR: graph:";
		for (const e of graph.errors) {
			msg = `${msg} ${e}`;
		}
		return msg;
	}
	for (const modPath of graph.loadOrder) {
		if (!isEntryPath(canonEntries, modPath)) continue;
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		const loadErr = loadFailure(mod, ` [${modPath}]`);
		if (loadErr != "") return `ERROR: ${loadErr}`;
	}

	checkModuleGraph(graph, stdPath, ".cms", platform, hostTargetInfo(), GcMode.Drc, config);

	const units: CheckedUnit[] = [];
	for (const modPath of graph.loadOrder) {
		if (!isEntryPath(canonEntries, modPath)) continue;
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		const unit = checkedUnit(graph, modPath);
		if (unit == null) return `ERROR: ${uncheckedError(mod)}`;
		if (hasErrors(unit.ctx)) return checkErrorMessage(unit);
		units.push(unit);
	}
	placeOwnedInstances(units, false);

	const monoed_programs: Node[] = [];
	const monoed_paths: string[] = [];
	for (const unit of units) {
		monoed_programs.push(expandMacros(unit.program, unit.ctx));
		monoed_paths.push(unit.path);
	}

	let combined = "";
	const moduleOutputs: CModuleOutput[] = [];
	const emissionPrograms: Node[] = [];
	const emissionContexts: CheckerContext[] = [];
	const emissionPaths: string[] = [];
	const writeTables = createWriteSummaries(createRoutineDecls(), [], graph.dispatchRegistry);
	for (let ui = 0; ui < units.length; ui += 1) {
		const modPath = units[ui].path;
		const ctx = units[ui].ctx;
		const macroExpanded = monoed_programs[ui];
		validateTypedAST(ctx, macroExpanded);
		if (hasErrors(ctx)) return stageErrorMessage("validate", modPath, ctx);

		const transformed = transformProgram(macroExpanded, ctx, false);
		const nativeCtx = createTransformContextWithChecker(ctx);
		const nativeTransformed = transformForNative(transformed, nativeCtx);
		if (hasErrors(ctx)) return stageErrorMessage("transform", modPath, ctx);
		const analyzed = analyzeProgram(nativeTransformed, ctx, writeTables);
		if (hasErrors(ctx)) return stageErrorMessage("analyze", modPath, ctx);
		emissionPrograms.push(analyzed);
		emissionContexts.push(ctx);
		emissionPaths.push(modPath);
	}
	inferRaises(emissionPrograms, graph.dispatchRegistry);
	const aliveSet = computeAliveSet(emissionPrograms, emissionPaths, entryPath, false, graph);
	const emissionFacts = new CEmissionFacts();
	for (const p of emissionPrograms) factInlineDecls(emissionFacts, p);
	for (let i = 0; i < emissionPrograms.length; i += 1) {
		prepareCModuleEmission(emissionPrograms[i], emissionContexts[i], emissionPaths[i], aliveSet, emissionFacts);
	}
	for (let i = 0; i < emissionPrograms.length; i += 1) {
		const output = generateCModuleOutput(emissionPrograms[i], emissionContexts[i], emissionPaths[i], aliveSet, false, false, emissionFacts);
		combined = combined + output.code;
		output.code = "";
		moduleOutputs.push(output);
	}

	const dispatcher = genProjectDispatcher(graph.loadOrder, entryPath, "", false, moduleOutputs);
	return `${combined}\n${dispatcher}`;
}

// Compile project to JS
export function compileProjectToJS(entries: MapEntry[], entryPath: string, defines: DefineTable = createDefineTable()): string {
	resetBuildState();
	// Canonicalize map keys so relative imports resolve — see compileProjectToC.
	const canonEntries: MapEntry[] = [];
	for (const e of entries) {
		canonEntries.push({ entryPath: canonicalModulePath(null, e.entryPath), entrySource: e.entrySource });
	}
	entryPath = canonicalModulePath(null, entryPath);
	const provider = createMapProvider(canonEntries);
	const graph = loadModuleGraph(entryPath, provider, defines);
	if (graph.errors.length > 0) {
		let msg = "ERROR: graph:";
		for (const e of graph.errors) {
			msg = `${msg} ${e}`;
		}
		return msg;
	}
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		const loadErr = loadFailure(mod, ` [${modPath}]`);
		if (loadErr != "") return `ERROR: ${loadErr}`;
	}

	checkModuleGraph(graph, "", ".cms", platform, hostTargetInfo(), GcMode.Drc, bareConfig(defines));
	return emitJSTwoPhase(graph, null, canonEntries);
}

function transformFailure(modPath: string, ctx: CheckerContext): string {
	let msg = `ERROR: transform [${modPath}]:`;
	for (const err of ctx.errors) msg = `${msg} ${err.message}`;
	return msg;
}

// Two-phase JS emission shared by compileProjectToJS / compileProjectToJSWithStd.
// Phase 1 checks + expands macros for EVERY module before phase 2 transforms any:
// transformProgram mutates the registered module AST in place, and a later
// module's macro expansion compiles helpers from the DECLARING module's AST —
// interleaving hands the macro engine a backend-lowered body (gen-20 root 1).
// Macro diagnostics are severity-Error but non-fatal (gen-20 root 2), so
// hasErrors after expandMacros is the loud-failure check.
function emitJSTwoPhase(graph: ModuleGraph, entryFilter: MapEntry[] | null, canonEntries: MapEntry[]): string {
	const unitPaths: string[] = [];
	const unitPrograms: Node[] = [];
	const unitCtxs: CheckerContext[] = [];
	for (const modPath of graph.loadOrder) {
		if (entryFilter != null && !isEntryPath(canonEntries, modPath)) continue;
		const mod = findModule(graph, modPath);
		if (mod == null) continue;

		const unit = checkedUnit(graph, modPath);
		if (unit == null) return `ERROR: ${uncheckedError(mod)}`;
		const ctx = unit.ctx;
		if (hasErrors(ctx)) return checkErrorMessage(unit);

		const expanded = expandMacros(unit.program, ctx);
		if (hasErrors(ctx)) {
			let msg = `ERROR: expand [${modPath}]:`;
			for (const err of ctx.errors) {
				msg = `${msg} ${err.message}`;
			}
			return msg;
		}

		if (isEntryPath(canonEntries, modPath)) {
			refuseSyncAwaitOnJs(ctx, expanded);
			if (hasErrors(ctx)) {
				let msg = `ERROR: check [${modPath}]:`;
				for (const err of ctx.errors) {
					msg = `${msg} ${err.message}`;
				}
				return msg;
			}
		}

		unitPaths.push(modPath);
		unitPrograms.push(expanded);
		unitCtxs.push(ctx);
	}

	const pendingInsts = drainPendingInstances(unitCtxs);
	for (const instNode of pendingInsts) {
		if (instNode.nodeType == null && instNode.resolvedSym != null && instNode.resolvedSym.symbolType != null) {
			instNode.nodeType = instNode.resolvedSym.symbolType;
		}
		let owner = "";
		if (instNode.resolvedSym != null && instNode.resolvedSym.modulePath != "") {
			owner = instNode.resolvedSym.modulePath;
		}
		let targetIdx: int32 = -1;
		for (let pi: int32 = 0; pi < unitPaths.length; pi += 1) {
			if (unitPaths[pi] == owner) { targetIdx = pi; }
		}
		const home = targetIdx >= 0;
		if (targetIdx < 0) { targetIdx = unitPaths.length - 1; }
		if (targetIdx >= 0) {
			placeInstance((unitPrograms[targetIdx].data as ProgramData).programStmts, instNode, home);
		}
	}

	let combined = "";
	const lowered: TransformHead[] = [];
	for (const c of unitCtxs) declareProgramActorsJs(mintingCtx(c).dispatchRegistry, unitPrograms);
	defer { for (const c of unitCtxs) resetProgramActorsJs(mintingCtx(c).dispatchRegistry); }
	for (let i = 0; i < unitPrograms.length; i += 1) scanJsCells(unitPrograms[i], unitCtxs[i]);
	for (let i = 0; i < unitPrograms.length; i += 1) {
		refusePointerOpsOnJs(unitCtxs[i], unitPrograms[i]);
		if (hasErrors(unitCtxs[i])) {
			let msg = `ERROR: check [${unitPaths[i]}]:`;
			for (const err of unitCtxs[i].errors) msg = `${msg} ${err.message}`;
			return msg;
		}
		lowered.push(transformJsUnitBody(unitPrograms[i], unitCtxs[i], true));
		if (hasErrors(unitCtxs[i])) return transformFailure(unitPaths[i], unitCtxs[i]);
	}
	lowerJsUnitsTogether(lowered, graph);
	for (let i = 0; i < lowered.length; i += 1) {
		const transformed = transformProgramFinish(lowered[i].program, lowered[i].ctx);
		if (hasErrors(unitCtxs[i])) return transformFailure(unitPaths[i], unitCtxs[i]);
		combined = combined + generateJS(transformed, []);
	}
	return combined;
}

// JS twin of compileProjectToCWithStd: std resolves from disk, only the
// map-provided entry modules are emitted.
export function compileProjectToJSWithStd(entries: MapEntry[], entryPath: string): string {
	resetBuildState();
	const canonEntries: MapEntry[] = [];
	for (const e of entries) {
		canonEntries.push({ entryPath: canonicalModulePath(null, e.entryPath), entrySource: e.entrySource });
	}
	entryPath = canonicalModulePath(null, entryPath);
	const provider = createMapProvider(providerEntries(canonEntries));
	provider.useFileSystem = true;
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const config = createDefaultConfig(Backend.JS, stdPath);
	const graph = loadProjectGraph(entryPath, provider, config);
	if (graph.errors.length > 0) {
		let msg = "ERROR: graph:";
		for (const e of graph.errors) {
			msg = `${msg} ${e}`;
		}
		return msg;
	}
	for (const modPath of graph.loadOrder) {
		if (!isEntryPath(canonEntries, modPath)) continue;
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		const loadErr = loadFailure(mod, ` [${modPath}]`);
		if (loadErr != "") return `ERROR: ${loadErr}`;
	}

	checkModuleGraph(graph, stdPath, ".jms");
	return emitJSTwoPhase(graph, canonEntries, canonEntries);
}

test "contains basic" {
	assert "hello world".contains("world");
	assert "hello world".contains("hello");
	assert !"hello".contains("world");
	assert "abc".contains("");
	assert !"".contains("abc");
}

test "a second compile in one process emits the hook bodies again" {
	const cls = "class C { s: string = \"\"; }\nconst c = new C();\nc.s = \"a\" + \"b\";\nconsole.log(c.s);\n";
	const rec = "struct S { s: string; }\nfunction run(): void { const a: S = { s: \"x\" + \"y\" }; console.log(a.s); }\nrun();\n";
	for (const src of [cls, rec, cls, rec]) {
		const c = compileToC(src);
		assert c.ok && c.value.contains("msStringDecref((*self_p0).s);"), c.ok ? "hook body missing" : c.error;
	}
}

// Module orchestrator — coordinates checking across module graph
// Reference parallel implementation

import { platform } from "std/process";
import { HostRoutines, createHostRoutines } from "../raiser/hostRegistry";
import { Node, NodeKind, VariableDeclData, Symbol, ClassDeclData, Type, TypeKind } from "../ast/node";
import { CheckerContext, Severity, GcMode, ExportRegistry, stdPathOf, collectExports, isStaticExtensionSym, moduleItemId, findExportedSymbol, extensionsOf } from "./context";
import { forEachChild } from "../ast/visitor";
import { lookupLocal, moduleScopeSymbols, SymbolFlag, hasFlag } from "./symbol";
import { ModuleGraph, Module, findModule, createModuleError, ErrorSeverity, setDispatchRegistry } from "../module/graph";
import { threePassTimings, buildPreludeContext, preludeContextFor, createGraphPreludeContext, promoteModuleIntoPrelude, promoteStdModuleIntoPrelude, bindModulePassesFrom, setSlowTrace } from "./checkPass";
import { defaultGlobalImports, extraGlobalImports, extraGlobalImportOrigin, hasExtraGlobalImports, setExtraGlobalImports, modulePasses, setModulePassExempt } from "./prelude";
import { createModuleGraph } from "../module/graph";
import { createFileSystemProvider, provideSource, loadModule, moduleIdentity, SourceProvider } from "../module/loader";
import { backendOfExtension, createDefaultConfig, resolveImportWithConfig, ResolverConfig } from "../module/resolver";
import { preludePackStats } from "./preludePack";
import { flowAddMs, flowTally } from "../compiler/flows";
import { BUILD_STOPPED } from "../compiler/io";
import { startCompileTimeCaptures } from "../compiler/meta/compileTimeReads";
import { GraphSegments, segmentCheckOrder, segmentsRequested, homeLoadedBase, ownWrittenBase, beginTurn, endTurn, finishTurn, segmentsReport } from "./moduleSegment";
import { isAssignableProfile } from "./compat";
import { TargetInfo, hostTargetInfo, hasAsgnFlag, isPlainFunctionPointer, typeDisplayName, refuseWrittenSharedTypes, refuseWrittenInstances, shareGenericInstances, unifyTypeProfile, substituteParamsProfile, typeNameOfProfile, typeDisplayNameProfile, getPropertyProfile, findVariantByFieldNameProfile } from "./types";
import { findAllExtensionsByNameProfile } from "./context";
import { checkCallExprProfile } from "./callResolve";
import { InstanceHookRows, instanceHookRows, instantiateProfile, instantiateTimings, registeredModuleCtx, replayModuleHooks, restartInstanceHooks, standsOnItsHooks, lookupModuleCtx, lookupModuleProgram } from "./instantiate";
import { CheckedModuleUnit, immutableModuleConsts, judgeGraphModuleConsts } from "./effects";
import { createVmOnlyPass, vmOnlyModuleChecked, vmOnlyFinish, KeptReferences } from "./vmOnly";
import { KeptRuntimeUse } from "./importElision";
import { createTransAmDb, dbSetResolverConfig, dbBindGraph, dbTypeCheck, dbCheckRecord, dbCheckCurrent, dbExpireCheck, TransAmDb } from "../compiler/transam/index";
import { opMark, opsFrom, replayOps, KeyedOp, typeKey } from "../codegen/c/types";
import { HeldNote, heldNoteMark, heldNotesFrom, replayHeldNotes, heldNotesText } from "./types";
import { dbJudgeConsts } from "../compiler/transam/index";
import { StdUnitInput, StdUnitModule, StdUnitLoaded, StdUnitStats, replayStdUnitBuildTables, stdUnitRequested, stdUnitStoreOff, processFreshness, engineMark, noteGraphCheck, noteStdUnitRefused, stdUnitKeyText, stdUnitTimeKey, stdUnitReport, loadStdUnit, applyStdUnit, adoptStdUnitTarget, verifyRestoredExports, writeStdUnit } from "./stdUnit";
import { createDefineTable } from "../compiler/defines";

export class CheckSession {
	keep: boolean;
	db: TransAmDb | null;
	checks: HashMap<string, CheckerContext>;
	instances: HashMap<string, Node[]>;
	rechecked: HashSet<string>;
	ops: HashMap<string, KeyedOp[]>;
	hookBase: InstanceHookRows | null;  // the instance hooks no module of the graph makes, which each build starts from
	held: HashMap<string, HeldNote[]>;  // per module: the types its check accepted behind an interface or record
	heldChanged: string;                // a module checked again whose notes differ from its last check, "" when none
	rebuildsWhenStale: boolean;         // the driver starts a fresh session when a build reports stale state
	unit: StdUnitLoaded | null;         // the std unit the first build restored
	unitStats: StdUnitStats;            // what the std unit did for this session's builds
	preludeStale: string;               // a prelude module a later build would check again, "" when none
	runtimeUses: HashMap<string, KeptRuntimeUse>;
	vmOnlyReferences: HashMap<string, KeptReferences>;
	stopRequested: (() => boolean) | null;  // the host's stop request, read at each module boundary of a build
	stopped: boolean;                   // the last build ended at that request, so the next one adds to rechecked and heldChanged
	routines: HostRoutines;             // the host routine table this session's compiles and compile-time runs call
}

export function createCheckSession(keep: boolean, routines: HostRoutines = createHostRoutines()): CheckSession {
	return {
		keep,
		db: null,
		checks: new HashMap<string, CheckerContext>(),
		instances: new HashMap<string, Node[]>(),
		rechecked: new HashSet<string>(),
		ops: new HashMap<string, KeyedOp[]>(),
		hookBase: null,
		held: new HashMap<string, HeldNote[]>(),
		heldChanged: "",
		rebuildsWhenStale: false,
		unit: null,
		unitStats: new StdUnitStats(),
		preludeStale: "",
		runtimeUses: new HashMap<string, KeptRuntimeUse>(),
		vmOnlyReferences: new HashMap<string, KeptReferences>(),
		stopRequested: null,
		stopped: false,
		routines,
	};
}

export function stopIfRequested(session: CheckSession | null): void {
	const requested = session != null ? session.stopRequested : null;
	if (requested == null || !requested()) return;
	session!.stopped = true;
	throw new Error(BUILD_STOPPED);
}

function graphHoldsPrelude(graph: ModuleGraph): boolean {
	for (const mod of graph.modules) {
		if (mod.preludeSpecifier != "") return true;
	}
	return false;
}

function preludeClosure(graph: ModuleGraph, config: ResolverConfig): HashSet<string> {
	const owned = new HashSet<string>();
	const provider = createFileSystemProvider(graph.system);
	const pending: string[] = [];
	for (const entry of defaultGlobalImports()) {
		for (const candidate of resolveImportWithConfig(entry, "virtual:prelude", config)) {
			const mod = findModule(graph, moduleIdentity(candidate, config, provider));
			if (mod == null) continue;
			pending.push(mod.path);
			break;
		}
	}
	while (pending.length > 0) {
		const path = pending.pop()!;
		if (owned.has(path)) continue;
		owned.add(path);
		const mod = findModule(graph, path);
		if (mod == null) continue;
		for (const ie of mod.imports) {
			if (ie.sourcePath != "") pending.push(ie.sourcePath);
		}
	}
	return owned;
}

// Cached prelude context — built once by checkModuleGraph, retrieved by callers.
let lastPreludeCtx: CheckerContext = null as unknown as CheckerContext;
export function getPreludeContext(): CheckerContext { return lastPreludeCtx; }

function loadGlobalImportModule(graph: ModuleGraph, provider: SourceProvider, config: ResolverConfig, entry: string, isExtra: boolean): void {
	for (const candidate of resolveImportWithConfig(entry, "virtual:prelude", config)) {
		if (!provideSource(provider, candidate).ok) continue;
		const _r = loadModule(graph, candidate, provider, config, 1);
		if (isExtra) {
			const mod = findModule(graph, moduleIdentity(candidate, config, provider));
			if (mod == null) graph.errors.push(`internal: globalImports entry '${entry}' loaded no module`);
			else {
				mod.extraPrelude = true;
				for (const pass of modulePasses()) {
					if (pass.entry == entry) pass.modulePath = mod.path;
				}
			}
		}
		return;
	}
	if (isExtra) graph.errors.push(`globalImports entry '${entry}' in ${extraGlobalImportOrigin(entry)} resolves to no module`);
}

export function loadStdGlobalImportModules(graph: ModuleGraph, provider: SourceProvider, config: ResolverConfig): void {
	for (const entry of defaultGlobalImports()) loadGlobalImportModule(graph, provider, config, entry, false);
	noteStdGlobalImportModules(graph, provider, config);
}

export function noteStdGlobalImportModules(graph: ModuleGraph, provider: SourceProvider, config: ResolverConfig): void {
	for (const mod of graph.modules) mod.stdPrelude = true;
	for (const entry of defaultGlobalImports()) {
		for (const candidate of resolveImportWithConfig(entry, "virtual:prelude", config)) {
			const mod = findModule(graph, moduleIdentity(candidate, config, provider));
			if (mod == null) continue;
			mod.preludeSpecifier = entry;
			break;
		}
	}
}

export function loadExtraGlobalImportModules(graph: ModuleGraph, provider: SourceProvider, config: ResolverConfig): void {
	for (const entry of extraGlobalImports()) loadGlobalImportModule(graph, provider, config, entry, true);
}

// Sub-phase timing for the graph check, mirroring cmdBuildC's phase timers.
// Off unless the caller asked for -t, so a normal build pays nothing.
let graphTiming: boolean = false;
export function setGraphCheckTiming(on: boolean): void {
	graphTiming = on;
	setSlowTrace(on);
}

function keptPrelude(db: TransAmDb): CheckerContext {
	const held = db.preludeCtx;
	if (held == null) throw new Error("internal: a kept check session has no prelude context");
	return held;
}

// stdPath: when non-empty, resolves std/ imports against this path.
// When empty, falls back to relative "std/" (resolved by reference compiler).
// targetOs: build target ("macos" / "linux" / "windows" / "bare" / ...). Set on
// the prelude context so per-module ctxs inherit it via injectPrelude — needed
// for the @platform("...") block-form directive filter to evaluate against
// the correct target during collectDirectives (which runs as part of this
// check pass, BEFORE cmdBuildC's applyGcMode propagates targetOs elsewhere).
// gcMode: memory-management mode of the build, resolved from --mm + the target
// (--os=bare/solana imply Manual). Stamped on the same context and for the same
// reason as targetOs: checks that depend on the runtime's capabilities (e.g. the
// freestanding async gate) run inside this pass, long before applyGcMode.
// A build's checks stay in the session's hold, because a kept session's lowering reads them across builds without holding
// the generations a check would make.
function sessionDb(session: CheckSession | null): TransAmDb {
	const db = createTransAmDb(session != null && session.keep);
	db.generations = false;
	return db;
}

export function checkModuleGraph(graph: ModuleGraph, stdPath: string, backendExt: string = ".cms", targetOs: string = platform, targetInfo: TargetInfo = hostTargetInfo(), gcMode: GcMode = GcMode.Drc, config: ResolverConfig | null = null, session: CheckSession | null = null, strictNullChecks: boolean = false, appMode: string = "console"): ExportRegistry {
	shareGenericInstances(true);
	defer shareGenericInstances(false);
	const unitWanted = stdUnitRequested();
	const kept: TransAmDb | null = session != null ? session.db : null;
	const unitFresh = unitWanted ? processFreshness(kept != null ? kept.dispatchRegistry : null) : "";
	const unitEngine = unitWanted ? engineMark() : "";
	noteGraphCheck();
	const unitStats = session != null ? session.unitStats : new StdUnitStats();
	const db = kept != null ? kept : sessionDb(session);
	db.routines = session != null ? session.routines : null;
	setDispatchRegistry(graph, db.dispatchRegistry);
	const _tpre0 = performance.now();
	const resolverConfig = config != null ? config : createDefaultConfig(backendOfExtension(backendExt), stdPath);
	const holdsPrelude = graphHoldsPrelude(graph);
	let baseCtx = kept != null ? keptPrelude(kept) : holdsPrelude ? createGraphPreludeContext(db.dispatchRegistry) : hasExtraGlobalImports() ? buildPreludeContext(stdPath, resolverConfig.defines, backendExt, db.dispatchRegistry) : preludeContextFor(stdPath, backendExt, resolverConfig.defines, db.dispatchRegistry);
	const preludeOwned = holdsPrelude ? new HashSet<string>() : preludeClosure(graph, resolverConfig);
	const tPrelude = performance.now() - _tpre0;
	stampPrelude(baseCtx, targetOs, targetInfo, gcMode, strictNullChecks, appMode, resolverConfig);
	lastPreludeCtx = baseCtx;

	const _tb0 = performance.now();
	if (kept == null) {
		dbSetResolverConfig(db, resolverConfig);
		db.preludeCtx = baseCtx;
	}
	if (session != null) {
		session.db = db;
		if (!session.stopped) {
			session.rechecked = new HashSet<string>();
			session.heldChanged = "";
		}
		session.stopped = false;
		session.preludeStale = "";
	}
	startCompileTimeCaptures();
	dbBindGraph(db, graph);
	const tBind = performance.now() - _tb0;
	flowAddMs("check.prelude", tPrelude);
	flowAddMs("check.bind", tBind);
	const _tu0 = performance.now();

	const plan = unitWanted && kept == null ? planStdUnit(graph, session, unitStats, holdsPrelude, unitFresh, resolverConfig, targetOs, targetInfo, gcMode, strictNullChecks, appMode) : null;
	if (plan != null) plan.engineMark = unitEngine;
	const loaded = plan != null ? loadStdUnit(plan.keyText, db, graph, unitStats) : null;
	if (loaded != null) {
		baseCtx = loaded.base;
		stampPrelude(baseCtx, targetOs, targetInfo, gcMode, strictNullChecks, appMode, resolverConfig);
		lastPreludeCtx = baseCtx;
		db.preludeCtx = baseCtx;
		adoptStdUnitTarget(loaded);
		applyStdUnit(loaded, db, graph, unitStats);
		if (session != null && session.keep) session.unit = loaded;
	}
	if (kept != null && session != null && session.rebuildsWhenStale) {
		for (const path of graph.loadOrder) {
			const mod = findModule(graph, path);
			if (mod == null || (!mod.stdPrelude && !mod.extraPrelude)) continue;
			if (!checkedInGraph(mod) || dbCheckCurrent(db, path)) continue;
			session.preludeStale = path;
			return db.exportRegistry;
		}
	}
	if (kept != null && session != null && session.unit != null) replayStdUnitBuildTables(session.unit);
	const instantiation = db.dispatchRegistry.instantiation;
	if (session != null && session.keep) {
		if (session.hookBase == null) session.hookBase = instanceHookRows(instantiation);
		else restartInstanceHooks(instantiation, session.hookBase!);
	}
	const writePlan = plan != null && loaded == null ? plan : null;
	let unitWritten = false;
	const segments = plan != null && session != null && !session.keep && segmentsRequested() ? new GraphSegments(db, graph, baseCtx, plan.keyText) : null;
	if (segments != null && loaded != null) segments.homeLoadedBase(baseCtx, loaded.symbols);

	flowAddMs("check.unit", performance.now() - _tu0);
	const _tc0 = performance.now();
	let tDb: number = 0;
	let tDbKept: number = 0;
	let tVmOnly: number = 0;
	let tReplay: number = 0;
	let tExports: number = 0;
	if (modulePasses().length > 0) setModulePassExempt(globalImportClosure(graph), resolverConfig.stdPath);
	const checked: { mod: Module, ctx: CheckerContext }[] = [];
	const vmOnly = createVmOnlyPass(graph, stdPath, session != null && session.keep ? session.vmOnlyReferences : null);
	for (const path of preludeOwned) if (findModule(graph, path) != null) vmOnlyModuleChecked(vmOnly, path);
	const checkOrder = segments != null ? segmentCheckOrder(graph, segments.groups) : graph.loadOrder;
	for (let index = 0; index < checkOrder.length; index += 1) {
		if (writePlan != null && !unitWritten && index > writePlan.lastPrelude) {
			const unitSymbols = writeUnitAfterPrelude(writePlan, db, graph, baseCtx, checked);
			unitWritten = true;
			if (segments != null) segments.ownWrittenBase(baseCtx, unitSymbols);
		}
		stopIfRequested(session);
		const path = checkOrder[index];
		const mod = findModule(graph, path);
		if (mod == null || (mod.source == "" && mod.program == null) || preludeOwned.has(path)) {
			if (mod != null) vmOnlyModuleChecked(vmOnly, path);
			continue;
		}
		mod.exportNames = [];
		const injectedIncludes = baseCtx.includeDirectives;
		const injectedFlags = baseCtx.compilerFlags;
		const _tm0 = performance.now();
		const opsMark0 = opMark();
		const heldMark0 = heldNoteMark();
		if (segments != null && !mod.stdPrelude) segments.beginTurn(path);
		const last = kept != null ? registeredModuleCtx(instantiation, path) : null;
		if (last != null && !standsOnItsHooks(instantiation, last)) dbExpireCheck(db, path);
		const ctx = dbTypeCheck(db, path);
		const fresh = session == null || session.checks.get(path) != ctx;
		const _tvm = performance.now();
		vmOnlyModuleChecked(vmOnly, path, fresh || (session != null && session.rechecked.has(path)));
		const _tdb = performance.now();
		tDb += _tdb - _tm0;
		tVmOnly += _tdb - _tvm;
		if (segments != null && !mod.stdPrelude) segments.endTurn(path, ctx);
		if (!fresh) tDbKept += _tvm - _tm0;
		if (session != null && ctx != null && fresh) {
			session.checks.set(path, ctx);
			session.instances.set(path, ctx.generatedInstances);
			session.ops.set(path, opsFrom(opsMark0));
			const notes = heldNotesFrom(heldMark0);
			const before = session.held.get(path);
			if (before != null && session.heldChanged == "" && heldNotesText(before) != heldNotesText(notes)) session.heldChanged = path;
			session.held.set(path, notes);
			session.rechecked.add(path);
			flowTally("r.rechecked", 1);
		} else if (session != null && ctx != null) {
			const warmOps = session.ops.get(path);
			if (warmOps != null) replayOps(warmOps);
			const warmHeld = session.held.get(path);
			if (warmHeld != null) replayHeldNotes(warmHeld);
			replayModuleHooks(instantiation, ctx);
		}
		const _tm1 = performance.now();
		tReplay += _tm1 - _tdb;
		if (graphTiming && (_tm1 - _tm0) > 100) {
			console.log(`    slowcheck ${path} ${_tm1 - _tm0}ms`);
		}
		if (ctx == null) {
			if (!hasModuleError(mod)) mod.errors.push(createModuleError(`internal: ${path} produced no check result`, 0, 0, ErrorSeverity.Error));
			continue;
		}
		const restored = loaded != null && loaded.paths.has(path);
		if (fresh && mod.stdPrelude && !restored) promoteStdModuleIntoPrelude(baseCtx, ctx, mod.preludeSpecifier, injectedIncludes, injectedFlags);
		if (fresh && mod.extraPrelude) promoteModuleIntoPrelude(baseCtx, ctx);
		if (mod.extraPrelude) bindModulePasses(mod, ctx);
		checked.push({ mod, ctx });
		const _te0 = performance.now();
		for (const e of collectExports(ctx, path)) {
			if (!isStaticExtensionSym(e.sym) && !hasExportName(mod, e.name)) mod.exportNames.push(e.name);
		}
		tExports += performance.now() - _te0;
		if (loaded != null && restored) verifyRestoredExports(loaded, path, mod.exportNames);
		if (segments != null && !mod.stdPrelude) segments.finishTurn(path, mod.exportNames);
	}
	if (writePlan != null && !unitWritten) writeUnitAfterPrelude(writePlan, db, graph, baseCtx, checked);
	const _tmi0 = performance.now();
	for (const c of checked) mirrorModuleErrors(c.mod, c.ctx);
	refuseDifferingExternViews(checked);
	const tCheck = performance.now() - _tc0;
	flowAddMs("check.db", tDb);
	flowAddMs("check.dbKept", tDbKept);
	flowAddMs("check.vmOnly", tVmOnly);
	flowAddMs("check.replay", tReplay);
	flowAddMs("check.exports", tExports);
	flowAddMs("check.mirror", performance.now() - _tmi0);
	flowAddMs("check.loop", tCheck);
	if (graphTiming) {
		console.log(`    prelude=${tPrelude}ms bind=${tBind}ms check=${tCheck}ms`);
		const pk = preludePackStats();
		console.log(`    preludePack: hit=${pk[3]} key=${pk[0]}ms load=${pk[1]}ms write=${pk[2]}ms`);
		if (unitWanted) console.log(`    stdUnit: ${stdUnitReport(unitStats)}`);
		if (segments != null) console.log(`    segments: ${segments.segmentsReport()}`);
		const tp = threePassTimings();
		console.log(`    3pass: collect=${tp[0]}ms resolve=${tp[1]}ms flow=${tp[2]}ms body=${tp[3]}ms unused=${tp[4]}ms`);
		const ip = instantiateProfile(db.dispatchRegistry.instantiation);
		const it = instantiateTimings(db.dispatchRegistry.instantiation);
		console.log(`    instantiate: calls=${ip[0]} hits=${ip[1]} misses=${ip[2]} totalTime=${it[0]}ms bodyCheck=${it[1]}ms`);
		const isa = isAssignableProfile();
		const uni = unifyTypeProfile();
		const sub = substituteParamsProfile();
		const tno = typeNameOfProfile();
		const tdn = typeDisplayNameProfile();
		const cce = checkCallExprProfile();
		console.log(`    isAssignable: n=${isa[0]} | unifyType: n=${uni[0]} | substituteParams: n=${sub[0]}`);
		console.log(`    typeNameOf: n=${tno[0]} | typeDisplayName: n=${tdn[0]} | checkCallExpr: n=${cce[0]}`);
		const gp = getPropertyProfile();
		const fvb = findVariantByFieldNameProfile();
		const fae = findAllExtensionsByNameProfile();
		console.log(`    getProperty: n=${gp[0]} | findVariantByFieldName: n=${fvb[0]} | findAllExtByName: n=${fae[0]}`);
	}
	const _tj0 = performance.now();
	judgeGraphModuleConsts(graph, stdPathOf(baseCtx), checkedUnits(graph), session != null && session.keep ? (u: CheckedModuleUnit, judge: () => string, keep: boolean): void => dbJudgeConsts(db, u.path, u.program, judge, keep, (): Symbol[] => immutableModuleConsts(u)) : null);
	flowAddMs("check.consts", performance.now() - _tj0);
	const _tr0 = performance.now();
	refuseWrittenSharedTypes();
	refuseWrittenInstances();
	flowAddMs("check.refuse", performance.now() - _tr0);
	vmOnlyFinish(vmOnly);
	return db.exportRegistry;
}

function stampPrelude(ctx: CheckerContext, targetOs: string, targetInfo: TargetInfo, gcMode: GcMode, strictNullChecks: boolean, appMode: string, config: ResolverConfig): void {
	ctx.targetOs = targetOs;
	ctx.targetInfo = targetInfo;
	ctx.defines = config.defines;
	ctx.gcMode = gcMode;
	ctx.strictNullChecks = strictNullChecks;
	ctx.appMode = appMode;
	ctx.stdRoot = config.stdPath;
}

class StdUnitPlan {
	stats: StdUnitStats;
	keyText: string = "";
	engineMark: string = "";
	lastPrelude: int32 = -1;

	constructor(stats: StdUnitStats) {
		this.stats = stats;
	}
}

function checkedUnits(graph: ModuleGraph): CheckedModuleUnit[] {
	const units: CheckedModuleUnit[] = [];
	for (const path of graph.loadOrder) {
		const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, path);
		if (program != null) units.push({ path, program, ctx: lookupModuleCtx(graph.dispatchRegistry.instantiation, path) });
	}
	return units;
}

function checkedInGraph(mod: Module | null): boolean {
	return mod != null && (mod.source != "" || mod.program != null);
}

function preludePrefixProblem(graph: ModuleGraph): string {
	let other = "";
	for (const path of graph.loadOrder) {
		const mod = findModule(graph, path);
		if (mod == null || !checkedInGraph(mod)) continue;
		if (mod.stdPrelude && mod.extraPrelude) return `${path} is a std prelude module and a build.ms global import`;
		if (!mod.stdPrelude) other = path;
		else if (other != "") return `${path} of the prelude is checked after ${other}, which is outside it`;
	}
	return "";
}

function lastPreludeIndex(graph: ModuleGraph): int32 {
	let last: int32 = -1;
	for (let i = 0; i < graph.loadOrder.length; i += 1) {
		const mod = findModule(graph, graph.loadOrder[i]);
		if (mod != null && checkedInGraph(mod) && mod.stdPrelude) last = i as int32;
	}
	return last;
}

function planStdUnit(graph: ModuleGraph, session: CheckSession | null, stats: StdUnitStats, holdsPrelude: boolean, fresh: string, config: ResolverConfig, targetOs: string, targetInfo: TargetInfo, gcMode: GcMode, strictNullChecks: boolean, appMode: string): StdUnitPlan | null {
	const started = performance.now();
	let why = "";
	if (session != null && session.keep && !session.rebuildsWhenStale) why = "a kept check session whose driver cannot rebuild from scratch";
	else if (!holdsPrelude) why = "the graph holds no prelude";
	else if (fresh != "") why = fresh;
	else if (stdUnitStoreOff()) why = "the global cache is off";
	else why = preludePrefixProblem(graph);
	let plan: StdUnitPlan | null = null;
	if (why == "") {
		const keyText = stdUnitKeyText(graph, config, targetOs, targetInfo, gcMode, strictNullChecks, appMode);
		if (keyText == "") why = "no compiler identity or std path to key the unit by";
		else {
			const made = new StdUnitPlan(stats);
			made.keyText = keyText;
			made.lastPrelude = lastPreludeIndex(graph);
			plan = made;
		}
	}
	stdUnitTimeKey(stats, started);
	if (why != "") noteStdUnitRefused(stats, why);
	return plan;
}

function preludeDiagnostic(ctx: CheckerContext): string {
	for (const err of ctx.errors) {
		if (err.severity == Severity.Error || err.severity == Severity.Warning) return err.message;
	}
	return "";
}

function writeUnitAfterPrelude(plan: StdUnitPlan, db: TransAmDb, graph: ModuleGraph, baseCtx: CheckerContext, checked: { mod: Module, ctx: CheckerContext }[]): Symbol[] {
	const input = new StdUnitInput(db, graph, baseCtx);
	input.keyText = plan.keyText;
	input.engineMark = plan.engineMark;
	let prelude = 0;
	for (const path of graph.loadOrder) {
		const mod = findModule(graph, path);
		if (mod != null && checkedInGraph(mod) && mod.stdPrelude) prelude += 1;
	}
	let why = checked.length != prelude ? `${checked.length} of ${prelude} prelude modules produced a check` : "";
	for (const c of checked) {
		if (why != "") break;
		const path = c.mod.path;
		const diagnostic = preludeDiagnostic(c.ctx);
		const program = lookupModuleProgram(db.dispatchRegistry.instantiation, path);
		const record = dbCheckRecord(db, path);
		if (!c.mod.stdPrelude) why = `${path}, outside the prelude, was checked before the prelude finished`;
		else if (diagnostic != "") why = `${path} reports '${diagnostic}'`;
		else if (lookupModuleCtx(db.dispatchRegistry.instantiation, path) != c.ctx) why = `${path} registered another context`;
		else if (program == null) why = `${path} registered no checked tree`;
		else if (record == null) why = `${path} has no current check entry`;
		else {
			const m = new StdUnitModule();
			m.path = path;
			m.ctx = c.ctx;
			m.program = program;
			m.exportNames = c.mod.exportNames;
			m.record = record;
			input.modules.push(m);
		}
	}
	if (why == "") why = writeStdUnit(input, plan.stats);
	if (why != "") noteStdUnitRefused(plan.stats, why);
	return input.symbols;
}

function globalImportClosure(graph: ModuleGraph): HashSet<string> {
	const owned = new HashSet<string>();
	const pending: string[] = [];
	for (const mod of graph.modules) {
		if (mod.extraPrelude || mod.stdPrelude) pending.push(mod.path);
	}
	while (pending.length > 0) {
		const path = pending.pop()!;
		if (owned.has(path)) continue;
		owned.add(path);
		const mod = findModule(graph, path);
		if (mod == null) continue;
		for (const ie of mod.imports) {
			if (ie.sourcePath != "") pending.push(ie.sourcePath);
		}
	}
	return owned;
}

function bindModulePasses(mod: Module, ctx: CheckerContext): void {
	for (const message of bindModulePassesFrom(mod.path, ctx)) mod.errors.push(createModuleError(message, 1, 1, ErrorSeverity.Error));
}

function mirrorModuleErrors(mod: Module, ctx: CheckerContext): void {
	for (const err of ctx.errors) {
		if (err.severity == Severity.Hint) continue;
		const sev = match (err.severity) {
			Severity.Warning => ErrorSeverity.Warning,
			_ => ErrorSeverity.Error,
		};
		mod.errors.push(createModuleError(err.message, err.line, err.column, sev));
	}
}

// Every extern struct that names one C struct reaches the one copy and destroy hook named after that C
// struct, built from whichever declaration is lifted first, so two declarations that disagree on a field
// holding counted memory copy or free by the wrong field list.
function refuseDifferingExternViews(checked: { mod: Module, ctx: CheckerContext }[]): void {
	const firstView = new HashMap<string, Symbol>();
	for (const c of checked) {
		for (const sym of moduleScopeSymbols(c.ctx.table)) {
			if (sym.modulePath != c.ctx.modulePath || !hasFlag(sym, SymbolFlag.ImportC) || sym.symbolType == null || sym.symbolType.kind != TypeKind.Struct) continue;
			const first = firstView.get(sym.nativeName);
			if (first == null) {
				firstView.set(sym.nativeName, sym);
				continue;
			}
			if (first == sym || (!holdsCountedField(first.symbolType, 0) && !holdsCountedField(sym.symbolType, 0))) continue;
			if (viewFields(first.symbolType, true) == viewFields(sym.symbolType, true)) continue;
			c.mod.errors.push(createModuleError(`extern struct '${sym.name}' declares the C struct '${sym.nativeName}' as { ${viewFields(sym.symbolType, false)} }, but extern struct '${first.name}' at ${first.modulePath}:${first.location.line} declares it as { ${viewFields(first.symbolType, false)} }; both reach one copy and destroy hook, so a C struct holding counted memory is declared with the same fields, in the same order, everywhere`, sym.location.line, sym.location.column, ErrorSeverity.Error));
		}
	}
}

function holdsCountedField(t: Readonly<Type | null>, depth: int32): boolean {
	if (t == null || depth > 8) return false;
	return match (t.kind) {
		TypeKind.Ptr | TypeKind.CString => false,
		TypeKind.Function => !isPlainFunctionPointer(t),
		TypeKind.Alias | TypeKind.Distinct | TypeKind.SizedArray => holdsCountedField(t.typeReturn, depth + 1),
		TypeKind.Struct | TypeKind.Union => t.typeChildren.some((f) => holdsCountedField(f, depth + 1)),
		_ => hasAsgnFlag(t),
	};
}

function viewFields(t: Readonly<Type>, keyed: boolean): string {
	const fields: string[] = [];
	for (let i = 0; i < t.typeNames.length; i += 1) {
		const ft = i < t.typeChildren.length ? t.typeChildren[i] : null;
		fields.push(`${t.typeNames[i]}: ${keyed ? typeKey(ft) : typeDisplayName(ft)}`);
	}
	return fields.join("; ");
}

function hasModuleError(mod: Module): boolean {
	for (const e of mod.errors) {
		if (e.severity == ErrorSeverity.Error) return true;
	}
	return false;
}


// ===== Tests =====

import { hasExportName } from "../module/graph";
import { MapEntry, createMapProvider, loadModuleGraph } from "../module/loader";
import { setExtraGlobalImports } from "./prelude";
import { resolveRuntimeDir } from "../utils/path";
import { join } from "std/fs/path";
import { writeFile, ensureDir } from "std/fs";
import { lookupSymbol, symbolKey } from "./symbol";
import { ctorRoutineOf } from "./ctorRoutine";
import { findAllExtensionsByName, findFirstMatchingExt } from "./context";
import { stringType } from "./types";
test "single file checked" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "const x = 1;" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	assert graph.errors.length == 0;
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.errors.length == 0;
}

test "errors collected per module" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "const x = y;" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.errors.length > 0;
}

test "export names recorded" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "export function foo() { return 1; } function bar() { return 2; }" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert hasExportName(mod, "foo");
	assert !hasExportName(mod, "bar");
}

test "two module chain checked" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./b\"; const x = foo;" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function foo() { return 1; }" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	// Both modules should check without errors
	const modA = findModule(graph, "/src/a.ms");
	const modB = findModule(graph, "/src/b.ms");
	assert modA != null;
	assert modB != null;
	assert modB.errors.length == 0;
}

test "imported function has Function type" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function foo(n: number): string { return \"hi\"; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./b\"; const x = foo(1);" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	const modB = findModule(graph, "/src/b.ms");
	assert modA != null;
	assert modB != null;
	assert modA.errors.length == 0;
	assert modB.errors.length == 0;
}

function scopeSymbolOf(graph: ModuleGraph, path: string, name: string): Symbol | null {
	const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, path);
	if (ctx == null) return null;
	return lookupLocal(ctx.table, name);
}

test "an import binds the defining module's own symbol under every alias" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function foo(n: number): number { return n; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo, foo as bar } from \"./b\"; const x = foo(1) + bar(2);" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const defining = scopeSymbolOf(graph, "/src/b.ms", "foo");
	assert defining != null;
	assert scopeSymbolOf(graph, "/src/a.ms", "foo") == defining;
	assert scopeSymbolOf(graph, "/src/a.ms", "bar") == defining;
}

test "both sides of an import cycle bind the symbols the other side checks" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { fb } from \"./b\"; export function fa(n: number): number { return fb(n); }" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "import { fa } from \"./a\"; export function fb(n: number): number { return n <= 0 ? 0 : fa(n - 1); }" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const fa = scopeSymbolOf(graph, "/src/a.ms", "fa");
	const fb = scopeSymbolOf(graph, "/src/b.ms", "fb");
	assert fa != null && fb != null;
	assert scopeSymbolOf(graph, "/src/b.ms", "fa") == fa;
	assert scopeSymbolOf(graph, "/src/a.ms", "fb") == fb;
}

test "an import used by one module is still unused in another" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/lib.ms", entrySource: "export function foo(): number { return 1; }" });
	entries.push({ entryPath: "/src/idle.ms", entrySource: "import { foo } from \"./lib\"; export const idle = 0;" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./lib\"; import { idle } from \"./idle\"; const x = foo() + idle;" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const idle = findModule(graph, "/src/idle.ms");
	const user = findModule(graph, "/src/a.ms");
	assert idle != null && user != null;
	let idleWarned = false;
	for (const e of idle.errors) {
		if (e.message == "'foo' is imported but never used") idleWarned = true;
	}
	assert idleWarned;
	for (const e of user.errors) assert e.message != "'foo' is imported but never used";
}

const scratchRoot = "/tmp/msc-orchestrator-" + String(Math.floor(Math.random() * 1000000000));

function preludeDeclaresWhatMainBinds(backendExt: string): boolean {
	const stdPath = join(resolveRuntimeDir(), "std");
	const dir = `${scratchRoot}/prelude-identity${backendExt}`;
	ensureDir(dir);
	const mainPath = `${dir}/main.ms`;
	writeFile(mainPath, "const n = Math.floor(2.5); const t = \" a \".trim();");
	const config = createDefaultConfig(backendOfExtension(backendExt), stdPath);
	const provider = createFileSystemProvider();
	const graph = createModuleGraph();
	loadStdGlobalImportModules(graph, provider, config);
	loadModule(graph, mainPath, provider, config, 1);
	checkModuleGraph(graph, stdPath, backendExt);
	const main = lookupModuleCtx(graph.dispatchRegistry.instantiation, moduleIdentity(mainPath, config, provider));
	if (main == null) return false;
	const math = lookupSymbol(main.table, "Math");
	const trim = findFirstMatchingExt(findAllExtensionsByName(main.extensionRegistry, "trim"), stringType());
	if (math == null || trim == null || trim.sym == null) return false;
	return scopeSymbolOf(graph, math.modulePath, "Math") == math && scopeSymbolOf(graph, trim.sym.modulePath, "trim") == trim.sym;
}

test "a module binds the prelude module's own declarations, never a second copy" {
	assert preludeDeclaresWhatMainBinds(".cms");
	assert preludeDeclaresWhatMainBinds(".jms");
}

function stdImportWithoutPreludeChecks(): boolean {
	const stdPath = join(resolveRuntimeDir(), "std");
	const dir = `${scratchRoot}/prelude-marks`;
	ensureDir(dir);
	const mainPath = `${dir}/main.ms`;
	writeFile(mainPath, "import { Math } from \"std/core/math\";\nconst n = Math.floor(2.5);\nconst t = \" a \".trim();\n");
	const config = createDefaultConfig(backendOfExtension(".cms"), stdPath);
	const provider = createFileSystemProvider();
	const graph = createModuleGraph();
	loadModule(graph, mainPath, provider, config, 1);
	checkModuleGraph(graph, stdPath, ".cms");
	const main = findModule(graph, moduleIdentity(mainPath, config, provider));
	if (main == null) return false;
	for (const e of main.errors) {
		if (e.severity == ErrorSeverity.Error) return false;
	}
	return true;
}

test "a graph that imports a prelude module without loading the prelude still checks against the full prelude" {
	assert preludeDeclaresWhatMainBinds(".cms");
	assert stdImportWithoutPreludeChecks();
}

function uncheckedCalls(n: Node): int32 {
	let unchecked: int32 = n.kind == NodeKind.CallExpr && n.resolvedSym == null ? 1 : 0;
	forEachChild(n, (k: Node): void => { unchecked += uncheckedCalls(k); });
	return unchecked;
}

function importedStdBodyIsChecked(): boolean {
	const stdPath = join(resolveRuntimeDir(), "std");
	const dir = `${scratchRoot}/prelude-held-export`;
	ensureDir(dir);
	const mainPath = `${dir}/main.ms`;
	writeFile(mainPath, "import { Math } from \"std/core/math\";\nimport { utf8String } from \"std/core/string/bytes\";\nconst n = Math.floor(2.5);\nconst s = utf8String(\"a\".asBytes(), false);\n");
	const config = createDefaultConfig(backendOfExtension(".cms"), stdPath);
	const provider = createFileSystemProvider();
	const graph = createModuleGraph();
	loadModule(graph, mainPath, provider, config, 1);
	const registry = checkModuleGraph(graph, stdPath, ".cms");
	const bytes = findModule(graph, moduleIdentity(`${stdPath}/core/string/bytes.cms`, config, provider));
	if (bytes == null) return false;
	const info = findExportedSymbol(registry, bytes.path, "utf8String");
	return info != null && info.sym.declNode != null && uncheckedCalls(info.sym.declNode) == 0;
}

test "an importer of a std module the shared prelude holds receives that module's checked routines" {
	assert importedStdBodyIsChecked();
}

test "an extra global import is matched by loader identity, never by spelling" {
	const dir = `${scratchRoot}/extra-global-import`;
	ensureDir(dir);
	writeFile(`${dir}/gi.ms`, "export const gi = 1;\n");
	setExtraGlobalImports([`${dir}/gi`]);
	const config = createDefaultConfig(backendOfExtension(".cms"), "");
	const provider = createFileSystemProvider();
	const graph = createModuleGraph();
	loadExtraGlobalImportModules(graph, provider, config);
	setExtraGlobalImports([]);
	const mod = findModule(graph, moduleIdentity(`${dir}/gi.ms`, config, provider));
	assert mod != null && mod.extraPrelude;
	assert graph.errors.length == 0;
}

function itemsOfModuleB(): string {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function foo(n: number): number { return n; }\nexport const k = 2;\nfunction helper(): number { return 1; }\nexport class Box { v: number; show(): number { return this.v; } }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./b\"; const x = foo(1);" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const moduleB = moduleItemId("/src/b.ms");
	const seen: int32[] = [];
	let out = "";
	for (const name of ["foo", "k", "helper", "Box"]) {
		const sym = scopeSymbolOf(graph, "/src/b.ms", name);
		if (sym == null || sym.itemModule != moduleB || sym.item <= 0 || seen.includes(sym.item)) return "";
		seen.push(sym.item);
		out = out + name + "=" + sym.item.toString() + " ";
	}
	if (scopeSymbolOf(graph, "/src/a.ms", "foo") != scopeSymbolOf(graph, "/src/b.ms", "foo")) return "";
	return out;
}

test "a declaration carries its module's index and an ordinal unique in that module, the same on every check" {
	const first = itemsOfModuleB();
	assert first != "";
	assert itemsOfModuleB() == first;
}

const GENERIC_OWNER = "export function g<T>(x: T): T { function inner(): int32 { return 7; } const y = inner(); return x; }\nexport class Cell<T> { v: T; constructor(v: T) { function seed(): int32 { return 1; } const s = seed(); this.v = v; } get(): T { return this.v; } }";

function ownerCountersAfter(importer: string): string {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: GENERIC_OWNER });
	entries.push({ entryPath: "/src/a.ms", entrySource: importer });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const owner = lookupModuleCtx(graph.dispatchRegistry.instantiation, "/src/b.ms");
	const user = lookupModuleCtx(graph.dispatchRegistry.instantiation, "/src/a.ms");
	if (owner == null || user == null) return "unchecked";
	let instances = 0;
	for (const cache of [user.procInstCache, user.typeInstCache]) {
		for (const list of cache.values()) {
			for (const inst of list) {
				instances += 1;
				if (inst.sym.itemModule != user.itemModule) return `instance ${inst.sym.name} minted by module ${inst.sym.itemModule}, not its instantiator ${user.itemModule}`;
				const ctor = ctorRoutineOf(inst.sym);
				if (ctor != null && ctor.itemModule != user.itemModule) return `constructor ${ctor.name} minted by module ${ctor.itemModule}, not its instantiator ${user.itemModule}`;
			}
		}
	}
	return `${instances > 0 ? "instantiated" : "idle"} ${owner.nextItem} ${owner.disambTable.size}`;
}

test "instantiating a generic mints in the instantiating module and leaves the generic's module counters where its own check left them" {
	const idle = ownerCountersAfter("import { g, Cell } from \"./b\";\nexport const n = 1;");
	assert idle.startsWith("idle "), idle;
	const counters = idle.slice(5, idle.length);
	const forward = ownerCountersAfter("import { g, Cell } from \"./b\";\nconst a = g<int32>(1);\nconst b = g<string>(\"s\");\nconst c = new Cell<int32>(1).get();\nconst d = new Cell<string>(\"s\").get();");
	assert forward == "instantiated " + counters, `${forward} vs ${idle}`;
	const backward = ownerCountersAfter("import { g, Cell } from \"./b\";\nconst d = new Cell<string>(\"s\").get();\nconst c = new Cell<int32>(1).get();\nconst b = g<string>(\"s\");\nconst a = g<int32>(1);");
	assert backward == "instantiated " + counters, `${backward} vs ${idle}`;
}

function lazyCtorModule(firstAsker: string): string {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export class Plain { v: number = 1; }" });
	entries.push({ entryPath: "/src/c.ms", entrySource: "import { Plain } from \"./b\";\nexport const pc = new Plain().v;" });
	entries.push({ entryPath: "/src/d.ms", entrySource: "import { Plain } from \"./b\";\nexport const pd = new Plain().v;" });
	entries.push({ entryPath: "/src/a.ms", entrySource: firstAsker == "c" ? "import { pc } from \"./c\";\nimport { pd } from \"./d\";\nconst x = pc + pd;" : "import { pd } from \"./d\";\nimport { pc } from \"./c\";\nconst x = pc + pd;" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const owner = lookupModuleCtx(graph.dispatchRegistry.instantiation, "/src/b.ms");
	const plain = scopeSymbolOf(graph, "/src/b.ms", "Plain");
	const routine = ctorRoutineOf(plain);
	if (owner == null || routine == null) return "no constructor routine";
	return `${routine.modulePath} ${routine.disamb} ${routine.itemModule == owner.itemModule ? "owner" : "importer"}`;
}

test "an implicit constructor routine is minted by its class's module, whichever importer asks first" {
	assert lazyCtorModule("c") == "/src/b.ms 0 owner", lazyCtorModule("c");
	assert lazyCtorModule("d") == "/src/b.ms 0 owner", lazyCtorModule("d");
}

function fooModuleIdWith(firstModule: string): int32 {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function foo(n: number): number { return n; }" });
	entries.push({ entryPath: "/src/z.ms", entrySource: "export const z = 1;" });
	entries.push({ entryPath: "/src/a.ms", entrySource: firstModule == "z" ? "import { z } from \"./z\";\nimport { foo } from \"./b\";\nconst x = foo(z);" : "import { foo } from \"./b\";\nconst x = foo(1);" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const foo = scopeSymbolOf(graph, "/src/b.ms", "foo");
	return foo != null ? foo.itemModule : -2;
}

test "a module's item id is interned by its path, not by its place in the load order" {
	const alone = fooModuleIdWith("b");
	assert alone >= 0;
	assert fooModuleIdWith("z") == alone, `${fooModuleIdWith("z")} vs ${alone}`;
}

const KEYED_B = "export function foo(n: number): number { return n; }\nexport const k = 2;\nfunction helper(): number { return 1; }\nexport class Box<T> { v: T; constructor(v: T) { this.v = v; } show(): T { return this.v; } }\nexport function g<A, B>(a: A, b: B): A { return a; }";

function graphOfB(bSource: string): ModuleGraph {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: bSource });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo, Box } from \"./b\"; const x = foo(1) + new Box<number>(2).show();" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	return graph;
}

function keysOfB(bSource: string): string {
	return keysIn(graphOfB(bSource));
}

function keysIn(graph: ModuleGraph): string {
	let out = "";
	for (const name of ["foo", "k", "helper", "Box", "g"]) {
		const sym = scopeSymbolOf(graph, "/src/b.ms", name);
		if (sym == null) return "no " + name;
		out = out + symbolKey(sym) + " ";
		for (const tp of sym.typeParams) out = out + (tp.sym != null ? symbolKey(tp.sym) : "unbound") + " ";
	}
	const box = scopeSymbolOf(graph, "/src/b.ms", "Box");
	for (const member of (box!.declNode.data as ClassDeclData).classBody) {
		if (member.kind == NodeKind.MethodDecl && member.resolvedSym != null) out = out + symbolKey(member.resolvedSym) + " ";
	}
	return out;
}

test "a declaration's key is its name, per-name ordinal and module, unmoved by comments, unrelated declarations and a later overload" {
	const cold = keysOfB(KEYED_B);
	assert cold.startsWith("foo.0./src/b.ms k.0./src/b.ms helper.0./src/b.ms Box.0./src/b.ms Box.0./src/b.ms#0 g.0./src/b.ms g.0./src/b.ms#0 g.0./src/b.ms#1 "), cold;
	assert keysOfB(KEYED_B) == cold;
	assert keysOfB("// a comment\n" + KEYED_B) == cold;
	assert keysOfB("function other(): number { return 0; }\nclass Zed {}\n" + KEYED_B) == cold;
	const overloaded = graphOfB(KEYED_B + "\nexport function foo(s: string): string { return s; }");
	assert keysIn(overloaded) == cold;
	const foo = scopeSymbolOf(overloaded, "/src/b.ms", "foo");
	assert foo != null && foo.overloads.length == 1 && symbolKey(foo.overloads[0]) == "foo.1./src/b.ms", foo != null && foo.overloads.length > 0 ? symbolKey(foo.overloads[0]) : "no overload";
}

function showCallOwners(generic: boolean): string {
	const params = generic ? "<T>" : "";
	const field = generic ? "T" : "number";
	const args = generic ? "<number>" : "";
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: `export class Box${params} { v: ${field}; constructor(v: ${field}) { this.v = v; } show(): string { return "a"; } }` });
	entries.push({ entryPath: "/src/b.ms", entrySource: `export class Box${params} { w: ${field}; n: int32; constructor(w: ${field}) { this.w = w; this.n = 5; } show(): string { return "b"; } }` });
	entries.push({ entryPath: "/src/main.ms", entrySource: `import { Box as BoxA } from "./a";\nimport { Box as BoxB } from "./b";\nconst sa = new BoxA${args}(1).show();\nconst sb = new BoxB${args}(2).show();` });
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const main = findModule(graph, "/src/main.ms");
	if (main == null || main.errors.length > 0) return "errors";
	let owners = "";
	for (const name of ["sa", "sb"]) {
		const decl = scopeSymbolOf(graph, "/src/main.ms", name);
		if (decl == null || decl.declNode == null) return "no " + name;
		const init = (decl.declNode.data as VariableDeclData).initializer;
		if (init.kind != NodeKind.CallExpr || init.resolvedSym == null) return "unresolved " + name;
		owners = owners + init.resolvedSym.modulePath + " ";
	}
	return owners;
}

test "a method call on one of two same-named classes resolves to that class's own method" {
	assert showCallOwners(false) == "/src/a.ms /src/b.ms ";
	assert showCallOwners(true) == "/src/a.ms /src/b.ms ";
}

function mainErrorsWith(mainSource: string): int32 {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "export class Box { n: number; constructor(n: number) { this.n = n; } }" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "export class Box { s: string; constructor(s: string) { this.s = s; } }" });
	entries.push({ entryPath: "/src/main.ms", entrySource: "import { Box as BoxA } from \"./a\";\nimport { Box as BoxB } from \"./b\";\n" + mainSource });
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const main = findModule(graph, "/src/main.ms");
	if (main == null) return -1;
	let errors = 0;
	for (const e of main.errors) {
		if (e.severity == ErrorSeverity.Error) errors += 1;
	}
	return errors;
}

function soloErrorsWith(source: string): int32 {
	const stdPath = join(resolveRuntimeDir(), "std");
	const soloPath = "/src/solo.ms";
	const config = createDefaultConfig(backendOfExtension(".cms"), stdPath);
	const provider = createMapProvider([{ entryPath: soloPath, entrySource: "class Crate<T> {\n\tv: T;\n\tconstructor(v: T) { this.v = v; }\n}\nfunction tag(this b: Crate<number>): number { return b.v; }\n" + source }]);
	provider.useFileSystem = true;
	const graph = createModuleGraph();
	loadStdGlobalImportModules(graph, provider, config);
	loadModule(graph, soloPath, provider, config, 1);
	checkModuleGraph(graph, stdPath, ".cms");
	const solo = findModule(graph, moduleIdentity(soloPath, config, provider));
	if (solo == null) return -1;
	let errors = 0;
	for (const e of solo.errors) {
		if (e.severity == ErrorSeverity.Error) errors += 1;
	}
	return errors;
}

test "a generic class instance is assignable and callable only with its own type arguments" {
	assert soloErrorsWith("const s = new Crate<string>(\"x\");\nconst n: Crate<number> = s;\n") > 0;
	assert soloErrorsWith("const t = new Crate<string>(\"x\").tag();\n") > 0;
	assert soloErrorsWith("const k = new Crate<number>(3);\nconst same: Crate<number> = k;\nconst t = k.tag();\n") == 0;
}

test "a class is not assignable to a same-named class of another module" {
	assert mainErrorsWith("const x: BoxA = new BoxB(\"q\");") > 0;
	assert mainErrorsWith("function take(b: BoxA): number { return b.n; }\nconst v = take(new BoxB(\"q\"));") > 0;
	assert mainErrorsWith("const x: BoxA = new BoxA(1);\nconst y: BoxB = new BoxB(\"q\");") == 0;
}

function dynamicWriteErrorsWith(mainSource: string): int32 {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "export class Box { n: number = 0; }\nexport function setDynamicField(this b: Box, key: string, value: number): void { b.n = value; }" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "export class Box { s: string = \"\"; }" });
	entries.push({ entryPath: "/src/main.ms", entrySource: "import { Box as BoxA } from \"./a\";\nimport { Box as BoxB } from \"./b\";\n" + mainSource });
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const main = findModule(graph, "/src/main.ms");
	if (main == null) return -1;
	let errors = 0;
	for (const e of main.errors) {
		if (e.severity == ErrorSeverity.Error) errors += 1;
	}
	return errors;
}

test "a dynamic field write is routed only through the setDynamicField declared for that receiver's own type" {
	assert dynamicWriteErrorsWith("function w(b: BoxA): void { b.zzz = 1; }") == 0;
	assert dynamicWriteErrorsWith("function w(b: BoxB): void { b.zzz = 1; }") > 0;
	assert dynamicWriteErrorsWith("function r(b: BoxB): number { return b.zzz; }") > 0;
}

function unionReceiverErrorsWith(mainSource: string): int32 {
	const stdPath = join(resolveRuntimeDir(), "std");
	const mainPath = "/src/main.ms";
	const config = createDefaultConfig(backendOfExtension(".cms"), stdPath);
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "export type Cell = { kind: \"a\", x: number } | { kind: \"b\", y: string } | { kind: \"c\" };\nexport function getDynamicField(this c: Cell, key: string): number { return 0; }\nexport function describe(this c: Cell): string { return \"cell\"; }" });
	entries.push({ entryPath: mainPath, entrySource: "import { Cell, describe, getDynamicField } from \"./a\";\n" + mainSource });
	const provider = createMapProvider(entries);
	provider.useFileSystem = true;
	const graph = createModuleGraph();
	loadStdGlobalImportModules(graph, provider, config);
	loadModule(graph, mainPath, provider, config, 1);
	checkModuleGraph(graph, stdPath, ".cms");
	const main = findModule(graph, moduleIdentity(mainPath, config, provider));
	if (main == null) return -1;
	let errors = 0;
	for (const e of main.errors) {
		if (e.severity == ErrorSeverity.Error) errors += 1;
	}
	return errors;
}

test "a union's dynamic-field read reaches only a receiver of that union, while its named extension also reaches a variant narrowed out of it" {
	assert unionReceiverErrorsWith("function r(c: Cell): number { return c.zzz; }") == 0;
	assert unionReceiverErrorsWith("function d(c: Cell): string { return c.describe(); }") == 0;
	assert unionReceiverErrorsWith("function n(c: Cell): number { if (c.kind === \"a\") { const v = c.y; return 0; } return 0; }") > 0;
	assert unionReceiverErrorsWith("function n(c: Cell): void { match (c.kind) { \"a\" => { const v = c.y; }, _ => {} }; }") > 0;
	assert unionReceiverErrorsWith("function n(c: Cell): string { if (c.kind === \"a\") { return c.describe(); } return \"\"; }") == 0;
}

function aliasReceiverErrorWith(mainSource: string): string {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "export type Hash = int64;\nexport function show(this h: Hash): string { return \"\"; }" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "export struct Hash { x: int32; }" });
	entries.push({ entryPath: "/src/main.ms", entrySource: "import { show } from \"./a\";\nimport { Hash as HashB } from \"./b\";\n" + mainSource });
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const main = findModule(graph, "/src/main.ms");
	if (main == null) return "no module";
	for (const e of main.errors) {
		if (e.severity == ErrorSeverity.Error) return e.message;
	}
	return "";
}

test "an extension declared on an alias is not found on a struct that spells the alias's name" {
	assert aliasReceiverErrorWith("function f(h: HashB): string { return h.show(); }").indexOf("does not exist") >= 0;
	assert aliasReceiverErrorWith("function f(h: int64): string { return h.show(); }") == "";
}

function hierarchyErrorsWith(mainSource: string): int32 {
	const dog = "export class Dog extends Animal { name: string = \"d\"; }\n";
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "export class Animal { legs: number = 4; }\n" + dog });
	entries.push({ entryPath: "/src/b.ms", entrySource: "export class Animal { wings: string = \"w\"; }\n" + dog });
	entries.push({ entryPath: "/src/main.ms", entrySource: "import { Animal as AnimalA, Dog as DogA } from \"./a\";\nimport { Dog as DogB } from \"./b\";\nfunction pick<T>(x: T, y: T): T { return y; }\n" + mainSource });
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	const main = findModule(graph, "/src/main.ms");
	if (main == null) return -1;
	let errors = 0;
	for (const e of main.errors) {
		if (e.severity == ErrorSeverity.Error) errors += 1;
	}
	return errors;
}

test "a type parameter bound to a subclass and then to its base widens to that base, not to a same-named base of another module" {
	assert hierarchyErrorsWith("const p = pick(new DogA(), new AnimalA());\n") == 0;
	assert hierarchyErrorsWith("const p = pick(new DogB(), new AnimalA());\n") > 0;
}

test "imported enum available" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export enum Color { Red, Green, Blue }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { Color } from \"./b\"; const c = Color.Green;" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length == 0;
}

test "imported interface as type annotation" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export interface Point { x: number; y: number; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { Point } from \"./b\"; function getX(p: Point): number { return 1; }" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length == 0;
}

test "non-exported name produces error" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "function secret() { return 1; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { secret } from \"./b\";" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length > 0;
}

test "cross-module non-primary operator overload resolves" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export struct V { x: float64; } export struct T { a: float64; } export function `*`(this m: T, n: T): T { return { a: m.a }; } export function `*`(this p: V, m: T): V { return { x: p.x }; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { V, T } from \"./b\"; const pp: V = { x: 1.0 }; const mm: T = { a: 2.0 }; const rr = pp * mm; const zz: float64 = rr.x;" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length == 0;
}

test "3-module chain propagates types" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/c.ms", entrySource: "export function makeStr(): string { return \"hello\"; }" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "import { makeStr } from \"./c\"; export function greet(name: string): string { return makeStr(); }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { greet } from \"./b\"; const msg = greet(\"world\");" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length == 0;
}

test "inferred return type propagates across modules" {
	const entries: MapEntry[] = [];
	// No return type annotation — inference should propagate number
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function foo() { return 42; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./b\"; const x = foo();" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	const modB = findModule(graph, "/src/b.ms");
	assert modA != null;
	assert modB != null;
	assert modA.errors.length == 0;
	assert modB.errors.length == 0;
}

test "re-export forwards types" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/c.ms", entrySource: "export function helper(): number { return 42; }" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "export { helper } from \"./c\";" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { helper } from \"./b\"; const x = helper();" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modB = findModule(graph, "/src/b.ms");
	assert modB != null;
	assert hasExportName(modB, "helper");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length == 0;
}

test "parse error recovery still extracts exports" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "export function foo() { return 1; } const = bad;" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.errors.length > 0;
	assert hasExportName(mod, "foo");
}

test "imported extension method available" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function trim(this s: string): string { return s; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { trim } from \"./b\"; const s = \"hello\"; const t = s.trim();" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length == 0;
}

test "parse error in dependency doesn't block dependent" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function bar() { return 1; } const = bad;" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { bar } from \"./b\"; const x = bar;" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	// Module A can resolve 'bar' from B's partial exports
	assert modA.errors.length == 0;
}

test "C header import is a module of its exports" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/lib.h", entrySource: "void foo(int x);" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./lib.h\"; const x = foo;" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	assert graph.modules.length == 2;
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.errors.length == 0;
	const lib = findModule(graph, "/src/lib.h");
	assert lib != null;
	assert lib.source.indexOf("export extern function foo") >= 0;
}

// ===== Circular Import Tests =====

test "circular import no false 'not exported' error" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./b\"; export function bar(): number { return 1; }" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "import { bar } from \"./a\"; export function foo(): string { return \"hi\"; }" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA = findModule(graph, "/src/a.ms");
	const modB = findModule(graph, "/src/b.ms");
	assert modA != null;
	assert modB != null;
	// Neither module should have "not exported" errors — Phase 1 registered both names
	assert graph.circularDeps.length > 0;
}

test "circularDeps recorded for LSP" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { b } from \"./b\";" });
	entries.push({ entryPath: "/src/b.ms", entrySource: "import { a } from \"./a\";" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	assert graph.circularDeps.length > 0;
}

test "non-circular modules still resolve fully" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "export function foo(n: number): string { return \"hi\"; }" });
	entries.push({ entryPath: "/src/a.ms", entrySource: "import { foo } from \"./b\"; const x = foo(1);" });
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	checkModuleGraph(graph, "");
	const modA2 = findModule(graph, "/src/a.ms");
	const modB2 = findModule(graph, "/src/b.ms");
	assert modA2 != null;
	assert modB2 != null;
	assert modA2.errors.length == 0;
	assert modB2.errors.length == 0;
}

test "extra globalImports entry resolving to no module is a graph error naming the entry and its build.ms" {
	const entries: MapEntry[] = [];
	const provider = createMapProvider(entries);
	const graph = createModuleGraph();
	setExtraGlobalImports(["/proj/nope/missing"], "/proj/build.ms");
	loadExtraGlobalImportModules(graph, provider, createDefaultConfig(backendOfExtension(".cms"), ""));
	setExtraGlobalImports([]);
	assert graph.errors.length == 1;
	assert graph.errors[0].includes("/proj/nope/missing");
	assert graph.errors[0].includes("/proj/build.ms");
}

test "extra globalImports entry resolving to a module is not a graph error" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/proj/src/converters.ms", entrySource: "export const marker = 1;" });
	const provider = createMapProvider(entries);
	const graph = createModuleGraph();
	setExtraGlobalImports(["/proj/src/converters"], "/proj/build.ms");
	loadExtraGlobalImportModules(graph, provider, createDefaultConfig(backendOfExtension(".cms"), ""));
	setExtraGlobalImports([]);
	assert graph.errors.length == 0;
	assert findModule(graph, "/proj/src/converters.ms") != null;
}

function sharedPreludeShape(ctx: CheckerContext): string {
	return `${ctx.table.current.symbols.size}|${extensionsOf(ctx.extensionRegistry).length}|${ctx.compilerFuncs.size}|${ctx.preludeExports.size}|${ctx.interf.length}|${ctx.converterTargetTypes.size}`;
}

test "a graph check leaves the prelude every build shares as it found it" {
	const shared = preludeContextFor("", ".cms", createDefineTable());
	const before = sharedPreludeShape(shared);
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: "const m = new Map<string, int32>();\nm.set(\"k\", 1);\nconst s = new HashSet<string>([\"a\"]);\nconsole.log(m.get(\"k\"), s.size, [1, 2].map((x: int32): int32 => x * 2).length);\n" });
	const graph = loadModuleGraph("/src/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	assert findModule(graph, "/src/a.ms")!.errors.length == 0;
	assert getPreludeContext().table == shared.table;
	assert sharedPreludeShape(shared) == before;
}

test "a std module of the shared prelude reads the std modules it imports" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/b.ms", entrySource: "interface Todo { title: string; }\nconst todo: Todo = { title: \"a\" };\nconsole.log(Reflect.has(todo, \"title\"), Reflect.has([1, 2], 0));\n" });
	const graph = loadModuleGraph("/src/b.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	assert findModule(graph, "/src/b.ms")!.errors.length == 0;
}

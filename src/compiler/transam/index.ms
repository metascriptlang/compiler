// Trans-Am Hub — incremental query engine entry point
//
// Pipeline: parse → check → transform → analyze → (codegen)
//           \_______________\________________\_______________/
//                    Trans-Am (incremental query cache)
//
// TransAmDb aggregates all stores. dbSetFileText triggers invalidation.
// dbExecute runs the full pipeline through the red-green engine.

import { Node, NodeKind, Symbol, SymbolKind, TypeKind, BuiltinKind } from "../../ast/node";
import { readFile as readStdFile } from "std/fs";
import { TaExternalReads, createExternalReads, noteExternalRead } from "./externalReads";
import { installCompileTimeReadSink, compileTimeValueNow } from "../meta/compileTimeReads";
import { flowStart, flowStop, flowTally } from "../flows";
import { TaAbsentProbes, createAbsentProbes, enterCheckProbes, leaveCheckProbes, knownAbsentAt, recordAbsentAt, recordDiskProbe, recordModuleResolution, boundOnReadAt, recordBoundOnReadAt } from "./absentProbes";
import { ResolverConfig, createDefaultConfig, resolveImportWithConfig, Backend, backendName } from "../../module/resolver";
import { definesForBackend } from "../../parser/context";
import { CheckerContext, CheckerError, CancelCtx, createContext, createContextWithCache, nextDisamb, extensionsOf, isCancelled, contextHold } from "../../checker/context";
import type { HostRoutines } from "../../raiser/hostRegistry";
import { CompileArena, GenerationFrame, openGeneration, enterGeneration, leaveGeneration, liveGenerations, sealGeneration, resealModule, settleGenerations, auditLiveGenerations } from "../../checker/generation";
import { processTypeCount, generationOwnedTypes, heldForProcess } from "../../checker/types";
import { lookupLocal, lookupSymbol, defineSymbolAs, builtinKindName, openScope, ScopeKind, forgetImmutableModuleConst, markImmutableModuleConst, processSymbolCount } from "../../checker/symbol";
import { intrinsicBuiltins } from "../../checker/decoratorHelpers";
import {
	TaQueryKey, TaQueryKind, TaQueryState, TaDurability,
	TaRevision, createRevision, incrementRevision, nextRevision, TA_REVISION_MAX,
	createQueryKey, queryKeysEqual
} from "./revision";
import { taHashString } from "./hash";
import { ifaceDigest, implDigest, surfaceDigest } from "./digest";
import { TaExportStore, TaClosureSurface, createExportStore, keepPreviousExports, previousExports, forgetPreviousExports, forgetCollected, forgetAllCollected, markCollected, holdsPlaceholders, placeholderHolders, forgetPlaceholders, collectedAtOf, collectedSeqOf, knownImplChangedAt, recordImpl, recordImplSource, hasImplStamp, undigestedImplSource, settleImplText, closureSurfaceOf, setClosureSurface, noteWritten, noteEntryChanged, recordSurfaceMoved, surfaceStampOf, writtenSinceCollected, addConsumed, consumedOf, consumedFloorOf, clearConsumed } from "./exportStore";
import { installBodyReadSink, installConsumedSink, enterOwner, leaveOwner, installImportShapeSink, installVerdictReadSink, installFactReadSink } from "../../checker/bodyReads";
import {
	TaCacheEntry, createCacheEntry,
	TaDependencyStack,
	createDependencyStack, pushFrame, popFrame, recordDependency, recordDurability,
} from "./query";
import { TaCacheStore, createCacheStore, cacheGet, cachePut, cacheContains, cacheRemove } from "./cache";
import { TaOutputStore, createOutputStore, outputChangedAt } from "./outputs";
import { TaDispatchStore, createDispatchStore, prepareDispatch, trackDispatchReads } from "./dispatch";
import { DispatchRegistry, createDispatchRegistry, installDispatchReadSink, scopeDispatchToProgram } from "../../checker/context";
import {
	TaFileInputStore, createFileInputStore,
	setFileText, setFileAbsent, getFileText, getFileId, getInputId, getInputPath, getFilePath, hasFile,
	getFileCount, getFilePathByIndex,
	getFileDurability, setFileDurability, getPresenceChangedAt
} from "./fileInput";
import {
	TaModuleDepGraph, createModuleDepGraph,
	recordModuleImport, clearImportsFor, getTransitiveDependents,
	getRegisteredAt, setRegisteredAt, resetRegisteredAt,
	getImportsResolvedAt, setImportsResolvedAt, forgetImportResolutions
} from "./moduleDeps";
import { tryMarkGreen, executeQueryWith } from "./redGreen";
import { TaLexAhead, createLexAhead, queueLex, lexQueued, takeLex, settleLexAhead } from "./lexAhead";
import {
	createCancelContext,
	getCancelVersion, requestCancel, resetCancel
} from "./cancel";

import { parseSource } from "../../parser/statements/validation";
import { preludeContextFor, bindModuleForCheck, finishModuleCheck, BoundModule, sharedPreludeOwns, buildGlobalImportsLayer, bindModulePassesFrom, openModuleScope } from "../../checker/checkPass";
import { resetCapturedAssignments, capturedAssignmentCount } from "../../checker/flow";
import { registerModuleProgram, registerModuleCtx, lookupModuleProgram, lookupModuleCtx, registeredModuleCtx, withoutInstanceHooks, preludeViewHolders, forgetFreedInstances } from "../../checker/instantiate";
import { ModuleBinder } from "../../checker/instantiationState";
import { callDecoratorDefers } from "../../checker/checkerCallbacks";
import { transformProgram } from "../../transform/index";
import { lowerIterInline, offerIterBodies } from "../../transform/lowering/iterInline";
import { createTransformContextWithChecker } from "../../transform/context";
import { analyzeProgram } from "../../analyzer/index";
import { RoutineDecls, createRoutineDecls, createWriteSummaries } from "../../analyzer/writeEffects";
import "../../codegen/raiser/eval"; // side-effect: registers macro evaluator callback
import { macroCompileCount, macroPreprocessCount } from "../meta/expand";
import { noteModuleRechecked } from "../meta/callbacks";
import { boundHandleCount } from "../meta/bridge"; // also registers the expandMacroInvocation callback
import "../meta/modulePass";
import "../meta/comptime"; // side-effect: registers evalComptimeBlock callback
import { lifecycleHookOp } from "../../checker/context";
import { lookupInstanceHook } from "../../checker/instantiate";
import { ExportRegistry, ExportedSymInfo, createExportRegistry, findModuleExports, registerModuleExports, updateModuleExports, findExportedSymbol, collectExports, buildExportInfo } from "../../checker/context";
import { collectTopLevel } from "../../checker/collectPass";
import { Adoption, adoptDecls, adoptHook, moduleSymbols, settleAdoption } from "./adopt";
import { resolveDeclarations } from "../../checker/resolvePass";
import { ProgramData } from "../../ast/node";
import { ModuleGraph, createModule, createModuleGraph, addModule, findModule, findModuleIndex, ImportEntry, createImportEntry, ParsedModule, setDispatchRegistry } from "../../module/graph";
import { getDirectImports } from "./moduleDeps";
import { headerModuleSource, createTaReadProvider, createFileSystemProvider, moduleIdentity, SourceProvider, MapEntry, createMapProvider, loadModuleGraph, parseModuleLexedLenient } from "../../module/loader";
import { cloneNodeForCheck, cloneNodeKeepSem } from "../../monomorphize/clone";
import { resolveRuntimeDir, physicalPath, runtimeRootOfStd } from "../../utils/path";
import { forEachChild } from "../../ast/visitor";
import { errorCount as checkErrorCount, addError } from "../../checker/context";
import { modulePasses, modulePassExempt, setModulePassExempt, ModulePass } from "../../checker/prelude";

// ===== Stdlib Detection =====

// Check if filePath starts with db.stdPath prefix (set via dbSetStdPath).
// When stdPath is empty (tests, unconfigured), returns false — no files get High durability.
function isStdPathFor(db: TransAmDb, filePath: string): boolean {
	if (db.stdPath.length == 0) return false;
	if (filePath.length < db.stdPath.length) return false;
	for (let i = 0; i < db.stdPath.length; i = i + 1) {
		if (filePath[i] != db.stdPath[i]) return false;
	}
	return true;
}

export function dbSetStdPath(db: TransAmDb, stdPath: string): void {
	db.stdPath = stdPath;
	db.resolverConfig = createDefaultConfig(Backend.C, stdPath);
	forgetImportResolutions(db.moduleDeps);
}

export function dbSetResolverConfig(db: TransAmDb, config: ResolverConfig): void {
	db.stdPath = config.stdPath;
	db.resolverConfig = config;
	forgetImportResolutions(db.moduleDeps);
}

export function dbBindGraph(db: TransAmDb, graph: ModuleGraph): void {
	db.graph = graph;
	if (db.identityProvider.system != graph.system) db.identityProvider = createFileSystemProvider(graph.system);
	for (const consts of db.constsImmutable.values()) {
		for (const sym of consts) forgetImmutableModuleConst(sym);
	}
	setDispatchRegistry(graph, db.dispatchRegistry);
	const fDispatch = flowStart();
	scopeDispatchToProgram(db.dispatchRegistry, graph.loadOrder);
	flowStop("bind.dispatch", fDispatch);
	const fReads = flowStart();
	for (const path of db.externalReads.paths) dbRefreshExternalRead(db, path);
	flowStop("bind.reads", fReads);
	flowTally("bind.readPaths", db.externalReads.paths.length);
	const fValues = flowStart();
	for (const key of db.externalValues.paths) dbSetFileText(db, compileTimeValueInput(key), compileTimeValueNow(key, db.resolverConfig.defines));
	flowStop("bind.values", fValues);
	flowTally("bind.valueKeys", db.externalValues.paths.length);
	const fFiles = flowStart();
	for (const path of graph.loadOrder) {
		const mod = findModule(graph, path);
		if (mod != null && (mod.source != "" || mod.program != null)) dbSetFileText(db, path, mod.rawSource);
	}
	flowStop("bind.files", fFiles);
	const fImports = flowStart();
	for (const path of graph.loadOrder) {
		const mod = findModule(graph, path);
		if (mod == null || (mod.source == "" && mod.program == null)) continue;
		const fileId = getFileId(db.fileInput, path);
		clearImportsFor(db.moduleDeps, fileId);
		for (const imp of mod.imports) {
			const targetId = getFileId(db.fileInput, imp.sourcePath);
			if (targetId >= 0) recordModuleImport(db.moduleDeps, fileId, targetId);
		}
	}
	flowStop("bind.imports", fImports);
	if (db.handedToCheck == null) dbSetFileText(db, IMPORT_EDGES, importEdgesText(graph));
}

const IMPORT_EDGES = "<import edges>";

function importEdgesText(graph: ModuleGraph): string {
	const lines: string[] = [];
	for (const m of graph.modules) {
		for (const imp of m.imports) if (!imp.typeOnly) lines.push(`${m.path}\t${imp.sourcePath}`);
	}
	lines.push(graph.loadOrder.join("\t"));
	return lines.join("\n");
}


export function dbEnsurePrelude(db: TransAmDb): void {
	if (db.stdPath.length > 0) dbPrelude(db);
}

function dbPrelude(db: TransAmDb): CheckerContext {
	const held = db.preludeCtx;
	if (held != null) return held;
	const make = (): CheckerContext => preludeContextFor(db.stdPath, ".cms", db.resolverConfig.defines, db.dispatchRegistry);
	const made = db.generations ? heldForProcess(make) : make();
	db.preludeCtx = made;
	return made;
}

// ===== TransAmDb =====

export class TransAmDb {
	revision: TaRevision;
	fileInput: TaFileInputStore;
	depStack: TaDependencyStack;
	cache: TaCacheStore;
	outputs: TaOutputStore;
	dispatch: TaDispatchStore;
	moduleDeps: TaModuleDepGraph;
	cancelCtx: CancelCtx;
	exportRegistry: ExportRegistry;
	dispatchRegistry: DispatchRegistry;
	exportStore: TaExportStore;                // the exports a written module held, and what says whether a module's registered exports are current
	ensuring: HashSet<string>;                 // modules whose imports dbEnsureExportsRegistered is walking
	backEdges: int32;                          // imports of a module in `ensuring`, counted as the walk meets them
	stdPath: string;
	resolverConfig: ResolverConfig;
	preludeCtx: CheckerContext | null;
	routines: Unowned<HostRoutines> | null;    // the host routine table of the check session that owns this database (the session owns it); each context it makes reaches it
	absent: TaAbsentProbes;
	externalReads: TaExternalReads;            // files a compile-time evaluation read, re-read at every bind
	externalValues: TaExternalReads;
	preprocessCache: HashMap<int32, string>;  // fileId → preprocessed source
	checkInProgress: HashSet<string>;          // cycle guard for macro-dep pre-checks
	verifying: HashSet<string>;                // modules whose recorded imports are being rechecked for early cutoff
	graph: ModuleGraph | null;                 // loaded graph whose modules this db checks
	identityProvider: SourceProvider;          // canonicalizes a probed import through the bound graph's System
	editGraph: ModuleGraph;                    // the graph of every module bound outside `graph`; one compilation for the db's life, a rebind replaces the module
	parses: HashMap<int32, ParsedModule>;      // fileId → its parse
	trees: HashMap<int32, Node>;               // tree key → checked, transformed or analyzed tree
	treeGenerations: HashMap<int32, CompileArena>; // tree key → the generation holding the Symbols and Types its tree names
	generations: boolean;                      // each collect, bind and check holds what it makes in a generation its memo owns
	contexts: HashMap<int32, CheckerContext>;  // check key → checker context
	bound: HashMap<string, BoundCheck>;         // bound and not finished: in progress, or bound on demand from an import cycle
	routineDecls: RoutineDecls;
	globalImports: TaGlobalImport[];            // the project's build.ms globalImports, resolved, in build.ms order
	globalClosures: TaGlobalImportClosures;
	globalLayers: TaGlobalImportsLayer[];       // [k - 1]: the names of the first k global imports
	passModules: HashMap<string, CheckerContext>; // global import → the check its module passes were bound from
	passesExemptFor: ModulePass[] | null;
	exemptFrom: TaGlobalImportClosures | null;
	handedToCheck: HashSet<int32> | null;       // null for a kept db; else the files whose parse tree their check took over
	editorFiles: HashSet<string>;              // files open in the editor, whose parse every request reads
	editorDependents: TaEditorDependents;
	lexAhead: TaLexAhead;
	constsJudged: HashMap<int32, Node>;        // fileId → the checked program its const verdicts were judged on
	constsImmutable: HashMap<int32, Symbol[]>; // fileId → its consts that judgment found immutable
	loweredFacts: HashMap<int32, KeptSubclassFact[]>;  // fileId → the subclass facts its lowering read, asked again before the lowering is reused
	analysedFacts: HashMap<int32, KeptSubclassFact[]>; // fileId → the subclass facts its analysis read
}

interface KeptSubclassFact {
	holder: Symbol;
	digest: string;
	now: () => string;
}

// The modules whose import closure holds a file open in the editor, at a revision: each surface edit collects them again.
interface TaEditorDependents {
	revision: int32;
	ids: HashSet<int32>;
}

interface TaGlobalImport {
	entry: string;
	path: string;
}

interface TaGlobalImportClosures {
	revision: int32;
	closures: HashSet<string>[];
	modules: string[];
}

interface TaGlobalImportsLayer {
	checked: CheckerContext[];
	layer: CheckerContext | null;
}

interface BoundCheck {
	revision: int32;
	inputs: int32[];
	unit: BoundModule;
}

const ABSENT_ENTRY: int32 = -1;

function dbTree(db: TransAmDb, key: int32): Node | null {
	return db.trees.get(key) ?? null;
}

function dbContext(db: TransAmDb, key: int32): CheckerContext | null {
	return db.contexts.get(key) ?? null;
}

function setTree(db: TransAmDb, key: int32, tree: Node, held: CompileArena | null): void {
	db.trees.set(key, tree);
	const was = db.treeGenerations.get(key) ?? null;
	if (held != null) db.treeGenerations.set(key, held);
	else db.treeGenerations.delete(key);
	if (was !== held) retireHold(was);
}

function deleteTree(db: TransAmDb, key: int32): void {
	db.trees.delete(key);
	const was = db.treeGenerations.get(key) ?? null;
	db.treeGenerations.delete(key);
	retireHold(was);
}

// A tree its memo no longer keeps leaves its generation to the readers that hold it, which need only what its objects name.
function retireHold(held: CompileArena | null): void {
	if (held != null) resealModule((held.of ?? held).modulePath);
}

// The query's result is taken by its memo: its context and its trees keep the query's hold from here on.
function sealQuery(db: TransAmDb, ctx: CheckerContext, filePath: string): CompileArena | null {
	const gen = ctx.generation;
	if (gen == null) return null;
	const held = sealGeneration(gen, ctx.held);
	ctx.held = held;
	const programs = db.dispatchRegistry.instantiation.modules.programGenerations;
	if (programs.get(filePath) === gen) programs.set(filePath, held);
	return held;
}

// A kept db's collect, bind and check hold what they make in a generation the memo that keeps their result owns, so a
// replaced result frees its Symbols and Types; a reader of another module's objects holds that module's generation.
function openQueryGeneration(db: TransAmDb, modulePath: string): CompileArena | null {
	if (!db.generations) return null;
	forgetFreedInstances(db.dispatchRegistry.instantiation);
	return openGeneration(modulePath);
}

function enterQueryGeneration(gen: CompileArena | null): GenerationFrame | null {
	return gen != null ? enterGeneration(gen) : null;
}

function leaveQueryGeneration(frame: GenerationFrame | null): void {
	if (frame != null) leaveGeneration(frame);
}

export function createTransAmDb(kept: boolean = true): TransAmDb {
	const dispatchRegistry = createDispatchRegistry();
	return {
		revision: createRevision(),
		fileInput: createFileInputStore(),
		depStack: createDependencyStack(),
		cache: createCacheStore(),
		outputs: createOutputStore(),
		dispatch: createDispatchStore(dispatchRegistry),
		moduleDeps: createModuleDepGraph(),
		cancelCtx: createCancelContext(),
		exportRegistry: createExportRegistry(),
		dispatchRegistry,
		exportStore: createExportStore(),
		ensuring: new HashSet<string>(),
		backEdges: 0,
		stdPath: "",
		resolverConfig: createDefaultConfig(Backend.C, ""),
		identityProvider: createFileSystemProvider(),
		preludeCtx: null,
		routines: null,
		absent: createAbsentProbes(),
		externalReads: createExternalReads(),
		externalValues: createExternalReads(),
		preprocessCache: new HashMap<int32, string>(),
		checkInProgress: new HashSet<string>(),
		verifying: new HashSet<string>(),
		graph: null,
		editGraph: createModuleGraph(dispatchRegistry),
		parses: new HashMap<int32, ParsedModule>(),
		trees: new HashMap<int32, Node>(),
		treeGenerations: new HashMap<int32, CompileArena>(),
		generations: kept,
		contexts: new HashMap<int32, CheckerContext>(),
		bound: new HashMap<string, BoundCheck>(),
		routineDecls: createRoutineDecls(),
		globalImports: [],
		globalClosures: { revision: -1, closures: [], modules: [] },
		globalLayers: [],
		passModules: new HashMap<string, CheckerContext>(),
		passesExemptFor: null,
		exemptFrom: null,
		handedToCheck: kept ? null : new HashSet<int32>(),
		editorFiles: new HashSet<string>(),
		editorDependents: { revision: -1, ids: new HashSet<int32>() },
		lexAhead: createLexAhead(),
		constsJudged: new HashMap<int32, Node>(),
		constsImmutable: new HashMap<int32, Symbol[]>(),
		loweredFacts: new HashMap<int32, KeptSubclassFact[]>(),
		analysedFacts: new HashMap<int32, KeptSubclassFact[]>(),
	};
}

const STAGE_COUNT: int32 = 7;

function stageKey(fileId: int32, stage: int32): int32 {
	if (fileId < 0 || fileId > (2147483647 - stage) / STAGE_COUNT) throw new Error(`internal: Trans-Am file id ${fileId} has no stage key`);
	return fileId * STAGE_COUNT + stage;
}

function parseNodeKey(fileId: int32): int32 { return stageKey(fileId, 0); }
function checkCtxKey(fileId: int32): int32 { return stageKey(fileId, 1); }
function checkNodeKey(fileId: int32): int32 { return stageKey(fileId, 2); }
function transformNodeKey(fileId: int32): int32 { return stageKey(fileId, 3); }
function analyzeNodeKey(fileId: int32): int32 { return stageKey(fileId, 4); }
function lowerNodeKey(fileId: int32): int32 { return stageKey(fileId, 5); }
function exportNodeKey(fileId: int32): int32 { return stageKey(fileId, 6); }

// ===== Public API =====

// Set file content. Stores the RAW source as-is; preprocessing happens lazily via
// the Preprocess query (see dbPreprocess). This means .h files are stored as C source,
// .ms files are stored with unresolved .h imports. The Preprocess query handles both,
// with dep tracking so .h changes propagate to dependent .ms files automatically.
export function dbSetFileText(db: TransAmDb, filePath: string, rawSource: string): boolean {
	const known = getFileId(db.fileInput, filePath);
	if (known >= 0 && getFileText(db.fileInput, known) == rawSource) return false;
	const revision = nextRevision(db.revision);
	setFileText(db.fileInput, filePath, rawSource, revision);
	db.revision.value = revision;
	const fileId = getFileId(db.fileInput, filePath);
	// G2: Mark stdlib files as High durability (skip verification in tryMarkGreen)
	if (isStdPathFor(db, filePath)) {
		setFileDurability(db.fileInput, fileId, TaDurability.High, revision);
	}
	dbRetireExports(db, fileId);
	noteWritten(db.exportStore, fileId);
	return true;
}

export function dbSetFileAbsent(db: TransAmDb, filePath: string): boolean {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return false;
	dbRetireExports(db, fileId);
	const revision = nextRevision(db.revision);
	setFileAbsent(db.fileInput, filePath, revision);
	db.revision.value = revision;
	noteWritten(db.exportStore, fileId);
	return true;
}

export function dbForgetAllTypeChecks(db: TransAmDb): void {
	for (let index = 0; index < getFileCount(db.fileInput); index = index + 1) {
		const path = getFilePathByIndex(db.fileInput, index);
		if (path == "" || isStdPathFor(db, path)) continue;
		cacheRemove(db.cache, createQueryKey(TaQueryKind.TypeCheck, getFileId(db.fileInput, path)));
	}
}

// Resolves build.ms globalImports as the project's implicit imports and returns the entries
// that resolve to no module.
export function dbSetGlobalImports(db: TransAmDb, entries: string[]): string[] {
	const unresolved: string[] = [];
	const resolved: TaGlobalImport[] = [];
	for (const entry of entries) {
		const path = dbResolveImport(db, "virtual:prelude", entry);
		if (path == "") unresolved.push(entry);
		else resolved.push({ entry, path });
	}
	if (sameGlobalImports(db.globalImports, resolved)) return unresolved;
	db.globalImports = resolved;
	db.globalClosures = { revision: -1, closures: [], modules: [] };
	db.globalLayers = [];
	db.passModules = new HashMap<string, CheckerContext>();
	db.passesExemptFor = null;
	db.exemptFrom = null;
	db.revision.value = nextRevision(db.revision);
	db.bound = new HashMap<string, BoundCheck>();
	dbForgetAllExports(db);
	dbForgetAllTypeChecks(db);
	return unresolved;
}

function dbForgetAllExports(db: TransAmDb): void {
	for (let index = 0; index < getFileCount(db.fileInput); index = index + 1) {
		const path = getFilePathByIndex(db.fileInput, index);
		if (path == "" || isStdPathFor(db, path)) continue;
		removeExportEntry(db.exportRegistry, path);
		resetRegisteredAt(db.moduleDeps, getFileId(db.fileInput, path));
	}
	forgetAllCollected(db.exportStore);
}

function sameGlobalImports(a: TaGlobalImport[], b: TaGlobalImport[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i].entry != b[i].entry || a[i].path != b[i].path) return false;
	}
	return true;
}

function globalImportClosures(db: TransAmDb): TaGlobalImportClosures {
	if (db.globalClosures.revision == db.revision.value) return db.globalClosures;
	const closures: HashSet<string>[] = [];
	const modules: string[] = [];
	const walked = new HashSet<string>();
	for (const global of db.globalImports) {
		const owned = new HashSet<string>();
		const pending: string[] = [global.path];
		while (pending.length > 0) {
			const path = pending.pop()!;
			if (path == "" || owned.has(path) || isStdPathFor(db, path)) continue;
			owned.add(path);
			if (!walked.has(path)) {
				walked.add(path);
				modules.push(path);
			}
			for (const ie of buildImportEntries(db, path)) pending.push(ie.sourcePath);
		}
		closures.push(owned);
	}
	db.globalClosures = { revision: db.revision.value, closures, modules };
	return db.globalClosures;
}

// A module sees the global imports listed before the first one whose import closure holds it,
// as batch checking promotes them in build.ms order.
function visibleGlobalImports(db: TransAmDb, filePath: string): TaGlobalImport[] {
	const visible: TaGlobalImport[] = [];
	if (db.globalImports.length == 0 || isStdPathFor(db, filePath)) return visible;
	const closures = globalImportClosures(db).closures;
	for (let i = 0; i < db.globalImports.length; i += 1) {
		if (closures[i].has(filePath)) break;
		visible.push(db.globalImports[i]);
	}
	return visible;
}

function recordGlobalImportEdges(db: TransAmDb, filePath: string, fileId: int32): void {
	for (const global of visibleGlobalImports(db, filePath)) recordModuleImport(db.moduleDeps, fileId, getFileId(db.fileInput, global.path));
}

function checkGlobalImports(db: TransAmDb, filePath: string, unchecked: string[]): CheckerContext[] {
	const checked: CheckerContext[] = [];
	for (const global of visibleGlobalImports(db, filePath)) {
		if (db.checkInProgress.has(global.path)) {
			unchecked.push(`internal: global import ${global.path} is still being checked when ${filePath} needs it`);
			continue;
		}
		dbRecordDepImports(db, global.path);
		const ctx = dbTypeCheck(db, global.path);
		if (ctx == null) continue;
		bindGlobalImportPasses(db, global, ctx);
		checked.push(ctx);
	}
	syncModulePassExempt(db);
	return checked;
}

function bindGlobalImportPasses(db: TransAmDb, global: TaGlobalImport, ctx: CheckerContext): void {
	const fresh = db.passModules.get(global.path) != ctx;
	if (!fresh && db.passesExemptFor == modulePasses()) return;
	for (const pass of modulePasses()) {
		if (pass.entry == global.entry) pass.modulePath = global.path;
	}
	const refused = bindModulePassesFrom(global.path, ctx);
	if (fresh) for (const message of refused) addError(ctx, message, 1, 1);
	db.passModules.set(global.path, ctx);
}

function syncModulePassExempt(db: TransAmDb): void {
	if (db.globalImports.length == 0 || modulePasses().length == 0) return;
	const closures = globalImportClosures(db);
	if (db.passesExemptFor == modulePasses() && db.exemptFrom == closures) return;
	const exempt = new HashSet<string>();
	for (const path of closures.modules) exempt.add(path);
	setModulePassExempt(exempt, db.stdPath);
	db.passesExemptFor = modulePasses();
	db.exemptFrom = closures;
}

function globalImportsLayer(db: TransAmDb, checked: CheckerContext[]): CheckerContext | null {
	if (checked.length == 0) return null;
	while (db.globalLayers.length < checked.length) db.globalLayers.push({ checked: [], layer: null });
	const held = db.globalLayers[checked.length - 1];
	if (sameContexts(held.checked, checked)) return held.layer;
	const build = (): CheckerContext => buildGlobalImportsLayer(db.preludeCtx!.table.identCache, checked);
	const layer = db.generations ? heldForProcess(build) : build();
	db.globalLayers[checked.length - 1] = { checked, layer };
	return layer;
}

function sameContexts(a: CheckerContext[], b: CheckerContext[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

// A written module's exports are collected again; the Symbols it held wait for that collection to adopt, and its
// importers are collected again only when the new export surface differs (exportsStale).
// G3: Skip std/ paths — their exports are immutable for the session
function dbRetireExports(db: TransAmDb, fileId: int32): void {
	const path = getFilePath(db.fileInput, fileId);
	if (path != "" && !isStdPathFor(db, path)) retireExportEntry(db, path);
	resetRegisteredAt(db.moduleDeps, fileId);
}

function retireExportEntry(db: TransAmDb, path: string): void {
	const entry = findModuleExports(db.exportRegistry, path);
	if (entry == null) return;
	keepPreviousExports(db.exportStore, path, entry.symbols);
	removeExportEntry(db.exportRegistry, path);
	noteEntryChanged(db.exportStore, getFileId(db.fileInput, path));
}

// Remove ExportRegistry entries for a file and its transitive dependents, and what would adopt their Symbols
// G3: Skip std/ paths — their exports are immutable for the session
function dbInvalidateExports(db: TransAmDb, fileId: int32): void {
	const all = getTransitiveDependents(db.moduleDeps, fileId);
	all.push(fileId);
	for (const id of all) {
		const path = getFilePath(db.fileInput, id);
		if (path != "" && !isStdPathFor(db, path)) {
			removeExportEntry(db.exportRegistry, path);
			forgetPreviousExports(db.exportStore, path);
			forgetCollected(db.exportStore, id);
		}
		resetRegisteredAt(db.moduleDeps, id);
	}
}

function removeExportEntry(registry: ExportRegistry, path: string): void {
	for (let i = 0; i < registry.entries.length; i = i + 1) {
		if (registry.entries[i].modulePath == path) {
			retireHold(registry.entries[i].generation);
			for (let j = i; j < registry.entries.length - 1; j = j + 1) {
				registry.entries[j] = registry.entries[j + 1];
			}
			registry.entries.pop();
			// moduleIndex must follow: drop the removed path and re-point every
			// shifted entry, or findModuleExports serves ANOTHER module's exports
			// (or reads out of bounds) after any edit-triggered invalidation.
			registry.moduleIndex.delete(path);
			for (let k = i; k < registry.entries.length; k = k + 1) {
				registry.moduleIndex.set(registry.entries[k].modulePath, k);
			}
			return;
		}
	}
}

// Count of all files in the DB
export function dbGetFileCount(db: TransAmDb): int32 {
	return getFileCount(db.fileInput);
}

// Get file path by sequential index (0..count-1)
export function dbGetFilePathByIndex(db: TransAmDb, index: int32): string {
	return getFilePathByIndex(db.fileInput, index);
}

// ===== Preprocess Query =====
//
// Produces preprocessed source for a file. Handles:
//   - .h files: the header's module source (via headerModuleSource)
//   - other: pass through raw
//
// The query runs through Trans-Am's red-green mechanism, so:
//   - Unchanged files return cached preprocessed text instantly
//   - a .h file's own text and its companion .c probe are tracked as FileText deps
//     (via lazy tryMarkGreen verification — on next query, deps are re-checked)

// Trans-Am-backed SourceProvider. When headerModuleSource reads a file through this
// provider, the read records a FileText dependency on the current query frame, so the
// containing Preprocess query auto-invalidates when the .h file changes.
function createTaSourceProvider(db: TransAmDb, currentFileId: int32): SourceProvider {
	return createTaReadProvider((headerPath: string): Result<string, string> => {
		dbEnsureFileLoaded(db, headerPath);
		recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, getInputId(db.fileInput, headerPath, db.revision.value)));
		const headerId = getFileId(db.fileInput, headerPath);
		if (headerId < 0) return Result.err(`File not found: ${headerPath}`);
		// Also record module edge (eager invalidation — getTransitiveDependents)
		if (currentFileId >= 0) recordModuleImport(db.moduleDeps, currentFileId, headerId);
		return Result.ok(getFileText(db.fileInput, headerId));
	}, db.graph != null ? db.graph!.system : null);
}

export function dbPreprocess(db: TransAmDb, filePath: string): string {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return "";
	const key = createQueryKey(TaQueryKind.Preprocess, fileId);

	if (dbMarkGreen(db, key)) {
		return db.preprocessCache.get(fileId) ?? "";
	}

	pushFrame(db.depStack, key);
	// Self file_text dep: preprocess output depends on the raw source
	recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, fileId));
	// G2: propagate durability (std/ stays High)
	recordDurability(db.depStack, getFileDurability(db.fileInput, fileId));

	const raw = getFileText(db.fileInput, fileId);
	let out = raw;
	const graphMod = db.graph != null ? findModule(db.graph, filePath) : null;

	if (graphMod != null && graphMod.source != "") {
		out = graphMod.source;
	} else if (filePath.endsWith(".h")) {
		out = headerModuleSource(filePath, db.resolverConfig.defines, runtimeRootOfStd(db.resolverConfig.stdPath), createTaSourceProvider(db, -1), null, db.dispatchRegistry.headers, []);
	}

	let changedAt = db.revision.value;
	const previous = cacheGet(db.cache, key);
	if (previous != null && db.preprocessCache.get(fileId) == out) changedAt = previous.changedAt;
	db.preprocessCache.set(fileId, out);
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, changedAt, true);
	return out;
}

function dbMarkGreen(db: TransAmDb, key: TaQueryKey): boolean {
	return tryMarkGreen(db.cache, db.fileInput, key, db.revision.value, (dep: TaQueryKey): boolean => refreshInput(db, dep));
}

function refreshInput(db: TransAmDb, key: TaQueryKey): boolean {
	const path = getFilePath(db.fileInput, key.fileId);
	if (path == "") return false;
	if (key.queryKind == TaQueryKind.Preprocess) {
		dbPreprocess(db, path);
		return true;
	}
	if (key.queryKind != TaQueryKind.Parse || (db.handedToCheck != null && db.handedToCheck.has(key.fileId))) return false;
	dbParsed(db, path);
	return true;
}

// The tree of a file's parse, before any check took it.
export function dbParse(db: TransAmDb, filePath: string): Node | null {
	const parsed = dbParsed(db, filePath);
	if (parsed == null) return null;
	if (db.handedToCheck != null && db.handedToCheck.has(getFileId(db.fileInput, filePath))) throw new Error(`internal: the parse tree of ${filePath} was handed to its check`);
	if (parsed.consumedBy == WALK_TAKER) return preCheckParse(db, filePath, "dbParse")!.program;
	if (parsed.consumedBy != "") throw new Error(`internal: dbParse read the parse of ${filePath} after ${parsed.consumedBy} took it`);
	return parsed.program;
}

// The imports a file's parse recorded, readable after a collection took its tree.
export function dbImportsOf(db: TransAmDb, filePath: string): ImportEntry[] {
	const parsed = dbParsed(db, filePath);
	return parsed != null ? parsed.imports : [];
}

// Execute parse query for a file.
function dbParsed(db: TransAmDb, filePath: string): ParsedModule | null {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return null;
	const key = createQueryKey(TaQueryKind.Parse, fileId);

	if (dbMarkGreen(db, key)) {
		const held = db.parses.get(fileId);
		if (held != null || (db.handedToCheck != null && db.handedToCheck.has(fileId))) return held ?? null;
		const reparsed = adoptLoaderParse(db, filePath, db.preprocessCache.get(fileId) ?? getFileText(db.fileInput, fileId));
		if (reparsed != null) db.parses.set(fileId, reparsed);
		return reparsed;
	}

	// Compute — get preprocessed source via the Preprocess query. This records
	// deps on the file's own FileText AND any .h files it imports, so parse
	// invalidates when the source OR any included header changes.
	const source = dbPreprocess(db, filePath);

	pushFrame(db.depStack, key);
	// Parse depends on Preprocess (for this file).
	const preprocessKey = createQueryKey(TaQueryKind.Preprocess, fileId);
	recordDependency(db.depStack, preprocessKey);
	// G2: Propagate durability so std/ parse queries inherit High durability
	const fileDur = getFileDurability(db.fileInput, fileId);
	recordDurability(db.depStack, fileDur);

	const parsed = adoptLoaderParse(db, filePath, source);
	if (parsed != null) db.parses.set(fileId, parsed);
	else db.parses.delete(fileId);
	const preprocessEntry = cacheGet(db.cache, preprocessKey);
	const changedAt = preprocessEntry != null ? preprocessEntry.changedAt : db.revision.value;
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, changedAt, true);
	return parsed;
}

function adoptLoaderParse(db: TransAmDb, filePath: string, source: string): ParsedModule | null {
	return takeGraphParse(db, filePath, source) ?? parseSource(db, filePath, source);
}

function parseSource(db: TransAmDb, filePath: string, source: string): ParsedModule | null {
	const fParse = flowStart();
	defer flowStop("db.parse", fParse);
	// Use lenient parse: LSP needs partial ASTs from incomplete code (e.g. "config.")
	const graphLoaded = db.graph != null && findModule(db.graph, filePath) != null;
	const lexed = takeLex(db.lexAhead, getFileId(db.fileInput, filePath), source);
	const parseResult = parseModuleLexedLenient(lexed, graphLoaded ? definesForBackend(db.resolverConfig.defines, backendName(db.resolverConfig.backend)) : db.resolverConfig.defines);
	return parseResult.ok ? parseResult.value : null;
}

function takeGraphParse(db: TransAmDb, filePath: string, source: string): ParsedModule | null {
	const graphMod = db.graph != null ? findModule(db.graph, filePath) : null;
	if (graphMod == null || graphMod.program == null || graphMod.source != source) return null;
	const parsed: ParsedModule = { program: graphMod.program!, imports: graphMod.parsedImports, consumedBy: "" };
	graphMod.program = null;
	return parsed;
}

// The parse of a file as it was before any check. A parse a check took is replaced by the graph's,
// or parsed again where the graph holds no tree (a module the prelude seed added).
function preCheckParse(db: TransAmDb, filePath: string, reader: string): ParsedModule | null {
	const parsed = dbParsed(db, filePath);
	if (parsed == null || parsed.consumedBy == "") return parsed;
	const fileId = getFileId(db.fileInput, filePath);
	const loaded = adoptLoaderParse(db, filePath, db.preprocessCache.get(fileId) ?? "");
	if (loaded == null) throw new Error(`internal: ${reader} read the parse of ${filePath} after ${parsed.consumedBy} took it`);
	db.cache.reparsed += 1;
	db.parses.set(fileId, loaded);
	return loaded;
}

// The parse a reader of its tree sees: one the export walk took is parsed again.
function untakenParse(db: TransAmDb, filePath: string): ParsedModule | null {
	const parsed = dbParsed(db, filePath);
	return parsed != null && parsed.consumedBy == WALK_TAKER ? preCheckParse(db, filePath, "untakenParse") : parsed;
}

const WALK_TAKER = "dbEnsureExportsRegistered";

// The tree a collection mutates. In the editor's db the first collection of a module the editor's surface edits do not
// reach takes its parse after recording its impl stamp, and the next reader parses again. A module they reach is
// collected again on each such edit, so it collects a clone: a parse costs about three clones.
function treeForCollection(db: TransAmDb, filePath: string, fileId: int32, parsed: ParsedModule): Node {
	if (db.handedToCheck == null && db.graph == null && !db.editorFiles.has(filePath) && collectedAtOf(db.exportStore, fileId) == null && !dependsOnEditorFile(db, fileId)) {
		implStamp(db, fileId, null);
		parsed.consumedBy = WALK_TAKER;
		return parsed.program;
	}
	db.cache.cloned += 1;
	return cloneNodeForCheck(parsed.program);
}

// The tree a check of filePath mutates. A module outside the loaded graph is checked on a clone,
// because the LSP reads its parse after the check and rechecks it after an edit elsewhere.
function treeForCheck(db: TransAmDb, filePath: string, reader: string): Node | null {
	const parsed = preCheckParse(db, filePath, reader);
	if (parsed == null) return null;
	if (db.handedToCheck == null && (db.graph == null || findModule(db.graph, filePath) == null)) {
		db.cache.cloned += 1;
		return cloneNodeForCheck(parsed.program);
	}
	parsed.consumedBy = reader;
	return parsed.program;
}

function dependsOnEditorFile(db: TransAmDb, fileId: int32): boolean {
	if (db.editorDependents.revision != db.revision.value) {
		const ids = new HashSet<int32>();
		for (const path of db.editorFiles) {
			const id = getFileId(db.fileInput, path);
			if (id < 0) continue;
			for (const dependent of getTransitiveDependents(db.moduleDeps, id)) ids.add(dependent);
		}
		db.editorDependents = { revision: db.revision.value, ids };
	}
	return db.editorDependents.ids.has(fileId);
}

// Files open in the editor keep their parse: every request reads it, and a clone costs less than a parse.
export function dbSetEditorOpen(db: TransAmDb, filePath: string, open: boolean): void {
	if (open) db.editorFiles.add(filePath);
	else db.editorFiles.delete(filePath);
}

// ===== Cross-Module Export Registration =====

// Ensure a file is loaded into the db (read from disk if needed).
// Preprocessing happens lazily via the Preprocess query (dbPreprocess), so this
// just reads raw and stores as-is. The Preprocess query later resolves .h imports.
function dbRefreshExternalRead(db: TransAmDb, path: string): void {
	const read = readStdFile(path);
	if (read.ok) {
		dbSetFileText(db, path, read.value);
		return;
	}
	const revision = nextRevision(db.revision);
	if (setFileAbsent(db.fileInput, path, revision)) db.revision.value = revision;
}

function dbRecordExternalRead(db: TransAmDb, key: string, isValue: boolean): void {
	const input = isValue ? compileTimeValueInput(key) : key;
	if (isValue && noteExternalRead(db.externalValues, key) && getFileId(db.fileInput, input) < 0) dbSetFileText(db, input, compileTimeValueNow(key, db.resolverConfig.defines));
	if (!isValue && noteExternalRead(db.externalReads, key)) dbEnsureFileLoaded(db, key);
	recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, getInputId(db.fileInput, input, db.revision.value)));
}

function compileTimeValueInput(key: string): string {
	return `<compile time ${key}>`;
}

function dbEnsureFileLoaded(db: TransAmDb, filePath: string): void {
	if (getFileId(db.fileInput, filePath) >= 0) return;
	const read = readStdFile(filePath);
	if (!read.ok) {
		getInputId(db.fileInput, filePath, db.revision.value);
		return;
	}
	dbSetFileText(db, filePath, read.value);
}

// Resolve import specifier to absolute path (relative + std/ imports).
export function dbResolveImport(db: TransAmDb, basePath: string, importSpec: string): string {
	return resolveProbing(db, basePath, importSpec, null);
}

// `probed` collects the input of each candidate that holds no file, so the check that resolved the import depends on them.
function resolveProbing(db: TransAmDb, basePath: string, importSpec: string, probed: int32[] | null): string {
	for (const c of resolveImportWithConfig(importSpec, basePath, db.resolverConfig)) {
		if (getFileId(db.fileInput, c) < 0 && !knownAbsentAt(db.absent, c, db.revision.value)) {
			recordDiskProbe(db.absent);
			const identity = moduleIdentity(c, db.resolverConfig, db.identityProvider);
			if (identity != c) {
				if (getFileId(db.fileInput, identity) >= 0) return identity;
				getInputId(db.fileInput, identity, db.revision.value);
			}
			dbEnsureFileLoaded(db, c);
		}
		if (getFileId(db.fileInput, c) >= 0) return c;
		recordAbsentAt(db.absent, c, db.revision.value);
		if (probed != null) probed.push(getInputId(db.fileInput, c, db.revision.value));
	}
	return "";
}

// Resolve a parse's import declarations, load their files, record dep edges.
// Enables depth-first traversal in dbEnsureExportsRegistered.
function dbRecordDepImports(db: TransAmDb, depPath: string): void {
	const depFileId = getFileId(db.fileInput, depPath);
	if (depFileId < 0) return;
	const parsed = dbParsed(db, depPath);
	if (parsed == null || importsStillResolved(db, depFileId)) return;
	const presence = getPresenceChangedAt(db.fileInput);
	recordModuleResolution(db.absent);
	for (const imp of parsed.imports) {
		if (imp.dynamic) continue;
		const targetPath = dbResolveImport(db, depPath, imp.sourceSpecifier);
		if (targetPath == "") continue;
		dbEnsureFileLoaded(db, targetPath);
		const targetId = getFileId(db.fileInput, targetPath);
		if (targetId >= 0) {
			recordModuleImport(db.moduleDeps, depFileId, targetId);
		}
	}
	if (getPresenceChangedAt(db.fileInput) == presence) setImportsResolvedAt(db.moduleDeps, depFileId, db.revision.value);
}

function importsStillResolved(db: TransAmDb, fileId: int32): boolean {
	const at = getImportsResolvedAt(db.moduleDeps, fileId);
	return at != null && at >= changedAtOf(db, TaQueryKind.Parse, fileId) && at >= getPresenceChangedAt(db.fileInput);
}

// Lazily ensure all files imported by `filePath` have their exports in the registry. The import edges of every module
// in its closure are recorded from that module's parse first, because a module only loaded (never opened or bound) has
// no edges and would bind its imports to nothing. Depth-first: processes transitive deps before current (compileModule pattern).
function dbEnsureExportsRegistered(db: TransAmDb, filePath: string, visited: HashSet<string>, startVersion: int32): void {
	const outermost = db.ensuring.size == 0 && !db.exportStore.settling;
	if (outermost) {
		db.exportStore.walked = [];
		db.exportStore.unsettled = false;
	}
	loadImportClosure(db, filePath);
	ensureExportsRegistered(db, filePath, visited, startVersion);
	if (outermost) settleWalk(db, startVersion);
}

// A decision met a written module no collection had given a surface yet, or a surface moved after modules were
// decided: decide the walked modules again until a pass collects none.
function settleWalk(db: TransAmDb, startVersion: int32): void {
	const store = db.exportStore;
	store.settling = true;
	try {
		settlePasses(db, startVersion);
	} finally {
		store.settling = false;
	}
}

function settlePasses(db: TransAmDb, startVersion: int32): void {
	const store = db.exportStore;
	collectPlaceholderHoldersAgain(db, startVersion);
	let passes = 0;
	while (store.unsettled) {
		store.unsettled = false;
		passes += 1;
		if (passes > store.walked.length + 1) throw new Error(`internal: the export surfaces of ${store.walked.length} walked modules still move after ${passes - 1} passes`);
		for (const id of store.walked.slice(0, store.walked.length)) {
			if (isCancelled(db.cancelCtx, startVersion)) return;
			const path = getFilePath(db.fileInput, id);
			if (findModuleExports(db.exportRegistry, path) == null || !exportsStale(db, id, true)) continue;
			collectExportsAgain(db, path, id, startVersion);
		}
		collectPlaceholderHoldersAgain(db, startVersion);
	}
}

function loadImportClosure(db: TransAmDb, filePath: string): void {
	const rootId = getFileId(db.fileInput, filePath);
	const seen = new HashSet<int32>();
	const pending: int32[] = [rootId];
	try {
		while (pending.length > 0) {
			const id = pending.pop()!;
			if (id < 0 || seen.has(id)) continue;
			seen.add(id);
			const registeredAt = getRegisteredAt(db.moduleDeps, id);
			if (id != rootId && registeredAt != null && registeredAt >= db.revision.value) continue;
			dbRecordDepImports(db, getFilePath(db.fileInput, id));
			const pushedFrom = pending.length;
			for (const next of getDirectImports(db.moduleDeps, id)) pending.push(next);
			queueImportLexes(db, pending, pushedFrom, seen);
		}
	} finally {
		settleLexAhead(db.lexAhead);
	}
}

// The import popped next is lexed here: queued, the walk would wait for its whole lex at once.
function queueImportLexes(db: TransAmDb, pending: int32[], pushedFrom: int32, seen: HashSet<int32>): void {
	let poppedNext = true;
	for (let i = pending.length - 1; i >= pushedFrom; i -= 1) {
		const id = pending[i];
		if (seen.has(id)) continue;
		if (poppedNext) {
			poppedNext = false;
			continue;
		}
		if (!lexQueued(db.lexAhead, id) && parsesOnLoad(db, id)) queueLex(db.lexAhead, id, getFileText(db.fileInput, id));
	}
}

function parsesOnLoad(db: TransAmDb, id: int32): boolean {
	const path = getFilePath(db.fileInput, id);
	if (path == "" || path.endsWith(".h") || db.parses.has(id) || (db.handedToCheck != null && db.handedToCheck.has(id))) return false;
	if (db.graph != null && findModule(db.graph, path) != null) return false;
	const registeredAt = getRegisteredAt(db.moduleDeps, id);
	return registeredAt == null || registeredAt < db.revision.value;
}

function ensureExportsRegistered(db: TransAmDb, filePath: string, visited: HashSet<string>, startVersion: int32): void {
	// Cycle protection — O(1) Set lookup
	if (visited.has(filePath)) return;
	visited.add(filePath);

	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return;

	db.ensuring.add(filePath);
	try {
		registerImportExports(db, fileId, visited, startVersion);
	} finally {
		db.ensuring.delete(filePath);
	}
}

function registerImportExports(db: TransAmDb, fileId: int32, visited: HashSet<string>, startVersion: int32): void {
	const depIds = getDirectImports(db.moduleDeps, fileId);
	for (const depId of depIds) {
		// G5: Bail early if cancelled (new keystroke arrived)
		if (isCancelled(db.cancelCtx, startVersion)) return;

		const depPath = getFilePath(db.fileInput, depId);
		if (depPath == "") continue;

		// Skip if registered at current revision (reference: incremental cache hit)
		const registeredAt = getRegisteredAt(db.moduleDeps, depId);
		if (registeredAt != null && registeredAt >= db.revision.value) continue;

		if (db.ensuring.has(depPath)) db.backEdges += 1;
		const edgesBefore = db.backEdges;

		// An entry still held is kept while no import's export surface changed after it was registered; the
		// walk still recurses for transitive deps.
		if (findModuleExports(db.exportRegistry, depPath) != null) {
			ensureExportsRegistered(db, depPath, visited, startVersion);
			if (findModuleExports(db.exportRegistry, depPath) != null && !exportsStale(db, depId, false) && !holdsPlaceholders(db.exportStore, depId)) {
				db.exportStore.walked.push(depId);
				if (db.backEdges == edgesBefore) setRegisteredAt(db.moduleDeps, depId, db.revision.value);
				continue;
			}
			if (exportsHeldByBind(db, depPath)) continue;
			retireExportEntry(db, depPath);
			const staleParse = preCheckParse(db, depPath, "dbEnsureExportsRegistered");
			if (staleParse != null && !registerCheckedExports(db, depPath, depId)) collectModuleExports(db, depPath, depId, staleParse, startVersion);
			continue;
		}

		const depParse = preCheckParse(db, depPath, "dbEnsureExportsRegistered");
		if (depParse == null) continue;
		ensureExportsRegistered(db, depPath, visited, startVersion);
		const registeredAtNow = getRegisteredAt(db.moduleDeps, depId);
		if (registeredAtNow != null && registeredAtNow >= db.revision.value) {
			if (holdsPlaceholders(db.exportStore, depId) && !bindsPlaceholders(db, depId, false)) collectExportsAgain(db, depPath, depId, startVersion);
			continue;
		}
		if (registerCheckedExports(db, depPath, depId)) continue;
		collectModuleExports(db, depPath, depId, depParse, startVersion);
	}
}

function collectModuleExports(db: TransAmDb, depPath: string, depId: int32, depParse: ParsedModule, startVersion: int32): void {
	if (exportsHeldByBind(db, depPath)) throw new Error(`internal: ${depPath} is bound for its check and its exports were about to be collected again, which would move its Symbols to a tree no check reaches`);
	const gen = openQueryGeneration(db, depPath);
	const frame = enterQueryGeneration(gen);
	try {
		collectModuleExportsIn(db, depPath, depId, depParse, startVersion, gen);
	} finally {
		leaveQueryGeneration(frame);
	}
	sealCollected(db, depId, gen);
	db.exportStore.walked.push(depId);
}

function sealCollected(db: TransAmDb, fileId: int32, gen: CompileArena | null): void {
	if (gen == null) return;
	const key = exportNodeKey(fileId);
	const held = sealGeneration(gen, null);
	if (db.treeGenerations.get(key) === gen) db.treeGenerations.set(key, held);
}

function collectModuleExportsIn(db: TransAmDb, depPath: string, depId: int32, depParse: ParsedModule, startVersion: int32, gen: CompileArena | null): void {
	// Wire db.exportRegistry + module imports so collectImport can resolve
	// cross-module types (e.g., DrcContext.ctx: TransformContext).
	const tmpCtx = createTempCollectContext(db, depPath);
	tmpCtx.exportRegistry = db.exportRegistry;
	const depMod = createModule(depPath);
	depMod.imports = buildImportEntries(db, depPath);
	tmpCtx.currentModule = depMod;
	const collected = treeForCollection(db, depPath, depId, depParse);
	tmpCtx.outOfTree.push(collected);
	const adoption = earlyAdoptions(db, depPath);
	tmpCtx.adoptedDecls = adoption.decls;
	tmpCtx.adoptStmt = adoptHook(adoption);
	const withPlaceholders = bindsPlaceholders(db, depId, db.ensuring.has(depPath));
	const owner = enterModuleOwner(db, depId);
	try {
		collectTopLevel(tmpCtx, collected);
		db.cache.collected += 1;
		if (db.preludeCtx != null && db.preludeCtx.preludeModuleScopes.has(depPath)) withoutSubclassNotes(db.dispatchRegistry.takenSubclassNotes, (): void => withoutInstanceHooks(db.dispatchRegistry.instantiation, (): void => resolveDeclarations(tmpCtx, collected)));
		else withoutInstanceHooks(db.dispatchRegistry.instantiation, (): void => resolveDeclarations(tmpCtx, collected));
		if (!isCancelled(db.cancelCtx, startVersion)) settleAdoption(adoption);
		setTree(db, exportNodeKey(depId), collected, gen);

		const earlyExports = checkedByPrelude(db, depPath, collectExports(tmpCtx, depPath));
		registerModuleExports(db.exportRegistry, depPath, earlyExports);
		setRegisteredAt(db.moduleDeps, depId, db.revision.value);
		dbRegisterMacroExpandedExports(db, depPath, depMod.imports, startVersion, decoratorRewritesTop(tmpCtx, collected));
		if (!withPlaceholders && !isCancelled(db.cancelCtx, startVersion)) noteSurface(db, depId, depPath);
		markExportsCollected(db, depPath, depId, withPlaceholders);
	} finally {
		leaveModuleOwner(owner);
	}
}

interface TaOwnerFrame {
	depth: int32;
	outerSink: ((owner: string, modulePath: string) => void) | null;
}

function enterModuleOwner(db: TransAmDb, fileId: int32): TaOwnerFrame {
	clearConsumed(db.exportStore, fileId, consumedChangedAt(db, fileId));
	return { depth: enterOwner(getFilePath(db.fileInput, fileId)), outerSink: installConsumedSink(consumedSink(db)) };
}

function enterCheckOwner(db: TransAmDb, fileId: int32): TaOwnerFrame {
	return { depth: enterOwner(getFilePath(db.fileInput, fileId)), outerSink: installConsumedSink(consumedSink(db)) };
}

function leaveModuleOwner(frame: TaOwnerFrame): void {
	leaveOwner(frame.depth);
	installConsumedSink(frame.outerSink);
}

function consumedSink(db: TransAmDb): ((owner: string, modulePath: string) => void) | null {
	if (db.handedToCheck != null) return null;
	return (owner: string, modulePath: string): void => {
		const ownerId = getFileId(db.fileInput, owner);
		const readId = getFileId(db.fileInput, modulePath);
		if (ownerId >= 0 && readId >= 0 && ownerId != readId) addConsumed(db.exportStore, ownerId, readId);
	};
}

function noteSurface(db: TransAmDb, fileId: int32, path: string): void {
	const entry = findModuleExports(db.exportRegistry, path);
	const text = surfaceDigest(path, entry != null ? entry.symbols : []);
	if (recordSurfaceMoved(db.exportStore, fileId, text)) db.exportStore.unsettled = true;
}

function bindsPlaceholders(db: TransAmDb, fileId: int32, walking: boolean): boolean {
	for (const importedId of getDirectImports(db.moduleDeps, fileId)) {
		const path = getFilePath(db.fileInput, importedId);
		if (path == "" || findModuleExports(db.exportRegistry, path) != null) continue;
		if (walking || db.ensuring.has(path)) return true;
	}
	return false;
}

// A module bound or under check at this revision owns its Symbols: its bind adopted the collected ones and points
// them at the tree its check walks, so a second collection would move them to a fresh tree no check reaches.
function exportsHeldByBind(db: TransAmDb, path: string): boolean {
	if (db.checkInProgress.has(path)) return true;
	const entry = db.bound.get(path);
	return entry != null && entry.revision == db.revision.value;
}

function collectExportsAgain(db: TransAmDb, path: string, fileId: int32, startVersion: int32): void {
	if (exportsHeldByBind(db, path) || registerCheckedExports(db, path, fileId)) return;
	const parse = preCheckParse(db, path, "dbEnsureExportsRegistered");
	if (parse == null) throw new Error(`internal: ${path} was collected with placeholders and has no parse to collect again`);
	forgetPlaceholders(db.exportStore, fileId);
	retireExportEntry(db, path);
	collectModuleExports(db, path, fileId, parse, startVersion);
}

function collectPlaceholderHoldersAgain(db: TransAmDb, startVersion: int32): void {
	for (const id of placeholderHolders(db.exportStore)) {
		if (isCancelled(db.cancelCtx, startVersion)) return;
		const path = getFilePath(db.fileInput, id);
		if (!holdsPlaceholders(db.exportStore, id) || findModuleExports(db.exportRegistry, path) == null) continue;
		collectExportsAgain(db, path, id, startVersion);
	}
}

// Registered exports are out of date when a module of their import closure changed its surface after they were
// collected, or a module whose body or inferred type their Symbols consumed, directly or through another, changed.
// A walk that meets a written module with no surface yet decides it once the walk is over (`final`).
function exportsStale(db: TransAmDb, depId: int32, final: boolean): boolean {
	const store = db.exportStore;
	if (consumedChangedAt(db, depId) > (collectedAtOf(store, depId) ?? -1)) return true;
	const collectedSeq = collectedSeqOf(store, depId) ?? -1;
	let waits = false;
	for (const importedId of getDirectImports(db.moduleDeps, depId)) {
		const closure = importClosureSurface(db, importedId);
		if (closure.known > collectedSeq) return true;
		if (closure.waitingForCollection > collectedSeq) waits = true;
	}
	if (!waits) return false;
	if (final) return true;
	store.unsettled = true;
	return false;
}

function importClosureSurface(db: TransAmDb, fileId: int32): TaClosureSurface {
	if (fileId < 0) return { known: -1, waitingForCollection: -1 };
	const held = closureSurfaceOf(db.exportStore, fileId, db.revision.value);
	if (held != null) return held;
	fillClosureSurfacesByCycleGroup(db, fileId);
	const filled = closureSurfaceOf(db.exportStore, fileId, db.revision.value);
	if (filled == null) throw new Error(`internal: the import closure surface of ${getFilePath(db.fileInput, fileId)} was not filled`);
	return filled;
}

interface TaClosureFrame {
	id: int32;
	next: int32;
}

function fillClosureSurfacesByCycleGroup(db: TransAmDb, rootId: int32): void {
	const store = db.exportStore;
	const revision = db.revision.value;
	const order = new HashMap<int32, int32>();
	const low = new HashMap<int32, int32>();
	const open: int32[] = [];
	const onOpen = new HashSet<int32>();
	const work: TaClosureFrame[] = [];
	const visit = (id: int32): void => {
		order.set(id, order.size);
		low.set(id, order.size - 1);
		open.push(id);
		onOpen.add(id);
		work.push({ id: id, next: 0 });
	};
	visit(rootId);
	while (work.length > 0) {
		const frame = work[work.length - 1];
		const imports = getDirectImports(db.moduleDeps, frame.id);
		if (frame.next < imports.length) {
			const next = imports[frame.next];
			frame.next += 1;
			if (next < 0 || closureSurfaceOf(store, next, revision) != null) continue;
			const at = order.get(next);
			if (at == null) visit(next);
			else if (onOpen.has(next) && at < low.get(frame.id)!) low.set(frame.id, at);
			continue;
		}
		work.pop();
		const frameLow = low.get(frame.id)!;
		if (work.length > 0) {
			const parent = work[work.length - 1].id;
			if (frameLow < low.get(parent)!) low.set(parent, frameLow);
		}
		if (frameLow != order.get(frame.id)!) continue;
		const group: int32[] = [];
		while (true) {
			const id = open.pop()!;
			onOpen.delete(id);
			group.push(id);
			if (id == frame.id) break;
		}
		const surface: TaClosureSurface = { known: -1, waitingForCollection: -1 };
		for (const id of group) {
			store.closureReads += 1;
			const stamp = surfaceStampOf(store, id);
			if (writtenSinceCollected(store, id) && findModuleExports(db.exportRegistry, getFilePath(db.fileInput, id)) == null) {
				if (stamp > surface.waitingForCollection) surface.waitingForCollection = stamp;
			} else if (stamp > surface.known) {
				surface.known = stamp;
			}
			for (const imported of getDirectImports(db.moduleDeps, id)) {
				const outside = imported >= 0 ? closureSurfaceOf(store, imported, revision) : null;
				if (outside == null) continue;
				if (outside.known > surface.known) surface.known = outside.known;
				if (outside.waitingForCollection > surface.waitingForCollection) surface.waitingForCollection = outside.waitingForCollection;
			}
		}
		for (const id of group) setClosureSurface(store, id, revision, surface);
	}
}

function consumedChangedAt(db: TransAmDb, fileId: int32): int32 {
	const store = db.exportStore;
	let latest = consumedFloorOf(store, fileId);
	const direct = consumedOf(store, fileId);
	if (direct == null) return latest;
	const seen = new HashSet<int32>();
	seen.add(fileId);
	const pending: int32[] = [];
	for (const id of direct) pending.push(id);
	while (pending.length > 0) {
		const id = pending.pop()!;
		if (seen.has(id)) continue;
		seen.add(id);
		const impl = implStamp(db, id, null);
		const floor = consumedFloorOf(store, id);
		const at = impl > floor ? impl : floor;
		if (at > latest) latest = at;
		const next = consumedOf(store, id);
		if (next != null) {
			for (const n of next) pending.push(n);
		}
	}
	return latest;
}

// The revision a module's tree, without comments and positions, last changed at; what a bind or an inference that
// reads another module's body can see. A first stamp is the file's revision whatever its tree, so it digests nothing
// and keeps the source it stands for, digested when an ask first finds the file changed; a check hands the digest of
// the tree it checked (`checked`).
function implStamp(db: TransAmDb, fileId: int32, checked: string | null): int32 {
	const store = db.exportStore;
	const fileAt = getFileChangedAt(db.fileInput, fileId) ?? ABSENT_ENTRY;
	const known = knownImplChangedAt(store, fileId, fileAt);
	if (known != null) {
		if (checked != null && undigestedImplSource(store, fileId) != null) settleImplText(store, fileId, checked);
		return known;
	}
	const path = getFilePath(db.fileInput, fileId);
	if (path != "" && checked == null && !hasImplStamp(store, fileId) && dbParsed(db, path) != null) {
		return recordImplSource(store, fileId, fileAt, db.preprocessCache.get(fileId) ?? getFileText(db.fileInput, fileId));
	}
	const before = undigestedImplSource(store, fileId);
	if (before != null) {
		const parsedBefore = parseSource(db, path, before);
		settleImplText(store, fileId, parsedBefore != null ? implDigest(parsedBefore.program) : null);
	}
	const parsed = checked == null && path != "" ? untakenParse(db, path) : null;
	return recordImpl(store, fileId, fileAt, checked ?? (parsed != null ? implDigest(parsed.program) : null), db.revision.value);
}

function markExportsCollected(db: TransAmDb, path: string, fileId: int32, withPlaceholders: boolean): void {
	markCollected(db.exportStore, fileId, db.revision.value, withPlaceholders);
	forgetPreviousExports(db.exportStore, path);
}

function registerCheckedExports(db: TransAmDb, depPath: string, depId: int32): boolean {
	const ctx = db.contexts.get(checkCtxKey(depId));
	if (ctx == null || checkedElsewhere(db, depPath)) return false;
	if (!dbMarkGreen(db, createQueryKey(TaQueryKind.TypeCheck, depId))) return false;
	updateModuleExports(db.exportRegistry, depPath, collectExports(ctx, depPath));
	setRegisteredAt(db.moduleDeps, depId, db.revision.value);
	markExportsCollected(db, depPath, depId, false);
	return true;
}

// A module the shared prelude holds is body-checked once, there, and the graph never checks it again: its
// importers must receive that checked copy, not the declaration-only symbols this collection produced.
function checkedByPrelude(db: TransAmDb, modulePath: string, collected: ExportedSymInfo[]): ExportedSymInfo[] {
	const prelude = db.preludeCtx;
	if (prelude == null || !prelude.preludeModuleScopes.has(modulePath)) return collected;
	const out: ExportedSymInfo[] = [];
	for (const info of collected) {
		if (!prelude.preludeModuleScopes.has(info.sym.modulePath)) {
			out.push(info);
			continue;
		}
		const held = preludeHeldSymbol(prelude, info);
		if (held == null) throw new Error(`internal: the shared prelude holds ${info.sym.modulePath} but no symbol '${info.sym.name}' of it, exported by ${modulePath}`);
		out.push(buildExportInfo(held, prelude.extensionRegistry, modulePath, prelude, info.name));
	}
	return out;
}

// The prelude's own copy of an export: a module-scope symbol, a static member of one, or the extension routine registered for it.
function preludeHeldSymbol(prelude: CheckerContext, info: ExportedSymInfo): Symbol | null {
	const home = info.sym.modulePath;
	const scope = prelude.preludeModuleScopes.get(home);
	if (scope == null) return null;
	for (const sym of scope) {
		if (sym.name == info.sym.name && sym.modulePath == home) return sym;
		if (sym.staticFields == null) continue;
		for (const field of sym.staticFields) {
			if (field.name == info.sym.name && field.modulePath == home) return field;
		}
	}
	const ext = info.ext;
	if (ext == null || prelude.extensionRegistry == null) return null;
	for (const held of extensionsOf(prelude.extensionRegistry)) {
		if (held.sym == null || held.methodName != ext.methodName || held.isStatic != ext.isStatic || held.sym.modulePath != home) continue;
		if (sameDeclaration(held.sym, info.sym)) return held.sym;
	}
	return null;
}

function sameDeclaration(a: Symbol, b: Symbol): boolean {
	return a.declNode != null && b.declNode != null && a.declNode.location.line == b.declNode.location.line && a.declNode.location.column == b.declNode.location.column;
}

// Create a minimal CheckerContext for Phase 1 collection (no imports, no type checking)
function createTempCollectContext(db: TransAmDb, modulePath: string): CheckerContext {
	const prelude = dbPrelude(db);
	if (prelude.preludeModuleScopes.has(modulePath)) return preludeModuleCollectContext(db, prelude, modulePath);
	const ctx = createContextWithCache(prelude.table.identCache, db.dispatchRegistry);
	ctx.modulePath = modulePath;
	ctx.routines = db.routines;
	ctx.defines = db.resolverConfig.defines;
	openModuleScope(ctx, prelude, globalImportsLayer(db, checkGlobalImports(db, modulePath, [])));
	return ctx;
}

// A module the prelude holds declares prelude names: its importers receive the prelude's copies (`checkedByPrelude`),
// and opening the prelude over it would make each of its declarations an overload of its own copy.
function preludeModuleCollectContext(db: TransAmDb, prelude: CheckerContext, modulePath: string): CheckerContext {
	const ctx = createContext(db.dispatchRegistry);
	ctx.modulePath = modulePath;
	ctx.routines = db.routines;
	ctx.defines = db.resolverConfig.defines;
	for (const kind of intrinsicBuiltins) {
		const name = builtinKindName(kind);
		const sym = lookupSymbol(prelude.table, name);
		if (sym != null) defineSymbolAs(ctx.table, name, sym);
	}
	openScope(ctx.table, ScopeKind.Module);
	return ctx;
}

// Register a single file's exports into the ExportRegistry.
// Used by import completion when the target module hasn't been processed as a dependency yet.
export function dbEnsureModuleExports(db: TransAmDb, filePath: string): void {
	const fileId = getFileId(db.fileInput, filePath);
	if (findModuleExports(db.exportRegistry, filePath) != null) {
		if (fileId < 0 || collectedAtOf(db.exportStore, fileId) == null) return;
		dbEnsureExportsRegistered(db, filePath, new HashSet<string>(), getCancelVersion(db.cancelCtx));
		if (!exportsStale(db, fileId, true)) return;
		retireExportEntry(db, filePath);
	}
	const parsed = preCheckParse(db, filePath, "dbEnsureModuleExports");
	if (parsed == null) return;
	dbEnsureExportsRegistered(db, filePath, new HashSet<string>(), getCancelVersion(db.cancelCtx));
	const gen = openQueryGeneration(db, filePath);
	const frame = enterQueryGeneration(gen);
	try {
		ensureModuleExportsIn(db, filePath, fileId, parsed, gen);
	} finally {
		leaveQueryGeneration(frame);
	}
	sealCollected(db, fileId, gen);
}

function ensureModuleExportsIn(db: TransAmDb, filePath: string, fileId: int32, parsed: ParsedModule, gen: CompileArena | null): void {
	const tmpCtx = createTempCollectContext(db, filePath);
	tmpCtx.exportRegistry = db.exportRegistry;
	const depMod = createModule(filePath);
	depMod.imports = buildImportEntries(db, filePath);
	tmpCtx.currentModule = depMod;
	const collected = treeForCollection(db, filePath, fileId, parsed);
	tmpCtx.outOfTree.push(collected);
	const adoption = earlyAdoptions(db, filePath);
	tmpCtx.adoptedDecls = adoption.decls;
	tmpCtx.adoptStmt = adoptHook(adoption);
	const withPlaceholders = bindsPlaceholders(db, fileId, db.ensuring.has(filePath));
	const owner = enterModuleOwner(db, fileId);
	try {
		collectTopLevel(tmpCtx, collected);
		db.cache.collected += 1;
		withoutInstanceHooks(db.dispatchRegistry.instantiation, (): void => resolveDeclarations(tmpCtx, collected));
		settleAdoption(adoption);
		setTree(db, exportNodeKey(fileId), collected, gen);
		const exports = collectExports(tmpCtx, filePath);
		if (exports.length > 0) {
			registerModuleExports(db.exportRegistry, filePath, exports);
			markExportsCollected(db, filePath, fileId, withPlaceholders);
		}
		dbRegisterMacroExpandedExports(db, filePath, depMod.imports, getCancelVersion(db.cancelCtx), decoratorRewritesTop(tmpCtx, collected));
		if (!withPlaceholders) noteSurface(db, fileId, filePath);
	} finally {
		leaveModuleOwner(owner);
	}
}

// The parse's imports, resolved with the same resolver as everything else.
function buildImportEntries(db: TransAmDb, filePath: string, probed: int32[] | null = null): ImportEntry[] {
	const entries: ImportEntry[] = [];
	const parsed = dbParsed(db, filePath);
	if (parsed == null) return entries;
	for (const imp of parsed.imports) {
		entries.push(createImportEntry(imp.names, imp.aliases, resolveProbing(db, filePath, imp.sourceSpecifier, probed), imp.sourceSpecifier, imp.dynamic));
	}
	return entries;
}

function earlyAdoptions(db: TransAmDb, filePath: string): Adoption {
	const fileId = getFileId(db.fileInput, filePath);
	const checked = dbTree(db, checkNodeKey(fileId));
	const checkedCtx = db.contexts.get(checkCtxKey(fileId));
	if (checked != null && checkedCtx != null) return adoptDecls(checked, moduleSymbols(checkedCtx.table, filePath), filePath, db.dispatchRegistry);
	const entry = findModuleExports(db.exportRegistry, filePath);
	const held = entry != null ? entry.symbols : previousExports(db.exportStore, filePath);
	const parsed = dbTree(db, exportNodeKey(fileId));
	if (held == null || parsed == null) return new Adoption(db.dispatchRegistry);
	const exported: Symbol[] = [];
	for (const info of held) exported.push(info.sym);
	return adoptDecls(parsed, exported, filePath, db.dispatchRegistry);
}

function exportsMacro(db: TransAmDb, modulePath: string): boolean {
	const exports = findModuleExports(db.exportRegistry, modulePath);
	if (exports == null) return false;
	for (const es of exports.symbols) {
		if (es.sym.symbolKind == SymbolKind.Macro) return true;
	}
	return false;
}

function directImportPaths(db: TransAmDb, filePath: string): string[] {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return [];
	return getDirectImports(db.moduleDeps, fileId).map((id: int32): string => getFilePath(db.fileInput, id));
}

function checkMacroDeps(db: TransAmDb, filePath: string, imports: ImportEntry[]): void {
	for (const ie of imports) {
		if (ie.sourcePath == "" || ie.sourcePath == filePath) continue;
		if (db.checkInProgress.has(ie.sourcePath)) continue;
		if (exportsMacro(db, ie.sourcePath)) dbTypeCheck(db, ie.sourcePath);
	}
}

function makeModuleCurrent(db: TransAmDb, modulePath: string): void {
	if (db.checkInProgress.has(modulePath)) return;
	const fileId = getFileId(db.fileInput, modulePath);
	if (fileId < 0 || boundOnReadAt(db.absent, fileId, db.revision.value)) return;
	recordBoundOnReadAt(db.absent, fileId, db.revision.value);
	if (importedByACheck(db, fileId)) bindUncheckedModule(db, modulePath);
}

function importedByACheck(db: TransAmDb, fileId: int32): boolean {
	const seen = new HashSet<int32>();
	const pending: int32[] = [];
	for (const path of db.checkInProgress) pending.push(getFileId(db.fileInput, path));
	while (pending.length > 0) {
		const id = pending.pop()!;
		if (id < 0 || seen.has(id)) continue;
		if (id == fileId) return true;
		seen.add(id);
		for (const next of getDirectImports(db.moduleDeps, id)) pending.push(next);
	}
	return false;
}

function bindUncheckedModule(db: TransAmDb, modulePath: string): void {
	if (boundInputsUnchanged(db, modulePath) || dbCheckIsCurrent(db, modulePath)) return;
	if (checkedElsewhere(db, modulePath)) return;
	const outer = enterChecking(db);
	dbBoundModule(db, modulePath);
	leaveChecking(db, outer);
}

function checkedElsewhere(db: TransAmDb, modulePath: string): boolean {
	const held = registeredModuleCtx(db.dispatchRegistry.instantiation, modulePath);
	return held != null && held.exportRegistry != db.exportRegistry || sharedPreludeOwns(db.preludeCtx, modulePath)
		|| db.preludeCtx != null && db.preludeCtx.preludeModuleScopes.has(modulePath);
}

function importsMacro(db: TransAmDb, filePath: string, imports: ImportEntry[]): boolean {
	for (const ie of imports) {
		if (ie.sourcePath != filePath && exportsMacro(db, ie.sourcePath)) return true;
	}
	return false;
}

function decoratorRewritesTop(ctx: CheckerContext, program: Node): boolean {
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (callDecoratorDefers(ctx, stmt)) return true;
	}
	return false;
}

// A module whose top level a macro or a user decorator rewrites is bound, because only running
// the rewrite says what it exports; the collect alone drops a decorated function.
function dbRegisterMacroExpandedExports(db: TransAmDb, filePath: string, imports: ImportEntry[], startVersion: int32, decoratorRewrites: boolean): void {
	if (!decoratorRewrites && !importsMacro(db, filePath, imports)) return;
	const outer = enterChecking(db);
	const ctx = dbBoundModule(db, filePath);
	leaveChecking(db, outer);
	if (ctx == null || isCancelled(db.cancelCtx, startVersion)) return;
	updateModuleExports(db.exportRegistry, filePath, collectExports(ctx, filePath));
}

function boundInputsUnchanged(db: TransAmDb, filePath: string): boolean {
	const entry = db.bound.get(filePath);
	if (entry == null) return false;
	if (entry.revision == db.revision.value) return true;
	dbEnsureExportsRegistered(db, filePath, new HashSet<string>(), getCancelVersion(db.cancelCtx));
	return sameInputs(entry.inputs, bindInputs(db, filePath));
}

function sameInputs(a: int32[], b: int32[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

// What a bound unit read: its own text, and of each module in its import closure the implementation and the check it
// was bound against. A comment or a position moves neither, so an edit that leaves the closure's trees equal keeps the
// unit; any other edit may reach an inference cached on a Symbol, which only a new bind redoes.
function bindInputs(db: TransAmDb, filePath: string): int32[] {
	const inputs: int32[] = [];
	const rootId = getFileId(db.fileInput, filePath);
	const seen = new HashSet<int32>();
	const pending: int32[] = [rootId];
	while (pending.length > 0) {
		const fileId = pending.pop()!;
		if (fileId < 0 || seen.has(fileId)) continue;
		seen.add(fileId);
		inputs.push(fileId);
		if (fileId == rootId) {
			inputs.push(getFileChangedAt(db.fileInput, fileId) ?? ABSENT_ENTRY);
			inputs.push(changedAtOf(db, TaQueryKind.Parse, fileId));
		} else {
			inputs.push(implStamp(db, fileId, null));
		}
		inputs.push(changedAtOf(db, TaQueryKind.TypeCheck, fileId));
		for (const depId of getDirectImports(db.moduleDeps, fileId)) pending.push(depId);
	}
	return inputs;
}

function changedAtOf(db: TransAmDb, kind: TaQueryKind, fileId: int32): int32 {
	const entry = cacheGet(db.cache, createQueryKey(kind, fileId));
	return entry != null ? entry.changedAt : ABSENT_ENTRY;
}

function reusableBound(db: TransAmDb, filePath: string): BoundModule | null {
	const entry = db.bound.get(filePath);
	return entry != null && boundInputsUnchanged(db, filePath) ? entry.unit : null;
}

function dbBindModule(db: TransAmDb, filePath: string, program: Node, imports: ImportEntry[], globals: CheckerContext[], startVersion: int32): BoundModule {
	const graphMod = db.graph != null ? findModule(db.graph, filePath) : null;
	const graph: ModuleGraph = graphMod != null ? db.graph! : db.editGraph;
	const mod = graphMod != null ? graphMod : createModule(filePath);
	if (graphMod == null) {
		mod.imports = imports;
		const at = findModuleIndex(graph, filePath);
		if (at >= 0) {
			graph.modules[at] = mod;
			graph.cyclesAt = 0;
		}
		else addModule(graph, mod);
	}
	const prelude = dbPrelude(db);
	const gen = openQueryGeneration(db, filePath);
	const frame = enterQueryGeneration(gen);
	resetCapturedAssignments(db.dispatchRegistry.flow);
	registerModuleProgram(db.dispatchRegistry.instantiation, filePath, program);
	db.cache.bound += 1;
	const adoption = earlyAdoptions(db, filePath);
	const owner = enterModuleOwner(db, getFileId(db.fileInput, filePath));
	let bound: BoundModule | null = null;
	try {
		bound = bindModuleForCheck(
			program, db.exportRegistry, graph, mod,
			prelude, db.cancelCtx, startVersion,
			adoption.decls,
			adoptHook(adoption),
			true,
			globalImportsLayer(db, globals),
			null,
			db.routines,
		);
	} finally {
		leaveModuleOwner(owner);
		leaveQueryGeneration(frame);
	}
	const unit = bound!;
	if (unit.ctx.generation !== gen) throw new Error(`internal: the bind of ${filePath} made its context outside its generation`);
	sealQuery(db, unit.ctx, filePath);
	if (isCancelled(db.cancelCtx, startVersion)) {
		holdDiscardedTree(db, filePath, program, unit.ctx.held);
		return unit;
	}
	settleAdoption(adoption);
	db.bound.set(filePath, { revision: db.revision.value, inputs: bindInputs(db, filePath), unit });
	return unit;
}

function holdDiscardedTree(db: TransAmDb, filePath: string, program: Node, generation: CompileArena | null): void {
	if (findModuleExports(db.exportRegistry, filePath) == null && previousExports(db.exportStore, filePath) == null) return;
	setTree(db, exportNodeKey(getFileId(db.fileInput, filePath)), program, generation);
}

function enterChecking(db: TransAmDb): ModuleBinder | null {
	const st = db.dispatchRegistry.instantiation;
	const outer = st.binder;
	st.binder = {
		bound: (modulePath: string): CheckerContext | null => dbBoundModule(db, modulePath),
		makeCurrent: (modulePath: string): void => makeModuleCurrent(db, modulePath),
	};
	return outer;
}

function leaveChecking(db: TransAmDb, outer: ModuleBinder | null): void {
	db.dispatchRegistry.instantiation.binder = outer;
}

function dbBoundModule(db: TransAmDb, modulePath: string): CheckerContext | null {
	const fileId = getFileId(db.fileInput, modulePath);
	if (fileId < 0) return null;
	const filePath = getFilePath(db.fileInput, fileId);
	const bound = reusableBound(db, filePath);
	if (bound != null) return bound.ctx;
	if (db.checkInProgress.has(filePath)) return null;
	const checked = dbCheckIsCurrent(db, filePath) ? dbContext(db, checkCtxKey(fileId)) : null;
	if (checked != null) return checked;
	const unchecked: string[] = [];
	const globals = checkGlobalImports(db, filePath, unchecked);
	const program = treeForCheck(db, filePath, "dbBoundModule");
	if (program == null) return null;
	const startVersion = getCancelVersion(db.cancelCtx);
	dbEnsureExportsRegistered(db, filePath, new HashSet<string>(), startVersion);
	const imports = buildImportEntries(db, filePath);
	db.checkInProgress.add(filePath);
	let unit: BoundModule;
	try {
		checkMacroDeps(db, filePath, imports);
		unit = dbBindModule(db, filePath, program, imports, globals, startVersion);
	} catch (e) {
		db.checkInProgress.delete(filePath);
		throw e;
	}
	for (const message of unchecked) addError(unit.ctx, message, 1, 1);
	db.checkInProgress.delete(filePath);
	if (!checkedElsewhere(db, filePath) && !isCancelled(db.cancelCtx, startVersion)) registerModuleCtx(db.dispatchRegistry.instantiation, filePath, unit.ctx);
	return unit.ctx;
}

// An import this db only binds has no TypeCheck entry to depend on: its bound exports read the
// parses of its own imports, down to the modules this db checks.
function recordBoundImportReads(db: TransAmDb, boundId: int32, reached: HashSet<int32>): void {
	const pending: int32[] = [];
	for (const depId of getDirectImports(db.moduleDeps, boundId)) pending.push(depId);
	while (pending.length > 0) {
		const depId = pending.pop()!;
		if (reached.has(depId)) continue;
		reached.add(depId);
		const parseKey = createQueryKey(TaQueryKind.Parse, depId);
		const parseEntry = cacheGet(db.cache, parseKey);
		if (parseEntry == null) continue;
		recordDependency(db.depStack, parseKey);
		if (checkedElsewhere(db, getFilePath(db.fileInput, depId))) continue;
		const checkKey = createQueryKey(TaQueryKind.TypeCheck, depId);
		if (cacheGet(db.cache, checkKey) != null) {
			recordDependency(db.depStack, checkKey);
			continue;
		}
		for (const next of getDirectImports(db.moduleDeps, depId)) pending.push(next);
	}
}

// The discarded unit's export Symbols die with it, so a reader that kept them is rechecked
// against the next unit, as a recompiled module marks its clients dirty.
function forgetClientsOfDiscardedUnit(db: TransAmDb, fileId: int32): void {
	dbInvalidateExports(db, fileId);
	for (const clientId of getTransitiveDependents(db.moduleDeps, fileId)) {
		cacheRemove(db.cache, createQueryKey(TaQueryKind.TypeCheck, clientId));
		db.bound.delete(getFilePath(db.fileInput, clientId));
	}
}

// Execute type check query. Returns CheckerContext.
export function dbTypeCheck(db: TransAmDb, filePath: string): CheckerContext | null {
	enterCheckProbes(db.absent);
	try {
		return typeCheckQuery(db, filePath);
	} finally {
		leaveCheckProbes(db.absent);
	}
}

function typeCheckQuery(db: TransAmDb, filePath: string): CheckerContext | null {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return null;
	const key = createQueryKey(TaQueryKind.TypeCheck, fileId);
	const fEdges = flowStart();
	recordGlobalImportEdges(db, filePath, fileId);
	flowStop("db.globalEdges", fEdges);

	const fGreen = flowStart();
	const green = dbMarkGreen(db, key);
	flowStop("db.green", fGreen);
	if (green) {
		return dbContext(db, checkCtxKey(fileId));
	}
	if (recheckImports(db, key) && dbMarkGreen(db, key)) {
		return dbContext(db, checkCtxKey(fileId));
	}
	noteModuleRechecked(filePath, (path: string): string[] => directImportPaths(db, path));
	const unchecked: string[] = [];
	const globals = checkGlobalImports(db, filePath, unchecked);

	const held = dbParsed(db, filePath);
	const parsed = db.handedToCheck == null && held != null && held.consumedBy == "dbTypeCheck" ? preCheckParse(db, filePath, "dbTypeCheck") : untakenParse(db, filePath);
	if (parsed == null) return null;
	const implText = db.handedToCheck == null ? implDigest(parsed.program) : "";

	const startVersion = getCancelVersion(db.cancelCtx);

	// Ensure cross-module exports are registered for all dependencies
	const visitedPaths: HashSet<string> = new HashSet<string>();
	dbEnsureExportsRegistered(db, filePath, visitedPaths, startVersion);

	const bound = reusableBound(db, filePath);
	const program = bound != null ? bound.program : treeForCheck(db, filePath, "dbTypeCheck");
	if (program == null) throw new Error(`internal: ${filePath} has a parse but no tree to check`);

	const depth = db.depStack.frames.length;
	const entryBinder = db.dispatchRegistry.instantiation.binder;
	const entrySink = installBodyReadSink(null);
	installBodyReadSink(entrySink);
	const entryFacts = installFactReadSink(null);
	installFactReadSink(entryFacts);
	const entryTimeReads = installCompileTimeReadSink(null);
	installCompileTimeReadSink(entryTimeReads);
	try {
		// Macro-declaring deps need a FULL check first: checkProgram registers their
		// module ctx (registerModuleCtx), which the comptime engine seeds macro-body
		// imports from (eval.ms lookupModuleCtx). Batch compile gets this for free
		// from dep-order compilation; the db must do it on demand.
		const probed: int32[] = [];
		const imports = buildImportEntries(db, filePath, probed);
		db.checkInProgress.add(filePath);
		checkMacroDeps(db, filePath, imports);

		pushFrame(db.depStack, key);
		for (const probe of probed) recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, probe));
		const pKey = createQueryKey(TaQueryKind.Parse, fileId);
		recordDependency(db.depStack, pKey);
		recordDurability(db.depStack, getFileDurability(db.fileInput, fileId));

		const importDepIds = getDirectImports(db.moduleDeps, fileId);
		const reached = new HashSet<int32>();
		reached.add(fileId);
		for (const depId of importDepIds) reached.add(depId);
		for (let di = 0; di < importDepIds.length; di = di + 1) {
			const depId = importDepIds[di];
			const depCheckKey = createQueryKey(TaQueryKind.TypeCheck, depId);
			const depCheckEntry = checkedElsewhere(db, getFilePath(db.fileInput, depId)) ? null : cacheGet(db.cache, depCheckKey);
			if (depCheckEntry != null) {
				recordDependency(db.depStack, depCheckKey);
				continue;
			}
			recordParseRead(db, depId);
			if (!checkedElsewhere(db, getFilePath(db.fileInput, depId))) recordBoundImportReads(db, depId, reached);
		}

		if (!modulePassExempt(filePath)) {
			for (const pass of modulePasses()) {
				const passId = getFileId(db.fileInput, pass.modulePath);
				if (passId < 0) continue;
				recordDependency(db.depStack, createQueryKey(TaQueryKind.TypeCheck, passId));
			}
		}

		const outerBinder = enterChecking(db);
		if (bound == null && db.handedToCheck != null) db.handedToCheck.add(fileId);
		const bodyReads = new HashSet<string>();
		const outerSink = installBodyReadSink((modulePath: string): void => { bodyReads.add(modulePath); });
		const factReads = new HashSet<string>();
		const outerFacts = installFactReadSink((modulePath: string): void => { factReads.add(modulePath); });
		const outerTimeReads = installCompileTimeReadSink((key: string, isValue: boolean): void => { dbRecordExternalRead(db, key, isValue); });
		const owner = enterCheckOwner(db, fileId);
		let finished: CheckerContext | null = null;
		try {
			const unit = bound != null ? bound : dbBindModule(db, filePath, program, imports, globals, startVersion);
			const frame = enterQueryGeneration(unit.ctx.generation);
			try {
				finished = finishModuleCheck(unit);
			} finally {
				leaveQueryGeneration(frame);
			}
		} finally {
			leaveModuleOwner(owner);
		}
		const checkerCtx = finished!;
		sealQuery(db, checkerCtx, filePath);
		for (const message of unchecked) addError(checkerCtx, message, 1, 1);
		installBodyReadSink(outerSink);
		installFactReadSink(outerFacts);
		installCompileTimeReadSink(outerTimeReads);
		leaveChecking(db, outerBinder);
		db.bound.delete(filePath);

		// If cancelled, discard frame without caching — partial result not reliable
		if (isCancelled(db.cancelCtx, startVersion)) {
			popFrame(db.depStack);
			db.checkInProgress.delete(filePath);
			forgetClientsOfDiscardedUnit(db, fileId);
			db.contexts.delete(checkCtxKey(fileId));
			deleteTree(db, checkNodeKey(fileId));
			holdDiscardedTree(db, filePath, program, checkerCtx.held);
			return checkerCtx;
		}

		checkerCtx.disambAfterCheck = copyDisambTable(checkerCtx.disambTable);
		db.contexts.set(checkCtxKey(fileId), checkerCtx);
		updateModuleExports(db.exportRegistry, filePath, collectExports(checkerCtx, filePath), checkerCtx.generation);
		if (db.graph != null && findModule(db.graph, filePath) != null) setRegisteredAt(db.moduleDeps, fileId, db.revision.value);
		setTree(db, checkNodeKey(fileId), program, checkerCtx.held);  // cache checked program (has resolvedSym/nodeType)
		for (const read of bodyReads) {
			const readId = getFileId(db.fileInput, read);
			if (readId >= 0 && readId != fileId) recordImplRead(db, readId);
		}
		for (const read of factReads) {
			const readId = getFileId(db.fileInput, read);
			if (readId >= 0 && readId != fileId) recordInterfaceRead(db, readId);
		}
		const kept = db.handedToCheck == null;
		const iface = kept ? ifaceDigest(checkerCtx) : null;
		const checkChangedAt = outputChangedAt(db.outputs, db.cache, key, iface, [], db.revision.value);
		executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, checkChangedAt, true);
		if (kept) storeImpl(db, fileId, implText);
		implStamp(db, fileId, kept ? implText : null);
		db.checkInProgress.delete(filePath);
		return checkerCtx;
	} catch (e) {
		while (db.depStack.frames.length > depth) popFrame(db.depStack);
		db.checkInProgress.delete(filePath);
		leaveChecking(db, entryBinder);
		installBodyReadSink(entrySink);
		installFactReadSink(entryFacts);
		installCompileTimeReadSink(entryTimeReads);
		db.bound.delete(filePath);
		forgetClientsOfDiscardedUnit(db, fileId);
		throw e;
	}
}

// A judged fact of another module's routine is part of that module's interface digest, so its check stands for it.
function recordInterfaceRead(db: TransAmDb, readId: int32): void {
	const checkKey = createQueryKey(TaQueryKind.TypeCheck, readId);
	if (!checkedElsewhere(db, getFilePath(db.fileInput, readId)) && cacheGet(db.cache, checkKey) != null) recordDependency(db.depStack, checkKey);
	else recordImplRead(db, readId);
}

function recordImplRead(db: TransAmDb, readId: int32): void {
	const implKey = createQueryKey(TaQueryKind.Impl, readId);
	if (cacheGet(db.cache, implKey) == null) recordParseRead(db, readId);
	else recordDependency(db.depStack, implKey);
}

function recordParseRead(db: TransAmDb, readId: int32): void {
	const parseKey = createQueryKey(TaQueryKind.Parse, readId);
	if (cacheGet(db.cache, parseKey) != null) {
		recordDependency(db.depStack, parseKey);
		return;
	}
	recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, readId));
	recordDurability(db.depStack, getFileDurability(db.fileInput, readId));
}

function storeImpl(db: TransAmDb, fileId: int32, impl: string): void {
	const checkKey = createQueryKey(TaQueryKind.TypeCheck, fileId);
	const implKey = createQueryKey(TaQueryKind.Impl, fileId);
	pushFrame(db.depStack, implKey);
	recordDependency(db.depStack, checkKey);
	recordDurability(db.depStack, getFileDurability(db.fileInput, fileId));
	const changedAt = outputChangedAt(db.outputs, db.cache, implKey, impl, [checkKey], db.revision.value);
	executeQueryWith(db.cache, db.fileInput, db.depStack, implKey, db.revision.value, changedAt, true);
}

// Salsa's deep verify: a check that is not green yet rechecks the modules it depends on first, so each one's
// recomputed output hash is there for the early cutoff to compare. Only modules this db already checked are visited.
function recheckImports(db: TransAmDb, key: TaQueryKey): boolean {
	const entry = cacheGet(db.cache, key);
	if (entry == null) return false;
	const path = getFilePath(db.fileInput, key.fileId);
	db.verifying.add(path);
	for (const dep of entry.dependencies) {
		const kind = dep.queryKind;
		if (kind != TaQueryKind.TypeCheck && kind != TaQueryKind.Impl) continue;
		if (dep.fileId == key.fileId || cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, dep.fileId)) == null) continue;
		const depPath = getFilePath(db.fileInput, dep.fileId);
		if (db.verifying.has(depPath) || db.checkInProgress.has(depPath) || checkedElsewhere(db, depPath)) continue;
		dbTypeCheck(db, depPath);
	}
	db.verifying.delete(path);
	return true;
}

// Get the checked program (has resolvedSym/nodeType on AST nodes).
// Falls back to raw parse if no checked version is cached.
export function dbGetCheckedProgram(db: TransAmDb, filePath: string): Node | null {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return null;
	const checked = dbTree(db, checkNodeKey(fileId));
	if (checked != null) return checked;
	return dbParse(db, filePath);
}

export function dbExpireCheck(db: TransAmDb, filePath: string): void {
	const entry = cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, getFileId(db.fileInput, filePath)));
	if (entry == null) return;
	entry.state = TaQueryState.Red;
	entry.verifiedAt = db.revision.value;
}

export function dbCheckIsCurrent(db: TransAmDb, filePath: string): boolean {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return false;
	return dbMarkGreen(db, createQueryKey(TaQueryKind.TypeCheck, fileId));
}

export class TaCheckRecord {
	kinds: TaQueryKind[] = [];
	paths: string[] = [];
	durability: TaDurability = TaDurability.High;
	collected: boolean = false;
}

export function dbCheckRecord(db: TransAmDb, filePath: string): TaCheckRecord | null {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return null;
	const entry = cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, fileId));
	const now = db.revision.value;
	if (entry == null || entry.state != TaQueryState.Green || entry.computedAt != now || entry.verifiedAt != now || entry.changedAt != now) return null;
	if (dbContext(db, checkCtxKey(fileId)) == null || getRegisteredAt(db.moduleDeps, fileId) != now) return null;
	const record = new TaCheckRecord();
	for (const dep of entry.dependencies) {
		const path = getInputPath(db.fileInput, dep.fileId);
		if (path == "") return null;
		record.kinds.push(dep.queryKind);
		record.paths.push(path);
	}
	record.durability = entry.durability;
	const collectedAt = collectedAtOf(db.exportStore, fileId);
	if (collectedAt != null && collectedAt != now) return null;
	record.collected = collectedAt != null;
	return record;
}

export function dbStdUnitBlocker(db: TransAmDb, unitPaths: string[]): string {
	if (db.handedToCheck == null) {
		for (const path of unitPaths) {
			const parsed = db.parses.get(getFileId(db.fileInput, path));
			if (parsed != null && parsed.consumedBy == "") return `${path} holds a parse no check took`;
		}
	}
	if (db.depStack.frames.length > 0) return "a query frame is still open";
	if (db.bound.size > 0) return "a module was bound and never checked";
	if (db.checkInProgress.size > 0) return "a check is still in progress";
	if (db.externalReads.paths.length > 0) return "a compile-time evaluation read a file";
	return "";
}

export function dbCheckRecordMissing(db: TransAmDb, record: TaCheckRecord): string {
	for (let i = 0; i < record.kinds.length; i += 1) {
		if (record.kinds[i] != TaQueryKind.FileText && getFileId(db.fileInput, record.paths[i]) < 0) return record.paths[i];
	}
	return "";
}

function restoreSourceQueries(db: TransAmDb, fileId: int32, source: string): void {
	const durability = getFileDurability(db.fileInput, fileId);
	const preprocessKey = createQueryKey(TaQueryKind.Preprocess, fileId);
	db.preprocessCache.set(fileId, source);
	pushFrame(db.depStack, preprocessKey);
	recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, fileId));
	recordDurability(db.depStack, durability);
	executeQueryWith(db.cache, db.fileInput, db.depStack, preprocessKey, db.revision.value, db.revision.value, true);
	const parseKey = createQueryKey(TaQueryKind.Parse, fileId);
	pushFrame(db.depStack, parseKey);
	recordDependency(db.depStack, preprocessKey);
	recordDurability(db.depStack, durability);
	executeQueryWith(db.cache, db.fileInput, db.depStack, parseKey, db.revision.value, db.revision.value, true);
}

export function dbRestoreCheck(db: TransAmDb, filePath: string, ctx: CheckerContext, program: Node, record: TaCheckRecord): void {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) throw new Error(`internal: the std unit restores ${filePath} into a db that does not hold it`);
	const graphMod = db.graph != null ? findModule(db.graph, filePath) : null;
	if (graphMod != null && graphMod.program != null) {
		const parsed = dbParsed(db, filePath);
		if (parsed == null) throw new Error(`internal: the std unit restores ${filePath}, whose loader parse the db did not take`);
		if (db.handedToCheck != null) {
			parsed.consumedBy = "dbTypeCheck";
			db.handedToCheck.add(fileId);
		}
	} else {
		restoreSourceQueries(db, fileId, graphMod != null && graphMod.source != "" ? graphMod.source : getFileText(db.fileInput, fileId));
	}
	registerModuleProgram(db.dispatchRegistry.instantiation, filePath, program);
	const key = createQueryKey(TaQueryKind.TypeCheck, fileId);
	pushFrame(db.depStack, key);
	const inputs = new HashSet<string>();
	for (let i = 0; i < record.kinds.length; i += 1) {
		const path = record.paths[i];
		if (record.kinds[i] != TaQueryKind.FileText && getFileId(db.fileInput, path) < 0) throw new Error(`internal: the std unit restores ${filePath} with a dependency on ${path}, which this db does not hold`);
		if (inputs.has(path)) continue;
		inputs.add(path);
		recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, getInputId(db.fileInput, path, db.revision.value)));
	}
	recordDurability(db.depStack, record.durability);
	db.contexts.set(checkCtxKey(fileId), ctx);
	setRegisteredAt(db.moduleDeps, fileId, db.revision.value);
	setTree(db, checkNodeKey(fileId), program, contextHold(ctx));
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, db.revision.value, true);
	if (record.collected) markCollected(db.exportStore, fileId, db.revision.value, false);
	registerModuleCtx(db.dispatchRegistry.instantiation, filePath, ctx);
}

export function dbFileTextOf(db: TransAmDb, filePath: string): string | null {
	const fileId = getFileId(db.fileInput, filePath);
	return fileId < 0 ? null : getFileText(db.fileInput, fileId);
}

export function dbExportsCollected(db: TransAmDb, filePath: string): boolean {
	const fileId = getFileId(db.fileInput, filePath);
	return fileId >= 0 && collectedAtOf(db.exportStore, fileId) != null;
}

export function dbHoldsCheck(db: TransAmDb, filePath: string): boolean {
	const fileId = getFileId(db.fileInput, filePath);
	return fileId >= 0 && db.contexts.has(checkCtxKey(fileId));
}

export function dbCheckCurrent(db: TransAmDb, filePath: string): boolean {
	const fileId = getFileId(db.fileInput, filePath);
	return fileId >= 0 && dbMarkGreen(db, createQueryKey(TaQueryKind.TypeCheck, fileId));
}

function copyDisambTable(table: HashMap<string, int32>): HashMap<string, int32> {
	const copy = new HashMap<string, int32>();
	for (const [name, count] of table) copy.set(name, count);
	return copy;
}

function checkedUnlessCancelled(db: TransAmDb, filePath: string): CheckerContext | null {
	const startVersion = getCancelVersion(db.cancelCtx);
	const ctx = dbTypeCheck(db, filePath);
	if (ctx == null || isCancelled(db.cancelCtx, startVersion)) return null;
	return ctx;
}

export function dbLower<T>(db: TransAmDb, filePath: string, lower: (checked: Node, ctx: CheckerContext, arg: T) => Node, arg: T): Node | null {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return null;
	const key = createQueryKey(TaQueryKind.Lower, fileId);
	prepareDispatch(db.dispatch, db.cache, db.fileInput, db.depStack, db.revision.value);
	if (subclassFactsMoved(db, key)) cacheRemove(db.cache, key);
	if (dbMarkGreen(db, key)) return dbTree(db, lowerNodeKey(fileId));
	const ctx = checkedUnlessCancelled(db, filePath);
	if (ctx == null) return null;
	prepareDispatch(db.dispatch, db.cache, db.fileInput, db.depStack, db.revision.value);
	if (recheckImports(db, key) && dbMarkGreen(db, key)) return dbTree(db, lowerNodeKey(fileId));
	const checked = dbTree(db, checkNodeKey(fileId));
	if (checked == null) throw new Error(`internal: ${filePath} is lowered from a check that kept no tree`);
	pushFrame(db.depStack, key);
	const checkKey = createQueryKey(TaQueryKind.TypeCheck, fileId);
	recordDependency(db.depStack, checkKey);
	recordInputsOfBackdatedCheck(db, checkKey);
	recordDurability(db.depStack, getFileDurability(db.fileInput, fileId));
	const afterCheck = ctx.disambAfterCheck;
	if (afterCheck == null) throw new Error(`internal: ${filePath} is lowered from a context with no post-check disambiguation table`);
	const checkTable = ctx.disambTable;
	ctx.disambTable = copyDisambTable(afterCheck);
	const lowerReads = new HashSet<string>();
	const outerSink = installBodyReadSink((modulePath: string): void => { lowerReads.add(modulePath); });
	const outerTimeReads = installCompileTimeReadSink((key: string, isValue: boolean): void => { dbRecordExternalRead(db, key, isValue); });
	const outerDispatch = trackDispatchReads(db.dispatch, db.cache, db.fileInput, db.depStack);
	const verdictReads = new HashSet<string>();
	const outerVerdicts = installVerdictReadSink((modulePath: string): void => { verdictReads.add(modulePath); });
	const facts: KeptSubclassFact[] = [];
	const outerFacts = installSubclassFactSink(keptFactSink(facts));
	let lowered: Node;
	try {
		lowered = lower(checked, ctx, arg);
	} catch (e) {
		popFrame(db.depStack);
		throw e;
	} finally {
		installDispatchReadSink(db.dispatchRegistry, outerDispatch);
		installBodyReadSink(outerSink);
		installCompileTimeReadSink(outerTimeReads);
		installVerdictReadSink(outerVerdicts);
		installSubclassFactSink(outerFacts);
		ctx.disambTable = checkTable;
	}
	db.loweredFacts.set(fileId, facts);
	for (const read of lowerReads) {
		const readId = getFileId(db.fileInput, read);
		if (readId >= 0 && readId != fileId) recordImplRead(db, readId);
	}
	recordVerdictReads(db, verdictReads, -1);
	setTree(db, lowerNodeKey(fileId), lowered, contextHold(ctx));
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, db.revision.value, true);
	return lowered;
}

function keptFactSink(facts: KeptSubclassFact[]): SubclassFactSink {
	const asked = new HashMap<Symbol, HashSet<string>>();
	return (question: string, holder: Symbol, digest: string, now: () => string): void => {
		let questions = asked.get(holder);
		if (questions == null) {
			questions = new HashSet<string>();
			asked.set(holder, questions);
		}
		if (questions.has(question)) return;
		questions.add(question);
		facts.push({ holder, digest, now });
	};
}

// A reused lowering is the cold one only while every subclass fact it read still has the answer it took; a holder whose
// module was checked again since is a new symbol, so its old answer says nothing and the lowering runs again. A holder
// the db never checked (std restored from its store) keeps its symbol across builds and is asked.
function subclassFactsMoved(db: TransAmDb, key: TaQueryKey): boolean {
	const entry = cacheGet(db.cache, key);
	if (entry == null) return false;
	for (const facts of [db.loweredFacts.get(key.fileId), db.analysedFacts.get(key.fileId)]) {
		if (facts == null) continue;
		for (const fact of facts) {
			const holderId = getFileId(db.fileInput, fact.holder.modulePath);
			const holderCheck = holderId >= 0 ? cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, holderId)) : null;
			if (holderCheck != null && holderCheck.computedAt > entry.verifiedAt) return true;
			if (fact.now() != fact.digest) return true;
		}
	}
	return false;
}

function recordInputsOfBackdatedCheck(db: TransAmDb, checkKey: TaQueryKey): void {
	const checkEntry = cacheGet(db.cache, checkKey);
	if (checkEntry != null) for (const dep of checkEntry.dependencies) recordDependency(db.depStack, dep);
}

// The analysis runs after every head of the build, so outside the lowering's frame; its tree is the lowering's output, so its verdict reads join that query.
export function dbAnalyzeLowered(db: TransAmDb, filePath: string, analyze: () => Node): Node {
	const key = createQueryKey(TaQueryKind.Lower, getFileId(db.fileInput, filePath));
	const entry = cacheGet(db.cache, key);
	if (entry == null) throw new Error(`internal: ${filePath} is analysed with no lowering`);
	const verdictReads = new HashSet<string>();
	const outerVerdicts = installVerdictReadSink((modulePath: string): void => { verdictReads.add(modulePath); });
	defer installVerdictReadSink(outerVerdicts);
	const facts: KeptSubclassFact[] = [];
	const outerFacts = installSubclassFactSink(keptFactSink(facts));
	defer installSubclassFactSink(outerFacts);
	const analyzed = analyze();
	db.analysedFacts.set(key.fileId, facts);
	pushFrame(db.depStack, key);
	for (const dep of entry.dependencies) recordDependency(db.depStack, dep);
	recordDurability(db.depStack, entry.durability);
	recordVerdictReads(db, verdictReads, -1);
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, entry.changedAt, true);
	return analyzed;
}

function recordVerdictReads(db: TransAmDb, paths: HashSet<string>, judging: int32): void {
	for (const path of paths) {
		const id = getFileId(db.fileInput, path);
		if (id >= 0 && id != judging) recordDependency(db.depStack, createQueryKey(TaQueryKind.Consts, id));
	}
}

export function dbJudgeConsts(db: TransAmDb, filePath: string, program: Node, judge: () => string, keep: boolean, immutable: () => Symbol[]): void {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) throw new Error(`internal: the consts of ${filePath} are judged with no file in the db`);
	const key = createQueryKey(TaQueryKind.Consts, fileId);
	if (!keep) {
		db.constsJudged.delete(fileId);
		db.constsImmutable.delete(fileId);
		judge();
		return;
	}
	prepareDispatch(db.dispatch, db.cache, db.fileInput, db.depStack, db.revision.value);
	if (db.constsJudged.get(fileId) == program && dbMarkGreen(db, key)) {
		for (const sym of db.constsImmutable.get(fileId) ?? []) markImmutableModuleConst(sym);
		return;
	}
	pushFrame(db.depStack, key);
	recordDurability(db.depStack, getFileDurability(db.fileInput, fileId));
	const bodyReads = new HashSet<string>();
	const verdictReads = new HashSet<string>();
	let shapeRead = false;
	const outerSink = installBodyReadSink((modulePath: string): void => { bodyReads.add(modulePath); });
	const outerVerdicts = installVerdictReadSink((modulePath: string): void => { verdictReads.add(modulePath); });
	const outerShape = installImportShapeSink((): void => { shapeRead = true; });
	const outerDispatch = trackDispatchReads(db.dispatch, db.cache, db.fileInput, db.depStack);
	let output: string;
	try {
		output = judge();
	} catch (e) {
		popFrame(db.depStack);
		throw e;
	} finally {
		installDispatchReadSink(db.dispatchRegistry, outerDispatch);
		installImportShapeSink(outerShape);
		installVerdictReadSink(outerVerdicts);
		installBodyReadSink(outerSink);
	}
	for (const read of bodyReads) {
		const readId = getFileId(db.fileInput, read);
		if (readId >= 0) recordImplRead(db, readId);
	}
	recordVerdictReads(db, verdictReads, fileId);
	if (shapeRead) {
		const edgesId = getFileId(db.fileInput, IMPORT_EDGES);
		if (edgesId < 0) throw new Error(`internal: the consts of ${filePath} read the import cycle of a db that holds no import edges`);
		recordDependency(db.depStack, createQueryKey(TaQueryKind.FileText, edgesId));
	}
	const changedAt = outputChangedAt(db.outputs, db.cache, key, output, [], db.revision.value);
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, changedAt, true);
	db.constsJudged.set(fileId, program);
	db.constsImmutable.set(fileId, immutable());
}

export function dbStoreLowered(db: TransAmDb, filePath: string, lowered: Node): void {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) throw new Error(`internal: no file id for lowered module ${filePath}`);
	setTree(db, lowerNodeKey(fileId), lowered, db.treeGenerations.get(checkNodeKey(fileId)) ?? null);
}

// Transform and analysis read the module's text and, through call summaries, the bodies of any module it reaches.
function recordSourceAndImplClosure(db: TransAmDb, fileId: int32): void {
	recordParseRead(db, fileId);
	const seen = new HashSet<int32>();
	const pending: int32[] = getDirectImports(db.moduleDeps, fileId);
	while (pending.length > 0) {
		const id = pending.pop()!;
		if (id == fileId || seen.has(id)) continue;
		seen.add(id);
		recordImplRead(db, id);
		for (const next of getDirectImports(db.moduleDeps, id)) pending.push(next);
	}
}

// Execute full pipeline: parse → check → transform → analyze
export function dbAnalyze(db: TransAmDb, filePath: string): Node | null {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return null;
	const key = createQueryKey(TaQueryKind.Analyze, fileId);

	if (dbMarkGreen(db, key)) {
		return dbTree(db, analyzeNodeKey(fileId));
	}

	// Ensure upstream queries are computed
	if (dbParsed(db, filePath) == null) return null;
	const checkerCtx = checkedUnlessCancelled(db, filePath);
	if (checkerCtx == null) return null;

	// Fresh parse for transform — checker already mutated its own copy
	// (enum MemberExpr → Identifier), and transforms also mutate the AST.
	const analyzeParse = parseSource(dbPreprocess(db, filePath), db.resolverConfig.defines);
	if (!analyzeParse.ok) return null;
	const program = analyzeParse.value;

	pushFrame(db.depStack, key);
	const ckKey = createQueryKey(TaQueryKind.TypeCheck, fileId);
	recordDependency(db.depStack, ckKey);
	recordSourceAndImplClosure(db, fileId);

	const transformed = transformProgram(program, checkerCtx, false);
	const analyzed = analyzeProgram(transformed, checkerCtx, createWriteSummaries(db.routineDecls, [], db.dispatchRegistry));
	setTree(db, analyzeNodeKey(fileId), analyzed, contextHold(checkerCtx));
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, db.revision.value, true);
	return analyzed;
}

// Execute transform query: parse → check → transform (no analyzer)
export function dbTransform(db: TransAmDb, filePath: string): Node | null {
	const fileId = getFileId(db.fileInput, filePath);
	if (fileId < 0) return null;
	const key = createQueryKey(TaQueryKind.Transform, fileId);

	if (dbMarkGreen(db, key)) {
		return dbTree(db, transformNodeKey(fileId));
	}

	if (dbParsed(db, filePath) == null) return null;
	const checkerCtx = checkedUnlessCancelled(db, filePath);
	if (checkerCtx == null) return null;

	// Fresh parse — checker mutates AST, transforms also mutate
	const txParse = parseSource(dbPreprocess(db, filePath), db.resolverConfig.defines);
	if (!txParse.ok) return null;
	const program = txParse.value;

	pushFrame(db.depStack, key);
	const tckKey = createQueryKey(TaQueryKind.TypeCheck, fileId);
	recordDependency(db.depStack, tckKey);
	recordSourceAndImplClosure(db, fileId);

	const transformed = transformProgram(program, checkerCtx, false);
	setTree(db, transformNodeKey(fileId), transformed, contextHold(checkerCtx));
	executeQueryWith(db.cache, db.fileInput, db.depStack, key, db.revision.value, db.revision.value, true);
	return transformed;
}

// ===== High-Level Compile API =====

// Compile source through full pipeline (C backend): parse → check → transform → analyze
export function dbCompileSource(db: TransAmDb, source: string): Node | null {
	const filePath = "__inline__.ms";
	dbSetFileText(db, filePath, source);
	return dbAnalyze(db, filePath);
}

// Compile source for JS backend: parse → check → transform (no analyzer)
export function dbCompileToJS(db: TransAmDb, source: string): Node | null {
	const filePath = "__inline__.ms";
	dbSetFileText(db, filePath, source);
	return dbTransform(db, filePath);
}

// The work an edit leaves for when its answer is out: the module reseals its checks asked for.
export function dbSettle(db: TransAmDb): void {
	if (!db.generations) return;
	settleGenerations();
	forgetFreedInstances(db.dispatchRegistry.instantiation);
}

export function dbStats(db: TransAmDb): string {
	const cache = db.cache;
	let recomputed = "";
	for (let kind = 0; kind < cache.recomputed.length; kind++) {
		const count = cache.recomputed[kind];
		if (count > 0) recomputed += ` ${(kind as TaQueryKind).toString()}=${count}`;
	}
	return `entries=${cache.entries.length} hits=${cache.hits} misses=${cache.misses}`
		+ ` bound=${cache.bound} collected=${cache.collected} cloned=${cache.cloned} reparsed=${cache.reparsed}`
		+ ` macros=${macroCompileCount()}`
		+ ` held=${processSymbolCount()}/${processTypeCount()} generations=${liveGenerations()}/${generationOwnedTypes()}`
		+ ` recomputed:${recomputed}` + auditLiveGenerations();
}

// ===== Re-exports =====

export {
	TaQueryKind, TaQueryState, TaDurability, TaRevision,
	TaQueryKey, createQueryKey, queryKeysEqual,
	createRevision, incrementRevision
} from "./revision";
export {
	TaCacheEntry, createCacheEntry,
	TaDependencyStack, createDependencyStack
} from "./query";
export { TaCacheStore, createCacheStore, cacheGet, cachePut } from "./cache";
export {
	TaFileInputStore, createFileInputStore,
	setFileText, getFileText, getFileChangedAt, getFileId, getFilePath, hasFile, isProbedAbsent,
	getFileCount, getFilePathByIndex
} from "./fileInput";
export {
	TaModuleDepGraph, createModuleDepGraph,
	recordModuleImport, clearImportsFor, getTransitiveDependents,
	getDirectImports, detectCycle
} from "./moduleDeps";
export { tryMarkGreen, executeQueryWith } from "./redGreen";
export {
	createCancelContext,
	getCancelVersion, requestCancel, resetCancel
} from "./cancel";

// ===== Integration Tests =====

function isValidProgram(program: Node): boolean {
	if (program == null) return false;
	return program.kind == NodeKind.Program;
}

test "create db" {
	const db = createTransAmDb();
	assert db.revision.value == 0;
}

test "set file text increments revision" {
	const db = createTransAmDb();
	dbSetFileText(db, "a.ms", "const x = 1;");
	assert db.revision.value == 1;
}

test "same content does not increment" {
	const db = createTransAmDb();
	dbSetFileText(db, "a.ms", "const x = 1;");
	assert db.revision.value == 1;
	dbSetFileText(db, "a.ms", "const x = 1;");
	assert db.revision.value == 1;  // no change
}

test "parse produces AST" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const x = 1;");
	const result = dbParse(db, "test.ms");
	assert result != null;
	assert result.kind == NodeKind.Program;
}

test "parse caches result" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const y = 2;");
	const r1 = dbParse(db, "test.ms");
	assert r1 != null;
	// Second call should hit cache
	const key = createQueryKey(TaQueryKind.Parse, 0);
	assert cacheContains(db.cache, key);
}

test "file change invalidates parse" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const a = 1;");
	dbParse(db, "test.ms");
	dbSetFileText(db, "test.ms", "const b = 2;");
	assert !tryMarkGreen(db.cache, db.fileInput, createQueryKey(TaQueryKind.Parse, 0), db.revision.value);
}

test "preprocess query passes through non-header files" {
	const db = createTransAmDb();
	dbSetFileText(db, "plain.ms", "const x = 1;");
	const out = dbPreprocess(db, "plain.ms");
	assert out == "const x = 1;";
}

test "preprocess query caches result" {
	const db = createTransAmDb();
	dbSetFileText(db, "plain.ms", "const x = 1;");
	const out1 = dbPreprocess(db, "plain.ms");
	const out2 = dbPreprocess(db, "plain.ms");
	assert out1 == out2;
	// Second call should be a cache hit — Preprocess query state is Green
	const fileId = getFileId(db.fileInput, "plain.ms");
	const key = createQueryKey(TaQueryKind.Preprocess, fileId);
	const entry = cacheGet(db.cache, key);
	assert entry != null;
	assert entry.state == TaQueryState.Green;
}

test "preprocess query invalidates on file change" {
	const db = createTransAmDb();
	dbSetFileText(db, "plain.ms", "const a = 1;");
	dbPreprocess(db, "plain.ms");
	dbSetFileText(db, "plain.ms", "const b = 2;");
	const fileId = getFileId(db.fileInput, "plain.ms");
	assert !tryMarkGreen(db.cache, db.fileInput, createQueryKey(TaQueryKind.Preprocess, fileId), db.revision.value);
	assert dbPreprocess(db, "plain.ms") == "const b = 2;";
}

test "full pipeline produces analyzed AST" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const x = 1; const y = 2;");
	const result = dbAnalyze(db, "test.ms");
	assert result != null;
	assert isValidProgram(result);
}

test "unknown file returns null" {
	const db = createTransAmDb();
	const result = dbParse(db, "nonexistent.ms");
	assert result == null;
}

test "dbTransform produces transformed AST" {
	const db = createTransAmDb();
	dbSetFileText(db, "t.ms", "const x = 1;");
	const result = dbTransform(db, "t.ms");
	assert result != null;
	assert result.kind == NodeKind.Program;
}

test "dbCompileSource runs full pipeline" {
	const db = createTransAmDb();
	const result = dbCompileSource(db, "const a = 1; const b = 2;");
	assert result != null;
	assert isValidProgram(result);
}

test "dbCompileToJS runs without analyzer" {
	const db = createTransAmDb();
	const result = dbCompileToJS(db, "const x = 42;");
	assert result != null;
	assert result.kind == NodeKind.Program;
}

test "dbCompileSource caches on same input" {
	const db = createTransAmDb();
	dbCompileSource(db, "const z = 1;");
	assert db.revision.value == 1;
	// Same input should not increment revision
	dbCompileSource(db, "const z = 1;");
	assert db.revision.value == 1;
}

test "db has cancel context" {
	const db = createTransAmDb();
	assert db.cancelCtx.version == 0;
	assert !db.cancelCtx.cancelled;
}

test "unused .h import identifier gets warning via Phase B" {
	// Verifies the root-cause fix: .h imports now survive preprocessing as
	// real ImportDecl nodes, so the existing reportUnusedImports pass walks
	// them uniformly with .cms imports. No side-channel needed.
	const db = createTransAmDb();
	dbSetFileText(db, "fake/os.h",
		"typedef struct CpuInfo { int speed; } CpuInfo;\n" +
		"const char* msOsHostname(void);\n");
	// Line 3 is the import. msOsHostname should be flagged as unused;
	// CpuInfo is used in the return type below and must NOT be flagged.
	dbSetFileText(db, "consumer.cms",
		"// header comment\n" +
		"\n" +
		"import { CpuInfo, msOsHostname } from \"fake/os.h\";\n" +
		"export function getCpu(): CpuInfo { return null as unknown as CpuInfo; }\n");
	const ctx = dbTypeCheck(db, "consumer.cms");
	assert ctx != null;
	let foundUnusedHostname = false;
	let foundUnusedCpuInfo = false;
	for (const err of ctx.errors) {
		if (err.message.indexOf("msOsHostname") >= 0 && err.message.indexOf("imported but never used") >= 0) {
			foundUnusedHostname = true;
			assert err.line == 3;
		}
		if (err.message.indexOf("CpuInfo") >= 0 && err.message.indexOf("imported but never used") >= 0) {
			foundUnusedCpuInfo = true;
		}
	}
	assert foundUnusedHostname;
	assert !foundUnusedCpuInfo;
}

// ===== Early Cutoff Integration Tests =====

function lowerMinting(db: TransAmDb, path: string, names: string[]): int32[] {
	const minted: int32[] = [];
	cacheRemove(db.cache, createQueryKey(TaQueryKind.Lower, getFileId(db.fileInput, path)));
	dbLower(db, path, (checked: Node, ctx: CheckerContext, arg: string[]): Node => {
		for (const name of arg) minted.push(nextDisamb(ctx, "/t.ms", name));
		return checked;
	}, names);
	return minted;
}

test "lowering a checked module twice mints the same disamb for a clone" {
	const db = createTransAmDb();
	dbSetFileText(db, "/t.ms", "function f(a: int32): int32 { return a; }");
	const first = lowerMinting(db, "/t.ms", ["f$lent", "f$lent"]);
	const second = lowerMinting(db, "/t.ms", ["f$lent", "f$lent"]);
	assert first.join(",") == "0,1";
	assert second.join(",") == first.join(",");
}

test "a relowering continues a name the check declared from the check's count, not the last lowering's" {
	const db = createTransAmDb();
	dbSetFileText(db, "/t.ms", "function f(a: int32): int32 { return a; } function f(a: string): string { return a; }");
	const first = lowerMinting(db, "/t.ms", ["f", "g$lent"]);
	const second = lowerMinting(db, "/t.ms", ["f", "g$lent"]);
	assert first.join(",") == "2,0";
	assert second.join(",") == first.join(",");
	assert dbTypeCheck(db, "/t.ms").disambTable.get("/t.ms\tf") == 2;
}

test "a comment-only edit rechecks the module" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const x = 1;");
	dbTypeCheck(db, "test.ms");
	const checkKey = createQueryKey(TaQueryKind.TypeCheck, 0);
	assert cacheGet(db.cache, checkKey).state == TaQueryState.Green;

	dbSetFileText(db, "test.ms", "const x = 1; // comment");
	dbParse(db, "test.ms");
	assert !tryMarkGreen(db.cache, db.fileInput, checkKey, db.revision.value);
}

test "an unchanged text keeps the module's check green" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const x = 1;");
	const first = dbTypeCheck(db, "test.ms");
	dbSetFileText(db, "test.ms", "const x = 1;");
	dbParse(db, "test.ms");
	assert dbTypeCheck(db, "test.ms") == first;
}

test "a bound-context read answers with the checked context only until the module is edited" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "export const x = 1;");
	const first = dbTypeCheck(db, "test.ms");
	const outer = enterChecking(db);
	assert dbBoundModule(db, "test.ms") == first;
	dbSetFileText(db, "test.ms", "export const x = 2;");
	const edited = dbBoundModule(db, "test.ms");
	leaveChecking(db, outer);
	assert edited != null && edited != first;
}

test "real code edit invalidates typecheck" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const x = 1;");
	dbTypeCheck(db, "test.ms");

	// Edit: actual code change
	dbSetFileText(db, "test.ms", "const x = 2;");
	dbParse(db, "test.ms");

	// TypeCheck should NOT verify green (the parse changed)
	const checkKey = createQueryKey(TaQueryKind.TypeCheck, 0);
	assert !tryMarkGreen(db.cache, db.fileInput, checkKey, db.revision.value);
}

function changedAtOf(db: TransAmDb, kind: TaQueryKind, path: string): int32 {
	return cacheGet(db.cache, createQueryKey(kind, getFileId(db.fileInput, path))).changedAt;
}

test "a preprocess and its parse change at the revision their text last changed, through edit and undo" {
	const db = createTransAmDb();
	const path = "/revisions/value.ms";
	const texts = ["const x = 1;", "const x = 2;", "const x = 1;"];
	for (let i = 0; i < texts.length; i += 1) {
		dbSetFileText(db, path, texts[i]);
		dbParse(db, path);
		assert db.revision.value == i + 1;
		assert changedAtOf(db, TaQueryKind.Preprocess, path) == i + 1;
		assert changedAtOf(db, TaQueryKind.Parse, path) == i + 1;
	}
}

test "text restored before any query keeps the change revisions of its preprocess and parse, and its parse is not rerun" {
	const db = createTransAmDb();
	const path = "/restore/value.ms";
	const first = "export const value: int32 = 1;";
	dbSetFileText(db, path, first);
	const ctx = dbTypeCheck(db, path);
	dbSetFileText(db, path, "export const value: int32 = 2;");
	dbSetFileText(db, path, first);
	dbParse(db, path);
	assert changedAtOf(db, TaQueryKind.Preprocess, path) == 1;
	assert changedAtOf(db, TaQueryKind.Parse, path) == 1;
	const parse = cacheGet(db.cache, createQueryKey(TaQueryKind.Parse, getFileId(db.fileInput, path)));
	assert parse.computedAt == 1 && parse.verifiedAt == 3, `${parse.computedAt} ${parse.verifiedAt}`;
	assert dbTypeCheck(db, path) == ctx;
}

test "dbTypeCheck records its parse dependency" {
	const db = createTransAmDb();
	dbSetFileText(db, "test.ms", "const x = 1;");
	dbTypeCheck(db, "test.ms");

	const entry = cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, 0));
	assert entry != null;
	const parseKey = createQueryKey(TaQueryKind.Parse, 0);
	let foundParseDep = false;
	for (const dep of entry.dependencies) {
		if (queryKeysEqual(dep, parseKey)) foundParseDep = true;
	}
	assert foundParseDep;
}

test "position edits and undo refresh checked spans and lower once per revision" {
	const db = createTransAmDb();
	const path = "/reuse/value.ms";
	const source = "export const value: int32 = 1;";
	dbSetFileText(db, path, source);
	dbSetFileText(db, "/reuse/other.ms", "export const other: int32 = 7;");
	const count: LowerCount = { n: 0 };
	const first = dbLower(db, path, countLowering, count);
	const firstCtx = dbTypeCheck(db, path)!;
	const initialRevision = db.revision.value;
	const fileId = getFileId(db.fileInput, path);
	const kinds: TaQueryKind[] = [TaQueryKind.Parse, TaQueryKind.TypeCheck, TaQueryKind.Lower];
	assert firstCtx.errors.length == 0;
	assert localTypeName(firstCtx, "value") == "int32";
	const firstDecl = (first.data as ProgramData).programStmts[0];
	assert firstDecl.location.line == 1;
	assert firstDecl.location.column == 1;
	assert firstDecl.location.endLine == 1;
	assert firstDecl.location.endColumn == 31;
	assert dbLower(db, path, countLowering, count) == first;
	assert count.n == 1;

	dbSetFileText(db, "/reuse/other.ms", "export const other: int32 = 8;");
	assert db.revision.value > initialRevision;
	assert dbLower(db, path, countLowering, count) == first;
	assert dbTypeCheck(db, path) == firstCtx;
	assert count.n == 1;
	for (const kind of kinds) {
		const entry = cacheGet(db.cache, createQueryKey(kind, fileId));
		assert entry != null;
		assert entry.computedAt == initialRevision;
		assert entry.verifiedAt == db.revision.value;
	}

	const snapshots = ["\n  " + source, source];
	const lines: int32[] = [2, 1];
	const columns: int32[] = [3, 1];
	const ends: int32[] = [33, 31];
	for (let i = 0; i < snapshots.length; i += 1) {
		dbSetFileText(db, path, snapshots[i]);
		const revision = db.revision.value;
		const lowered = dbLower(db, path, countLowering, count);
		const ctx = dbTypeCheck(db, path)!;
		assert ctx.errors.length == 0;
		assert localTypeName(ctx, "value") == "int32";
		const decl = (lowered.data as ProgramData).programStmts[0];
		assert decl.location.line == lines[i];
		assert decl.location.column == columns[i];
		assert decl.location.endLine == lines[i];
		assert decl.location.endColumn == ends[i];
		assert count.n == i + 2;
		dbSetFileText(db, path, snapshots[i]);
		assert db.revision.value == revision;
		assert dbLower(db, path, countLowering, count) == lowered;
		assert dbTypeCheck(db, path) == ctx;
		assert count.n == i + 2;
		for (const kind of kinds) {
			const entry = cacheGet(db.cache, createQueryKey(kind, fileId));
			assert entry != null;
			assert entry.state == TaQueryState.Green;
			assert entry.computedAt == revision;
			assert entry.verifiedAt == revision;
		}
	}
}

test "a syntax error parse is still stored" {
	const db = createTransAmDb();
	dbSetFileText(db, "bad.ms", "const = ;");
	dbParse(db, "bad.ms");

	const parseKey = createQueryKey(TaQueryKind.Parse, 0);
	const entry = cacheGet(db.cache, parseKey);
	assert entry != null;
	assert entry.state == TaQueryState.Green;
}

import { nodeText } from "./hash";
import { lex } from "../../lexer/lexer";

test "an import walk lexes on the pool each module it does not parse next, and parses it as a lex here would" {
	const root = "/lexAhead";
	const db = createTransAmDb();
	const texts = [
		["e", "export const e: int32 = 5;\n"],
		["d", "export function d(x: int32 = 2, ...rest: string[]): int32 {\n\treturn x + rest.length;\n}\n"],
		["c", "export const c = `c ${1 + 2}`;\n"],
		["b", 'import { e } from "./e";\nimport { c } from "./c";\nexport const b: int32 = e + c.length;\n'],
		["a", 'import { b } from "./b";\nimport { c } from "./c";\nimport { d } from "./d";\nexport const a: int32 = b + d() + c.length;\n'],
	];
	for (const t of texts) dbSetFileText(db, `${root}/${t[0]}.ms`, t[1]);
	loadImportClosure(db, `${root}/a.ms`);
	assert db.lexAhead.pooled == 2, `${db.lexAhead.pooled} lexes taken from the pool, expected b and c`;
	assert db.lexAhead.lexes.length == 0;
	for (const t of texts) {
		const here = parseModuleLexedLenient(lex(t[1]), db.resolverConfig.defines);
		assert here.ok;
		assert nodeText(dbParse(db, `${root}/${t[0]}.ms`)) == nodeText(here.value.program), `${t[0]} parsed otherwise from the pool's tokens`;
	}
}

test "cross-module interface field resolution" {
	const db = createTransAmDb();
	dbSetFileText(db, "/test/c.ms", "export interface Bar { value: number; }");
	dbSetFileText(db, "/test/b.ms", 'import { Bar } from "./c";\nexport interface Foo { x: Bar; count: number; }');
	dbSetFileText(db, "/test/a.ms", 'import { Foo } from "./b";\nfunction test(f: Foo): number { return f.count; }');

	const aId = getFileId(db.fileInput, "/test/a.ms");
	const bId = getFileId(db.fileInput, "/test/b.ms");
	recordModuleImport(db.moduleDeps, aId, bId);

	const visited: HashSet<string> = new HashSet<string>();
	dbEnsureExportsRegistered(db, "/test/a.ms", visited, 0);

	// Foo should be registered with resolved fields
	const fooInfo = findExportedSymbol(db.exportRegistry, "/test/b.ms", "Foo");
	assert fooInfo != null;
	const fooType = fooInfo.sym.symbolType;
	assert fooType != null;
	// Interface = Ref<Struct>. Unwrap Ref to get inner Struct.
	const inner = fooType.typeReturn != null ? fooType.typeReturn : fooType;
	assert inner.typeNames != null;
	assert inner.typeNames.length == 2;
	assert inner.typeNames[0] == "x";
	assert inner.typeNames[1] == "count";
	// Field types should be resolved — x: Bar is Ref<Struct(Bar)>
	assert inner.typeChildren != null;
	assert inner.typeChildren.length == 2;
}

test "exported static extension carries its signature" {
	const db = createTransAmDb();
	dbSetFileText(db, "/test/box.ms", "export struct Box { v: int32; }\nexport function make(this typeof Box, v: int32, w: int32): Box { const b: Box = { v: v + w }; return b; }");
	dbSetFileText(db, "/test/use.ms", 'import { Box } from "./box";\nexport function f(): int32 { return Box.make(3, 4).v; }');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/test/use.ms"), getFileId(db.fileInput, "/test/box.ms"));
	const visited: HashSet<string> = new HashSet<string>();
	dbEnsureExportsRegistered(db, "/test/use.ms", visited, 0);
	const make = findExportedSymbol(db.exportRegistry, "/test/box.ms", "make");
	assert make != null;
	assert make.ext != null && make.ext.isStatic;
	assert make.sym.symbolType.kind == TypeKind.Function;
	assert make.sym.symbolType.typeChildren.length == 2;
}

test "module exports keep a decorated exported class" {
	const db = createTransAmDb();
	dbSetFileText(db, "decmod.ms", "macro noop(value: int32): int32 {\n\treturn value;\n}\n\n@noop\nexport class Widget { v: int32 = 1; }\n");
	dbEnsureModuleExports(db, "decmod.ms");
	const info = findExportedSymbol(db.exportRegistry, "decmod.ms", "Widget");
	assert info != null;
}

test "one module's exports resolve the types it imports from a module not yet registered" {
	const db = createTransAmDb();
	dbSetFileText(db, "/test/box.ms", "export struct Box { v: int32; }");
	dbSetFileText(db, "/test/use.ms", 'import { Box } from "./box";\nexport function f(b: Box): int32 { return b.v; }');
	dbEnsureModuleExports(db, "/test/use.ms");
	const f = findExportedSymbol(db.exportRegistry, "/test/use.ms", "f");
	assert f != null;
	const param = f.sym.symbolType.typeChildren[0];
	assert param.sym != null && param.sym.modulePath == "/test/box.ms";
}

test "one module's exports resolve what it imports from std" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/test/kinds.ms", 'import { NodeKind } from "std/meta";\nexport function kindOf(k: NodeKind): int32 { return k as int32; }');
	dbEnsureModuleExports(db, "/test/kinds.ms");
	const f = findExportedSymbol(db.exportRegistry, "/test/kinds.ms", "kindOf");
	assert f != null;
	const param = f.sym.symbolType.typeChildren[0];
	assert param.sym != null && param.sym.builtinKind == BuiltinKind.MetaNodeKind;
}

test "a dependency's exported type keeps its declaring module" {
	const db = createTransAmDb();
	dbSetFileText(db, "/test/box.ms", "export class Box { v: int32 = 1; }\nexport struct Pair { a: int32; b: int32; }");
	dbSetFileText(db, "/test/use.ms", 'import { Box, Pair } from "./box";\nexport function f(b: Box, p: Pair): int32 { return b.v + p.a; }');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/test/use.ms"), getFileId(db.fileInput, "/test/box.ms"));
	const visited: HashSet<string> = new HashSet<string>();
	dbEnsureExportsRegistered(db, "/test/use.ms", visited, 0);
	for (const name of ["Box", "Pair"]) {
		const info = findExportedSymbol(db.exportRegistry, "/test/box.ms", name);
		assert info != null;
		assert info.sym.modulePath == "/test/box.ms";
		const t = info.sym.symbolType;
		const inner = t.typeReturn != null ? t.typeReturn : t;
		assert inner.sym != null;
		assert inner.sym.modulePath == "/test/box.ms";
	}
}

test "an importer resolves members through a dependency's checked exports" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/test/holder.ms", "export interface Holder { items: Map<int32, string>; }\nexport function makeHolder(): Holder { return { items: new Map<int32, string>() }; }\nexport class Tags { names: Map<string, int32> = new Map<string, int32>(); }");
	dbSetFileText(db, "/test/reader.ms", 'import { Holder, makeHolder, Tags } from "./holder";\nexport function count(): int32 { const h: Holder = makeHolder(); let n = 0; for (const v of h.items.values()) n += v.length; return n; }\nexport function tagged(t: Tags): boolean { return t.names.has("x"); }');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/test/reader.ms"), getFileId(db.fileInput, "/test/holder.ms"));
	dbTypeCheck(db, "/test/holder.ms");
	const ctx = dbTypeCheck(db, "/test/reader.ms");
	assert ctx != null;
	assert checkErrorCount(ctx) == 0;
}

test "a module's type check registers the program it checked" {
	const db = createTransAmDb();
	dbSetFileText(db, "/test/registered.ms", "export function one(): int32 { return 1; }");
	const ctx = dbTypeCheck(db, "/test/registered.ms");
	assert ctx != null;
	const program = lookupModuleProgram(db.dispatchRegistry.instantiation, "/test/registered.ms");
	assert program != null;
	assert program == dbGetCheckedProgram(db, "/test/registered.ms");
}

test "import cycles refresh signatures and reuse lowering through undo and redo" {
	const paths = ["/cycles/a.ms", "/cycles/b.ms", "/cycles/view.ms", "/cycles/stable.ms"];
	const a32 = 'import { fb } from "./b";
export function fa(n: int32): int32 { return fb(n); }';
	const b32 = 'import { fa } from "./a";
export function fb(n: int32): int32 { return n <= 0 ? 0 : fa(n - 1); }';
	const a64 = 'import { fb } from "./b";
export function fa(n: int64): int64 { return fb(n); }';
	const b64 = 'import { fa } from "./a";
export function fb(n: int64): int64 { return n <= 0 ? 0 : fa(n - 1); }';
	const sourcesA = [a32, a64, a32, a64];
	const sourcesB = [b32, b64, b32, b64];
	const types = ["int32", "int64", "int32", "int64"];
	const names = ["fa", "fb", "observed", "stable"];
	for (let order = 0; order < 2; order++) {
		const db = createTransAmDb();
		dbSetFileText(db, paths[0], a32);
		dbSetFileText(db, paths[1], b32);
		dbSetFileText(db, paths[2], 'import { fa } from "./a";
export const observed = fa(2);');
		dbSetFileText(db, paths[3], "export const stable: int32 = 7;");
		const aId = getFileId(db.fileInput, paths[0]);
		const bId = getFileId(db.fileInput, paths[1]);
		recordModuleImport(db.moduleDeps, aId, bId);
		recordModuleImport(db.moduleDeps, bId, aId);
		recordModuleImport(db.moduleDeps, getFileId(db.fileInput, paths[2]), aId);
		const counts: LowerCount[] = [{ n: 0 }, { n: 0 }, { n: 0 }, { n: 0 }];
		const indices = order == 0 ? [0, 1, 2, 3] : [1, 0, 2, 3];
		for (let i = 0; i < sourcesA.length; i++) {
			dbSetFileText(db, paths[0], sourcesA[i]);
			dbSetFileText(db, paths[1], sourcesB[i]);
			for (const path of paths) dbParse(db, path);
			for (const j of indices) {
				const ctx = dbTypeCheck(db, paths[j])!;
				assert ctx.errors.length == 0;
				const expectedType = j == 3 ? "int32" : types[i];
				const sym = lookupLocal(ctx.table, names[j]);
				assert sym != null;
				if (j < 2) {
					assert sym.symbolType.typeReturn != null;
					assert typeDisplayName(sym.symbolType.typeReturn) == expectedType;
					assert sym.symbolType.typeChildren.length == 1;
					assert typeDisplayName(sym.symbolType.typeChildren[0]) == expectedType;
				} else {
					assert localTypeName(ctx, names[j]) == expectedType;
				}
				const lowered = dbLower(db, paths[j], countLowering, counts[j]);
				const expectedCount = j == 3 ? 1 : i + 1;
				assert counts[j].n == expectedCount;
				assert dbLower(db, paths[j], countLowering, counts[j]) == lowered;
				assert dbTypeCheck(db, paths[j]) == ctx;
				assert counts[j].n == expectedCount;
			}
			const ctxA = dbTypeCheck(db, paths[0]);
			const ctxB = dbTypeCheck(db, paths[1]);
			const fa = lookupLocal(ctxA.table, "fa");
			const fb = lookupLocal(ctxB.table, "fb");
			assert fa != null && fb != null;
			assert lookupLocal(ctxB.table, "fa") == fa;
			assert lookupLocal(ctxA.table, "fb") == fb;
		}
	}
}

test "a db bound to a loaded graph checks each module against the graph's module" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/g/b.ms", entrySource: "export function two(): int32 { return 2; }" });
	entries.push({ entryPath: "/g/a.ms", entrySource: 'import { two } from "./b";\nexport const four = two() + two();' });
	const graph = loadModuleGraph("/g/a.ms", createMapProvider(entries));
	const db = createTransAmDb();
	dbBindGraph(db, graph);
	for (const path of graph.loadOrder) dbTypeCheck(db, path);
	const ctx = dbTypeCheck(db, "/g/a.ms");
	assert ctx != null;
	assert checkErrorCount(ctx) == 0;
	assert ctx.currentModule == findModule(graph, "/g/a.ms");
}

const HEADER_API = "int apiValue(int x);";
const HEADER_MAIN = "import { apiValue } from \"./api.h\";\nexport function twice(): int32 { return apiValue(1) + apiValue(2); }";

function headerGraph(): ModuleGraph {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/g/api.h", entrySource: HEADER_API });
	entries.push({ entryPath: "/g/main.ms", entrySource: HEADER_MAIN });
	return loadModuleGraph("/g/main.ms", createMapProvider(entries));
}

test "a db bound to a loaded graph parses the header text the loader inlined" {
	const graph = headerGraph();
	const db = createTransAmDb();
	dbBindGraph(db, graph);
	const ctx = dbTypeCheck(db, "/g/main.ms");
	assert ctx != null;
	assert checkErrorCount(ctx) == 0;
	assert dbPreprocess(db, "/g/main.ms") == findModule(graph, "/g/main.ms")!.source;
}

test "an unbound db inlines a C header the way the loader does" {
	const graph = headerGraph();
	const db = createTransAmDb();
	dbSetFileText(db, "/g/api.h", HEADER_API);
	dbSetFileText(db, "/g/main.ms", HEADER_MAIN);
	assert dbPreprocess(db, "/g/main.ms") == findModule(graph, "/g/main.ms")!.source;
}

test "a graph-bound check marks its module registered at the current revision" {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/g/b.ms", entrySource: "export function two(): int32 { return 2; }" });
	entries.push({ entryPath: "/g/a.ms", entrySource: 'import { two } from "./b";\nexport const four = two() + two();' });
	const graph = loadModuleGraph("/g/a.ms", createMapProvider(entries));
	const db = createTransAmDb();
	dbBindGraph(db, graph);
	for (const path of graph.loadOrder) dbTypeCheck(db, path);
	assert getRegisteredAt(db.moduleDeps, getFileId(db.fileInput, "/g/b.ms")) == db.revision.value;
	assert getRegisteredAt(db.moduleDeps, getFileId(db.fileInput, "/g/a.ms")) == db.revision.value;
}

test "two dbs keep their own trees and contexts for the same file id" {
	const first = createTransAmDb();
	dbSetFileText(first, "/test/first.ms", "export const firstName = 1;");
	const firstTree = dbParse(first, "/test/first.ms");
	const firstCtx = dbTypeCheck(first, "/test/first.ms");
	const second = createTransAmDb();
	dbSetFileText(second, "/test/second.ms", "export const secondName = 2;");
	dbParse(second, "/test/second.ms");
	dbTypeCheck(second, "/test/second.ms");
	assert dbParse(first, "/test/first.ms") == firstTree;
	assert dbTypeCheck(first, "/test/first.ms") == firstCtx;
}

import { typeDisplayName, withoutSubclassNotes } from "../../checker/types";
import { installSubclassFactSink, SubclassFactSink } from "../../transform/cycles";

function checkChain(db: TransAmDb, paths: string[]): CheckerContext {
	for (const path of paths) dbParse(db, path);
	let last: CheckerContext | null = null;
	for (const path of paths) last = dbTypeCheck(db, path);
	return last!;
}

function localTypeName(ctx: CheckerContext, name: string): string {
	const sym = lookupLocal(ctx.table, name);
	return sym != null ? typeDisplayName(sym.symbolType) : "";
}

test "an inferred export type change reaches an importer of an importer" {
	const db = createTransAmDb();
	dbSetFileText(db, "/chain/logic.ms", "export function value(): int32 { return 1; }");
	dbSetFileText(db, "/chain/mid.ms", 'import { value } from "./logic";
export function midValue() { return value(); }');
	dbSetFileText(db, "/chain/far.ms", 'import { midValue } from "./mid";
export const farValue = () => midValue();');
	dbSetFileText(db, "/chain/view.ms", 'import { midValue } from "./mid";
import { farValue } from "./far";
const v = midValue();
const w = farValue();');
	const edges = [["/chain/mid.ms", "/chain/logic.ms"], ["/chain/far.ms", "/chain/mid.ms"], ["/chain/view.ms", "/chain/mid.ms"], ["/chain/view.ms", "/chain/far.ms"]];
	for (const e of edges) recordModuleImport(db.moduleDeps, getFileId(db.fileInput, e[0]), getFileId(db.fileInput, e[1]));
	const order = ["/chain/logic.ms", "/chain/mid.ms", "/chain/far.ms", "/chain/view.ms"];
	const before = checkChain(db, order);
	assert localTypeName(before, "v") == "int32";
	assert localTypeName(before, "w") == "int32";
	dbSetFileText(db, "/chain/logic.ms", "export function value(): int64 { return 1; }");
	const after = checkChain(db, order);
	assert localTypeName(after, "v") == "int64";
	assert localTypeName(after, "w") == "int64";
}

test "exported field edits reach transitive readers through undo and redo" {
	const db = createTransAmDb();
	const paths = ["/fields/dep.ms", "/fields/view.ms", "/fields/far.ms", "/fields/stable.ms"];
	const integerSource = 'export interface Reading { value: int32; }
export const reading: Reading = { value: 1 };';
	const stringSource = 'export interface Reading { value: string; }
export const reading: Reading = { value: "ok" };';
	dbSetFileText(db, paths[0], integerSource);
	dbSetFileText(db, paths[1], 'import { reading } from "./dep";
export const observed = reading.value;');
	dbSetFileText(db, paths[2], 'import { observed } from "./view";
export const mirrored = observed;');
	dbSetFileText(db, paths[3], "export const stable: int32 = 7;");
	recordModuleImport(
		db.moduleDeps, getFileId(db.fileInput, paths[1]), getFileId(db.fileInput, paths[0]),
	);
	recordModuleImport(
		db.moduleDeps, getFileId(db.fileInput, paths[2]), getFileId(db.fileInput, paths[1]),
	);
	const counts: LowerCount[] = [{ n: 0 }, { n: 0 }, { n: 0 }, { n: 0 }];
	const names = ["reading", "observed", "mirrored", "stable"];
	const snapshots = [integerSource, stringSource, integerSource, stringSource];
	const types = ["int32", "string", "int32", "string"];
	for (let i = 0; i < snapshots.length; i++) {
		dbSetFileText(db, paths[0], snapshots[i]);
		for (const path of paths) dbParse(db, path);
		const expectedTypes = ["Reading", types[i], types[i], "int32"];
		for (let j = 0; j < paths.length; j++) {
			const ctx = dbTypeCheck(db, paths[j])!;
			assert ctx.errors.length == 0;
			assert localTypeName(ctx, names[j]) == expectedTypes[j];
			const lowered = dbLower(db, paths[j], countLowering, counts[j]);
			const expectedCount = j == 3 ? 1 : i + 1;
			assert counts[j].n == expectedCount;
			assert dbLower(db, paths[j], countLowering, counts[j]) == lowered;
			assert dbTypeCheck(db, paths[j]) == ctx;
			assert counts[j].n == expectedCount;
		}
	}
}

test "inferred export changes recompute each transitive importer once per edit through undo and redo" {
	const db = createTransAmDb();
	const paths = ["/inferred/logic.ms", "/inferred/mid.ms", "/inferred/far.ms", "/inferred/stable.ms"];
	const narrow = "export function value(): int32 { return 1; }";
	const wide = "export function value(): int64 { return 1; }";
	dbSetFileText(db, paths[0], narrow);
	dbSetFileText(db, paths[1], 'import { value } from "./logic";
export function midValue() { return value(); }
export const viaMid = midValue();');
	dbSetFileText(db, paths[2], 'import { midValue } from "./mid";
export const farValue = () => midValue();
export const viaFar = farValue();');
	dbSetFileText(db, paths[3], "export const stable: int32 = 7;");
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, paths[1]), getFileId(db.fileInput, paths[0]));
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, paths[2]), getFileId(db.fileInput, paths[1]));
	const counts: LowerCount[] = [{ n: 0 }, { n: 0 }, { n: 0 }, { n: 0 }];
	const names = ["value", "viaMid", "viaFar", "stable"];
	const snapshots = [narrow, wide, narrow, wide];
	const types = ["int32", "int64", "int32", "int64"];
	for (let i = 0; i < snapshots.length; i++) {
		dbSetFileText(db, paths[0], snapshots[i]);
		for (const path of paths) dbParse(db, path);
		for (let j = 0; j < paths.length; j++) {
			const ctx = dbTypeCheck(db, paths[j]);
			assert ctx.errors.length == 0;
			const sym = lookupLocal(ctx.table, names[j]);
			assert sym != null;
			const shown = j == 0 ? sym.symbolType.typeReturn : sym.symbolType;
			assert shown != null;
			assert typeDisplayName(shown) == (j == 3 ? "int32" : types[i]);
			const lowered = dbLower(db, paths[j], countLowering, counts[j]);
			const expectedCount = j == 3 ? 1 : i + 1;
			assert counts[j].n == expectedCount;
			assert dbLower(db, paths[j], countLowering, counts[j]) == lowered;
			assert dbTypeCheck(db, paths[j]) == ctx;
			assert counts[j].n == expectedCount;
		}
	}
}

test "a line shift in a dependency moves the declaration its importer resolves without rechecking the importer" {
	const paths = ["/moved/dep.ms", "/moved/user.ms"];
	const source = "export function one(): int32 { return 1; }";
	const snapshots = [source, "\n\n" + source, source];
	const lines: int32[] = [1, 3, 1];
	for (const order of [[0, 1], [1, 0]]) {
		const db = createTransAmDb();
		dbSetFileText(db, paths[0], source);
		dbSetFileText(db, paths[1], 'import { one } from "./dep";
export const n = one();');
		recordModuleImport(db.moduleDeps, getFileId(db.fileInput, paths[1]), getFileId(db.fileInput, paths[0]));
		const counts: LowerCount[] = [{ n: 0 }, { n: 0 }];
		for (let i = 0; i < snapshots.length; i++) {
			dbSetFileText(db, paths[0], snapshots[i]);
			for (const path of paths) dbParse(db, path);
			for (const j of order) {
				const ctx = dbTypeCheck(db, paths[j]);
				assert ctx.errors.length == 0;
				const one = lookupLocal(ctx.table, "one");
				assert one != null;
				assert one.location.line == lines[i];
				assert one.declNode != null && one.declNode.location.line == lines[i];
				dbLower(db, paths[j], countLowering, counts[j]);
				// An importer checked before its dependency has no digest to read at first and reads the dependency's text once.
				const importerCount = order[0] == 0 || i == 0 ? 1 : 2;
				assert counts[j].n == (j == 0 ? i + 1 : importerCount), `${j} ${i}: ${counts[j].n}`;
			}
		}
	}
}

test "a line shift in a module rechecks it at the new positions" {
	const db = createTransAmDb();
	dbSetFileText(db, "/shift/a.ms", "export function one(): int32 { return 1; }");
	checkChain(db, ["/shift/a.ms"]);
	assert (dbGetCheckedProgram(db, "/shift/a.ms").data as ProgramData).programStmts[0].location.line == 1;
	dbSetFileText(db, "/shift/a.ms", "

export function one(): int32 { return 1; }");
	checkChain(db, ["/shift/a.ms"]);
	assert (dbGetCheckedProgram(db, "/shift/a.ms").data as ProgramData).programStmts[0].location.line == 3;
}

interface LowerCount {
	n: int32;
}

function countLowering(checked: Node, ctx: CheckerContext, count: LowerCount): Node {
	count.n += 1;
	return checked;
}

test "a module's lowering is reused while its check stays green" {
	const db = createTransAmDb();
	dbSetFileText(db, "/lower/a.ms", "export function one(): int32 { return 1; }");
	dbSetFileText(db, "/lower/b.ms", "export function two(): int32 { return 2; }");
	const count: LowerCount = { n: 0 };
	const first = dbLower(db, "/lower/a.ms", countLowering, count);
	assert dbLower(db, "/lower/a.ms", countLowering, count) == first;
	dbSetFileText(db, "/lower/b.ms", "export function two(): int32 { return 3; }");
	dbParse(db, "/lower/a.ms");
	assert dbLower(db, "/lower/a.ms", countLowering, count) == first;
	assert count.n == 1;
}

test "a module's lowering reruns after its check reruns" {
	const db = createTransAmDb();
	dbSetFileText(db, "/lower/c.ms", "export function one(): int32 { return 1; }");
	const count: LowerCount = { n: 0 };
	dbLower(db, "/lower/c.ms", countLowering, count);
	dbSetFileText(db, "/lower/c.ms", "export function one(): int32 { return 7; }");
	dbParse(db, "/lower/c.ms");
	dbLower(db, "/lower/c.ms", countLowering, count);
	assert count.n == 2;
}

function inlineLowering(checked: Node, ctx: CheckerContext, count: LowerCount): Node {
	count.n += 1;
	const program = cloneNodeKeepSem(checked);
	const transformCtx = createTransformContextWithChecker(ctx);
	offerIterBodies(program, transformCtx);
	return lowerIterInline(program, transformCtx);
}

test "a module's lowering reruns after a generator body it expanded changes in another module" {
	const db = createTransAmDb();
	const gen = "export function* g(): Iterator<int32> { yield 1; }";
	dbSetFileText(db, "/inl/a.ms", gen);
	dbSetFileText(db, "/inl/b.ms", 'import { g } from "./a";\nlet s: int32 = 0;\nfor (const x of g()) { s += x; }');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/inl/b.ms"), getFileId(db.fileInput, "/inl/a.ms"));
	const a: LowerCount = { n: 0 };
	const b: LowerCount = { n: 0 };
	dbLower(db, "/inl/a.ms", inlineLowering, a);
	const expanded = dbLower(db, "/inl/b.ms", inlineLowering, b);
	assert (expanded.data as ProgramData).programStmts[2].kind == NodeKind.BlockStmt;
	dbSetFileText(db, "/inl/a.ms", gen.replace("yield 1", "yield 2"));
	dbParse(db, "/inl/a.ms");
	dbLower(db, "/inl/a.ms", inlineLowering, a);
	dbLower(db, "/inl/b.ms", inlineLowering, b);
	assert a.n == 2;
	assert b.n == 2;
}

test "a user module's check keeps its file's durability" {
	const db = createTransAmDb();
	dbSetFileText(db, "/durable/a.ms", "export function one(): int32 { return 1; }");
	dbTypeCheck(db, "/durable/a.ms");
	const entry = cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, getFileId(db.fileInput, "/durable/a.ms")));
	assert entry.durability == TaDurability.Low;
}

const MAP_USE = "const m = new Map<string, int32>();\nm.set(\"k\", 1);\nconsole.log(m.get(\"k\"), [3, 4].findIndex((x: int32): boolean => x == 4));\n";

function checkAfterOpening(stdFile: string): string[] {
	const db = createTransAmDb();
	const std = resolveRuntimeDir() + "/std";
	dbSetStdPath(db, std);
	dbSetFileText(db, "/p/a.ms", MAP_USE);
	const problems = dbTypeCheck(db, "/p/a.ms").errors.map((e: CheckerError): string => "before: " + e.message);
	const opened = std + stdFile;
	dbSetFileText(db, opened, try readStdFile(opened) catch "");
	dbTypeCheck(db, opened);
	if (lookupModuleCtx(db.dispatchRegistry.instantiation, opened) != null) problems.push(opened + " was registered over the prelude's copy");
	dbSetFileText(db, "/p/a.ms", MAP_USE + "const n = 2;\n");
	const after = dbTypeCheck(db, "/p/a.ms");
	if (lookupModuleCtx(db.dispatchRegistry.instantiation, "/p/a.ms") != after) problems.push("the edited module is not registered");
	for (const e of after.errors) problems.push("after: " + e.message);
	return problems;
}

test "opening a module the shared prelude loaded leaves its generics on the prelude's copy" {
	const errors = checkAfterOpening("/core/struct.ms");
	assert errors.length == 0, errors.join("\n");
}

test "opening a directory module the shared prelude loaded leaves its generics on the prelude's copy" {
	const errors = checkAfterOpening("/core/array/index.cms");
	assert errors.length == 0, errors.join("\n");
}

test "an edited module checks clean again and stays registered for its importers" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	for (const tail of ["", "const n = 1;\n", "const n = 2;\n"]) {
		dbSetFileText(db, "/p/b.ms", MAP_USE + tail);
		const ctx = dbTypeCheck(db, "/p/b.ms");
		assert ctx.errors.length == 0, ctx.errors.map((e: CheckerError): string => e.message).join("\n");
		assert lookupModuleCtx(db.dispatchRegistry.instantiation, "/p/b.ms") == ctx;
	}
}

test "edits of a module in a kept db leave no table holding the prelude views of its replaced checks" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/p/v.ms", MAP_USE);
	dbTypeCheck(db, "/p/v.ms");
	const held = preludeViewHolders(db.dispatchRegistry.instantiation);
	for (let i = 1; i <= 6; i += 1) {
		dbSetFileText(db, "/p/v.ms", i % 2 == 1 ? MAP_USE + `// edit ${i}\n` : MAP_USE + `const n: int32 = ${i};\n`);
		dbTypeCheck(db, "/p/v.ms");
	}
	assert preludeViewHolders(db.dispatchRegistry.instantiation) == held, `${preludeViewHolders(db.dispatchRegistry.instantiation)} contexts hold prelude views after 6 edits, ${held} after the open`;
}

const STD_BODY_READER = 'export const same: boolean = valueEquals<[int32, int32]>([1, 2], [1, 3]);\n';

test "a module reading a body the shared prelude parsed stays green across an edit of another module" {
	const db = createTransAmDb();
	const std = resolveRuntimeDir() + "/std";
	dbSetStdPath(db, std);
	const value = std + "/core/value/index.ms";
	dbSetFileText(db, value, try readStdFile(value) catch "");
	dbSetFileText(db, "/p/a.ms", STD_BODY_READER);
	dbSetFileText(db, "/p/b.ms", "const y = 1;\n");
	const first = dbTypeCheck(db, "/p/a.ms");
	assert first.errors.length == 0, first.errors.map((e: CheckerError): string => e.message).join("\n");
	const entry = cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, getFileId(db.fileInput, "/p/a.ms")));
	let readsUnparsedStd = false;
	for (const dep of entry.dependencies) {
		const unparsed = cacheGet(db.cache, createQueryKey(TaQueryKind.Parse, dep.fileId)) == null;
		if (unparsed && getFilePath(db.fileInput, dep.fileId).startsWith(std)) readsUnparsedStd = true;
	}
	assert readsUnparsedStd, "the check of /p/a.ms records no read of a std module the db did not parse";
	dbSetFileText(db, "/p/b.ms", "const y = 2;\n");
	assert dbTypeCheck(db, "/p/a.ms") == first;
}

test "a module the shared prelude imports stays registered when checked, as a build registers it" {
	const db = createTransAmDb();
	const std = resolveRuntimeDir() + "/std";
	dbSetStdPath(db, std);
	dbSetFileText(db, "/p/c.ms", MAP_USE);
	dbTypeCheck(db, "/p/c.ms");
	const imported = std + "/core/array/shared.ms";
	assert db.preludeCtx.preludeModuleScopes.has(imported), imported;
	dbSetFileText(db, imported, try readStdFile(imported) catch "");
	const ctx = dbTypeCheck(db, imported);
	assert lookupModuleCtx(db.dispatchRegistry.instantiation, imported) == ctx;
}

const MACRO_TWICE = 'import { Node } from "std/meta";\nexport macro twice(n: Node): Node {\n\treturn quote { (${n} * 2) };\n}\n';
const MACRO_USER = 'import { twice } from "./mac";\nexport const x: int32 = twice(2);\n';

function macroDb(macroText: string, userText: string): TransAmDb {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/m/mac.ms", macroText);
	dbSetFileText(db, "/m/use.ms", userText);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/m/use.ms"), getFileId(db.fileInput, "/m/mac.ms"));
	return db;
}

function checkMessages(db: TransAmDb, path: string): string {
	const ctx = dbTypeCheck(db, path);
	return ctx.errors.map((e: CheckerError): string => e.message).join("\n");
}

test "editing a call site reuses the macro build" {
	const db = macroDb(MACRO_TWICE, MACRO_USER);
	assert checkMessages(db, "/m/use.ms") == "";
	const built = macroCompileCount();
	dbSetFileText(db, "/m/use.ms", MACRO_USER.replace("twice(2)", "twice(3)"));
	assert checkMessages(db, "/m/use.ms") == "";
	dbSetFileText(db, "/m/use.ms", MACRO_USER + "export const y: int32 = twice(4);\n");
	assert checkMessages(db, "/m/use.ms") == "";
	assert macroCompileCount() == built, `${macroCompileCount() - built} recompiles`;
}

const GENERIC_LIB = "export function twice<T>(x: T): T { const y = x; return y; }\nexport class Box<T> { v: T; constructor(v: T) { this.v = v; } }\n";
const GENERIC_USE = 'import { twice, Box } from "./lib";\nconst a: int32 = twice(1);\nconst b = new Box<int32>(2);\nconst c: string = twice("s");\n';

function instanceBodiesKept(libPath: string, usePath: string, lib: string, use: string): string {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, libPath, lib);
	dbSetFileText(db, usePath, use);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, usePath), getFileId(db.fileInput, libPath));
	const kept = (): int32 => {
		const libCtx = lookupModuleCtx(db.dispatchRegistry.instantiation, libPath)!;
		return libCtx.table.allScopes.length + libCtx.symRecords.length;
	};
	for (let k = 0; k < 2; k += 1) {
		dbSetFileText(db, usePath, use + `const n${k} = ${k};\n`);
		const errors = dbTypeCheck(db, usePath).errors;
		if (errors.length != 0) return errors[0].message;
	}
	const afterTwo = kept();
	for (let k = 2; k < 8; k += 1) {
		dbSetFileText(db, usePath, use + `const n${k} = ${k};\n`);
		const errors = dbTypeCheck(db, usePath).errors;
		if (errors.length != 0) return errors[0].message;
	}
	const grown = kept() - afterTwo;
	return grown == 0 ? "" : `${grown} scopes and records stayed`;
}

test "rechecking a module leaves no instance body on the module that defines its generics" {
	const left = instanceBodiesKept("/g/lib.ms", "/g/use.ms", GENERIC_LIB, GENERIC_USE);
	assert left == "", left;
}

test "rechecking a module leaves no instance body on the module whose class constructor it instantiates" {
	const use = 'import { Box } from "./lib2";\nconst b = new Box<int32>(2);\nconst c = new Box<string>("s");\n';
	const left = instanceBodiesKept("/g/lib2.ms", "/g/use2.ms", GENERIC_LIB, use);
	assert left == "", left;
}

function capturedFlowKept(libPath: string, usePath: string, lib: string, use: string): string {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, libPath, lib);
	dbSetFileText(db, usePath, use);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, usePath), getFileId(db.fileInput, libPath));
	const edit = (k: int32): string => {
		dbSetFileText(db, usePath, use + `const n${k} = ${k};\n`);
		const errors = dbTypeCheck(db, usePath).errors;
		return errors.length == 0 ? "" : errors[0].message;
	};
	for (let k = 0; k < 2; k += 1) { if (edit(k) != "") return edit(k); }
	const afterTwo = capturedAssignmentCount(db.dispatchRegistry.flow);
	if (afterTwo == 0) return "no captured assignment was recorded, the pin observes nothing";
	for (let k = 2; k < 8; k += 1) { if (edit(k) != "") return edit(k); }
	const grown = capturedAssignmentCount(db.dispatchRegistry.flow) - afterTwo;
	return grown == 0 ? "" : `${grown} captured-assignment entries stayed`;
}

test "rechecking a module keeps no captured-assignment entry of an instance body it replaced" {
	const lib = "export function twice<T>(x: T): T { let y = x; const f = (): T => y; return f(); }\n";
	const use = 'import { twice } from "./lib3";\nconst a: int32 = twice(1);\nconst c: string = twice("s");\n';
	const left = capturedFlowKept("/g/lib3.ms", "/g/use3.ms", lib, use);
	assert left == "", left;
}

test "rechecking a module keeps no captured-assignment entry of a class method body it replaced" {
	const lib = "export class Box<T> { v: T; constructor(v: T) { this.v = v; } get(): T { let y = this.v; const f = (): T => y; return f(); } }\n";
	const use = 'import { Box } from "./lib4";\nconst a: int32 = new Box<int32>(2).get();\nconst c: string = new Box<string>("s").get();\n';
	const left = capturedFlowKept("/g/lib4.ms", "/g/use4.ms", lib, use);
	assert left == "", left;
}

test "editing the macro body rebuilds it and the new expansion reaches the importer" {
	const db = macroDb(MACRO_TWICE, MACRO_USER);
	assert checkMessages(db, "/m/use.ms") == "";
	const built = macroCompileCount();
	dbSetFileText(db, "/m/mac.ms", MACRO_TWICE.replace("(${n} * 2)", "\"two\""));
	assert checkMessages(db, "/m/use.ms") != "";
	assert macroCompileCount() == built + 1;
	dbSetFileText(db, "/m/mac.ms", MACRO_TWICE);
	assert checkMessages(db, "/m/use.ms") == "";
}

test "a macro that fails to compile is reported on every check that reaches it" {
	const db = macroDb(MACRO_TWICE.replace("quote { (${n} * 2) }", "missingHelper(${n})"), MACRO_USER);
	const first = checkMessages(db, "/m/use.ms");
	assert first != "";
	dbSetFileText(db, "/m/use.ms", MACRO_USER.replace("twice(2)", "twice(3)"));
	assert checkMessages(db, "/m/use.ms") != "";
	dbSetFileText(db, "/m/use.ms", MACRO_USER.replace("twice(2)", "twice(4)"));
	assert checkMessages(db, "/m/use.ms") != "";
}

test "editing a helper module the macro imports rebuilds the macro" {
	const helper = (text: string): string => `export function pick(): string {\n\treturn ${text};\n}\n`;
	const mac = 'import { Node } from "std/meta";\nimport { pick } from "./h";\nexport macro twice(n: Node): Node {\n\tconst s = pick();\n\treturn quote { (${n} * 2) };\n}\n';
	const db = macroDb(mac, MACRO_USER);
	dbSetFileText(db, "/m/h.ms", helper('"a"'));
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/m/mac.ms"), getFileId(db.fileInput, "/m/h.ms"));
	assert checkMessages(db, "/m/use.ms") == "";
	const built = macroCompileCount();
	dbSetFileText(db, "/m/h.ms", helper('"b"'));
	assert checkMessages(db, "/m/use.ms") == "";
	assert macroCompileCount() == built + 1, `${macroCompileCount() - built} recompiles`;
	dbSetFileText(db, "/m/use.ms", MACRO_USER.replace("twice(2)", "twice(3)"));
	assert checkMessages(db, "/m/use.ms") == "";
	assert macroCompileCount() == built + 1;
}

test "a macro body is preprocessed once per declaration, not once per call site or check" {
	const db = macroDb(MACRO_TWICE, MACRO_USER + "export const y: int32 = twice(4);\n");
	const before = macroPreprocessCount();
	assert checkMessages(db, "/m/use.ms") == "";
	assert macroPreprocessCount() == before + 1, `${macroPreprocessCount() - before} preprocesses for two call sites`;
	dbSetFileText(db, "/m/use.ms", MACRO_USER.replace("twice(2)", "twice(3)"));
	assert checkMessages(db, "/m/use.ms") == "";
	assert macroPreprocessCount() == before + 1;
	dbSetFileText(db, "/m/mac.ms", MACRO_TWICE.replace("* 2", "* 3"));
	assert checkMessages(db, "/m/use.ms") == "";
	assert macroPreprocessCount() == before + 2;
}

test "rechecking a module that passes typed arguments to a macro keeps no handle table entry" {
	const user = MACRO_USER.replace("twice(2)", "twice(a)").replace("export const x", "const a: int32 = 2;\nexport const x");
	const db = macroDb(MACRO_TWICE, user);
	const edit = (k: int32): string => {
		dbSetFileText(db, "/m/use.ms", user + `const n${k} = ${k};\n`);
		return checkMessages(db, "/m/use.ms");
	};
	for (let k = 0; k < 2; k += 1) assert edit(k) == "";
	const afterTwo = boundHandleCount(db.dispatchRegistry.metaHandles);
	for (let k = 2; k < 8; k += 1) assert edit(k) == "";
	assert boundHandleCount(db.dispatchRegistry.metaHandles) == afterTwo, `${boundHandleCount(db.dispatchRegistry.metaHandles) - afterTwo} handles stayed over 6 rechecks`;
}

const HANDLE_LIB = 'import { Node, NodeKind, bindSym, getImpl } from "std/meta";\n'
	+ 'export function helper(x: int32): int32 { return x + 100; }\n'
	+ 'export function other(): string { return "o"; }\n'
	+ 'export macro wrapped(n: Node): Node {\n'
	+ '\treturn { kind: NodeKind.CallExpr, line: n.line, column: n.column, callee: bindSym("helper"), arguments: [n] };\n'
	+ '}\n'
	+ 'export macro hasImpl(fn: Node): Node {\n'
	+ '\tconst decl = getImpl(bindSym(fn.name));\n'
	+ '\treturn { kind: NodeKind.NumberLiteral, line: fn.line, column: fn.column, value: decl === null ? 0 : 1, isFloat: false };\n'
	+ '}\n';
const HANDLE_USE = 'import { wrapped, hasImpl, other } from "./hlib";\n'
	+ 'const found = hasImpl(later);\n'
	+ 'function later(): int32 { return wrapped(1); }\n'
	+ 'const second: int32 = wrapped(other().length + other().length + other().length + other().length + other().length + other().length);\n';

test "a macro first built inside another macro's run keeps the symbol its body baked" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/h/hlib.ms", HANDLE_LIB);
	dbSetFileText(db, "/h/use.ms", HANDLE_USE);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/h/use.ms"), getFileId(db.fileInput, "/h/hlib.ms"));
	for (let k = 0; k < 3; k += 1) {
		dbSetFileText(db, "/h/use.ms", HANDLE_USE + `const n${k} = ${k};\n`);
		const messages = checkMessages(db, "/h/use.ms");
		assert messages == "", `check ${k}: ${messages}`;
	}
}

test "a kept db expands in a later check the macro body an earlier check baked, and its bound symbol still resolves" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/k/hlib.ms", HANDLE_LIB);
	dbSetFileText(db, "/k/use.ms", HANDLE_USE);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/k/use.ms"), getFileId(db.fileInput, "/k/hlib.ms"));
	assert checkMessages(db, "/k/use.ms") == "";
	const built = macroCompileCount();
	const baked = db.dispatchRegistry.metaHandles.bakedSyms.length;
	assert baked > 0;
	dbSetFileText(db, "/k/use.ms", HANDLE_USE + "const later2: int32 = wrapped(7);\n");
	const messages = checkMessages(db, "/k/use.ms");
	assert messages == "", messages;
	assert macroCompileCount() == built, `${macroCompileCount() - built} macro builds in the later check`;
	assert db.dispatchRegistry.metaHandles.bakedSyms.length == baked;
}

function typedNodeCount(node: Node): int32 {
	const counts: int32[] = [node.nodeType != null ? 1 : 0];
	forEachChild(node, (child: Node): void => { counts[0] += typedNodeCount(child); });
	return counts[0];
}

const DEP_LIB = "export function twice(n: int32): int32 { return n * 2; }\n";

function oneShotDb(kept: boolean): TransAmDb {
	const db = createTransAmDb(kept);
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/o/dep.ms", DEP_LIB);
	return db;
}

test "a db that is not kept checks its parse tree without cloning it" {
	const db = oneShotDb(false);
	const parsed = dbParse(db, "/o/dep.ms")!;
	assert typedNodeCount(parsed) == 0;
	assert checkMessages(db, "/o/dep.ms") == "";
	assert dbGetCheckedProgram(db, "/o/dep.ms") == parsed;
	assert typedNodeCount(parsed) > 0;
}

test "a kept db clones its parse tree and leaves it clean" {
	const db = oneShotDb(true);
	const parsed = dbParse(db, "/o/dep.ms")!;
	assert checkMessages(db, "/o/dep.ms") == "";
	assert dbGetCheckedProgram(db, "/o/dep.ms") != parsed;
	assert typedNodeCount(parsed) == 0;
	assert dbParse(db, "/o/dep.ms") == parsed;
}

function editorDb(openDep: boolean): TransAmDb {
	const db = oneShotDb(true);
	dbSetFileText(db, "/o/use.ms", 'import { twice } from "./dep";\nexport const r: int32 = twice(2);\n');
	dbSetEditorOpen(db, "/o/use.ms", true);
	dbSetEditorOpen(db, "/o/dep.ms", openDep);
	return db;
}

function collectedTree(db: TransAmDb, path: string): Node | null {
	return dbTree(db, exportNodeKey(getFileId(db.fileInput, path)));
}

test "an editor db collects a module not open in the editor on its parse, and the next read parses it again" {
	const db = editorDb(false);
	const parsed = dbParse(db, "/o/dep.ms")!;
	assert checkMessages(db, "/o/use.ms") == "";
	assert collectedTree(db, "/o/dep.ms") == parsed;
	assert db.cache.cloned == 1, `${db.cache.cloned} clones: only the open module's check clones`;
	const fresh = dbParse(db, "/o/dep.ms")!;
	assert fresh != parsed && typedNodeCount(fresh) == 0;
	assert dbParse(db, "/o/dep.ms") == fresh;
	assert db.cache.reparsed == 1;
	dbSetFileText(db, "/o/dep.ms", DEP_LIB + "export const k: int32 = 1;\n");
	assert checkMessages(db, "/o/use.ms") == "";
	assert db.cache.cloned == 3, `${db.cache.cloned} clones: a module collected before is collected on a clone`;
}

test "an editor db collects a module whose imports reach an open file on a clone" {
	const db = oneShotDb(true);
	dbSetFileText(db, "/o/mid.ms", 'import { r } from "./use";\nimport { twice } from "./dep";\nexport function m(): int32 { return twice(1); }\nexport function mr(): int32 { return r; }\n');
	dbSetFileText(db, "/o/use.ms", 'import { m } from "./mid";\nexport const r: int32 = m();\n');
	dbSetEditorOpen(db, "/o/use.ms", true);
	const mid = dbParse(db, "/o/mid.ms")!;
	const dep = dbParse(db, "/o/dep.ms")!;
	assert checkMessages(db, "/o/use.ms") == "";
	assert collectedTree(db, "/o/mid.ms") != mid && dbParse(db, "/o/mid.ms") == mid;
	assert collectedTree(db, "/o/dep.ms") == dep;
}

test "an editor db collects a module open in the editor on a clone" {
	const db = editorDb(true);
	const parsed = dbParse(db, "/o/dep.ms")!;
	assert checkMessages(db, "/o/use.ms") == "";
	assert collectedTree(db, "/o/dep.ms") != parsed;
	assert dbParse(db, "/o/dep.ms") == parsed && typedNodeCount(parsed) == 0;
	assert db.cache.reparsed == 0;
}

test "a parse read after the check took the tree fails loud" {
	const db = oneShotDb(false);
	dbTypeCheck(db, "/o/dep.ms");
	let message = "";
	try { dbParse(db, "/o/dep.ms"); } catch (e) { message = (e as Error).message; }
	assert message == "internal: the parse tree of /o/dep.ms was handed to its check";
}

function graphMessages(kept: boolean): string {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/g/dep.ms", entrySource: DEP_LIB });
	entries.push({ entryPath: "/g/use.ms", entrySource: 'import { twice } from "./dep";\nconst r: string = twice(2);\n' });
	const graph = loadModuleGraph("/g/use.ms", createMapProvider(entries));
	const db = createTransAmDb(kept);
	dbBindGraph(db, graph);
	const messages: string[] = [];
	for (const path of graph.loadOrder) messages.push(checkMessages(db, path));
	return messages.join("|");
}

test "a dependent checked after its dependency gives the same diagnostics whether or not the db is kept" {
	const once = graphMessages(false);
	assert once.indexOf("string") >= 0;
	assert once == graphMessages(true);
}

function seededRebuildMessages(chain: string[]): string {
	const entries: MapEntry[] = [{ entryPath: "/seed/out.ms", entrySource: "export function out(): int32 {\n\treturn 1;\n}\n" }];
	let previous = "out";
	for (const name of chain) {
		entries.push({ entryPath: `/seed/${name}.ms`, entrySource: `import { ${previous} } from "./${previous}";\nexport function ${name}(): int32 {\n\treturn ${previous}();\n}\n` });
		previous = name;
	}
	const main = `import { ${previous} } from "./${previous}";\nconst v: int32 = ${previous}();\n`;
	entries.push({ entryPath: "/seed/main.ms", entrySource: main });
	const db = createTransAmDb(true);
	const first = loadModuleGraph("/seed/main.ms", createMapProvider(entries));
	dbBindGraph(db, first);
	const messages: string[] = [];
	for (const path of first.loadOrder) messages.push(checkMessages(db, path));
	entries[entries.length - 1] = { entryPath: "/seed/main.ms", entrySource: main + "const w: int32 = v;\n" };
	const second = loadModuleGraph("/seed/main.ms", createMapProvider(entries));
	for (const name of chain) findModule(second, `/seed/${name}.ms`)!.program = null;
	dbBindGraph(db, second);
	for (const path of second.loadOrder) messages.push(checkMessages(db, path));
	return messages.join("");
}

test "a warm build collects again a module the graph holds no tree of, after its check took the parse" {
	for (const chain of [["rep"], ["rep", "lib"]]) {
		const messages = seededRebuildMessages(chain);
		assert messages == "", `${chain.join(">")}: ${messages}`;
	}
}

// ===== Change-revision pins =====

import { taHashString } from "./hash";
import { getLastChange } from "./fileInput";

test "different source texts with the same hash refresh preprocessing" {
	for (const pair of [
		["export const Az = 1;", "export const BY = 1;"],
		["export const value = \"Az\";", "export const value = \"BY\";"],
	]) {
		assert pair[0] != pair[1];
		assert taHashString(pair[0]) == taHashString(pair[1]);
		const db = createTransAmDb();
		dbSetFileText(db, "/collision/source.ms", pair[0]);
		assert dbPreprocess(db, "/collision/source.ms") == pair[0];
		assert dbSetFileText(db, "/collision/source.ms", pair[1]);
		assert dbPreprocess(db, "/collision/source.ms") == pair[1];
	}
}

test "renaming an export to a same-hash name refreshes its checked symbols" {
	for (const pair of [["Az", "BY"], ["Cx", "DW"]]) {
		const db = createTransAmDb();
		const path = "/collision/export.ms";
		dbSetFileText(db, path, `export const ${pair[0]} = 1;`);
		assert lookupLocal(dbTypeCheck(db, path).table, pair[0]) != null;
		dbSetFileText(db, path, `export const ${pair[1]} = 1;`);
		const ctx = dbTypeCheck(db, path);
		assert lookupLocal(ctx.table, pair[1]) != null;
		assert lookupLocal(ctx.table, pair[0]) == null;
	}
}

test "a same-hash rename and its undo return the right names at every step" {
	for (const pair of [["Az", "BY"], ["Cx", "DW"]]) {
		const db = createTransAmDb();
		const path = "/collision/undo.ms";
		const names = [pair[0], pair[1], pair[0]];
		for (let i = 0; i < names.length; i += 1) {
			dbSetFileText(db, path, `export const ${names[i]} = 1;`);
			assert dbPreprocess(db, path) == `export const ${names[i]} = 1;`;
			const ctx = dbTypeCheck(db, path);
			assert lookupLocal(ctx.table, names[i]) != null;
			assert lookupLocal(ctx.table, names[i] == pair[0] ? pair[1] : pair[0]) == null;
		}
	}
}

test "a same-hash rename undone before any query returns the original names" {
	for (const pair of [["Az", "BY"], ["Cx", "DW"]]) {
		const db = createTransAmDb();
		const path = "/collision/restore.ms";
		dbSetFileText(db, path, `export const ${pair[0]} = 1;`);
		dbTypeCheck(db, path);
		dbSetFileText(db, path, `export const ${pair[1]} = 1;`);
		dbSetFileText(db, path, `export const ${pair[0]} = 1;`);
		const ctx = dbTypeCheck(db, path);
		assert lookupLocal(ctx.table, pair[0]) != null;
		assert lookupLocal(ctx.table, pair[1]) == null;
	}
}

test "a same-hash edit of an import this db only binds re-checks its reader" {
	const root = "/boundHash";
	const texts = ["export const Az: int32 = 1;", "export const BY: int32 = 1;"];
	assert taHashString(texts[0]) == taHashString(texts[1]);
	const generic = "\nexport function id<T>(x: T): T { return x; }";
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/dep.ms`, texts[0] + generic);
	dbSetFileText(db, `${root}/user.ms`, 'import { Az, id } from "./dep";\nexport const seen = Az;\nexport const k = id(1);');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/user.ms`), getFileId(db.fileInput, `${root}/dep.ms`));
	assert dbTypeCheck(db, `${root}/user.ms`).errors.length == 0;
	assert db.bound.get(`${root}/dep.ms`) != null;
	const bound = db.cache.bound;
	dbSetFileText(db, `${root}/dep.ms`, texts[1] + generic);
	assert dbTypeCheck(db, `${root}/user.ms`).errors.length > 0;
	assert db.cache.bound - bound == 2, `${db.cache.bound - bound}`;
}

test "a same-hash edit of an import no check bound re-checks its reader" {
	const root = "/collectedHash";
	const texts = ["export const Az: int32 = 1;", "export const BY: int32 = 1;"];
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/dep.ms`, texts[0]);
	dbSetFileText(db, `${root}/user.ms`, 'import { Az } from "./dep";\nexport const seen = Az;');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/user.ms`), getFileId(db.fileInput, `${root}/dep.ms`));
	assert dbTypeCheck(db, `${root}/user.ms`).errors.length == 0;
	assert db.bound.get(`${root}/dep.ms`) == null;
	dbSetFileText(db, `${root}/dep.ms`, texts[1]);
	assert dbTypeCheck(db, `${root}/user.ms`).errors.length > 0;
}

test "an edited bind-only import is not reused before its parse reruns" {
	const root = "/boundStale";
	const generic = "\nexport function id<T>(x: T): T { return x; }";
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/dep.ms`, "export const Az: int32 = 1;" + generic);
	dbSetFileText(db, `${root}/user.ms`, 'import { Az, id } from "./dep";\nexport const seen = Az;\nexport const k = id(1);');
	const depId = getFileId(db.fileInput, `${root}/dep.ms`);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/user.ms`), depId);
	assert dbTypeCheck(db, `${root}/user.ms`).errors.length == 0;
	assert boundInputsUnchanged(db, `${root}/dep.ms`);
	dbSetFileText(db, `${root}/dep.ms`, "export const BY: int32 = 1;" + generic);
	assert !boundInputsUnchanged(db, `${root}/dep.ms`);
}

test "stage keys of different files never meet" {
	const keys = new HashSet<int32>();
	for (let fileId: int32 = 0; fileId <= 6000; fileId += 1) {
		for (const key of [parseNodeKey(fileId), checkCtxKey(fileId), checkNodeKey(fileId), transformNodeKey(fileId), analyzeNodeKey(fileId), lowerNodeKey(fileId), exportNodeKey(fileId)]) keys.add(key);
	}
	assert keys.size == 7 * 6001;
}

test "a stage key past the int32 range is refused" {
	const last: int32 = (2147483647 - 6) / STAGE_COUNT;
	assert exportNodeKey(last) == last * STAGE_COUNT + 6;
	let refused = false;
	try { exportNodeKey(last + 1); } catch (e) { refused = true; }
	assert refused;
}

test "at the revision maximum an edit is refused before anything changes" {
	const db = createTransAmDb();
	dbSetFileText(db, "/ceiling/a.ms", "export const a = 1;");
	const fileId = getFileId(db.fileInput, "/ceiling/a.ms");
	db.revision.value = TA_REVISION_MAX;
	const changedAt = getFileChangedAt(db.fileInput, fileId);
	const marker = getLastChange(db.fileInput, TaDurability.Low);
	assert !dbSetFileText(db, "/ceiling/a.ms", "export const a = 1;");
	let refused = false;
	try { dbSetFileText(db, "/ceiling/a.ms", "export const a = 2;"); } catch (e) { refused = true; }
	assert refused;
	assert getFileText(db.fileInput, fileId) == "export const a = 1;";
	assert getFileChangedAt(db.fileInput, fileId) == changedAt;
	assert getLastChange(db.fileInput, TaDurability.Low) == marker;
	assert db.revision.value == TA_REVISION_MAX;
}

test "a file under the std path is written at high durability" {
	const db = createTransAmDb();
	dbSetStdPath(db, "/pin/std");
	dbSetFileText(db, "/pin/std/dep.ms", "export const shared: int32 = 1;");
	dbSetFileText(db, "/pin/user.ms", "export const user = 1;");
	assert getFileDurability(db.fileInput, getFileId(db.fileInput, "/pin/std/dep.ms")) == TaDurability.High;
	assert getFileDurability(db.fileInput, getFileId(db.fileInput, "/pin/user.ms")) == TaDurability.Low;
	assert getLastChange(db.fileInput, TaDurability.High) == 0;
	dbSetFileText(db, "/pin/std/dep.ms", "export const shared: int32 = 2;");
	assert getLastChange(db.fileInput, TaDurability.High) == db.revision.value;
}

test "an edit to a high-durability module reaches the check of its importer" {
	const db = createTransAmDb();
	const dep = "/highDep/dep.ms";
	const user = "/highDep/user.ms";
	dbSetFileText(db, dep, "export const shared: int32 = 1;");
	dbSetFileText(db, user, 'import { shared } from "./dep";\nexport const seen = shared;');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, user), getFileId(db.fileInput, dep));
	setFileDurability(db.fileInput, getFileId(db.fileInput, dep), TaDurability.High, db.revision.value);
	const first = dbTypeCheck(db, user)!;
	assert localTypeName(first, "seen") == "int32";
	dbSetFileText(db, "/highDep/other.ms", "export const other = 1;");
	assert dbTypeCheck(db, user) == first;
	dbSetFileText(db, dep, 'export const shared: string = "s";');
	assert localTypeName(dbTypeCheck(db, user)!, "seen") == "string";
	dbSetFileText(db, dep, "export const shared: int32 = 1;");
	assert localTypeName(dbTypeCheck(db, user)!, "seen") == "int32";
}

const GENERATED_MAC = 'import { Node, NodeKind, DeclKind } from "std/meta";\nexport macro pair(): Node {\n\treturn { kind: NodeKind.SpliceMany, line: 0, column: 0, spliceNodes: [{ kind: NodeKind.ExportDecl, line: 0, column: 0, exportedDecl: { kind: NodeKind.VariableDecl, line: 0, column: 0, declName: "a", declType: "int32", initializer: { kind: NodeKind.NumberLiteral, line: 0, column: 0, value: 1, isFloat: false }, declKind: DeclKind.Const, nameLocation: { line: 0, column: 0 } } }] };\n}\n';
const GENERATED_USE = 'import { pair } from "./mac";\npair();\n';

function exportedSym(db: TransAmDb, path: string, name: string): Symbol {
	const entry = findModuleExports(db.exportRegistry, path);
	if (entry == null) throw new Error(`${path} has no registered exports`);
	for (const info of entry.symbols) {
		if (info.name == name) return info.sym;
	}
	throw new Error(`${path} exports no '${name}'`);
}

test "a declaration a macro generated keeps its Symbol when its module is edited" {
	const db = macroDb(GENERATED_MAC, GENERATED_USE);
	assert checkMessages(db, "/m/use.ms") == "";
	const held = exportedSym(db, "/m/use.ms", "a");
	dbSetFileText(db, "/m/use.ms", "const n: int32 = 1;\n" + GENERATED_USE);
	assert checkMessages(db, "/m/use.ms") == "";
	assert exportedSym(db, "/m/use.ms", "a") == held;
}

const RESIZE_HEAD = 'struct S { n: int32; }\nfunction grow(a: S[]): void { }\nfunction run(): int32 { let xs: S[] = [{ n: 1 }]; const sp: Span<S> = xs; grow(xs); return sp[0].n; }\nrun();\n';

test "an edit that makes a callee resize is seen by the borrow check of its adopted Symbol" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/r/a.ms", RESIZE_HEAD);
	assert checkMessages(db, "/r/a.ms") == "";
	dbSetFileText(db, "/r/a.ms", RESIZE_HEAD.replace("grow(a: S[]): void { }", "grow(a: S[]): void { a.push({ n: 2 }); }"));
	assert checkMessages(db, "/r/a.ms").indexOf("cannot borrow") >= 0;
}

const HOOK_BOX = 'export class Box<T> {\n\tv: T;\n\tconstructor(v: T) { this.v = v; }\n\tonDestroy(): void { }\n}\n';
const HOOK_USE = 'import { Box } from "./box";\nexport const held: Box<int32> = new Box<int32>(1);\n';

test "a generic class's instance hook is forgotten when its module is edited to drop the hook" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/h/box.ms", HOOK_BOX);
	dbSetFileText(db, "/h/use.ms", HOOK_USE);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/h/use.ms"), getFileId(db.fileInput, "/h/box.ms"));
	assert checkMessages(db, "/h/box.ms") == "";
	assert checkMessages(db, "/h/use.ms") == "";
	const op = lifecycleHookOp("onDestroy");
	assert lookupInstanceHook(db.dispatchRegistry.instantiation, exportedSym(db, "/h/use.ms", "held").symbolType, op) != null;
	dbSetFileText(db, "/h/box.ms", HOOK_BOX.replace("\tonDestroy(): void { }\n", ""));
	assert checkMessages(db, "/h/box.ms") == "";
	assert checkMessages(db, "/h/use.ms") == "";
	assert lookupInstanceHook(db.dispatchRegistry.instantiation, exportedSym(db, "/h/use.ms", "held").symbolType, op) == null;
}

test "a method removed from a class is not an overridden method of its subclass in another module" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	const base = "export class C {\n\tm(): void { }\n}\n";
	dbSetFileText(db, "/d/base.ms", base);
	dbSetFileText(db, "/d/sub.ms", 'import { C } from "./base";\nexport class D extends C {\n\tm<T>(): void { }\n}\n');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/d/sub.ms"), getFileId(db.fileInput, "/d/base.ms"));
	assert checkMessages(db, "/d/base.ms") == "";
	assert checkMessages(db, "/d/sub.ms").indexOf("overrides") >= 0;
	dbSetFileText(db, "/d/base.ms", "export class C {\n}\n");
	assert checkMessages(db, "/d/base.ms") == "";
	assert checkMessages(db, "/d/sub.ms") == "";
}

function cancelledBoundProject(root: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/shapes.ms`, "export class Box {\n\tv: int32;\n\tconstructor(v: int32) {\n\t\tthis.v = v;\n\t}\n}\nexport class Holder<T> {\n\titem: T;\n\tconstructor(item: T) {\n\t\tthis.item = item;\n\t}\n}\n");
	dbSetFileText(db, `${root}/makers.ms`, 'import { Box, Holder } from "./shapes";\nexport function mkBox(): Box {\n\treturn new Box(4);\n}\nexport function mkHolder(): Holder<Box> {\n\treturn new Holder<Box>(new Box(5));\n}\n');
	dbSetFileText(db, `${root}/use.ms`, 'import { Box, Holder } from "./shapes";\nimport { mkBox, mkHolder } from "./makers";\nconst b: Box = mkBox();\nconst h: Holder<Box> = mkHolder();\n');
	const shapes = getFileId(db.fileInput, `${root}/shapes.ms`);
	const makers = getFileId(db.fileInput, `${root}/makers.ms`);
	const use = getFileId(db.fileInput, `${root}/use.ms`);
	recordModuleImport(db.moduleDeps, makers, shapes);
	recordModuleImport(db.moduleDeps, use, shapes);
	recordModuleImport(db.moduleDeps, use, makers);
	return db;
}

function cancelledFirstCheck(db: TransAmDb, path: string): void {
	db.cancelCtx.inputPending = () => true;
	dbTypeCheck(db, path);
	db.cancelCtx.inputPending = null;
	resetCancel(db.cancelCtx);
}

function importerErrorsAfterEdit(db: TransAmDb, root: string): string[] {
	const use = `${root}/use.ms`;
	dbSetFileText(db, use, getFileText(db.fileInput, getFileId(db.fileInput, use)) + "// edited\n");
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, use).errors) messages.push(e.message);
	return messages;
}

function bindDiscarded(db: TransAmDb, path: string): void {
	const program = treeForCheck(db, path, "bindDiscarded")!;
	dbBindModule(db, path, program, buildImportEntries(db, path), [], getCancelVersion(db.cancelCtx));
}

test "a module bound twice under a cancelled check reads only declarations the db still holds" {
	const deps = [
		"export function one(): int32 {\n\treturn two();\n}\nfunction two(): int32 {\n\treturn 2;\n}\nexport class Box {\n\tv: int32 = 1;\n\tget(): int32 {\n\t\treturn this.v;\n\t}\n}\n",
		MACRO_TWICE + "export function one(): int32 {\n\treturn 1;\n}\n",
	];
	for (const depText of deps) {
		const db = macroDb(depText, 'import { one } from "./mac";\nexport const a: int32 = one();\n');
		assert checkMessages(db, "/m/use.ms") == "";
		db.cancelCtx.cancelled = true;
		bindDiscarded(db, "/m/mac.ms");
		bindDiscarded(db, "/m/mac.ms");
		resetCancel(db.cancelCtx);
		const messages = checkMessages(db, "/m/mac.ms");
		assert messages == "", messages;
	}
}

test "a cancelled first check of a bound-only module keeps the class its importer names" {
	const root = "/cancelBoundShapes";
	const db = cancelledBoundProject(root);
	assert dbTypeCheck(db, `${root}/use.ms`).errors.length == 0;
	cancelledFirstCheck(db, `${root}/shapes.ms`);
	assert dbTypeCheck(db, `${root}/shapes.ms`).errors.length == 0;
	const messages = importerErrorsAfterEdit(db, root);
	assert messages.length == 0, messages.join("; ");
}

test "a cancelled first check of a bound-only importing module keeps the class its importer names" {
	const root = "/cancelBoundMakers";
	const db = cancelledBoundProject(root);
	assert dbTypeCheck(db, `${root}/use.ms`).errors.length == 0;
	cancelledFirstCheck(db, `${root}/makers.ms`);
	assert dbTypeCheck(db, `${root}/makers.ms`).errors.length == 0;
	const messages = importerErrorsAfterEdit(db, root);
	assert messages.length == 0, messages.join("; ");
}

const DISCARD_STD = "/discardStd";
const DISCARD_LIB = "/discardStd/enc.ms";
const DISCARD_TEXT = "export class Value {\n\tv: int32 = 1;\n}\nexport function namesValue(x: Value): int32 {\n\treturn x.v;\n}\n";

function stopAtProbe(db: TransAmDb, probe: int32): int32[] {
	const probes: int32[] = [0];
	db.cancelCtx.inputPending = (): boolean => {
		probes[0] += 1;
		return probe > 0 && probes[0] >= probe;
	};
	return probes;
}

function stdCheckStoppedAt(probe: int32): string {
	const db = createTransAmDb();
	dbSetStdPath(db, DISCARD_STD);
	dbSetFileText(db, DISCARD_LIB, DISCARD_TEXT);
	dbEnsureModuleExports(db, DISCARD_LIB);
	dbSetFileText(db, DISCARD_LIB, getFileText(db.fileInput, getFileId(db.fileInput, DISCARD_LIB)) + "// edited\n");
	stopAtProbe(db, probe);
	dbTypeCheck(db, DISCARD_LIB);
	db.cancelCtx.inputPending = null;
	resetCancel(db.cancelCtx);
	return checkMessages(db, DISCARD_LIB);
}

function probesOfOneCheck(): int32 {
	const db = createTransAmDb();
	dbSetStdPath(db, DISCARD_STD);
	dbSetFileText(db, DISCARD_LIB, DISCARD_TEXT);
	const probes = stopAtProbe(db, 0);
	dbTypeCheck(db, DISCARD_LIB);
	db.cancelCtx.inputPending = null;
	return probes[0];
}

test "a std module whose exports were collected checks again after a check stopped at any point" {
	const total = probesOfOneCheck();
	assert total > 1, `${total}`;
	for (let probe = 1; probe <= total; probe += 1) {
		const messages = stdCheckStoppedAt(probe);
		assert messages == "", `probe ${probe} of ${total}: ${messages}`;
	}
}

function throwAtProbe(db: TransAmDb, probe: int32): void {
	const probes: int32[] = [0];
	db.cancelCtx.inputPending = (): boolean => {
		probes[0] += 1;
		if (probes[0] == probe) throw new Error("probe: the checker threw");
		return false;
	};
}

function checkThatThrows(db: TransAmDb, path: string, probe: int32): string {
	throwAtProbe(db, probe);
	let message = "";
	try {
		dbTypeCheck(db, path);
	} catch (e) {
		message = (e as Error).message;
	}
	db.cancelCtx.inputPending = null;
	resetCancel(db.cancelCtx);
	return message;
}

test "a check that throws leaves no frame and no check in progress, and the next check matches a fresh one" {
	const db = createTransAmDb();
	const path = "/throwLeaf/leaf.ms";
	dbSetFileText(db, path, "const a = 1;\nconst b = a;\nexport const value: int32 = \"wrong\";\n");
	assert checkThatThrows(db, path, 1) == "probe: the checker threw";
	assert db.depStack.frames.length == 0;
	assert db.checkInProgress.size == 0;
	assert !dbCheckIsCurrent(db, path);
	const errors = dbTypeCheck(db, path).errors;
	assert errors.length == 1 && errors[0].message == "Type 'string' is not assignable to type 'int32'", `${errors.length}`;
}

test "an importer check that throws while it binds its import leaves both modules checkable" {
	const root = "/throwImporter";
	const db = cancelledBoundProject(root);
	assert checkThatThrows(db, `${root}/use.ms`, 2) == "probe: the checker threw";
	assert db.depStack.frames.length == 0;
	assert db.checkInProgress.size == 0;
	assert dbTypeCheck(db, `${root}/makers.ms`).errors.length == 0;
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, `${root}/use.ms`).errors) messages.push(e.message);
	assert messages.length == 0, messages.join("; ");
}

function headerChain(root: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/api.h`, HEADER_API);
	dbSetFileText(db, `${root}/main.ms`, HEADER_MAIN);
	dbSetFileText(db, `${root}/top.ms`, 'import { twice } from "./main";\nexport const four = twice();\n');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/main.ms`), getFileId(db.fileInput, `${root}/api.h`));
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/top.ms`), getFileId(db.fileInput, `${root}/main.ms`));
	dbTypeCheck(db, `${root}/main.ms`);
	dbTypeCheck(db, `${root}/top.ms`);
	return db;
}

function checksAfterHeaderEdit(db: TransAmDb, root: string, header: string): int32 {
	const before = db.cache.recomputed[TaQueryKind.TypeCheck as int32];
	dbSetFileText(db, `${root}/api.h`, header);
	dbTypeCheck(db, `${root}/main.ms`);
	dbTypeCheck(db, `${root}/top.ms`);
	return db.cache.recomputed[TaQueryKind.TypeCheck as int32] - before;
}

test "a header comment edit that leaves its module text equal rechecks none of its importers" {
	const root = "/headerComment";
	const db = headerChain(root);
	const apiText = dbPreprocess(db, `${root}/api.h`);
	assert checksAfterHeaderEdit(db, root, "// a comment\n" + HEADER_API) == 0;
	assert dbPreprocess(db, `${root}/api.h`) == apiText;
}

test "a header signature edit rechecks its importer and the module above it" {
	const root = "/headerSignature";
	const db = headerChain(root);
	assert checksAfterHeaderEdit(db, root, "int apiValue(int x, int y);") == 2;
}

import { writeFile, mkdir, removeAll } from "std/fs";
import { normalize } from "std/fs/path";
import { env } from "std/process";

function resolveTmpDir(name: string): string {
	const tmp = env.get("TMPDIR") != "" ? env.get("TMPDIR") : "/tmp";
	const dir = normalize(tmp + "/msc-transam-" + name + "-" + Math.floor(Math.random() * 1000000000));
	mkdir(dir);
	return physicalPath(dir);
}

test "an import resolves to its highest-priority candidate whether or not a lower one is loaded" {
	const dir = resolveTmpDir("priority");
	mkdir(dir + "/a");
	writeFile(dir + "/a.ms", "export const v = 1;");
	writeFile(dir + "/b.cms", "export const w = 1;");
	const db = createTransAmDb();
	dbSetFileText(db, dir + "/a/index.ms", "export const v = 2;");
	dbSetFileText(db, dir + "/b.ms", "export const w = 2;");
	const fromDirIndex = dbResolveImport(db, dir + "/use.ms", "./a");
	const fromLowerExtension = dbResolveImport(db, dir + "/use.ms", "./b");
	removeAll(dir);
	assert fromDirIndex == dir + "/a.ms", fromDirIndex;
	assert fromLowerExtension == dir + "/b.cms", fromLowerExtension;
}

test "a module created after an import found none is seen by its importer's next check" {
	const db = createTransAmDb();
	dbSetFileText(db, "/miss/a.ms", 'import { x } from "./b";\nexport const y = x;\n');
	assert dbTypeCheck(db, "/miss/a.ms").errors.length > 0;
	dbSetFileText(db, "/miss/b.ms", "export const x = 1;");
	dbRecordDepImports(db, "/miss/a.ms");
	const errors = dbTypeCheck(db, "/miss/a.ms").errors;
	assert errors.length == 0, errors[0].message;
}

test "a module created at a higher-priority path than the one an import resolved to is seen by its importer" {
	const db = createTransAmDb();
	dbSetFileText(db, "/prio/a/index.ms", "export const v: int32 = 1;");
	dbSetFileText(db, "/prio/use.ms", 'import { v } from "./a";\nexport const w: int32 = v;\n');
	dbRecordDepImports(db, "/prio/use.ms");
	assert dbTypeCheck(db, "/prio/use.ms").errors.length == 0;
	dbSetFileText(db, "/prio/a.ms", 'export const v: string = "s";');
	dbRecordDepImports(db, "/prio/use.ms");
	assert dbTypeCheck(db, "/prio/use.ms").errors.length > 0;
}

test "a companion source created after its header was translated changes the header's preprocessing" {
	const db = createTransAmDb();
	dbSetFileText(db, "/hc/api.h", HEADER_API);
	assert dbPreprocess(db, "/hc/api.h").indexOf("@compile") < 0;
	dbSetFileText(db, "/hc/api.c", "int apiValue(int x) { return x; }");
	assert dbPreprocess(db, "/hc/api.h").indexOf("@compile") >= 0;
}

function globalsDb(): TransAmDb {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/gl/g.ms", "export const gv: int32 = 1;");
	dbSetFileText(db, "/gl/use.ms", "export const u: int32 = 2;\n");
	return db;
}

test "a changed global import list drops the transformed and analyzed trees made under the old list" {
	const db = globalsDb();
	const transformed = dbTransform(db, "/gl/use.ms");
	const analyzed = dbAnalyze(db, "/gl/use.ms");
	assert dbSetGlobalImports(db, ["/gl/g.ms"]).length == 0;
	assert dbTransform(db, "/gl/use.ms") != transformed;
	assert dbAnalyze(db, "/gl/use.ms") != analyzed;
}

test "a changed global import list drops the bound-only units built under the old list" {
	const db = globalsDb();
	bindUncheckedModule(db, "/gl/use.ms");
	assert db.bound.has("/gl/use.ms");
	dbSetGlobalImports(db, ["/gl/g.ms"]);
	assert !boundInputsUnchanged(db, "/gl/use.ms");
}

test "a changed global import list drops the exports registered from checks made under the old list" {
	const db = globalsDb();
	dbTypeCheck(db, "/gl/use.ms");
	assert findModuleExports(db.exportRegistry, "/gl/use.ms") != null;
	dbSetGlobalImports(db, ["/gl/g.ms"]);
	assert findModuleExports(db.exportRegistry, "/gl/use.ms") == null;
}

function keepLowering(checked: Node, ctx: CheckerContext, arg: int32): Node {
	return checked;
}

function requestWhileCancelled(db: TransAmDb, path: string, query: int32): Node | null {
	db.cancelCtx.inputPending = () => true;
	const tree = query == 0 ? dbTransform(db, path) : query == 1 ? dbAnalyze(db, path) : dbLower(db, path, keepLowering, 0);
	db.cancelCtx.inputPending = null;
	resetCancel(db.cancelCtx);
	return tree;
}

test "a transform, analysis or lowering requested while its check is cancelled returns and stores nothing" {
	const kinds = [TaQueryKind.Transform, TaQueryKind.Analyze, TaQueryKind.Lower];
	for (let query = 0; query < 3; query += 1) {
		const db = createTransAmDb();
		const path = "/cx/a.ms";
		dbSetFileText(db, path, "export const a: int32 = 1;\nexport const b: int32 = a;\n");
		assert requestWhileCancelled(db, path, query) == null;
		assert !cacheContains(db.cache, createQueryKey(kinds[query], getFileId(db.fileInput, path)));
		assert !dbCheckIsCurrent(db, path);
	}
}

test "a transform requested after a cancelled one is made from a complete check" {
	const db = createTransAmDb();
	const path = "/cx/b.ms";
	dbSetFileText(db, path, "export const a: int32 = 1;\nexport const b: int32 = a;\n");
	requestWhileCancelled(db, path, 0);
	assert dbTransform(db, path) != null;
	assert dbTypeCheck(db, path).errors.length == 0;
	assert dbCheckIsCurrent(db, path);
}

test "a transform and an analysis parse the preprocessed text of a header the check read" {
	const db = createTransAmDb();
	dbSetFileText(db, "/hp/api.h", HEADER_API);
	assert dbTransform(db, "/hp/api.h") != null;
	assert dbAnalyze(db, "/hp/api.h") != null;
}

test "a transform and an analysis of a graph-bound header parse the text the loader translated" {
	const graph = headerGraph();
	const db = createTransAmDb();
	dbBindGraph(db, graph);
	assert dbTransform(db, "/g/api.h") != null;
	assert dbAnalyze(db, "/g/api.h") != null;
	assert dbAnalyze(db, "/g/main.ms") != null;
}

test "a check probes each absent candidate once and a resolution outside a check finds a file created since" {
	const dir = resolveTmpDir("absent");
	const db = createTransAmDb();
	dbSetFileText(db, dir + "/a.ms", "import { m } from \"./missing\";\nimport { n } from \"./missing\";\nexport const a: int32 = 1;\n");
	const candidates = resolveImportWithConfig("./missing", dir + "/a.ms", db.resolverConfig).length;
	dbTypeCheck(db, dir + "/a.ms");
	const inCheck = db.absent.diskProbes;
	assert dbResolveImport(db, dir + "/a.ms", "./missing") == "";
	const outside = db.absent.diskProbes - inCheck;
	writeFile(dir + "/missing.ms", "export const m: int32 = 3;\n");
	const created = dbResolveImport(db, dir + "/a.ms", "./missing");
	removeAll(dir);
	assert inCheck == candidates, `${inCheck} probes for ${candidates} candidates`;
	assert outside == candidates, `${outside} probes for ${candidates} candidates`;
	assert created == dir + "/missing.ms", created;
}

function resolveOnceDb(root: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/d.ms`, "export function d(): int32 {\n\treturn 2;\n}\n");
	dbSetFileText(db, `${root}/c.ms`, 'import { a } from "./a";\nexport function c(): int32 {\n\treturn a();\n}\n');
	dbSetFileText(db, `${root}/b.ms`, 'import { c } from "./c";\nexport function b(): int32 {\n\treturn c();\n}\n');
	dbSetFileText(db, `${root}/a.ms`, RESOLVE_ONCE_A);
	checkWithoutErrors(db, `${root}/a.ms`);
	return db;
}

const RESOLVE_ONCE_A = 'import { b } from "./b";\nimport { d } from "./d";\nexport function a(): int32 {\n\treturn 1;\n}\nconst x: int32 = b() + d();\n';

function resolutionsOfEdit(db: TransAmDb, root: string, text: string): int32 {
	dbSetFileText(db, `${root}/a.ms`, text);
	const before = db.absent.moduleResolutions;
	checkWithoutErrors(db, `${root}/a.ms`);
	return db.absent.moduleResolutions - before;
}

function checkWithoutErrors(db: TransAmDb, path: string): void {
	const errors = dbTypeCheck(db, path)!.errors;
	if (errors.length > 0) throw new Error(`${path}: ${errors[0].message}`);
}

test "a check after an edit resolves the imports of the edited module only, once whatever the number of binds that walk to it" {
	const root = "/resolveOnce";
	const db = resolveOnceDb(root);
	const edits = [RESOLVE_ONCE_A + "const zz: int32 = 5;\n", RESOLVE_ONCE_A + "const zz: int32 = 5;\n/* note */\n"];
	for (let i = 0; i < edits.length; i += 1) {
		const resolved = resolutionsOfEdit(db, root, edits[i]);
		assert resolved == 1, `edit ${i}: the imports of ${resolved} modules were resolved after an edit of one module of a cycle of 3 and a leaf`;
	}
}

test "an open that loads its imports from disk leaves the next edit resolving the imports of the edited module only" {
	const root = resolveTmpDir("firstEdit");
	try {
		writeFile(`${root}/d.ms`, "export function d(): int32 {\n\treturn 2;\n}\n");
		writeFile(`${root}/c.ms`, 'import { d } from "./d";\nexport function c(): int32 {\n\treturn d();\n}\n');
		writeFile(`${root}/b.ms`, 'import { c } from "./c";\nexport function b(): int32 {\n\treturn c();\n}\n');
		const main = 'import { b } from "./b";\nconst x: int32 = b();\n';
		const db = createTransAmDb();
		dbSetFileText(db, `${root}/a.ms`, main);
		checkWithoutErrors(db, `${root}/a.ms`);
		const first = resolutionsOfEdit(db, root, main + "// one\n");
		const second = resolutionsOfEdit(db, root, main + "// two\n");
		assert first == 1 && second == 1, `the first edit after the open resolved the imports of ${first} modules, the second of ${second}`;
	} finally {
		removeAll(root);
	}
}

test "a path no resolution probed gaining its first file resolves the imports of the edited module only" {
	const root = "/resolveFirstFile";
	const db = resolveOnceDb(root);
	dbSetFileText(db, `${root}/e.ms`, "export const e: int32 = 1;\n");
	const gained = resolutionsOfEdit(db, root, RESOLVE_ONCE_A + "const zz: int32 = 5;\n");
	assert gained == 1, `${gained} modules resolved after a file no import probed was created`;
}

test "a probed path gaining its file or a path losing its file resolves the imports of every module of the walk again" {
	const root = "/resolveAgain";
	const db = resolveOnceDb(root);
	dbSetFileText(db, `${root}/e.ms`, "export const e: int32 = 1;\n");
	dbSetFileText(db, `${root}/b.cms`, getFileText(db.fileInput, getFileId(db.fileInput, `${root}/b.ms`))!);
	const gained = resolutionsOfEdit(db, root, RESOLVE_ONCE_A + "const zz: int32 = 5;\n");
	dbRefreshExternalRead(db, `${root}/e.ms`);
	const lost = resolutionsOfEdit(db, root, RESOLVE_ONCE_A);
	assert gained == 5, `${gained} modules resolved after a file was created where an import probed (the walk's four and the new b.cms)`;
	assert lost == 5, `${lost} modules resolved after a file was removed`;
}

function cycleRoot(root: string, back: boolean): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/d.ms`, "export function d(): int32 {\n\treturn 2;\n}\n");
	dbSetFileText(db, `${root}/c.ms`, back ? 'import { a } from "./a";\nexport function c(): int32 {\n\treturn a();\n}\n' : "export function c(): int32 {\n\treturn 3;\n}\n");
	dbSetFileText(db, `${root}/b.ms`, 'import { c } from "./c";\nexport function b(): int32 {\n\treturn c();\n}\n');
	dbSetFileText(db, `${root}/a.ms`, CYCLE_ENTRY);
	return db;
}

const CYCLE_ENTRY = 'import { b } from "./b";\nimport { d } from "./d";\nexport function a(): int32 {\n\treturn 1;\n}\nconst x: int32 = b() + d();\n';

test "a read inside a check binds a module the check imports and not one outside its imports" {
	const root = "/readsOutside";
	const db = createTransAmDb();
	const dep = `${root}/dep.ms`;
	const lib = `${root}/lib.ms`;
	const main = `${root}/main.ms`;
	dbSetFileText(db, dep, "export function id<T>(x: T): T {\n\treturn x;\n}\n");
	dbSetFileText(db, lib, 'import { id } from "./dep";\nexport const k = id(1);\n');
	dbSetFileText(db, main, 'import { k } from "./lib";\nexport const m = k;\n');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, lib), getFileId(db.fileInput, dep));
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, main), getFileId(db.fileInput, lib));
	dbEnsureExportsRegistered(db, main, new HashSet<string>(), getCancelVersion(db.cancelCtx));
	enterCheckProbes(db.absent);
	db.checkInProgress.add(lib);
	const outer = enterChecking(db);
	makeModuleCurrent(db, main);
	const outside = db.bound.get(main) == null;
	makeModuleCurrent(db, dep);
	const imported = db.bound.get(dep) != null;
	leaveChecking(db, outer);
	db.checkInProgress.delete(lib);
	leaveCheckProbes(db.absent);
	assert outside, "the entry, which the module in check does not import, was bound by a read";
	assert imported, "the import the module in check reads was not bound";
}

test "a check binds an import only when it reads that module's context" {
	const root = "/readsOnly";
	const db = cycleRoot(root, true);
	assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
	assert db.cache.bound == 1, `${db.cache.bound} binds for a check of a cycle of 3 and a leaf that reads no other module's context`;
}

test "a chain of imports without a back edge binds nothing but the checked module" {
	const root = "/readsChain";
	const db = cycleRoot(root, false);
	assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
	assert db.cache.bound == 1, `${db.cache.bound} binds for a check of a chain that reads no other module's context`;
}

const COLD_A = 'import { B } from "./b";\nimport { D } from "./d";\nexport const ab: B = new B();\nexport const ad: D = new D();\n';
const COLD_FILES = [
	["a.ms", COLD_A],
	["b.ms", 'import { C } from "./c";\nexport class B {\n\tw: int32 = 2;\n}\nexport function mc(): C {\n\treturn new C();\n}\n'],
	["c.ms", 'import { ab } from "./a";\nexport class C {\n\tu: int32 = 3;\n}\nexport function cw(): int32 {\n\treturn ab.w;\n}\n'],
	["d.ms", "export class D {\n\tv: int32 = 1;\n}\n"],
	["r.ms", 'export { ab, ad } from "./a";\n'],
];
const COLD_READS = "const s: string = ab.w;\nconst t: string = ad.v;\n";
const COLD_ERRORS = "2: Type 'int32' is not assignable to type 'string'; 3: Type 'int32' is not assignable to type 'string'";

function checkWithImportsOnDisk(name: string, from: string): string[] {
	const dir = resolveTmpDir(name);
	for (const f of COLD_FILES) writeFile(`${dir}/${f[0]}`, f[1]);
	const db = createTransAmDb();
	dbSetFileText(db, `${dir}/e.ms`, `import { ab, ad } from "${from}";\n` + COLD_READS);
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, `${dir}/e.ms`).errors) messages.push(`${e.line}: ${e.message}`);
	removeAll(dir);
	return [`${db.cache.collected}`, messages.join("; ")];
}

test "a cold check of an import cycle with a leaf collects each module once and the module collected at the back edge once more" {
	const run = checkWithImportsOnDisk("coldCycle", "./a");
	assert run[1] == COLD_ERRORS, `the importer read placeholder types of the back edge's module: ${run[1]}`;
	assert run[0] == "5", `${run[0]} collections of a, b, c and d, a collected at the back edge`;
}

test "a cold check that reaches an import cycle through a re-export collects each module once and the module collected at the back edge once more" {
	const run = checkWithImportsOnDisk("coldReexport", "./r");
	assert run[1] == COLD_ERRORS, `the importer read placeholder types of the back edge's module: ${run[1]}`;
	assert run[0] == "6", `${run[0]} collections of r, a, b, c and d, a collected at the back edge`;
}

test "an import whose generic the checked module instantiates is bound and its sibling import is not" {
	const root = "/readsGeneric";
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/g.ms`, "export function id<T>(x: T): T {\n\treturn x;\n}\n");
	dbSetFileText(db, `${root}/h.ms`, "export function h(): int32 {\n\treturn 2;\n}\n");
	dbSetFileText(db, `${root}/a.ms`, 'import { id } from "./g";\nimport { h } from "./h";\nexport const x = id(1);\nexport const y: int32 = h();\n');
	assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
	assert db.bound.get(`${root}/g.ms`) != null, "the module whose generic was instantiated has no bound unit";
	assert db.bound.get(`${root}/h.ms`) == null, "an import nothing read was bound";
	assert db.cache.bound == 2, `${db.cache.bound}`;
}

test "the first comment edit after a check of a module in an import cycle binds and collects it once" {
	const root = "/cycFirst";
	const db = cycleRoot(root, true);
	assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
	const lines: string[] = [];
	for (const note of ["one", "two"]) {
		const bound = db.cache.bound;
		const collected = db.cache.collected;
		dbSetFileText(db, `${root}/a.ms`, CYCLE_ENTRY + "/" + `/ ${note}\n`);
		assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
		lines.push(`bound +${db.cache.bound - bound} collected +${db.cache.collected - collected}`);
	}
	assert lines.join(", ") == "bound +1 collected +1, bound +1 collected +1", lines.join(", ");
}

const WAITING_A = 'import { b } from "./b";\nexport function a(): int32 {\n\treturn 1;\n}\nconst x: int32 = b();\n';

function waitingCycle(root: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/z.ms`, 'import { a } from "./a";\nexport function z(): int32 {\n\treturn a();\n}\n');
	dbSetFileText(db, `${root}/c.ms`, 'import { b } from "./b";\nexport function c(): int32 {\n\treturn 3;\n}\nexport function cb(): int32 {\n\treturn b();\n}\n');
	dbSetFileText(db, `${root}/b.ms`, 'import { c } from "./c";\nimport { z } from "./z";\nexport function b(): int32 {\n\treturn c() + z();\n}\n');
	dbSetFileText(db, `${root}/a.ms`, WAITING_A);
	return db;
}

test "a comment edit of a module in an import cycle reads each module's surface once per surface stamp change to decide the cycle" {
	const root = "/waitingCycle";
	const db = waitingCycle(root);
	assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
	const lines: string[] = [];
	for (const note of ["one", "two"]) {
		const reads = db.exportStore.closureReads;
		const collected = db.cache.collected;
		dbSetFileText(db, `${root}/a.ms`, WAITING_A + "/" + `/ ${note}\n`);
		assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
		lines.push(`reads +${db.exportStore.closureReads - reads} collected +${db.cache.collected - collected}`);
	}
	assert lines.join(", ") == "reads +8 collected +1, reads +8 collected +1", `${lines.join(", ")}: the write and the collection of a move a stamp, so 8 reads for 4 modules`;
}

const CYCLE_HELPER = "import { thrice } from \"./deep\";\n\nexport function twice(n: int32): int32 { return n * 2; }\n\nexport function sixfold(n: int32): int32 { return thrice(twice(n)); }\n\nexport class Tag {\n\tlabel: string = \"tag\";\n}\n";
const CYCLE_GENERICS = "import { twice, sixfold, Tag } from \"./helper\";\nimport { useIt } from \"./b\";\n\nexport function apply<T>(v: int32, body: () => T): T {\n\tconst n = twice(v);\n\treturn body();\n}\n\nexport function applyTyped<T>(v: int32, body: () => T): string {\n\tconst tag = new Tag();\n\treturn `${twice(v) / 2}${tag.label}:${body()}`;\n}\n\nexport function applyDeep<T>(v: int32, body: () => T): string {\n\treturn `${body()} ${sixfold(v)}`;\n}\n\nexport function guarded<T>(body: () => T): T {\n\tconst before = twice(1);\n\ttry {\n\t\treturn body();\n\t} finally {\n\t\tsixfold(before);\n\t}\n}\n\nexport function run(): string { return useIt(); }\n";
const CYCLE_USER = "export function useIt(): string {\n\treturn `${apply<string>(3, (): string => \"ok\")} ${applyTyped<int32>(2, (): int32 => 7)} ${applyDeep<string>(1, (): string => \"deep\")} ${guarded((): string => \"inferred\")}`;\n}\n";

test "generics of a module in an import cycle instantiate in the module checked first, direct import" {
	const root = "/shapeDirect";
	const files = [
		[`${root}/deep.ms`, "export function thrice(n: int32): int32 { return n * 3; }\n"],
		[`${root}/helper.ms`, CYCLE_HELPER],
		[`${root}/a.ms`, CYCLE_GENERICS],
		[`${root}/b.ms`, 'import { apply, applyTyped, applyDeep, guarded } from "./a";\n\n' + CYCLE_USER],
	];
	assert checkLoadedInOrder(files, [`${root}/b.ms`]) == "";
}

test "generics of a module in an import cycle instantiate in the module checked first, re-exported by a third module" {
	const root = "/shapeReexport";
	const files = [
		[`${root}/deep.ms`, "export function thrice(n: int32): int32 { return n * 3; }\n"],
		[`${root}/helper.ms`, CYCLE_HELPER],
		[`${root}/a.ms`, CYCLE_GENERICS],
		[`${root}/mid.ms`, 'export { apply, applyTyped, applyDeep, guarded } from "./a";\n'],
		[`${root}/b.ms`, 'import { apply, applyTyped, applyDeep, guarded } from "./mid";\n\n' + CYCLE_USER],
	];
	assert checkLoadedInOrder(files, [`${root}/b.ms`]) == "";
}

test "a generic class method of an indirect import instantiates in the module checked first" {
	const root = "/shapeMethod";
	const files = [
		[`${root}/c.ms`, "export class Box<T> {\n\tv: T;\n\tconstructor(v: T) { this.v = v; }\n\tmap<U>(f: (x: T) => U): U { return f(this.v); }\n}\n"],
		[`${root}/mid.ms`, 'import { Box } from "./c";\n\nexport function make(): Box<int32> { return new Box<int32>(4); }\n'],
		[`${root}/b.ms`, 'import { make } from "./mid";\n\nexport function useIt(): string {\n\treturn make().map<string>((x: int32): string => `${x}`);\n}\n'],
	];
	assert checkLoadedInOrder(files, [`${root}/b.ms`]) == "";
}

test "an empty file on disk is a module an import resolves to" {
	const dir = resolveTmpDir("empty");
	writeFile(dir + "/empty.ms", "");
	const db = createTransAmDb();
	const resolved = dbResolveImport(db, dir + "/use.ms", "./empty");
	removeAll(dir);
	assert resolved == dir + "/empty.ms", resolved;
}

test "building the prelude registers no module exports" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbEnsurePrelude(db);
	const prelude = db.preludeCtx;
	assert prelude != null;
	assert db.exportRegistry.entries.length == 0;
	dbEnsurePrelude(db);
	assert db.preludeCtx == prelude;
}

function checkLoadedInOrder(files: string[][], order: string[]): string {
	const db = createTransAmDb();
	for (const file of files) dbSetFileText(db, file[0], file[1]);
	return checkInOrder(db, order, true);
}

function checkInOrder(db: TransAmDb, order: string[], withErrors: boolean): string {
	const failures: string[] = [];
	for (const path of order) {
		const ctx = dbTypeCheck(db, path);
		if (ctx == null) return `${path}: no check`;
		if (withErrors) for (const e of ctx.errors) failures.push(`${path}: ${e.message}`);
		try {
			ifaceDigest(ctx);
		} catch (e) {
			failures.push(`${path}: ${(e as Error).message}`);
		}
	}
	return failures.join("; ");
}

function loadedChain(root: string, decl: string, name: string): string[][] {
	return [
		[`${root}/types.ms`, decl],
		[`${root}/mid.ms`, `import { ${name} } from "./types";\nexport { ${name} } from "./types";\n`],
		[`${root}/facade.ms`, `export { ${name} } from "./mid";\n`],
	];
}

const EXT_DECL = 'export function asStr(this v: int32, def: string = ""): string {\n\treturn def;\n}\n';
const CLASS_DECL = "export class Cell {\n\tv: int32;\n\tconstructor(v: int32) {\n\t\tthis.v = v;\n\t}\n}\n";

test "a loaded module that imports an extension function and re-exports it, checked before its re-exporter, exports the declaration" {
	const failure = checkLoadedInOrder(loadedChain("/loadedExt", EXT_DECL, "asStr"), ["/loadedExt/mid.ms", "/loadedExt/facade.ms"]);
	assert failure == "", failure;
}

test "a loaded module that imports a class and re-exports it, checked before its re-exporter, exports the declaration" {
	const failure = checkLoadedInOrder(loadedChain("/loadedClass", CLASS_DECL, "Cell"), ["/loadedClass/mid.ms", "/loadedClass/facade.ms"]);
	assert failure == "", failure;
}

function checkStdInOrder(names: string[], withErrors: boolean = false): string {
	const db = createTransAmDb();
	const std = resolveRuntimeDir() + "/std";
	dbSetStdPath(db, std);
	dbEnsurePrelude(db);
	const order: string[] = [];
	for (const name of names) {
		const text = readStdFile(`${std}/${name}`);
		if (!text.ok) return `${name}: unreadable`;
		dbSetFileText(db, `${std}/${name}`, text.value);
		order.push(`${std}/${name}`);
	}
	return checkInOrder(db, order, withErrors);
}

test "a loaded std module that re-exports an imported extension function, checked before the facade over it, gives the facade an interface" {
	const failure = checkStdInOrder(["serialize/json/accessors.ms", "core/json/index.ms"]);
	assert failure == "", failure;
}

test "a loaded std module binds the @compilerFunc exports it imports from a module only registered" {
	const failure = checkStdInOrder(["serialize/json/accessors.ms"], true);
	assert failure == "", failure;
}

test "a loaded module binds an intrinsically decorated export of a module only registered" {
	const db = createTransAmDb();
	dbSetFileText(db, "/intrinsicDep/dep.ms", '@throws\nexport function f(): int32 {\n\tthrow new Error("x");\n}\n');
	dbSetFileText(db, "/intrinsicDep/use.ms", 'import { f } from "./dep";\nexport function g(): int32 {\n\ttry {\n\t\treturn f();\n\t} catch (e) {\n\t\treturn 0;\n\t}\n}\n');
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, "/intrinsicDep/use.ms").errors) messages.push(e.message);
	assert messages.length == 0, messages.join("; ");
}

const KEEP_DECORATOR = 'import { Node } from "std/meta";\nexport function keep(value: Node, context: unknown): Node {\n\treturn value;\n}\n';

function userDecoratedImportErrors(root: string, dep: string, use: string): string {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, `${root}/keep.ms`, KEEP_DECORATOR);
	dbSetFileText(db, `${root}/dep.ms`, dep);
	dbSetFileText(db, `${root}/use.ms`, use);
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, `${root}/use.ms`).errors) messages.push(e.message);
	return messages.join("; ");
}

test "a loaded module binds a user-decorated function export of a module only registered" {
	const dep = 'import { keep } from "./keep";\n@keep\nexport function f(): int32 {\n\treturn 1;\n}\n';
	const failure = userDecoratedImportErrors("/userDecoFn", dep, 'import { f } from "./dep";\nexport const v: int32 = f();\n');
	assert failure == "", failure;
}

test "a loaded module binds a user-decorated class export of a module only registered" {
	const dep = 'import { keep } from "./keep";\n@keep\nexport class C {\n\tv: int32 = 1;\n}\n';
	const failure = userDecoratedImportErrors("/userDecoClass", dep, 'import { C } from "./dep";\nexport const v: int32 = new C().v;\n');
	assert failure == "", failure;
}

// ===== Early cutoff of bound units =====

const EARLY_LEAF = "export class Box {\n\tv: int32 = 1;\n\tget(): int32 {\n\t\treturn this.v;\n\t}\n}\nexport function id(a: int32): int32 {\n\treturn a;\n}\nexport function num(): int32 {\n\treturn 1;\n}\nexport function g() {\n\treturn 1;\n}\n";
const EARLY_MID = 'import { Box, id, num, g } from "./leaf";\nexport function make(): Box {\n\treturn new Box();\n}\nexport function twice(a: int32): int32 {\n\treturn id(a) * 2;\n}\nexport const numRef = num;\nexport const gv = g();\n';
const EARLY_TOP = 'import { make, twice, numRef, gv } from "./mid";\nimport { Box, g } from "./leaf";\nconst b: Box = make();\nconst n: int32 = b.v;\nconst s: string = twice(1);\nconst m: int32 = numRef();\nconst k: int32 = g();\nconst kv: int32 = gv;\n';

function earlyDb(root: string, leaf: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/leaf.ms`, leaf);
	dbSetFileText(db, `${root}/mid.ms`, EARLY_MID);
	dbSetFileText(db, `${root}/top.ms`, EARLY_TOP);
	const leafId = getFileId(db.fileInput, `${root}/leaf.ms`);
	const midId = getFileId(db.fileInput, `${root}/mid.ms`);
	const topId = getFileId(db.fileInput, `${root}/top.ms`);
	recordModuleImport(db.moduleDeps, midId, leafId);
	recordModuleImport(db.moduleDeps, topId, midId);
	recordModuleImport(db.moduleDeps, topId, leafId);
	return db;
}

function earlyMessages(db: TransAmDb, root: string): string {
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, `${root}/top.ms`).errors) messages.push(`${e.line}: ${e.message}`);
	return messages.join("; ");
}

// What a db that never saw the previous leaf answers: the answer an edited db must give.
function earlyFreshMessages(root: string, leaf: string): string {
	return earlyMessages(earlyDb(root, leaf), root);
}

function earlyEdited(root: string, edited: string): string[] {
	const db = earlyDb(root, EARLY_LEAF);
	const before = earlyMessages(db, root);
	const bound = db.cache.bound;
	const collected = db.cache.collected;
	dbSetFileText(db, `${root}/leaf.ms`, edited);
	const after = earlyMessages(db, root);
	return [before, after, earlyFreshMessages(`${root}Fresh`, edited), `${db.cache.bound - bound}`, `${db.cache.collected - collected}`];
}

test "a comment or whitespace edit of an imported module rebinds no importer and answers as a fresh db" {
	const edits = [
		"// head\n" + EARLY_LEAF,
		"\n\n" + EARLY_LEAF.replace("return a;", "return   a; /* inner */"),
	];
	for (let i = 0; i < edits.length; i += 1) {
		const run = earlyEdited(`/earlyKeep${i}`, edits[i]);
		assert run[0] != "", "the project has an error to keep";
		assert run[1] == run[0] && run[1] == run[2], `${run[0]} | ${run[1]} | ${run[2]}`;
		assert run[3] == "2", `edit ${i} rebound ${run[3]} modules, the checked top and the edited leaf are two`;
		assert run[4] == "1", `edit ${i} collected ${run[4]} modules`;
	}
}

test "a check digests the tree of no module it imports, only its own" {
	const root = "/earlyUndigested";
	const db = earlyDb(root, EARLY_LEAF);
	assert earlyMessages(db, root) != "";
	const texts = db.exportStore.implTexts;
	assert texts.size == 1 && texts.has(getFileId(db.fileInput, `${root}/top.ms`)), `${texts.size} modules digested`;
}

test "a body edit of an imported module answers as a fresh db" {
	const edits = [
		EARLY_LEAF.replace("return a;", "return a + 0;"),
		EARLY_LEAF.replace("return this.v;", "return this.v + 0;"),
	];
	for (let i = 0; i < edits.length; i += 1) {
		const run = earlyEdited(`/earlyBody${i}`, edits[i]);
		assert run[1] == run[0] && run[1] == run[2], `${run[0]} | ${run[1]} | ${run[2]}`;
	}
}

test "an exported body edit that changes an inferred type reaches the importers a bind reused" {
	const root = "/earlyInferred";
	const run = earlyEdited(root, EARLY_LEAF.replace("export function g() {\n\treturn 1;", 'export function g() {\n\treturn "s";'));
	assert run[1] == run[2], `${run[1]} | ${run[2]}`;
	assert run[1].indexOf("string") >= 0 && run[1] != run[0], run[1];
}

test "a signature edit of an imported module reaches the checked module through the module between" {
	const edits = [
		EARLY_LEAF.replace("v: int32 = 1;", 'v: string = "";'),
		EARLY_LEAF.replace("export function num(): int32 {\n\treturn 1;", 'export function num(): string {\n\treturn "";'),
	];
	for (let i = 0; i < edits.length; i += 1) {
		const run = earlyEdited(`/earlySignature${i}`, edits[i]);
		assert run[1] == run[2], `${run[1]} | ${run[2]}`;
		assert run[1] != run[0], `edit ${i}: ${run[1]}`;
		assert run[3] != "0" && run[3] != "1", `edit ${i} rebound ${run[3]} modules`;
	}
}

test "a class keeps its identity across an edit of its module, so no Box is not a Box" {
	const edits = [
		"// head\n" + EARLY_LEAF,
		EARLY_LEAF.replace("return this.v;", "return this.v + 0;"),
		EARLY_LEAF.replace("v: int32 = 1;", "v: int32 = 1;\n\tw: int32 = 2;"),
	];
	for (let i = 0; i < edits.length; i += 1) {
		const run = earlyEdited(`/earlyIdentity${i}`, edits[i]);
		assert run[1].indexOf("not a Box") < 0 && run[1].indexOf("is not a class") < 0, run[1];
		assert run[1] == run[2], `${run[1]} | ${run[2]}`;
	}
}

test "a registered entry whose import's surface changed is collected again, a current one is served as held" {
	const root = "/ensureStale";
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/leaf.ms`, "export type T = int32;\n");
	dbSetFileText(db, `${root}/mid.ms`, 'import { T } from "./leaf";\nexport const x: T = 1;\n');
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/mid.ms`), getFileId(db.fileInput, `${root}/leaf.ms`));
	dbEnsureModuleExports(db, `${root}/mid.ms`);
	const first = findExportedSymbol(db.exportRegistry, `${root}/mid.ms`, "x").sym.symbolType.kind as int32;
	const held = db.cache.collected;
	dbEnsureModuleExports(db, `${root}/mid.ms`);
	assert db.cache.collected == held, `${db.cache.collected - held} collections of a current entry`;
	dbSetFileText(db, `${root}/leaf.ms`, "export type T = string;\n");
	dbEnsureModuleExports(db, `${root}/mid.ms`);
	const second = findExportedSymbol(db.exportRegistry, `${root}/mid.ms`, "x").sym.symbolType.kind as int32;
	assert first != second, `${first} | ${second}`;
	dbSetFileText(db, `${root}/leaf.ms`, "// head\nexport type T = string;\n");
	const kept = db.cache.collected;
	dbEnsureModuleExports(db, `${root}/mid.ms`);
	assert db.cache.collected - kept == 1, `${db.cache.collected - kept} collections after a comment edit`;
}

test "a registered entry stays held after an unrelated file is written, over an import chain of any depth" {
	for (let depth = 1; depth <= 2; depth += 1) {
		const root = `/ensureHeld${depth}`;
		const db = createTransAmDb();
		dbSetFileText(db, `${root}/m0.ms`, "export type T = int32;\n");
		for (let i = 1; i <= depth; i += 1) {
			dbSetFileText(db, `${root}/m${i}.ms`, `import { T } from "./m${i - 1}";\nexport const x${i}: T = 1;\n`);
			recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/m${i}.ms`), getFileId(db.fileInput, `${root}/m${i - 1}.ms`));
		}
		const top = `${root}/m${depth}.ms`;
		dbEnsureModuleExports(db, top);
		dbSetFileText(db, `${root}/other.ms`, "export const o = 1;\n");
		const held = db.cache.collected;
		dbEnsureModuleExports(db, top);
		assert db.cache.collected == held, `${db.cache.collected - held} collections of a current entry at depth ${depth}`;
	}
}

const CONSUMED_LEAF = "export function g() {\n\treturn 1;\n}\nexport function h(): int32 {\n\treturn 2;\n}\n";
const CONSUMED_MID = 'import { g } from "./leaf";\nimport { Tag } from "./top";\nexport const gv = g();\nexport function tag(t: Tag): int32 {\n\treturn t.n;\n}\n';
const CONSUMED_TOP = 'import { gv, tag } from "./mid";\nimport { qv } from "./q";\nimport { h } from "./leaf";\nexport class Tag {\n\tn: int32 = 1;\n}\nconst k: int32 = gv;\nconst kq: int32 = qv;\nconst kh: int32 = h();\nconst kt: int32 = tag(new Tag());\n';

function consumedDb(root: string, leaf: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/leaf.ms`, leaf);
	dbSetFileText(db, `${root}/mid.ms`, CONSUMED_MID);
	dbSetFileText(db, `${root}/q.ms`, 'import { gv } from "./mid";\nexport const qv = gv;\n');
	dbSetFileText(db, `${root}/top.ms`, CONSUMED_TOP);
	return db;
}

function consumedMessages(db: TransAmDb, root: string): string {
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, `${root}/top.ms`).errors) messages.push(`${e.line}: ${e.message}`);
	return messages.join("; ");
}

test "a type inferred from a body and read already typed by another module's binding reaches that binding's reader when the body changes" {
	const root = "/consumedTyped";
	const db = consumedDb(root, CONSUMED_LEAF);
	assert consumedMessages(db, root).indexOf("string") < 0;
	const edited = CONSUMED_LEAF.replace("return 1;", 'return "s";');
	dbSetFileText(db, `${root}/leaf.ms`, edited);
	const after = consumedMessages(db, root);
	const fresh = consumedMessages(consumedDb(`${root}Fresh`, edited), `${root}Fresh`);
	assert after == fresh, `${after} | ${fresh}`;
	assert after.indexOf("8: Type 'string' is not assignable to type 'int32'") >= 0, after;
	const collected = db.cache.collected;
	dbSetFileText(db, `${root}/top.ms`, CONSUMED_TOP + "const kp: int32 = 4;\n");
	assert consumedMessages(db, root) == after;
	assert db.cache.collected - collected == 1, `${db.cache.collected - collected} collections after a private edit of the checked module, which no module consumed`;
}

test "a private declaration edit in an import cycle collects the edited module, an export added collects the cycle" {
	const root = "/surfaceCycle";
	const db = cycleRoot(root, true);
	assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
	const lines: string[] = [];
	for (const added of ["const zp: int32 = 7;\n", "export function az(): int32 {\n\treturn 9;\n}\n"]) {
		const collected = db.cache.collected;
		dbSetFileText(db, `${root}/a.ms`, CYCLE_ENTRY + added);
		assert dbTypeCheck(db, `${root}/a.ms`).errors.length == 0;
		lines.push(`collected +${db.cache.collected - collected}`);
	}
	assert lines.join(", ") == "collected +1, collected +3", lines.join(", ");
}

const DECIDED_TWICE_A = 'import { xv } from "./x";\nexport function a(): int32 {\n\treturn 1;\n}\nconst k: int32 = xv;\n';

function decidedTwiceDb(root: string, a: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/y.ms`, 'import { xv } from "./x";\nexport const yv: int32 = 3;\nexport function yx(): int32 {\n\treturn xv;\n}\n');
	dbSetFileText(db, `${root}/x.ms`, 'import { yv } from "./y";\nimport { a } from "./a";\nexport const xv: int32 = 2;\nexport function xa(): int32 {\n\treturn a() + yv;\n}\n');
	dbSetFileText(db, `${root}/a.ms`, a);
	return db;
}

function decidedTwiceMessages(db: TransAmDb, root: string): string {
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, `${root}/a.ms`).errors) messages.push(`${e.line}: ${e.message}`);
	return messages.join("; ");
}

test "a module of a cycle kept inside its own walk before the edited module moved its surface is collected again and keeps its exports" {
	const root = "/decidedTwice";
	const db = decidedTwiceDb(root, DECIDED_TWICE_A);
	assert decidedTwiceMessages(db, root) == "";
	const edited = DECIDED_TWICE_A + "export function az(): int32 {\n\treturn 9;\n}\n";
	dbSetFileText(db, `${root}/a.ms`, edited);
	const after = decidedTwiceMessages(db, root);
	assert after == decidedTwiceMessages(decidedTwiceDb(`${root}Fresh`, edited), `${root}Fresh`) && after == "", after;
	assert findModuleExports(db.exportRegistry, `${root}/x.ms`) != null, "the cycle member lost its registered exports";
}

const CYCLE_A = 'import { B, hb } from "./b";\nexport class A {\n\tv: int32 = 1;\n}\nexport function mk(): B {\n\treturn new B();\n}\nexport const av = hb();\n';
const CYCLE_B = 'import { A } from "./a";\nexport class B {\n\tw: int32 = 2;\n}\nexport function mkA(): A {\n\treturn new A();\n}\nexport function hb() {\n\treturn 1;\n}\n';
const CYCLE_C = 'import { av, A, mk } from "./a";\nconst k: int32 = av;\nconst a: A = new A();\nconst b = mk();\nconst e: string = b.w;\n';

function cycleDb(root: string, b: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, `${root}/a.ms`, CYCLE_A);
	dbSetFileText(db, `${root}/b.ms`, b);
	dbSetFileText(db, `${root}/c.ms`, CYCLE_C);
	const a = getFileId(db.fileInput, `${root}/a.ms`);
	const bId = getFileId(db.fileInput, `${root}/b.ms`);
	const c = getFileId(db.fileInput, `${root}/c.ms`);
	recordModuleImport(db.moduleDeps, a, bId);
	recordModuleImport(db.moduleDeps, bId, a);
	recordModuleImport(db.moduleDeps, c, a);
	return db;
}

function cycleMessages(db: TransAmDb, root: string): string {
	const messages: string[] = [];
	for (const e of dbTypeCheck(db, `${root}/c.ms`).errors) messages.push(`${e.line}: ${e.message}`);
	return messages.join("; ");
}

test "an edit of a module in an import cycle answers as a fresh db" {
	const edits = [
		["comment", "// head\n" + CYCLE_B, false],
		["body", CYCLE_B.replace("return 1;", 'return "s";'), true],
	];
	for (const edit of edits) {
		const root = `/cycle${edit[0]}`;
		const db = cycleDb(root, CYCLE_B);
		const before = cycleMessages(db, root);
		assert before != "", "the project has an error to keep";
		dbSetFileText(db, `${root}/b.ms`, edit[1] as string);
		const after = cycleMessages(db, root);
		const fresh = cycleMessages(cycleDb(`${root}Fresh`, edit[1] as string), `${root}Fresh`);
		assert after == fresh, `${edit[0]}: ${after} | ${fresh}`;
		assert (after != before) == (edit[2] as boolean), `${edit[0]}: ${before} | ${after}`;
	}
}

import { createDefineTable, initDefines } from "../defines";

function firstStmtOf(db: TransAmDb, path: string): NodeKind {
	const program = dbParse(db, path);
	if (program == null) throw new Error(`no parse of ${path}`);
	return (program.data as ProgramData).programStmts[0].kind;
}

test "a graph module the db parses again is read as a build of the graph's backend, not of the config's defines" {
	const source = "when (c) { function onC(): void {} } else { const notC = 1; }";
	const onC = createDefineTable();
	initDefines(onC, "c", "linux", "x86_64", "drc", 0);
	for (const backend of [Backend.Raiser, Backend.JS]) {
		const db = createTransAmDb();
		const config = createDefaultConfig(backend, "");
		config.defines = onC;
		dbSetResolverConfig(db, config);
		const graph = createModuleGraph();
		const seeded = createModule("/seeded/m.ms");
		seeded.rawSource = source;
		seeded.source = source;
		addModule(graph, seeded);
		graph.loadOrder.push(seeded.path);
		dbBindGraph(db, graph);
		assert firstStmtOf(db, "/seeded/m.ms") == NodeKind.VariableDecl, "a seeded module parsed with the C branch";
		dbSetFileText(db, "/edited/m.ms", source);
		assert firstStmtOf(db, "/edited/m.ms") == NodeKind.FunctionDecl, "a file outside the graph keeps the config's defines";
	}
}

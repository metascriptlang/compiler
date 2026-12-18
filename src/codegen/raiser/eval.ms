// Raiser eval — Full pipeline: parse → check → transform → codegen → execute
// Separate file to avoid import graph contamination in rgen.ms tests.


import { Node, Symbol, SymbolKind, SymbolFlag, SymbolState, Type, createNode, NodeKind, ProgramData, FunctionDeclData, ClassDeclData, MethodDeclData, ExportDeclData, DecoratedDeclData, CallExprData, makeLoc, BuiltinKind, TypeKind } from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { forEachChild } from "../../ast/visitor";
import { parseSource } from "../../parser/statements/validation";
import { definesForBackend } from "../../parser/context";
import { checkProgram, checkProgramOnPrelude, preludeBuilding, standalonePreludeCtx, checkProgramWithRegistry, checkProgramWithRegistryCancellable, buildPreludeContext, loadPreludeStdModule, registerSeedSymbols, clearSeedSymbols } from "../../checker/checkPass";
import { stdPathOf, DispatchRegistry, DispatchReadSink, createDispatchRegistry, dispatchRegistryVersion, dispatchFamilyMembers, installDispatchObserver, installDispatchReadSink, dispatchRecordMethod, dispatchDeclaredEntry, forgetDispatchOfModule, placeDispatchOfModule, CheckerContext, CheckerError, CancelCtx, ExtensionMethod, Severity, addError, setEngineCheckMode, declareReplica, forgetReplica, isPreludeExport, stdSymbol, extensionsOf, getExtReceiverType, getStaticExtTypeName, extractGenericNames, findAllExtensionsByName } from "../../checker/context";
import { sameType } from "../../checker/compat";
import { withDuVariantsApart, typeDisplayName, createUnifyBindings, unifyType, heldForProcess, createStruct, createRef, createFunction, stringType } from "../../checker/types";
import { lookupSymbol, isMetaBuiltin, makeSymbol } from "../../checker/symbol";
import { layoutOf, slotKindsOf } from "./valueCopy";
import { metaNodeModulePath, isMetaNodeSym } from "../../compiler/meta/nodeSym";
import { createCompState } from "./context";
import { findModule } from "../../module/graph";
import { installedStdPath } from "../../utils/path";
import { exists } from "std/fs";
import { platform } from "std/process";
import { writeToolchainLine } from "../../compiler/diagnosticSink";
import { CheckedDecl, swapCheckedDecls, restoreCheckedDecls } from "../../transform/context";

import { RaiserValueKind, RaiserValue, RaiserObjectHeap, heapObjectFieldCount, heapObjectFieldNameAt, heapObjectGetField, heapObjectGetString, heapStringText, heapStringLive, heapBoxLive, stringHandleRc, heapSeqHandles, heapObjectCellHandles, heapArrayIsView, heapArrayClass, raiserToFloat, raiserToBool, heapArrayLen, heapArrayGet, RaiserConst, raiserInt, raiserFloat, raiserNil, RaiserClassType, seqCellOf } from "../../raiser/value";
import { seqWidth } from "../../raiser/vmSeq";
import { unboxFloat } from "../../raiser/marshal";
import { RaiserInstruction, raiserABC, RaiserOpcode, RaiserRegClass, getSignedAx, branchOffset, regClassLetter, carriesSlot, ElemWidth } from "../../raiser/bytecode";
import { disasmFunc, opName } from "../../raiser/disasm";
import { RaiserContext, createContext, load, execute } from "../../raiser/context";
import { ModuleGraph, createModuleGraph } from "../../module/graph";
import { RaiserVM, HostCall, execModule, execLoop, createVM, vmReleaseHeaps, vmDumpStack, storeInPlaceHostIn, hostArgInt, hostArgFloat, hostReturnInt, hostReturnFloat, hostReturnNull } from "../../raiser/vm";
import { storeHostIn, HostCapability, HostRoutines } from "../../raiser/hostRegistry";
import { RaiserModule, RaiserFunction, createRaiserModule, createRaiserFunction, makeTestModule } from "../../raiser/module";
import { RaiserFuncMap, createFuncMap, isRoutineSym, constructorKey, takeRaiserCompileErrors, queueRaiserCompileError } from "./context";
import { ctorBodiesOf, isCtorSignature } from "../../checker/ctorRoutine";
import { stdModuleName } from "../../module/tiers";
import { moduleScopeNamed, enclosingScopeNamed, NamedSymbol, makeSymbolState, globalScope } from "../../checker/symbol";
import { metaTypeSeeds, isMetaSeedName, seedsComplete } from "../../compiler/meta/stdTags";
import { cloneNodeForCheck, cloneNodeKeepSem } from "../../monomorphize/clone";
import { lookupModuleCtx, moduleCtxInCheck, preludeModuleCtx, preludeBodyCtx, registerEngineBodyCtxFn, instanceArgsOf, instanceParamsOf, instantiateGenericFunction, instantiateClassConstructor, instanceCtorBody } from "../../checker/instantiate";
import { boundModuleCtx } from "../../checker/checkerCallbacks";
import { synthToken, heapHandles, holdMetaHandles, metaHandlesOf } from "../../compiler/meta/bridge";
import { generateRaiser, generateRaiserProject, RaiserModuleInput, appendProgramToImage, lowerForRaiser, underLiftedOps, unwrapToFuncDecl } from "./rgen";
import { CallInlining } from "../../transform/lowering/iterInline";
import { LiftedOpsState, freshLiftedOps } from "../../transform/lowering/destructorLifting";
import { hasHostCallback, unservedCallReason } from "./expressions";
import { getComptimeOuterCtx, keepingComptimeOuter, setOuterProgramForComptime, clearOuterCheckContext, registerMacroEngineCompiler, EngineMacroResult, callComptimeHelperPreparer, callHelperBindSymBaker, registerEngineStdSymbol, enterEngineCompile, leaveEngineCompile, engineCompiling, registerEngineHolds, registerModuleRecheck } from "../../compiler/meta/callbacks";
import { compileHostRoutines, loadCompileHosts } from "../../compiler/meta/hostTable";
import { registerTypeQueryHostFns } from "../../compiler/meta/typeQuery";
import { callWithComptimeHostPolicy, observeComptimeRuns } from "../../compiler/meta/hostPolicy";
import { recordBodyRead, installBodyReadSink } from "../../checker/bodyReads";
import { unwrapDecl } from "../../checker/visibility";
import { DefineTable, createDefineTable } from "../../compiler/defines";

// --- Full Pipeline API ---

export function evalSourceFull(code: string): RaiserContext {
	const parseResult = parseSource(code, createDefineTable());
	if (!parseResult.ok) return createContext(null);
	return evalASTFull(parseResult.value, compileHostRoutines(null));
}

// --- AST-based eval (no parsing step) ---
// Used by @comptime evaluation — takes a pre-built Program node.
//
// Spike 2: if the outer compile pipeline set the multi-module context
// (registry + graph + module + prelude), reuse it via checkProgramWithRegistry
// so cross-module imports inside the @comptime body resolve. Otherwise fall
// back to a single-file check (used by direct tests); while the shared prelude is being built,
// a @comptime block in a std module it loads checks on the Raiser prelude instead of requesting the prelude it belongs to.

// Macros always execute in the Raiser VM, so their std (string/array) methods must
// resolve to the .rms prelude (extern → host functions) regardless of the build
// target. The build target's prelude (e.g. .jms's pure-MS startsWith via asBytes)
// does not run in the VM. Cached — built once per process.
class RaiserPrelude {
	ctx: CheckerContext | null = null;   // null while it is being built
	ownSyms: HashSet<Symbol> | null = null;
	moduleSyms: HashSet<Symbol> | null = null;
	tiersTried: HashSet<string> = new HashSet<string>();
}

let _raiserPrelude: RaiserPrelude | null = null;

function buildingRaiserPrelude(): boolean {
	return _raiserPrelude != null && _raiserPrelude!.ctx == null;
}

function raiserPrelude(): RaiserPrelude {
	raiserPreludeCtx();
	return _raiserPrelude!;
}

function engineDefines(): DefineTable {
	const outer = getComptimeOuterCtx();
	return definesForBackend(outer != null && outer.preludeCtx != null ? outer.preludeCtx.defines : createDefineTable(), "raiser");
}

function engineStdPath(): string {
	const outer = getComptimeOuterCtx();
	const compiling = outer != null && outer.preludeCtx != null ? outer.preludeCtx.stdRoot : "";
	return compiling != "" ? compiling : installedStdPath();
}

function raiserPreludeCtx(): CheckerContext {
	if (_raiserPrelude == null || _raiserPrelude!.ctx == null) {
		if (_raiserPrelude != null) throw new Error("internal: a @comptime block in a module the Raiser prelude loads asked for the Raiser prelude while it was being built");
		const stdPath = engineStdPath();
		const building = new RaiserPrelude();
		_raiserPrelude = building;
		defer {
			if (building.ctx == null) _raiserPrelude = null;
		}
		building.ctx = heldForProcess((): CheckerContext => keepingComptimeOuter((): CheckerContext => underLiftedOps(_engine != null ? _engine.lifted : freshLiftedOps(), (): CheckerContext => withDuVariantsApart((): CheckerContext => buildPreludeContext(stdPath, engineDefines(), ".rms")))));
	}
	return _raiserPrelude!.ctx!;
}

interface EngineLowering {
	program: Node;
	errors: CheckerError[];
	guardFail: RaiserModuleInput;
}

// Check + lower over a synthetic Program, ready for
// bytecode generation. Runs the inner pipeline destructively, so the caller must
// pass a Program whose real-module decls are CLONED (never the canonical nodes).
function transformForEngine(program: Node, lifted: LiftedOpsState, dispatchRegistry: DispatchRegistry, routines: HostRoutines): EngineLowering {
	registerTypeQueryHostFns(routines);
	const outer = getComptimeOuterCtx();
	const hasFullOuterCtx = outer != null
		&& outer.registry != null
		&& outer.graph != null
		&& outer.module != null
		&& outer.preludeCtx != null;
	const prevEngineMode = setEngineCheckMode(true);
	defer setEngineCheckMode(prevEngineMode);
	return keepingComptimeOuter((): EngineLowering => {
		const checkerCtx = underLiftedOps(lifted, (): CheckerContext => hasFullOuterCtx
			? checkProgramWithRegistry(program, outer.registry, outer.graph, outer.module, raiserPreludeCtx())
			: checkProgramOnPrelude(program, preludeBuilding() ? raiserPreludeCtx() : standalonePreludeCtx(".cms", engineStdPath()), dispatchRegistry));
		if (checkerCtx.dispatchRegistry != dispatchRegistry) throw new Error("internal: engine checker and emitter have different dispatch owners");
		keepEngineInstances(checkerCtx);
		const transformed = readingEngineFamilies(dispatchRegistry, (): Node => lowerForRaiser(program, checkerCtx, lifted, new CallInlining([], routines)));
		keepEngineNodes(checkerCtx, transformed);
		return { program: transformed, errors: checkerCtx.errors, guardFail: guardFailModule(checkerCtx, lifted, routines) };
	});
}

// A prelude routine was checked once, in the prelude; the engine lowers that checked body
// as it stands, so its clone keeps the types and symbols the check gave it.
function transformCheckedForEngine(program: Node, bodyCtx: CheckerContext): Node {
	const routines = _engine.funcMap.routines!;
	registerTypeQueryHostFns(routines);
	const transformed = readingEngineFamilies(bodyCtx.dispatchRegistry, (): Node => lowerForRaiser(program, bodyCtx, _engine.lifted, new CallInlining([], routines)));
	if (_engine != null) _engine.kept.push(transformed);
	return transformed;
}

function isCheckedRoutineDecl(decl: Node): boolean {
	if (decl.nodeType == null) return false;
	return decl.kind == NodeKind.ClassDecl || (decl.kind == NodeKind.FunctionDecl && decl.paramSyms != null);
}

function compileCheckedBodyIntoEngine(sym: Symbol, decl: Node, engineName: string, bodyCtx: CheckerContext): int32 {
	enterEngineCompile();
	defer leaveEngineCompile();
	const before = _engine.image.functions.length as int32;
	const frame = openEngineFrame();
	defer closeEngineFrame(frame, before, sym, sym.modulePath);
	const clone = cloneNodeKeepSem(decl);
	if (clone.kind == NodeKind.FunctionDecl) (clone.data as FunctionDeclData).fnName = engineName;
	if (_engine.token != null) callHelperBindSymBaker(clone, sym, _engine.token);
	const program = createNode(NodeKind.Program, { programStmts: [clone] }, synthToken(decl.location));
	const transformed = transformCheckedForEngine(program, bodyCtx);
	return underLiftedOps(_engine.lifted, (): int32 => appendProgramToImage(_engine.image, _engine.funcMap, transformed, engineName, sym));
}

function compileLiftedOpIntoEngine(sym: Symbol): int32 {
	enterEngineCompile();
	defer leaveEngineCompile();
	const before = _engine.image.functions.length as int32;
	const frame = openEngineFrame();
	defer closeEngineFrame(frame, before, sym, sym.modulePath);
	const program = createNode(NodeKind.Program, { programStmts: [sym.declNode] }, synthToken(sym.declNode.location));
	return underLiftedOps(_engine.lifted, (): int32 => appendProgramToImage(_engine.image, _engine.funcMap, program, sym.name, sym));
}

function engineDispatchRegistry(): DispatchRegistry {
	const outer = getComptimeOuterCtx();
	if (outer != null && outer.graph != null) return outer.graph.dispatchRegistry;
	return _engine != null ? _engine.funcMap.dispatchRegistry : createDispatchRegistry();
}

export function evalASTFull(program: Node, routines: HostRoutines): RaiserContext {
	const lifted = _engine != null ? _engine.lifted : freshLiftedOps();
	const dispatchRegistry = engineDispatchRegistry();
	const lowered = transformForEngine(program, lifted, dispatchRegistry, routines);
	const ctx = createContext(routines);
	for (const e of lowered.errors) {
		if (e.severity != Severity.Error) continue;
		ctx.lastError = e.message;
		return ctx;
	}
	load(ctx, underLiftedOps(lifted, (): RaiserModule => generateRaiserProject([lowered.guardFail, { modulePath: "main", program: lowered.program }], createFuncMap(dispatchRegistry, routines, engineStdPath()))));
	execute(ctx);
	return ctx;
}

// --- Comptime engine (NIM-REF CT-3) ---
// ONE image + funcMap + persistent VM for the whole compilation. Each macro
// wrapper compiles ONCE into the shared image via appendProgramToImage (absolute
// funcIdx, no relocation); per invocation the caller marshals args into registers
// and re-enters through vmCallFunction. A kept check database's later builds are
// the same compilation; a module it checks again leaves stale the work compiled from it.

export interface ComptimeEngine {
	token: CheckerContext;       // the context of the module whose macro or fold is being compiled
	graph: ModuleGraph;
	frames: EngineFrame[];
	helperErrors: CheckerError[];         // what the checks of on-demand helpers reported: they belong to no wrapper, and a type-broken helper would otherwise run as garbage
	tierHost: CheckerContext | null;      // where a Raiser tier generic is instantiated while a build-checked helper lowers
	image: RaiserModule;
	funcMap: RaiserFuncMap;
	vm: RaiserVM;
	bodyCtxs: HashMap<CheckerContext, CheckerContext>;
	sources: HashMap<string, Node>;
	metaSeeds: NamedSymbol[] | null;
	instanceCtxs: HashMap<Symbol, CheckerContext>;
	lifted: LiftedOpsState;
	owners: HashMap<int32, EngineOwner>;
	kept: Node[];                // what the image's symbols still name once a compile's checker context and transformed program are gone
	groups: EngineGroup[];
	families: HashMap<Symbol, HashMap<string, Symbol[]>>;
	rechecked: HashSet<string>;
	importsOf: (modulePath: string) => string[];
	closures: HashMap<string, HashSet<string>>;
	dispatchVersion: int32;
}

// The routine (null for a fold or macro body) and module whose source a function of the image was compiled from.
interface EngineOwner {
	modulePath: string;
	group: int32;
}

// The functions one compile appended and the modules whose symbols, bodies or imports they were compiled from.
interface EngineGroup {
	functions: int32[];
	modules: string[];
	live: boolean;
}

class EngineFrame {
	reads: HashSet<string> = new HashSet<string>();
	families: HashMap<Symbol, HashMap<string, Symbol[]>> = new HashMap<Symbol, HashMap<string, Symbol[]>>();
	outerSink: ((modulePath: string) => void) | null = null;
	outerDecls: CheckedDecl[] | null = null;
}

let _engine: ComptimeEngine = null as unknown as ComptimeEngine;

export function swapEngine(next: ComptimeEngine | null): ComptimeEngine | null {
	if (_engine != null && _engine.frames.length > 0) throw new Error("internal: the comptime engine changes hands while it compiles");
	const prev = _engine;
	_engine = next != null ? next : null as unknown as ComptimeEngine;
	return prev;
}

// The engine belongs to one compilation, named as the macro cache names it: the dispatch
// registry every graph checked by one check database shares, or a context outside any graph.
function inEngineCompilation(token: CheckerContext): boolean {
	if (_engine == null) return false;
	if (token.moduleGraph != null) return _engine.graph != null && token.moduleGraph.dispatchRegistry == _engine.graph.dispatchRegistry;
	return _engine.graph == null && token == _engine.token;
}

// A view of the process's Raiser prelude instantiates for the compile the engine serves.
function engineInstantiation(): InstantiationState {
	return _engine.funcMap.instantiation;
}

// The table a compile-time run reads: its compile's own, or one the engine owns when the compile has none.
function engineRoutines(token: CheckerContext): HostRoutines {
	const routines = token.routines;
	if (routines == null) return compileHostRoutines(token.moduleGraph != null ? token.moduleGraph.system : null);
	loadCompileHosts(routines);
	return routines;
}

function freshEngine(dispatchRegistry: DispatchRegistry, routines: HostRoutines, token: CheckerContext, graph: ModuleGraph): ComptimeEngine {
	// Seed with a never-called Halt entry so createVM has a valid entry frame;
	// macro functions append at index 1+.
	const entryCode: RaiserInstruction[] = [raiserABC(RaiserOpcode.Halt, 0, 0, 0)];
	const entryConsts: RaiserConst[] = [];
	const entryFn = createRaiserFunction("__engineEntry", entryCode, entryConsts, 0, 0, 2);
	const functions: RaiserFunction[] = [entryFn];
	const image = createRaiserModule("comptime-engine", functions, 0);
	const funcMap = createFuncMap(dispatchRegistry, routines, engineStdPath());
	funcMap.classIds = image.classIds;
	funcMap.compileMissing = ensureCompiledIntoEngine;
	const vm = createVM(image, routines, true);
	holdMetaHandles(vm.objectHeap, token != null ? metaHandlesOf(token) : dispatchRegistry.metaHandles);
	vm.printSink = (text: string): void => { writeToolchainLine(text); };
	const bodyCtxs = new HashMap<CheckerContext, CheckerContext>();
	const instanceCtxs = new HashMap<Symbol, CheckerContext>();
	return {
		token, graph, frames: [], helperErrors: [], tierHost: null,
		image, funcMap, vm, bodyCtxs, sources: new HashMap<string, Node>(), metaSeeds: null, instanceCtxs, lifted: freshLiftedOps(), owners: new HashMap<int32, EngineOwner>(), kept: [],
		groups: [], families: new HashMap<Symbol, HashMap<string, Symbol[]>>(), rechecked: new HashSet<string>(), importsOf: (modulePath: string): string[] => [], closures: new HashMap<string, HashSet<string>>(), dispatchVersion: dispatchRegistryVersion(dispatchRegistry),
	};
}

registerModuleRecheck((modulePath: string, importsOf: (path: string) => string[]): void => {
	if (_engine == null) return;
	_engine.rechecked.add(modulePath);
	_engine.importsOf = importsOf;
});

function importClosure(start: string): HashSet<string> {
	const held = _engine.closures.get(start);
	if (held != null) return held;
	const seen = new HashSet<string>();
	const pending = [start];
	while (pending.length > 0) {
		const path = pending.pop()!;
		if (seen.has(path)) continue;
		seen.add(path);
		for (const next of _engine.importsOf(path)) pending.push(next);
	}
	_engine.closures.set(start, seen);
	return seen;
}

function importsAnyOf(start: string, stale: HashSet<string>): boolean {
	const closure = importClosure(start);
	for (const path of stale) if (closure.has(path)) return true;
	return false;
}

function movedFamilyModules(): HashSet<string> {
	const moved = new HashSet<string>();
	const registry = _engine.funcMap.dispatchRegistry;
	const version = dispatchRegistryVersion(registry);
	if (version == _engine.dispatchVersion) return moved;
	_engine.dispatchVersion = version;
	_engine.families.forEach((methods: HashMap<string, Symbol[]>, owner: Symbol): void => {
		methods.forEach((members: Symbol[], method: string): void => {
			const now = dispatchFamilyMembers(registry, owner, method);
			if (sameSymbols(now, members)) return;
			moved.add(owner.modulePath);
			methods.set(method, now);
		});
	});
	return moved;
}

function sameSymbols(a: Symbol[], b: Symbol[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) if (a[i] != b[i]) return false;
	return true;
}

// Before a compile or a run reuses the image, drops every group compiled from a module checked again since, or
// importing one, as a dirty module's clients are dirty; a dispatch family that moved dirties the module declaring it.
function settleEngine(): void {
	const stale = movedFamilyModules();
	for (const path of _engine.rechecked) stale.add(path);
	if (stale.size == 0) return;
	const dirty: string[] = [];
	_engine.closures.forEach((closure: HashSet<string>, path: string): void => {
		for (const s of stale) if (closure.has(s)) { dirty.push(path); return; }
	});
	const dirtySet = new HashSet<string>();
	for (const path of stale) dirtySet.add(path);
	for (const path of dirty) dirtySet.add(path);
	const dead = new HashSet<int32>();
	for (const group of _engine.groups) {
		if (!group.live || !group.modules.some((m: string): boolean => dirtySet.has(m) || importsAnyOf(m, stale))) continue;
		group.live = false;
		for (const idx of group.functions) dead.add(idx);
	}
	for (const path of dirtySet) _engine.closures.delete(path);
	if (dead.size > 0) forgetFunctions(dead);
	for (const path of _engine.rechecked) _engine.sources.delete(path);
	const staleCtxs: CheckerContext[] = [];
	for (const declCtx of _engine.bodyCtxs.keys()) if (stale.has(declCtx.modulePath)) staleCtxs.push(declCtx);
	for (const declCtx of staleCtxs) _engine.bodyCtxs.delete(declCtx);
	_engine.rechecked.clear();
}

function forgetFunctions(dead: HashSet<int32>): void {
	for (const map of [_engine.funcMap.symbolIndices, _engine.funcMap.ctorIndices, _engine.funcMap.initIndices]) {
		const gone: Symbol[] = [];
		map.forEach((idx: int32, sym: Symbol): void => { if (dead.has(idx)) gone.push(sym); });
		for (const sym of gone) map.delete(sym);
	}
}

function engineHoldsFunction(vm: RaiserVM, funcIdx: number): boolean {
	if (_engine == null || vm != _engine.vm) return false;
	if (!engineCompiling()) settleEngine();
	const owner = _engine.owners.get(funcIdx as int32);
	return owner != null && _engine.groups[owner.group].live;
}

registerEngineHolds(engineHoldsFunction);

function openEngineFrame(): EngineFrame {
	const frame = new EngineFrame();
	frame.outerSink = installBodyReadSink((modulePath: string): void => {
		frame.reads.add(modulePath);
		if (frame.outerSink != null) frame.outerSink!(modulePath);
	});
	if (_engine.frames.length == 0) frame.outerDecls = swapCheckedDecls([]);
	_engine.frames.push(frame);
	return frame;
}

function closeEngineFrame(frame: EngineFrame, before: int32, sym: Symbol | null, modulePath: string): void {
	_engine.frames.pop();
	installBodyReadSink(frame.outerSink);
	if (_engine.frames.length == 0) restoreCheckedDecls(swapCheckedDecls(frame.outerDecls)!);
	frame.families.forEach((methods: HashMap<string, Symbol[]>, owner: Symbol): void => {
		let held = _engine.families.get(owner);
		if (held == null) {
			held = new HashMap<string, Symbol[]>();
			_engine.families.set(owner, held);
		}
		methods.forEach((members: Symbol[], method: string): void => {
			if (!held!.has(method)) held!.set(method, members);
		});
	});
	const modules = new HashSet<string>();
	if (modulePath != "") modules.add(modulePath);
	for (const path of frame.reads) modules.add(path);
	if (sym != null && sym.instanceArgs != null) {
		const seen = new HashSet<Type>();
		for (const arg of sym.instanceArgs!) typeModules(arg, modules, seen);
	}
	ownCompiled(before, modulePath, [...modules]);
}

function typeModules(t: Type | null, into: HashSet<string>, seen: HashSet<Type>): void {
	if (t == null || seen.has(t!)) return;
	seen.add(t!);
	if (t!.sym != null && t!.sym!.modulePath != "") into.add(t!.sym!.modulePath);
	for (const child of t!.typeChildren) typeModules(child, into, seen);
	typeModules(t!.typeReturn, into, seen);
	typeModules(t!.typeExtra, into, seen);
}

function readingEngineFamilies<T>(registry: DispatchRegistry, body: () => T): T {
	if (_engine == null || _engine.frames.length == 0) return body();
	const frame = _engine.frames[_engine.frames.length - 1];
	let outer: DispatchReadSink | null = null;
	outer = installDispatchObserver(registry, (owner: Symbol, method: string): void => {
		if (outer != null) outer!(owner, method);
		let methods = frame.families.get(owner);
		if (methods == null) {
			methods = new HashMap<string, Symbol[]>();
			frame.families.set(owner, methods);
		}
		if (!methods!.has(method)) methods!.set(method, dispatchFamilyMembers(_engine.funcMap.dispatchRegistry, owner, method));
	});
	try {
		return body();
	} finally {
		installDispatchObserver(registry, outer);
	}
}

function withMetaSeeds(seeds: NamedSymbol[]): NamedSymbol[] {
	let meta = _engine.metaSeeds;
	if (meta == null) {
		meta = metaTypeSeeds(_engine.graph, _engine.token);
		if (seedsComplete(meta)) _engine.metaSeeds = meta;
	}
	const all: NamedSymbol[] = [];
	for (const s of meta) all.push(s);
	for (const s of seeds) all.push(s);
	return all;
}

function keepEngineNodes(checkerCtx: CheckerContext, transformed: Node): void {
	if (_engine == null) return;
	_engine.kept.push(transformed);
	for (const node of checkerCtx.outOfTree) _engine.kept.push(node);
	for (const node of checkerCtx.generatedInstances) _engine.kept.push(node);
}

function keepEngineInstances(checkerCtx: CheckerContext): void {
	if (_engine == null) return;
	for (const instances of checkerCtx.procInstCache.values()) {
		for (const inst of instances) _engine.instanceCtxs.set(inst.sym, checkerCtx);
	}
}

function seedExtensionsOf(mc: CheckerContext, skip: Symbol | null): ExtensionMethod[] {
	const out: ExtensionMethod[] = [];
	if (mc.extensionRegistry == null) return out;
	if (mc.currentModule != null && mc.currentModule.stdPrelude) return out;
	const fromPrelude = new HashSet<Symbol>();
	for (const layer of [mc.preludeCtx, mc.globalImportsCtx]) {
		if (layer == null || layer.extensionRegistry == null) continue;
		for (const p of extensionsOf(layer.extensionRegistry)) {
			if (p.sym != null) fromPrelude.add(p.sym);
		}
	}
	for (const m of extensionsOf(mc.extensionRegistry)) {
		if (m.sym == null || m.sym == skip) continue;
		if ((fromPrelude.has(m.sym) || isStdTierSym(m.sym)) && !engineLacksTierOf(m)) continue;
		out.push(m);
	}
	return out;
}

/** A static method of a build-tier class whose module the engine prelude does not hold: it compiles with its class (`declaringClassOf`), so a block sees it as the build does. */
function engineLacksTierOf(m: ExtensionMethod): boolean {
	const decl = unwrapDecl(m.sym!.declNode);
	if (!m.isStatic || decl == null || decl.kind != NodeKind.MethodDecl || !isStdTierSym(m.sym!)) return false;
	const stem = m.sym!.modulePath.slice(0, m.sym!.modulePath.byteLength - 4);
	const scopes = raiserPreludeCtx().preludeModuleScopes;
	return !scopes.has(stem + ".rms") && !scopes.has(stem + ".ms");
}

function addWithOverloads(set: HashSet<Symbol>, s: Symbol): void {
	set.add(s);
	for (const o of s.overloads) set.add(o);
}

function isVmPreludeSym(sym: Symbol): boolean {
	if (buildingRaiserPrelude()) return false;
	const held = raiserPrelude();
	if (held.ownSyms == null) {
		const own = new HashSet<Symbol>();
		const prelude = held.ctx!;
		for (const s of globalScope(prelude.table).symbols.values()) addWithOverloads(own, s);
		for (const path of prelude.ownModules) {
			for (const s of prelude.preludeModuleScopes.get(path) ?? []) addWithOverloads(own, s);
		}
		const exts = prelude.extensionRegistry;
		if (exts != null) {
			for (const e of extensionsOf(exts)) if (e.sym != null) own.add(e.sym);
		}
		held.ownSyms = own;
	}
	const origin = sym.instantiatedFrom != null ? sym.instantiatedFrom : sym;
	return held.ownSyms!.has(origin);
}

function isVmStdHelper(sym: Symbol): boolean {
	if (buildingRaiserPrelude()) return false;
	const held = raiserPrelude();
	if (held.moduleSyms == null) {
		const prelude = held.ctx!;
		const own = new HashSet<Symbol>();
		for (const scope of prelude.preludeModuleScopes.values()) {
			for (const s of scope) addWithOverloads(own, s);
		}
		if (prelude.extensionRegistry != null) {
			for (const ext of extensionsOf(prelude.extensionRegistry)) {
				if (ext.sym != null) addWithOverloads(own, ext.sym!);
			}
		}
		held.moduleSyms = own;
	}
	const origin = sym.instantiatedFrom != null ? sym.instantiatedFrom : sym;
	return held.moduleSyms!.has(origin);
}

// A module bound but not yet registered (inside an import cycle) is the scope its routines compile against, unless its check already reported an error: a body read from it would run with the error's holes, so the helper is rechecked instead and the error names it.
function cleanBoundModuleCtx(ctx: CheckerContext, modulePath: string): CheckerContext | null {
	const bound = boundModuleCtx(ctx, modulePath);
	if (bound == null) return null;
	for (const e of bound.errors) {
		if (e.severity == Severity.Error) return null;
	}
	return bound;
}

function engineBodyCtx(definingModulePath: string, owner: Symbol | null, moduleInCheck: boolean = false): CheckerContext | null {
	if (_engine == null || buildingRaiserPrelude()) return null;
	const outer = getComptimeOuterCtx();
	if (outer == null || outer.registry == null || outer.graph == null) return null;
	const mod = findModule(outer.graph, definingModulePath);
	if (mod == null) return null;
	if (mod.stdPrelude) return owner != null && isVmPreludeSym(owner) ? preludeBodyCtx(raiserPreludeCtx(), definingModulePath, engineInstantiation()) : null;
	const declCtx = lookupModuleCtx(engineInstantiation(), definingModulePath) ?? (moduleInCheck ? moduleCtxInCheck(engineInstantiation(), definingModulePath) : null);
	if (declCtx == null || declCtx.errors.some((e: CheckerError): boolean => e.severity == Severity.Error)) return null;
	const known = _engine.bodyCtxs.get(declCtx);
	if (known != null) return known;
	registerSeedSymbols(withMetaSeeds(moduleScopeNamed(declCtx.table)), seedExtensionsOf(declCtx, null));
	const empty = createNode(NodeKind.Program, { programStmts: [] }, synthToken(makeLoc(1, 1)));
	const prevEngineMode = setEngineCheckMode(true);
	const bodyCtx = keepingComptimeOuter((): CheckerContext => checkProgramWithRegistryCancellable(empty, outer.registry, outer.graph, mod, raiserPreludeCtx(), null as unknown as CancelCtx, 0));
	setEngineCheckMode(prevEngineMode);
	clearSeedSymbols();
	_engine.bodyCtxs.set(declCtx, bodyCtx);
	return bodyCtx;
}

function vmStdSeeds(sym: Symbol): NamedSymbol[] {
	const prelude = raiserPreludeCtx();
	const seeds: NamedSymbol[] = [];
	const home = prelude.preludeModuleScopes.get(sym.modulePath);
	if (home != null) {
		for (const s of home) {
			if (s.name != sym.name) seeds.push({ name: s.name, sym: s });
		}
	}
	for (const s of globalScope(prelude.table).symbols.values()) {
		if (s.name != sym.name && !isPreludeExport(prelude, s)) seeds.push({ name: s.name, sym: s });
	}
	return seeds;
}

registerEngineBodyCtxFn(engineBodyCtx);

// Every function appended since `before` that a nested compile did not already claim came from this compile's source.
function ownCompiled(before: int32, modulePath: string, modules: string[]): void {
	const group = _engine.groups.length as int32;
	const functions: int32[] = [];
	for (let i = before; i < _engine.image.functions.length; i += 1) {
		if (_engine.owners.has(i)) continue;
		_engine.owners.set(i, { modulePath, group });
		functions.push(i);
	}
	_engine.groups.push({ functions, modules, live: true });
}

// A run reads the source of every function it entered, a helper an earlier run compiled included, so a body
// edit of that helper reaches the module whose fold or macro ran it.
function noteEngineRun(vm: RaiserVM, ran: int32[]): void {
	if (_engine == null || vm != _engine.vm) return;
	for (const idx of ran) {
		const owner = _engine.owners.get(idx);
		if (owner == null) {
			if (idx == 0) continue;
			throw new Error(`internal: a compile-time run entered ${_engine.image.functions[idx].name} (function ${idx}), which no engine compile owns`);
		}
		recordBodyRead(owner.modulePath);
	}
}

observeComptimeRuns(noteEngineRun);

interface EngineCompiled {
	idx: int32;   // -1 when its own check failed
	errors: CheckerError[];
}

function compileProgramIntoEngine(program: Node, seeds: NamedSymbol[], exts: ExtensionMethod[], wantFn: string, ownerPath: string, wantSym: Symbol | null = null): EngineCompiled {
	enterEngineCompile();
	defer leaveEngineCompile();
	const before = _engine.image.functions.length as int32;
	const frame = openEngineFrame();
	defer closeEngineFrame(frame, before, wantSym, ownerPath);
	registerSeedSymbols(withMetaSeeds(seeds), exts);
	const lowered = transformForEngine(program, _engine.lifted, _engine.funcMap.dispatchRegistry, _engine.funcMap.routines!);
	clearSeedSymbols();
	for (const e of lowered.errors) if (e.severity == Severity.Error) return { idx: -1, errors: lowered.errors };
	const idx = underLiftedOps(_engine.lifted, (): int32 => appendProgramToImage(_engine.image, _engine.funcMap, lowered.program, wantFn, wantSym));
	return { idx, errors: lowered.errors };
}

export function compileMacroIntoEngine(program: Node, token: CheckerContext, macroFnName: string, declCtx: CheckerContext): EngineMacroResult {
	return compileIntoEngineSeeded(program, token, macroFnName, declCtx, []);
}

function reservedNameErrors(seeds: NamedSymbol[], declCtx: CheckerContext): CheckerError[] {
	const errors: CheckerError[] = [];
	const engineOwn = withMetaSeeds([]);
	for (const s of seeds) {
		if (!isMetaSeedName(s.name)) continue;
		if (engineOwn.some((m: NamedSymbol): boolean => m.name == s.name && m.sym == s.sym)) continue;
		const at = s.sym.declNode;
		errors.push({
			message: `'${s.name}' is reserved for the compiler's macro programs and cannot be declared (${declCtx.modulePath})`,
			line: at == null ? 0 : at.location.line, column: at == null ? 0 : at.location.column,
			endLine: 0, endColumn: 0, fatal: false, severity: Severity.Error, tags: 0,
		});
	}
	return errors;
}

function engineLegacyEntry(idx: int32): int32 {
	const packed = _engine.funcMap.packed.get(idx);
	return packed != null ? packed.entryIdx : idx;
}

function compileIntoEngineSeeded(program: Node, token: CheckerContext, macroFnName: string, declCtx: CheckerContext, leadSeeds: NamedSymbol[]): EngineMacroResult {
	const nested = engineCompiling();
	if (!nested) {
		if (!inEngineCompilation(token)) {
			_engine = freshEngine(token.dispatchRegistry, engineRoutines(token), token, token.moduleGraph);
		}
		_engine.token = token;
		settleEngine();
	}
	const seeds: NamedSymbol[] = [];
	for (const s of leadSeeds) seeds.push(s);
	for (const s of moduleScopeNamed(declCtx.table)) seeds.push(s);
	const reserved = reservedNameErrors(seeds, declCtx);
	if (reserved.length > 0) return { vm: _engine.vm, funcIdx: -1, errors: reserved };
	const exts = seedExtensionsOf(declCtx, null);
	const outerHelperErrors = _engine.helperErrors;
	_engine.helperErrors = [];
	const outerCompileErrors = takeRaiserCompileErrors(_engine.funcMap);
	const compiled = compileProgramIntoEngine(program, seeds, exts, macroFnName, declCtx.modulePath);
	const errors: CheckerError[] = [];
	for (const e of compiled.errors) errors.push(e);
	for (const e of _engine.helperErrors) errors.push(e);
	for (const e of takeRaiserCompileErrors(_engine.funcMap)) errors.push(e);
	_engine.helperErrors = nested ? outerHelperErrors : [];
	if (nested) _engine.funcMap.errors = outerCompileErrors;
	return { vm: _engine.vm, funcIdx: engineLegacyEntry(compiled.idx), errors };
}

registerMacroEngineCompiler(compileMacroIntoEngine);
registerEngineStdSymbol((name: string): Symbol | null => stdSymbol(raiserPreludeCtx(), name));

function routineShape(sym: Symbol): string {
	const origin = sym.instantiatedFrom ?? sym;
	const decl = origin.declNode != null ? unwrapToFuncDecl(origin.declNode) : null;
	if (decl == null) return "";
	const d = decl.data as FunctionDeclData;
	return `${origin.symbolKind}|${getExtReceiverType(d.fnFlags)}|${getStaticExtTypeName(d.fnFlags)}|${d.params.length}|${extractGenericNames(d.fnFlags).length}`;
}

function raiserCounterpart(own: Symbol): Symbol {
	if (buildingRaiserPrelude() || own.modulePath == "" || !isRoutineSym(own) || isVmPreludeSym(own) || isVmStdHelper(own)) return own;
	const dot = own.modulePath.lastIndexOf(".");
	const raiserPath = own.modulePath.slice(0, dot) + ".rms";
	const scope = jsTierScope(own.modulePath) ?? raiserPreludeCtx().preludeModuleScopes.get(raiserPath);
	if (scope == null) return own;
	const shape = routineShape(own);
	if (shape == "") return own;
	for (const held of scope) {
		if (held.name == own.name && isRoutineSym(held) && held.overloads.length == 0 && routineShape(held) == shape) return held;
	}
	return own;
}

function isStdTierSym(sym: Symbol): boolean {
	return (sym.modulePath.endsWith(".jms") || sym.modulePath.endsWith(".cms")) && stdModuleName(sym.modulePath, engineStdPath()) != "";
}

function raiserCounterpartClass(own: Symbol): Symbol {
	if (buildingRaiserPrelude() || own.symbolKind != SymbolKind.Class || !isStdTierSym(own)) return own;
	const stem = own.modulePath.slice(0, own.modulePath.byteLength - 4);
	const scopes = raiserPreludeCtx().preludeModuleScopes;
	const scope = jsTierScope(own.modulePath) ?? scopes.get(stem + ".rms") ?? scopes.get(stem + ".ms");
	if (scope == null) return own;
	for (const held of scope) {
		if (held.name == own.name && held.symbolKind == SymbolKind.Class) return held;
	}
	return own;
}

function raiserCounterpartSeed(seed: NamedSymbol): NamedSymbol {
	const counterpart = seed.sym.symbolKind == SymbolKind.Class ? raiserCounterpartClass(seed.sym) : raiserCounterpart(seed.sym);
	return counterpart == seed.sym ? seed : { name: seed.name, sym: counterpart };
}

function seedCtxForSym(sym: Symbol): CheckerContext {
	// A body ctx re-checking a generic instance carries the instantiating module's path over
	// the defining module's scope; a helper of the instantiating module takes that module's ctx.
	if (_engine.token != null) {
		const host = _engine.token.instantiatingCtx;
		if (host != null && host != _engine.token && sym.modulePath == host.modulePath) return host;
	}
	if (sym.modulePath != "" && _engine.token != null && sym.modulePath != _engine.token.modulePath) {
		const mc = lookupModuleCtx(engineInstantiation(), sym.modulePath) ?? preludeModuleCtx(_engine.token, sym.modulePath) ?? cleanBoundModuleCtx(_engine.token, sym.modulePath);
		if (mc != null) return mc;
	}
	if (_engine.token != null) return _engine.token;
	return null as unknown as CheckerContext;
}

function instanceTypeParamSeeds(sym: Symbol): NamedSymbol[] {
	const seeds: NamedSymbol[] = [];
	const generic = sym.instantiatedFrom;
	if (generic == null) return seeds;
	const params = instanceParamsOf(sym);
	const args = instanceArgsOf(sym);
	for (let i = 0; i < params.length; i += 1) {
		seeds.push({ name: params[i].typeName, sym: makeSymbolState(params[i].typeName, SymbolKind.TypeAlias, args[i], false, SymbolState.Shaped) });
	}
	return seeds;
}

let _engineRecheckCount: int32 = 0;

export function engineRecheckCount(): int32 {
	return _engineRecheckCount;
}

function raiserTierOf(sym: Symbol): Symbol | null {
	if (!sym.modulePath.endsWith(".cms")) return null;
	const tierPath = sym.modulePath.slice(0, sym.modulePath.byteLength - 4) + ".rms";
	const tier = raiserPreludeCtx().preludeModuleScopes.get(tierPath);
	if (tier == null) return null;
	return tierTwinIn(sym, tier);
}

// The Raiser prelude's scope for the module of a JS std symbol: its .rms tier, or the .ms module every
// native tier shares. A std module outside the prelude list joins the Raiser prelude the first time.
function jsTierScope(jsPath: string): Symbol[] | null {
	if (!jsPath.endsWith(".jms")) return null;
	const stem = jsPath.slice(0, jsPath.byteLength - 4);
	const shared = raiserPrelude();
	const prelude = shared.ctx!;
	const scopes = prelude.preludeModuleScopes;
	const held = scopes.get(stem + ".rms") ?? scopes.get(stem + ".ms");
	if (held != null || shared.tiersTried.has(stem)) return held ?? null;
	shared.tiersTried.add(stem);
	const stdPath = engineStdPath();
	const specifier = stdModuleName(jsPath, stdPath);
	if (specifier == "" || !(exists(stem + ".rms") || exists(stem + ".ms"))) return null;
	heldForProcess((): void => keepingComptimeOuter((): void => loadPreludeStdModule(prelude, specifier, stdPath, ".rms")));
	shared.ownSyms = null;
	shared.moduleSyms = null;
	return scopes.get(stem + ".rms") ?? scopes.get(stem + ".ms") ?? null;
}

// A JS routine of a std module runs its Raiser tier's routine of the same name, when the tier has one.
function jsTierOf(sym: Symbol): Symbol | null {
	if (!isRoutineSym(sym)) return null;
	const tier = jsTierScope(sym.modulePath);
	if (tier == null) return null;
	const owner = staticOwnerOf(sym);
	const named = owner != "" ? staticTierMembers(sym, owner).length > 0 : tier.some((head: Symbol): boolean => head.name == sym.name);
	if (!named) return null;
	return tierTwinIn(sym, tier);
}

function vmPreludeTwin(sym: Symbol): Symbol | null {
	const isClass = sym.symbolKind == SymbolKind.Class;
	if ((!isRoutineSym(sym) && !isClass) || stdModuleName(sym.modulePath, engineStdPath()) == "") return null;
	const path = sym.modulePath.endsWith(".jms") ? sym.modulePath.slice(0, sym.modulePath.byteLength - 4) + ".rms" : sym.modulePath;
	const tier = raiserPreludeCtx().preludeModuleScopes.get(path);
	if (tier == null) return null;
	return isClass ? tierClassTwinIn(sym, tier) : tierTwinIn(sym, tier);
}

function tierClassTwinIn(cls: Symbol, tier: Symbol[]): Symbol | null {
	const origin = cls.instantiatedFrom != null ? cls.instantiatedFrom : cls;
	const twin = tier.find((head: Symbol): boolean => head.name == origin.name && head.symbolKind == SymbolKind.Class) ?? null;
	if (twin == null || cls.instantiatedFrom == null) return twin;
	const names = instanceParamsOf(cls).map((p: Type): string => p.typeName);
	return instantiateClassConstructor(twin, names, [...instanceArgsOf(cls)], _engine.tierHost ?? tierModuleView(twin));
}

function staticOwnerOf(sym: Symbol): string {
	const decl = sym.declNode;
	return decl != null && decl.kind == NodeKind.FunctionDecl ? getStaticExtTypeName((decl.data as FunctionDeclData).fnFlags) : "";
}

function staticTierMembers(sym: Symbol, owner: string): Symbol[] {
	const stem = sym.modulePath.slice(0, sym.modulePath.lastIndexOf("."));
	const members: Symbol[] = [];
	const exts = raiserPreludeCtx().extensionRegistry;
	if (exts == null) return members;
	for (const e of findAllExtensionsByName(exts, sym.name)) {
		const held = e.sym;
		if (!e.isStatic || held == null || held == sym) continue;
		if ((held.modulePath == stem + ".rms" || held.modulePath == stem + ".ms") && staticOwnerOf(held) == owner) members.push(held);
	}
	return members;
}

function tierTwinIn(sym: Symbol, scope: Symbol[]): Symbol | null {
	const owner = staticOwnerOf(sym);
	const tier = owner != "" ? staticTierMembers(sym, owner) : scope;
	if (sym.instantiatedFrom != null) return tierInstanceOf(sym, tier);
	const builtShape = signatureShape(sym.symbolType);
	let tierShape = "";
	for (const head of tier) {
		if (head.name != sym.name) continue;
		for (const candidate of [head, ...head.overloads]) {
			if (sameType(candidate.symbolType, sym.symbolType)) return candidate;
			const shape = signatureShape(candidate.symbolType);
			if (shape == builtShape) return candidate;
			const instance = tierGenericAt(candidate, sym, builtShape);
			if (instance != null) return instance;
			tierShape = shape;
		}
	}
	const refusal = tierShape != ""
		? `the Raiser tier of ${stdModuleName(sym.modulePath, _engine.funcMap.stdPath)} declares '${sym.name}' as ${tierShape}, not as the build's ${builtShape}`
		: `the Raiser tier of ${stdModuleName(sym.modulePath, _engine.funcMap.stdPath)} does not declare '${sym.name}'`;
	queueRaiserCompileError(_engine.funcMap, refusal, sym.location.line, sym.location.column, true);
	return sym;
}

function signatureShape(t: Type | null): string {
	if (t == null || t.kind != TypeKind.Function) return typeDisplayName(t);
	return `(${t.typeChildren.map((p: Type): string => typeDisplayName(p)).join(", ")}) => ${typeDisplayName(t.typeReturn)}`;
}

function tierGenericOf(generic: Symbol, tier: Symbol[]): Symbol | null {
	const shape = routineShape(generic);
	const shown = signatureShape(generic.symbolType);
	const found: Symbol[] = [];
	for (const head of tier) {
		if (head.name != generic.name) continue;
		for (const candidate of [head, ...head.overloads]) {
			if (isRoutineSym(candidate) && candidate.typeParams.length > 0 && routineShape(candidate) == shape) found.push(candidate);
		}
	}
	if (found.length == 1) return found[0];
	const same = found.filter((candidate: Symbol): boolean => signatureShape(candidate.symbolType) == shown);
	return same.length == 1 ? same[0] : null;
}

function tierInstanceOf(inst: Symbol, tier: Symbol[]): Symbol | null {
	const generic = tierGenericOf(inst.instantiatedFrom!, tier);
	if (generic == null) return null;
	const params = instanceParamsOf(inst);
	const args = instanceArgsOf(inst);
	const types: Type[] = [];
	for (const p of generic.typeParams) {
		const i = params.findIndex((q: Type): boolean => q.typeName == p.typeName);
		if (i < 0) return null;
		types.push(args[i]);
	}
	return instantiateTier(generic, types, inst);
}

function tierGenericAt(generic: Symbol, built: Symbol, builtShape: string): Symbol | null {
	if (!isRoutineSym(generic) || generic.typeParams.length == 0 || built.typeParams.length != 0) return null;
	const bindings = createUnifyBindings();
	unifyType(generic.symbolType, built.symbolType, bindings);
	const types: Type[] = [];
	for (const p of generic.typeParams) {
		const i = bindings.names.indexOf(p.typeName);
		if (i < 0) return null;
		types.push(bindings.types[i]);
	}
	const instance = instantiateTier(generic, types, built);
	if (instance == null) return null;
	return sameType(instance.symbolType, built.symbolType) || signatureShape(instance.symbolType) == builtShape ? instance : null;
}

function tierModuleView(generic: Symbol): CheckerContext {
	recordBodyRead(generic.modulePath);
	return preludeBodyCtx(raiserPreludeCtx(), generic.modulePath, engineInstantiation());
}

function instantiateTier(generic: Symbol, types: Type[], built: Symbol): Symbol | null {
	const at = _engine.tierHost ?? tierModuleView(generic);
	return instantiatedInTier(at, built, (): Symbol | null => instantiateGenericFunction(generic, generic.typeParams, types, at, built.declNode != null ? built.declNode.location : makeLoc(1, 1)));
}

function tierCtorBody(generic: Symbol, inst: Symbol, declared: Symbol, built: Symbol): Symbol {
	const at = _engine.tierHost ?? tierModuleView(generic);
	return instantiatedInTier(at, built, (): Symbol => instanceCtorBody(at, generic, inst, declared, [...instanceArgsOf(inst)], built.location));
}

function instantiatedInTier<T>(at: CheckerContext, built: Symbol, instantiate: () => T): T {
	const errorsBefore = at.errors.length;
	const tierInst = instantiate();
	for (let i = errorsBefore; i < at.errors.length; i += 1) {
		const e = at.errors[i];
		if (e.severity != Severity.Error) continue;
		_engine.helperErrors.push({
			message: `helper '${built.name}': ${e.message}`,
			line: e.line, column: e.column, endLine: e.endLine, endColumn: e.endColumn,
			fatal: e.fatal, severity: e.severity, tags: e.tags,
		});
	}
	while (at.errors.length > errorsBefore) at.errors.pop();
	return tierInst;
}

let _engineBuildLowered: int32 = 0;

export function engineBuildLoweredCount(): int32 {
	return _engineBuildLowered;
}

const _engineRecheckReasons = new HashMap<string, int32>();

export function engineRecheckReasons(): string[] {
	const out: string[] = [];
	for (const reason of _engineRecheckReasons.keys()) out.push(`${reason} x${_engineRecheckReasons.get(reason) ?? 0}`);
	return out;
}

function noteRecheck(reason: string): void {
	_engineRecheckReasons.set(reason, (_engineRecheckReasons.get(reason) ?? 0) + 1);
}

interface BuildCheckedLowering {
	idx: int32;
	blockedBy: string;   // why the build's checked body cannot run in the engine, "" when it was lowered
}

function blockedLowering(reason: string): BuildCheckedLowering {
	return { idx: -1, blockedBy: reason };
}

function unservedCall(call: Node): string {
	const sym = (call.data as CallExprData).callee.resolvedSym;
	if (sym != null && sym.modulePath.endsWith(".jms")) return "js prelude routine";
	const s = createCompState(_engine.funcMap);
	return unservedCallReason(s, call);
}

function blockedForm(node: Node, afterTransform: boolean): string {
	if (node == null) return "";
	if (node.kind == NodeKind.QuoteExpr || node.kind == NodeKind.MacroInvocation) return "macro form";
	if (!afterTransform) {
		const sym = node.resolvedSym;
		if (sym != null && (isMetaBuiltin(sym.builtinKind) || isMetaNodeSym(sym))) return "meta builtin";
	}
	if (node.kind == NodeKind.FunctionDecl) {
		for (const dflt of (node.data as FunctionDeclData).fnDefaults) {
			const inDefault = blockedForm(dflt, afterTransform);
			if (inDefault != "") return inDefault;
		}
	}
	if (afterTransform && node.kind == NodeKind.CallExpr) {
		const unserved = unservedCall(node);
		if (unserved != "") return unserved;
	}
	let found = "";
	forEachChild(node, (child: Node): void => {
		if (found == "") found = blockedForm(child, afterTransform);
	});
	return found;
}

function buildBodyCtx(sym: Symbol): CheckerContext | null {
	const outer = getComptimeOuterCtx();
	if (outer == null || outer.preludeCtx == null) return null;
	if (outer.preludeCtx.preludeModuleScopes.has(sym.modulePath)) return preludeBodyCtx(outer.preludeCtx, sym.modulePath);
	return engineBodyCtx(sym.modulePath, sym, true);
}

function declaresEngineProcs(bodyCtx: CheckerContext): boolean {
	for (const name of raiserPreludeCtx().compilerFuncs.keys()) {
		if (!bodyCtx.compilerFuncs.has(name)) return false;
	}
	return true;
}

function lowerBuildCheckedHelper(sym: Symbol): BuildCheckedLowering {
	if (!isCheckedRoutineDecl(sym.declNode)) {
		return blockedLowering("not checked");
	}
	if (sym.modulePath.endsWith(".jms")) {
		return blockedLowering("js prelude routine");
	}
	const bodyCtx = buildBodyCtx(sym);
	if (bodyCtx == null) {
		return blockedLowering("no build context");
	}
	if (!declaresEngineProcs(bodyCtx)) {
		return blockedLowering("build std lacks engine procs");
	}
	const blocked = blockedForm(sym.declNode, false);
	if (blocked != "") {
		return blockedLowering(blocked);
	}
	enterEngineCompile();
	defer leaveEngineCompile();
	const before = _engine.image.functions.length as int32;
	const frame = openEngineFrame();
	defer closeEngineFrame(frame, before, sym, sym.modulePath);
	const outerHost = _engine.tierHost;
	const host = engineBodyCtx(sym.modulePath, sym, true);
	if (host != null) _engine.tierHost = host;
	defer { _engine.tierHost = outerHost; }
	const clone = cloneNodeKeepSem(sym.declNode);
	let engineName = "$comptime:helper";
	if (clone.kind == NodeKind.ClassDecl) engineName = (clone.data as ClassDeclData).className + "_new";
	else (clone.data as FunctionDeclData).fnName = engineName;
	if (_engine.token != null) callHelperBindSymBaker(clone, sym, _engine.token);
	const program = createNode(NodeKind.Program, { programStmts: [clone] }, synthToken(sym.declNode.location));
	const transformed = transformCheckedForEngine(program, bodyCtx);
	const unserved = blockedForm(transformed, true);
	if (unserved != "") {
		return blockedLowering(unserved);
	}
	_engineBuildLowered += 1;
	return { idx: underLiftedOps(_engine.lifted, (): int32 => appendProgramToImage(_engine.image, _engine.funcMap, transformed, engineName, sym)), blockedBy: "" };
}

const _engineBodyNames: string[] = [];

export function engineCompiledNames(): string[] {
	return _engineBodyNames;
}

function topLevelFunction(stmt: Node): Node | null {
	if (stmt.kind == NodeKind.ExportDecl) return topLevelFunction((stmt.data as ExportDeclData).exportedDecl);
	if (stmt.kind == NodeKind.DecoratedDecl) return topLevelFunction((stmt.data as DecoratedDeclData).decoratedNode);
	return stmt.kind == NodeKind.FunctionDecl ? stmt : null;
}

function sourceDeclOf(sym: Symbol): Node | null {
	const decl = sym.declNode;
	if (sym.instantiatedFrom != null || decl == null || decl.kind != NodeKind.FunctionDecl || sym.modulePath == "") return null;
	let program = _engine.sources.get(sym.modulePath) ?? null;
	if (program == null) {
		const outer = getComptimeOuterCtx();
		const mod = outer != null && outer.graph != null ? findModule(outer.graph, sym.modulePath) : null;
		if (mod == null) return null;
		const parsed = parseSource(mod.source, engineDefines());
		if (!parsed.ok) return null;
		program = parsed.value;
		_engine.sources.set(sym.modulePath, program);
	}
	for (const stmt of (program.data as ProgramData).programStmts) {
		const fn = topLevelFunction(stmt);
		if (fn != null && (fn.data as FunctionDeclData).fnName == sym.name
			&& fn.location.line == decl.location.line && fn.location.column == decl.location.column) return cloneNodeForCheck(fn);
	}
	return null;
}

/** The class whose body declares the method `sym`: a method compiles with its class, as `new K().m()` already does, never as a routine of its own. */
function declaringClassOf(sym: Symbol): Symbol | null {
	const decl = unwrapDecl(sym.declNode);
	if (decl == null || decl.kind != NodeKind.MethodDecl) return null;
	const candidates: Symbol[] = [];
	for (const held of raiserPreludeCtx().preludeModuleScopes.get(sym.modulePath) ?? []) candidates.push(held);
	for (const named of moduleScopeNamed(seedCtxForSym(sym).table)) candidates.push(named.sym);
	for (const candidate of candidates) {
		const cls = unwrapDecl(candidate.declNode);
		if (candidate.symbolKind != SymbolKind.Class || cls == null || cls.kind != NodeKind.ClassDecl) continue;
		for (const member of (cls.data as ClassDeclData).classBody) {
			if (member == decl) return candidate;
		}
	}
	return null;
}

/** A class checked again from a clone compiles its methods under the clone's symbols; each method symbol of the build reaches the entry of the same method, the n-th of its name. */
function indexMembersAsRechecked(original: Node, clone: Node): void {
	const built = unwrapDecl(original);
	const rechecked = unwrapDecl(clone);
	if (built == null || rechecked == null || built.kind != NodeKind.ClassDecl || rechecked.kind != NodeKind.ClassDecl) return;
	const twins = methodsByName(rechecked);
	const seen = new HashMap<string, int32>();
	for (const member of (built.data as ClassDeclData).classBody) {
		if (member.kind != NodeKind.MethodDecl || member.resolvedSym == null) continue;
		const name = (member.data as MethodDeclData).methodName;
		const nth = seen.get(name) ?? 0;
		seen.set(name, nth + 1);
		const named = twins.get(name);
		if (named == null || nth >= named.length) continue;
		const idx = _engine.funcMap.symbolIndices.get(named[nth]);
		if (idx != null) _engine.funcMap.symbolIndices.set(member.resolvedSym!, idx);
	}
}

function methodsByName(cls: Node): HashMap<string, Symbol[]> {
	const out = new HashMap<string, Symbol[]>();
	for (const member of (cls.data as ClassDeclData).classBody) {
		if (member.kind != NodeKind.MethodDecl || member.resolvedSym == null) continue;
		const name = (member.data as MethodDeclData).methodName;
		const list = out.get(name) ?? [];
		list.push(member.resolvedSym!);
		out.set(name, list);
	}
	return out;
}

function ctorBodyMembers(cls: Node | null): Node[] {
	if (cls == null || cls.kind != NodeKind.ClassDecl) return [];
	return (cls.data as ClassDeclData).classBody.filter((m: Node): boolean => m.kind == NodeKind.ConstructorDecl && !isCtorSignature(m) && m.resolvedSym != null);
}

/** A class checked again from a clone: the clone's n-th constructor body is the build's n-th. An instance holds its bodies in the order calls picked them, so the build's class finds its first body by that pairing, never by the clone's own first. */
function indexCtorBodiesAsRechecked(cls: Symbol, clone: Node): int32 {
	const rechecked = unwrapDecl(clone);
	const map = _engine.funcMap;
	const built = ctorBodyMembers(unwrapDecl(cls.declNode));
	const twins = ctorBodyMembers(rechecked);
	map.ctorIndices.delete(cls);
	map.initIndices.delete(cls);
	for (let i = 0; i < built.length && i < twins.length; i += 1) {
		const twin = twins[i].resolvedSym!;
		const newIdx = map.ctorIndices.get(constructorKey(rechecked!.resolvedSym!, twin));
		const initIdx = map.symbolIndices.get(twin);
		if (newIdx == null || initIdx == null) continue;
		const body = built[i].resolvedSym!;
		const key = constructorKey(cls, body);
		map.ctorIndices.set(key, newIdx);
		map.symbolIndices.set(body, initIdx);
		if (key == cls) map.initIndices.set(cls, initIdx);
	}
	return map.ctorIndices.get(cls) ?? -1;
}

function declaresSeveralCtorBodies(cls: Symbol): boolean {
	return ctorBodiesOf(cls.instantiatedFrom ?? cls).length > 1;
}

function indexCtorBodiesOfTier(cls: Symbol, twin: Symbol): boolean {
	const tierClass = twin.instantiatedFrom ?? twin;
	for (const body of ctorBodiesOf(cls)) {
		const shape = signatureShape((body.instantiatedFrom ?? body).symbolType);
		const declared = ctorBodiesOf(tierClass).find((b: Symbol): boolean => signatureShape(b.symbolType) == shape) ?? null;
		if (declared == null) {
			queueRaiserCompileError(_engine.funcMap, `the Raiser tier of ${stdModuleName(twin.modulePath, _engine.funcMap.stdPath)} declares no constructor of '${tierClass.name}' as ${shape}`, cls.location.line, cls.location.column, true);
			return false;
		}
		const tierBody = twin.instantiatedFrom != null ? tierCtorBody(tierClass, twin, declared, cls) : declared;
		const newIdx = ensureCtorBodyIntoEngine(tierBody, twin);
		const initIdx = _engine.funcMap.symbolIndices.get(tierBody);
		if (newIdx < 0 || initIdx == null) return false;
		_engine.funcMap.ctorIndices.set(constructorKey(cls, body), newIdx);
		_engine.funcMap.symbolIndices.set(body, initIdx);
	}
	return true;
}

function ensureCtorBodyIntoEngine(body: Symbol, owner: Symbol): int32 {
	if (constructorKey(owner, body) == owner) return ensureCompiledIntoEngine(owner);
	const held = _engine.funcMap.ctorIndices.get(body);
	if (held != null) return held;
	_engine.funcMap.ctorIndices.delete(owner);
	ensureCompiledIntoEngine(owner);
	return _engine.funcMap.ctorIndices.get(body) ?? -1;
}

function ensureCompiledIntoEngine(sym: Symbol): int32 {
	if (_engine == null) return -1;
	if (sym.ctorOwner != null) return ensureCtorBodyIntoEngine(sym, sym.ctorOwner!);
	recordBodyRead(sym.modulePath);
	const tierSym = raiserTierOf(sym) ?? jsTierOf(sym);
	if (tierSym == sym) return -1;
	if (tierSym != null) return ensureCompiledIntoEngine(tierSym);
	const isClass = sym.symbolKind == SymbolKind.Class;
	if (!isRoutineSym(sym) && !isClass) return -1;
	const declaringClass = isClass ? null : declaringClassOf(sym);
	if (declaringClass != null && ensureCompiledIntoEngine(declaringClass) >= 0) {
		const withClass = _engine.funcMap.symbolIndices.get(sym);
		if (withClass != null) return withClass;
	}
	const counterpart = raiserCounterpart(sym);
	if (counterpart != sym) {
		const counterpartIdx = ensureCompiledIntoEngine(counterpart);
		if (counterpartIdx >= 0) _engine.funcMap.symbolIndices.set(sym, counterpartIdx);
		return counterpartIdx;
	}
	const name = isClass ? sym.name + "_new" : sym.name;
	const seenIdx = isClass ? _engine.funcMap.ctorIndices.get(sym) : _engine.funcMap.symbolIndices.get(sym);
	if (seenIdx != null) return seenIdx;
	if (sym.declNode == null || hasHostCallback(_engine.funcMap, sym)) return -1;
	if (sym.symFlags.has(SymbolFlag.GeneratedOp)) return compileLiftedOpIntoEngine(sym);
	_engineBodyNames.push(sym.name);
	const homeOutsideBuild = lookupModuleCtx(engineInstantiation(), sym.modulePath) == null;
	const vmStd = isVmPreludeSym(sym) || (homeOutsideBuild && isVmStdHelper(sym));
	const checkedByVmPrelude = isVmPreludeSym(sym) || isVmStdHelper(sym);
	if (checkedByVmPrelude && isCheckedRoutineDecl(sym.declNode)) {
		return compileCheckedBodyIntoEngine(sym, sym.declNode, isClass ? name : "$comptime:helper", preludeBodyCtx(raiserPreludeCtx(), sym.modulePath, engineInstantiation()));
	}
	const checkedBy = _engine.instanceCtxs.get(sym);
	if (checkedBy != null && isCheckedRoutineDecl(sym.declNode)) {
		const bodyCtx = sym.modulePath == checkedBy.modulePath ? checkedBy : engineBodyCtx(sym.modulePath, sym);
		if (bodyCtx != null) return compileCheckedBodyIntoEngine(sym, sym.declNode, "$comptime:helper", bodyCtx);
	}
	let recheckReason = vmStd ? "vm std" : "";
	if (recheckReason == "") {
		const lowered = lowerBuildCheckedHelper(sym);
		if (lowered.blockedBy == "") return lowered.idx;
		recheckReason = lowered.blockedBy;
		const twin = vmPreludeTwin(sym);
		if (twin == sym) return -1;
		if (twin != null) {
			if (isClass && (declaresSeveralCtorBodies(sym) || declaresSeveralCtorBodies(twin))) {
				if (!indexCtorBodiesOfTier(sym, twin)) return -1;
				indexMembersAsRechecked(sym.declNode, twin.declNode);
				return _engine.funcMap.ctorIndices.get(sym) ?? -1;
			}
			const twinIdx = ensureCompiledIntoEngine(twin);
			if (twinIdx >= 0 && isClass) {
				_engine.funcMap.ctorIndices.set(sym, twinIdx);
				indexMembersAsRechecked(sym.declNode, twin.declNode);
			} else if (twinIdx >= 0) _engine.funcMap.symbolIndices.set(sym, twinIdx);
			return twinIdx;
		}
	}
	noteRecheck(recheckReason);
	const seedCtx = seedCtxForSym(sym);
	const seeds = instanceTypeParamSeeds(sym);
	let exts: ExtensionMethod[] = [];
	if (vmStd) {
		for (const s of vmStdSeeds(sym)) seeds.push(s);
	} else if (seedCtx != null) {
		for (const s of moduleScopeNamed(seedCtx.table)) {
			if (!isClass || s.name != sym.name) seeds.push(raiserCounterpartSeed(s));
		}
		exts = seedExtensionsOf(seedCtx, isClass ? sym : null);
	}
	const clone = sourceDeclOf(sym) ?? cloneNodeForCheck(sym.declNode);
	let engineName = name;
	if (clone.kind == NodeKind.FunctionDecl) {
		engineName = "$comptime:helper";
		(clone.data as FunctionDeclData).fnName = engineName;
	}
	callComptimeHelperPreparer(clone, seedCtx != null ? seedCtx : _engine.token, heapHandles(_engine.vm.objectHeap));
	if (_engine.token != null) callHelperBindSymBaker(clone, sym, _engine.token);
	if (isClass) declareReplica(clone, sym);
	defer forgetReplica(clone);
	const decls: Node[] = [clone];
	const program = createNode(NodeKind.Program, { programStmts: decls }, synthToken(sym.declNode.location));
	_engineRecheckCount += 1;
	const compiled = compileProgramIntoEngine(program, seeds, exts, engineName, sym.modulePath, sym);
	if (isClass) indexMembersAsRechecked(sym.declNode, clone);
	const idx = isClass && declaresSeveralCtorBodies(sym) ? indexCtorBodiesAsRechecked(sym, clone) : compiled.idx;
	for (const e of compiled.errors) {
		if (e.severity != Severity.Error) continue;
		_engine.helperErrors.push({
			message: `helper '${name}': ${e.message}`,
			line: e.line, column: e.column, endLine: e.endLine, endColumn: e.endColumn,
			fatal: e.fatal, severity: e.severity, tags: e.tags,
		});
	}
	return idx;
}

export function releaseEngineHeaps(): void {
	if (_engine != null) vmReleaseHeaps(_engine.vm);
}

export function evalProgramViaEngine(program: Node, token: CheckerContext, fnName: string): RaiserContext {
	const result = compileIntoEngineSeeded(program, token, fnName, token, enclosingScopeNamed(token.table));
	if (result == null as unknown as EngineMacroResult) return createContext(null);
	let refused = false;
	if (result.errors != null) {
		for (const e of result.errors) {
			if (e.severity != Severity.Error) continue;
			addError(token, `@comptime block: ${e.message}`, e.line, e.column);
			refused = true;
		}
	}
	if (refused || result.funcIdx < 0) return createContext(null);
	const noArgs: RaiserValue[] = [];
	const resultVal = callWithComptimeHostPolicy(result.vm, result.funcIdx, noArgs, token.modulePath);
	if (result.vm.diagMessage != "") {
		const diagMsg = result.vm.diagMessage;
		result.vm.diagMessage = "";
		addError(token, `@comptime block: ${diagMsg}`, result.vm.diagLine as int32, result.vm.diagColumn as int32);
	}
	return {
		mod: result.vm.mod,
		hasModule: true,
		lastResult: resultVal,
		lastOutput: result.vm.output,
		arrayHeap: result.vm.arrayHeap,
		objectHeap: result.vm.objectHeap,
		lastError: result.vm.error,
		comptime: result.vm.comptime,
		orphanFailures: [],
	};
}

// --- Test helper ---

function evalFull(code: string): RaiserContext {
	const parseResult = parseSource(code, createDefineTable());
	if (!parseResult.ok) {
		unreachable;
		return createContext(null);
	}
	return evalASTFull(parseResult.value, compileHostRoutines(null));
}

function compileLowered(code: string, routines: HostRoutines, queued: CheckerError[] = []): RaiserModule {
	const parseResult = parseSource(code, createDefineTable());
	if (!parseResult.ok) { unreachable; }
	const program = parseResult.value;
	const checkerCtx = checkProgram(program);
	const lifted = freshLiftedOps();
	const funcMap = createFuncMap(checkerCtx.dispatchRegistry, routines, stdPathOf(checkerCtx));
	const compiled = underLiftedOps(lifted, (): RaiserModule => generateRaiserProject([guardFailModule(checkerCtx, lifted, routines), { modulePath: "main", program: lowerForRaiser(program, checkerCtx, lifted, new CallInlining([], routines)) }], funcMap));
	for (const e of funcMap.errors) queued.push(e);
	return compiled;
}

// A guarded module binding read calls the prelude's msModuleBindingUninitialized; a program compiled on its own links that
// routine beside it, as a project links the module that declares it.
function guardFailModule(checkerCtx: CheckerContext, lifted: LiftedOpsState, routines: HostRoutines): RaiserModuleInput {
	const guardFail = checkerCtx.compilerFuncs.get("msModuleBindingUninitialized");
	if (guardFail == null || guardFail.declNode == null) throw new Error("internal: the checked prelude declares no msModuleBindingUninitialized to link beside a guarded module binding read");
	const failProgram = createNode(NodeKind.Program, { programStmts: [cloneNodeKeepSem(guardFail.declNode!)] }, synthToken(guardFail.declNode!.location));
	return { modulePath: guardFail.modulePath, program: lowerForRaiser(failProgram, checkerCtx, lifted, new CallInlining([], routines)) };
}

// Full pipeline — returns the VM so heap state is inspectable.
function evalVM(code: string, queued: CheckerError[] = [], routines: HostRoutines = compileHostRoutines(null)): RaiserVM {
	return execModule(compileLowered(code, routines, queued), routines, false);
}

test "engine: an extern routine read as a value calls its host bridge when stored, passed or held in an array" {
	const vm = evalVM("extern function magnitude(x: float64): float64 from \"fabs\";"
		+ " extern function lift(x: float64, y: float64): float64 from \"pow\";"
		+ " function apply(g: (x: float64) => float64, x: float64): float64 { return g(x); }"
		+ " const f = magnitude;"
		+ " const fs: ((x: float64, y: float64) => float64)[] = [lift];"
		+ " console.log(`${f(-2.5)} ${apply(magnitude, -1.5)} ${fs[0](2.0, 10.0)}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "2.5 1.5 1024\n", vm.output;
}

function heldStdRoutine(path: string, name: string): Symbol {
	const scopes = raiserPreludeCtx().preludeModuleScopes;
	for (const key of scopes.keys()) {
		if (!key.endsWith(path)) continue;
		for (const s of scopes.get(key)!) {
			if (s.name == name) return s;
		}
	}
	unreachable;
	return null as unknown as Symbol;
}

function buildRoutineBeside(keep: Node[], held: Symbol, source: string): Symbol {
	const parsed = parseSource(source, engineDefines());
	if (!parsed.ok) { unreachable; }
	const sym = makeSymbolState(held.name, SymbolKind.Function, null, false, SymbolState.Shaped);
	keep.push(parsed.value);
	sym.declNode = (parsed.value.data as ProgramData).programStmts[0];
	sym.modulePath = held.modulePath.slice(0, held.modulePath.length - 4) + ".cms";
	return sym;
}

test "engine: a build routine binds to the Raiser variant of its name only when both declare the same signature" {
	const held = heldStdRoutine("std/core/string/bytes.rms", "utf8Text");
	const keep: Node[] = [];
	const same = buildRoutineBeside(keep, held, "function utf8Text(raw: string, surrogates: boolean): string { return raw; }");
	assert raiserCounterpart(same) == held, "the same signature does not bind its Raiser variant";
	const others = [
		"function utf8Text(raw: string): string { return raw; }",
		"function utf8Text<T>(raw: T, surrogates: boolean): string { return \"\"; }",
		"function utf8Text(this raw: string, surrogates: boolean): string { return raw; }",
		"function utf8Text(this typeof Buffer, raw: string, surrogates: boolean): string { return raw; }",
	];
	for (const source of others) {
		const own = buildRoutineBeside(keep, held, source);
		assert raiserCounterpart(own) == own, `bound to a Raiser variant of another signature: ${source}`;
	}
}

test "engine: a check the engine starts on its own leaves the comptime block's outer context as it found it" {
	keepingComptimeOuter((): void => {
		const block = createNode(NodeKind.Program, { programStmts: [] }, synthToken(makeLoc(1, 1)));
		const nested = createNode(NodeKind.Program, { programStmts: [] }, synthToken(makeLoc(2, 1)));
		setOuterProgramForComptime(block);
		const held = getComptimeOuterCtx()!;
		keepingComptimeOuter((): void => {
			setOuterProgramForComptime(nested);
			clearOuterCheckContext();
		});
		assert getComptimeOuterCtx() == held && held.program == block, "a nested check left its own module as the block's outer context";
	});
}

const FAMILY_BASE = "/engine/base.ms";
const FAMILY_MAIN = "/engine/main.ms";

function familyMethod(base: Symbol, line: int32): Symbol {
	const method = makeSymbol("Base_name", SymbolKind.Function, createFunction([base.symbolType!], ["this"], stringType()), false);
	method.modulePath = FAMILY_BASE;
	method.location = makeLoc(line, 1);
	return method;
}

// One engine compile of FAMILY_MAIN that reads Base.name, during which FAMILY_BASE is bound again and records
// `rebound` as its method; answers whether the compile is still live once the engine settles.
function engineCompileAcrossRebind(rebound: (base: Symbol, first: Symbol) => Symbol): boolean {
	const registry = createDispatchRegistry();
	const body = createStruct("Base", [], [], false);
	const base = makeSymbol("Base", SymbolKind.Class, createRef(body), false);
	base.modulePath = FAMILY_BASE;
	body.sym = base;
	const first = familyMethod(base, 2);
	dispatchRecordMethod(registry, base, "name", first);
	const outer = swapEngine(freshEngine(registry, compileHostRoutines(null), null as unknown as CheckerContext, null as unknown as ModuleGraph));
	try {
		_engine.importsOf = (path: string): string[] => path == FAMILY_MAIN ? [FAMILY_BASE] : [];
		const before = _engine.image.functions.length as int32;
		const frame = openEngineFrame();
		try {
			readingEngineFamilies(registry, (): void => {
				dispatchDeclaredEntry(registry, base, "name");
				const at = forgetDispatchOfModule(registry, FAMILY_BASE);
				dispatchRecordMethod(registry, base, "name", rebound(base, first));
				placeDispatchOfModule(registry, FAMILY_BASE, at);
				_engine.image.functions.push(createRaiserFunction("probe", [raiserABC(RaiserOpcode.Halt, 0, 0, 0)], [], 0, 0, 2));
			});
		} finally {
			closeEngineFrame(frame, before, null, FAMILY_MAIN);
		}
		settleEngine();
		return _engine.groups[0].live;
	} finally {
		swapEngine(outer);
	}
}

test "engine: a module bound again while an engine compile reads dispatch keeps the compile when its entries come back the same" {
	assert engineCompileAcrossRebind((base: Symbol, first: Symbol): Symbol => first), "the compile was dropped though the family it read did not move";
}

test "engine: a module bound again while an engine compile reads dispatch drops the compile when a family it read moved" {
	assert !engineCompileAcrossRebind((base: Symbol, first: Symbol): Symbol => familyMethod(base, 7)), "the compile stayed live on the family it read before the bind moved it";
}

test "engine: a dispatch change under an engine compile inside a cached query is still refused" {
	const registry = createDispatchRegistry();
	const outer = swapEngine(freshEngine(registry, compileHostRoutines(null), null as unknown as CheckerContext, null as unknown as ModuleGraph));
	const query = installDispatchReadSink(registry, (owner: Symbol, method: string): void => {});
	let message = "";
	try {
		const before = _engine.image.functions.length as int32;
		const frame = openEngineFrame();
		try {
			readingEngineFamilies(registry, (): void => { forgetDispatchOfModule(registry, FAMILY_BASE); });
		} catch (e) {
			message = (e as Error).message;
		} finally {
			closeEngineFrame(frame, before, null, FAMILY_MAIN);
		}
	} finally {
		installDispatchReadSink(registry, query);
		swapEngine(outer);
	}
	assert message == "internal: dispatch changed during a cached query", message;
}

test "engine: an extern routine with no host bridge read as a value is refused by its name" {
	const vm = evalVM("extern function nowhere(x: float64): float64; const f = nowhere; console.log(`${f(1.0)}`);");
	assert vm.error.indexOf("no host bridge for 'nowhere'") >= 0, vm.error;
}

// The program stops on a trap before its globals are destroyed, so the cells it built are still in the heap.
function evalLive(code: string): RaiserVM {
	return evalVM(code + " const stopper: int32[] = []; console.log(stopper[1]);");
}

test "engine: an enum converts to an integer type as its ordinal does, as on C and JS" {
	const decl = "enum E { Neg = -5, Big = 1000000000 } let e: E[] = [E.Neg, E.Big];";
	const ok = evalVM(decl + " console.log(`${e[0] as uint8} ${e[0] as uint16} ${e[1] as uint8} ${e[0] as int64} ${e[1] as float64}`);");
	assert ok.error == "", ok.error;
	assert ok.output == "251 65531 0 -5 1000000000\n", ok.output;
	const narrow = evalVM(decl + " console.log(`${e[1] as int16}`);");
	assert narrow.error.indexOf("value 1000000000 not in range -32768 .. 32767") >= 0, narrow.error;
}

test "engine: a value outside an enum's members stops the conversion into it" {
	const decl = "enum D { A, B, C } let i: int32[] = [3]; let z: float64[] = [0.0, 1.5];";
	const fromInt = evalVM(decl + " console.log(`${i[0] as D}`);");
	assert fromInt.error.indexOf("value 3 not in range 0 .. 2") >= 0, fromInt.error;
	const fromNaN = evalVM(decl + " console.log(`${(z[0] / z[0]) as D}`);");
	assert fromNaN.error.indexOf("value NaN not in range 0 .. 2") >= 0, fromNaN.error;
	const fromFloat = evalVM(decl + " console.log(`${(z[1] as D) as int32}`);");
	assert fromFloat.error == "", fromFloat.error;
	assert fromFloat.output == "1\n", fromFloat.output;
}

test "engine: a uint64 past int64 converted into an enum stops with its unsigned value, as on C and JS" {
	const decl = "enum D { A, B, C } enum S { Neg = -5, Zero = 0, One = 1 }" +
		" let u: uint64[] = [9223372036854775808, 18446744073709551613, 1];";
	const past = evalVM(decl + " console.log(`${(u[0] as D) as int32}`);");
	assert past.error.indexOf("value 9223372036854775808 not in range 0 .. 2") >= 0, past.error;
	const negative = evalVM(decl + " console.log(`${(u[1] as S) as int32}`);");
	assert negative.error.indexOf("value 18446744073709551613 not in range -5 .. 1") >= 0, negative.error;
	const ok = evalVM(decl + " console.log(`${(u[2] as D) as int32} ${(u[2] as S) as int32}`);");
	assert ok.error == "", ok.error;
	assert ok.output == "1 1\n", ok.output;
}

test "engine: a bigint keeps every digit through arithmetic and a cast back" {
	const ok = evalVM("const a = 18446744073709551615n; console.log(`${a * a + 1n} ${(a - 1n) as float64 > 1.0} ${a as float64}`);");
	assert ok.error == "", ok.error;
	assert ok.output == "340282366920938463426481119284349108226 true 18446744073709552000\n", ok.output;
}

test "engine: a conversion into char stops outside 0 .. 255 and truncates a float, as on C and JS" {
	const decl = "let a: int32[] = [-1, 300, 200]; let f: float64[] = [300.7, 65.9];";
	assert evalVM(decl + " console.log(`${(a[0] as char) as int32}`);").error.indexOf("value -1 not in range 0 .. 255") >= 0;
	assert evalVM(decl + " console.log(`${(a[1] as char) as int32}`);").error.indexOf("value 300 not in range 0 .. 255") >= 0;
	assert evalVM(decl + " console.log(`${(f[0] as char) as int32}`);").error.indexOf("value 300.7 not in range 0 .. 255") >= 0;
	assert evalVM(decl + " const c = a[2] as char; console.log(`${c as int8}`);").error.indexOf("value 200 not in range -128 .. 127") >= 0;
	const ok = evalVM(decl + " const c = a[2] as char; console.log(`${(f[1] as char) as int32} ${c as int16} ${c as uint8}`);");
	assert ok.error == "", ok.error;
	assert ok.output == "65 200 200\n", ok.output;
}

test "engine: byteLength counts UTF-8 bytes independently from UTF-16 length" {
	const ctx = evalVM("const value = 'é😀'; console.log(value.byteLength); console.log(value.length);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "6\n3\n", ctx.output;
}

test "engine: conditional return retains a fallthrough terminator" {
	const ctx = evalVM("function emit(value: boolean): void { if (value) console.log('value'); else return; } emit(true); emit(false); console.log('end');");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "value\nend\n", ctx.output;
}

test "engine: explicit exit coerces its number and aborts module initialization" {
	const ctx = evalVM("console.log('before'); process.exit(7); console.log('after');");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "before\n", ctx.output;
	assert ctx.exitValue.kind == RaiserValueKind.Int;
	assert ctx.exitValue.intVal == 7;
}

test "engine: exit inside a spawned strand ends the program with its code" {
	const ctx = evalVM("function quit(): int32 { process.exit(3); return 0; }"
		+ " console.log('armed'); const f = spawn(() => quit());"
		+ " let n: int32 = 0; while (n < 1000) { n += 1; }"
		+ " console.log(`after ${await f}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "armed\n", ctx.output;
	assert ctx.exitValue.kind == RaiserValueKind.Int;
	assert ctx.exitValue.intVal == 3;
}

test "engine: for-of stops when its body changes the array length, a catch around it sees nothing" {
	const run = "function run(mode: int32): string { const arr: int32[] = [1, 2, 3]; let seen = ''; for (const x of arr) { seen = seen + String(x) + ','; if (seen.length > 20) break; if (mode == 0) arr.push(x); if (mode == 1 && x == 1) { arr.push(9); continue; } if (mode == 2) { arr.push(9); break; } } return 'finished ' + seen; }";
	for (const mode of [0, 1]) {
		const stops = evalVM(run + ` try { console.log(run(${mode})); } catch (e) { console.log('caught'); }`);
		assert stops.error.contains("the length of the array changed while iterating over it"), stops.error;
		assert stops.output == "", stops.output;
	}
	const quiet = evalVM(run + " console.log(run(2)); console.log(run(3));");
	assert quiet.error == "", quiet.error;
	assert quiet.output == "finished 1,\nfinished 1,2,3,\n", quiet.output;
}

test "engine: a for-of over a string yields its code points as strings" {
	const ctx = evalVM("let n = 0; let sum = 0; for (const c of 'h\u00e9llo') { n += 1; sum += c.charCodeAt(0); } console.log(n, sum);"
		+ " let s = 'ab'; let seen = ''; for (const c of s) { seen = seen + c + '|'; console.log(c); if (c == 'a') continue; seen = seen + '!'; }"
		+ " console.log(seen); for (const c of 'xyz') { if (c == 'y') break; console.log(`${c}`); }");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "5 664\na\nb\na|b|!\nx\n", ctx.output;
}

test "engine: a for-of over a generator runs it as a state machine" {
	const ctx = evalVM("class Bag { items: int32[] = []; }"
		+ " function* toItems(this b: Bag): Iterator<int32> { for (const x of b.items) yield x; }"
		+ " function* toPairs(this b: Bag): Iterator<[string, int32]> { for (const x of b.items) { const p: [string, int32] = ['k' + x.toString(), x]; yield p; } }"
		+ " const b = new Bag(); b.items.push(4); b.items.push(5); b.items.push(6);"
		+ " for (const x of b) { if (x == 6) break; console.log(x); } for (const [k, v] of b) { if (v == 5) continue; console.log(k); }"
		+ " function* upTo(n: int32): Iterator<int32> { let i: int32 = 0; try { while (i < n) { yield i; i = i + 1; } } finally { console.log('done'); } }"
		+ " let sum: int32 = 0; for (const i of upTo(4)) { if (i == 1) continue; sum = sum + i; } console.log(sum);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "4\n5\nk4\nk6\ndone\n5\n", ctx.output;
}

test "engine: an object keeps its class, which instanceof and a checked conversion test" {
	const ctx = evalVM("class A { a: int32 = 1; } class B extends A { b: int32 = 2; } class C extends B { } class D extends A { }"
		+ " const x: A = new C(); const d: A = new D(); const n: A | null = null; const u: unknown = new B();"
		+ " console.log(x instanceof B, x instanceof C, x instanceof D, d instanceof A, n instanceof A, u instanceof B, u instanceof C);"
		+ " console.log((x as B).b, (n as B | null) == null); console.log((d as B).b);");
	assert ctx.error == "invalid object conversion: D is not B", ctx.error;
	assert ctx.output == "true true false true false true false\n2 true\n", ctx.output;
}

test "engine: instanceof reads the class display through a 3-level chain, a sibling, an unrelated class and an object literal" {
	const ctx = evalVM("class A { a: int32 = 1; } class B extends A { } class C extends B { } class D extends A { } class E { } class F extends C { }"
		+ " const f: A = new F(); const c: A = new C(); const d: A = new D(); const a: A = new A(); const e: unknown = new E(); const lit: unknown = { a: 1 }; const w: unknown = 5;"
		+ " console.log(f instanceof A, f instanceof B, f instanceof C, f instanceof F, f instanceof D, f instanceof E);"
		+ " console.log(c instanceof F, c instanceof C, c instanceof B, d instanceof B, d instanceof A, a instanceof D, a instanceof A);"
		+ " console.log(e instanceof A, e instanceof E, lit instanceof A, lit instanceof E, w instanceof A);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "true true true true false false\nfalse true true false true false true\nfalse true false false false\n", ctx.output;
}

function moduleClassTypes(mod: RaiserModule): RaiserClassType[] {
	const all: RaiserClassType[] = [];
	for (const f of mod.functions) for (const t of f.classTypes) all.push(t);
	return all;
}

function moduleClassNamed(mod: RaiserModule, name: string): RaiserClassType | null {
	for (const t of moduleClassTypes(mod)) if (t.name == name) return t;
	return null;
}

test "engine: a class's display holds the ids of its ancestors by depth, and a layout without a class holds none" {
	const ctx = evalVM("class A { a: int32 = 1; } class B extends A { } class C extends B { } const c = new C(); const b = new B(); const o = { a: 1 }; console.log('ok');");
	assert ctx.error == "", ctx.error;
	let seenC = false;
	let seenB = false;
	for (const t of moduleClassTypes(ctx.mod)) {
		if (t.name == "C") {
			seenC = true;
			assert t.depth == 2 && t.display.length == 3, `${t.depth} ${t.display.length}`;
		}
		if (t.name == "B") {
			seenB = true;
			assert t.depth == 1 && t.display.length == 2, `${t.depth} ${t.display.length}`;
		}
		if (t.name == "") assert t.depth == -1 && t.display.length == 0;
	}
	assert seenC && seenB;
	const c = moduleClassNamed(ctx.mod, "C");
	const b = moduleClassNamed(ctx.mod, "B");
	assert c!.display[0] == b!.display[0] && c!.display[1] == b!.display[1] && c!.display[2] != b!.display[1];
}

test "engine: a class appended to the live image after its ancestors keeps their ids" {
	const outerPr = parseSource("class A { a: int32 = 1; } class B extends A { } class C extends B { } class D extends A { }", createDefineTable());
	assert outerPr.ok;
	const outerCtx = checkProgram(outerPr.value);
	const first = parseSource("export function __first(): number { const b: A = new B(); return (b instanceof A ? 1 : 0) + (b instanceof C ? 2 : 0); }", createDefineTable());
	assert first.ok;
	const r1 = compileMacroIntoEngine(first.value, outerCtx, "__first", outerCtx);
	assert r1.errors.length == 0, r1.errors.length > 0 ? r1.errors[0].message : "";
	const later = parseSource("export function __later(): number { const c: A = new C(); const d: A = new D(); return (c instanceof A ? 1 : 0) + (c instanceof B ? 2 : 0) + (c instanceof D ? 4 : 0) + (d instanceof B ? 8 : 0) + (d instanceof A ? 16 : 0); }", createDefineTable());
	assert later.ok;
	const r2 = compileMacroIntoEngine(later.value, outerCtx, "__later", outerCtx);
	assert r2.errors.length == 0, r2.errors.length > 0 ? r2.errors[0].message : "";
	const noArgs: RaiserValue[] = [];
	assert callWithComptimeHostPolicy(r2.vm, r1.funcIdx, noArgs, "").intVal == 1;
	assert callWithComptimeHostPolicy(r2.vm, r2.funcIdx, noArgs, "").intVal == 19;
	const b = moduleClassNamed(r2.vm.mod, "B");
	const c = moduleClassNamed(r2.vm.mod, "C");
	assert b != null && c != null;
	assert c!.display[0] == b!.display[0] && c!.display[1] == b!.display[1];
}

test "engine: each constructor body runs for the new that picks it, in the program that first names its class and in a later one" {
	const outerPr = parseSource("class P { x: int32 = 1; constructor() { this.x = 2; } constructor(x: int32) { this.x = x + 10; } }"
		+ " class G<V> { items: V[] = []; constructor() {} constructor(v: V) { this.items.push(v); } }", createDefineTable());
	assert outerPr.ok;
	const outerCtx = checkProgram(outerPr.value);
	const first = parseSource("export function __first(): int32 { return new P().x * 10 + (new G<int32>().items.length as int32); }", createDefineTable());
	assert first.ok;
	const r1 = compileMacroIntoEngine(first.value, outerCtx, "__first", outerCtx);
	assert r1.errors.length == 0, r1.errors.length > 0 ? r1.errors[0].message : "";
	const later = parseSource("export function __later(): int32 { return new P(5).x * 10 + (new G<int32>(7).items.length as int32) + (new G<int32>().items.length as int32); }", createDefineTable());
	assert later.ok;
	const r2 = compileMacroIntoEngine(later.value, outerCtx, "__later", outerCtx);
	assert r2.errors.length == 0, r2.errors.length > 0 ? r2.errors[0].message : "";
	const noArgs: RaiserValue[] = [];
	assert callWithComptimeHostPolicy(r2.vm, r1.funcIdx, noArgs, "").intVal == 20;
	assert callWithComptimeHostPolicy(r2.vm, r2.funcIdx, noArgs, "").intVal == 151;
}

test "engine: an as into a narrower literal union stops on a value outside it" {
	const strings = evalVM("type Wide = 'a' | 'b' | 'c'; type Narrow = 'a' | 'b'; function r(x: Wide | null): Wide | null { return x; }"
		+ " const n: Narrow | null = r(null) as Narrow | null; console.log(r('b') as Narrow | null, n); console.log(r('c') as Narrow | null);");
	assert strings.error.startsWith("invalid union conversion: \"c\" is not "), strings.error;
	assert strings.output == "b null\n", strings.output;
	const numbers = evalVM("type Wide = 1 | 2 | 3; type Narrow = 1 | 2; function r(x: int32): int32 { return x; }"
		+ " const k: Narrow = r(2) as Narrow; console.log(k); const w: Narrow = r(3) as Narrow; console.log(w);");
	assert numbers.error.startsWith("invalid union conversion: 3 is not "), numbers.error;
	assert numbers.output == "2\n", numbers.output;
}

test "engine: a value of a literal union is a value of its base type, as on C" {
	const ops = evalVM("type L = 'ab' | 'c'; function cat(x: L, y: L): string { return x + y; } function lt(x: L, y: L): boolean { return x < y; }"
		+ " console.log(cat('ab', 'c'), lt('c', 'ab'), lt('ab', 'c'));");
	assert ops.error == "", ops.error;
	assert ops.output == "abc false true\n", ops.output;
}

function fieldNames(heap: RaiserObjectHeap, handle: int64): string[] {
	const names: string[] = [];
	for (let i = 0; i < heapObjectFieldCount(heap, handle); i += 1) names.push(heapObjectFieldNameAt(heap, handle, i));
	return names;
}

test "engine: an instance holds its declared fields only, and the receiver's class picks the override" {
	const ctx = evalFull("class A { x: int32 = 1; get(): int32 { return this.x; } tag(): int32 { return 1; } }"
		+ " class B extends A { y: int32 = 2; tag(): int32 { return 2; } } class C extends B { tag(): int32 { return 3; } }"
		+ " function who(a: A): int32 { return a.tag() * 10 + a.get(); }"
		+ " const b = new B(); b.y = who(new A()) * 10000 + who(b) * 100 + who(new C()); return b;");
	const names = fieldNames(ctx.objectHeap, ctx.lastResult.intVal);
	assert names.length == 2 && names.includes("x") && names.includes("y"), names.join(",");
	assert heapObjectGetField(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "y").intVal == 112131;
}

test "engine: a subclass with no constructor holds its parent's fields first, as its type lays them out" {
	const ctx = evalFull("class A { x: int32 = 1; } class B extends A { y: int32 = 2; } return new B();");
	const names = fieldNames(ctx.objectHeap, ctx.lastResult.intVal);
	assert names.join(",") == "x,y", names.join(",");
}

test "engine: a for-of over a string iterates the string it started with when the body rebinds the variable" {
	const ctx = evalVM("let s = 'abc'; let seen = ''; try { for (const c of s) { seen = seen + c; s = s + 'd'; } } catch (e) { console.log('raised after ' + seen); } console.log(seen);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "abc\n", ctx.output;
}

test "engine: struct assignment preserves the source value" {
	const r = evalFull("struct S { x: int32; } let a: S = { x: 1 };"
		+ " let b = a; b.x = 2; return a.x * 10 + b.x;");
	assert r.lastError == "";
	assert r.lastResult.intVal == 12;
}

test "engine: shared arrays copy their value elements" {
	const ctx = evalVM("struct Item { value: int32; } const item: Item = { value: 1 }; const items: Item[] = [item]; items[0].value = 2; console.log(item.value); console.log(items[0].value);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "1\n2\n", ctx.output;
}

test "engine: recursive value copy plans preserve the source tree" {
	const ctx = evalVM("struct Tree { value: int32; children: Vec<Tree>; } const tree: Tree = { value: 1, children: [{ value: 2, children: [] }] }; const copy = tree; copy.children[0].value = 3; console.log(tree.children[0].value); console.log(copy.children[0].value);");
	assert ctx.error == "";
	assert ctx.output == "2\n3\n";
}

test "engine: nested value copy retains reference identity under ORC" {
	const vm = evalVM("interface R { x: int32; }"
		+ " struct S { child: Vec<int32>; shared: R; }"
		+ " let a: S = { child: [1], shared: { x: 1 } };"
		+ " let b = a; b.child.push(2); b.shared.x = 3;"
		+ " return a.child.length * 100 + b.child.length * 10 + a.shared.x;");
	assert vm.error == "";
	assert vm.exitValue.intVal == 123;
}

test "engine: value copy preserves Span fields and Span bindings" {
	const r = evalFull("struct S { view: Span<int32>; } function run(): int32 { let a: Vec<int32> = [1];"
		+ " let view: Span<int32> = a; let box: S = { view: a }; let copy = box;"
		+ " view[0] = 4; copy.view[0] = 7; return a[0]; } return run();");
	assert r.lastError == "";
	assert r.lastResult.intVal == 7;
}

test "engine: global initialization runs once and functions read its storage" {
	const r = evalFull("let calls: int32 = 0;"
		+ " function next(): int32 { calls += 1; return calls; }"
		+ " const first = next(); return calls * 100 + first * 10 + first;");
	assert r.lastError == "";
	assert r.lastResult.intVal == 111;
}

test "engine: global updates retain prefix and postfix values" {
	const r = evalFull("let calls: int32 = 1;"
		+ " function next(): int32 { const before = calls++; const after = ++calls;"
		+ " return before * 10 + after; } return next() * 10 + calls;");
	assert r.lastError == "";
	assert r.lastResult.intVal == 133;
}

test "engine: object spread copies owned fields and applies overrides" {
	const r = evalFull("struct S { x: int32; items: Vec<int32>; } let calls: int32 = 0;"
		+ " function source(): S { calls += 1; return { x: 1, items: [2] }; }"
		+ " const base = source(); let changed: S = { ...base, x: 3 };"
		+ " changed.items.push(4); return calls * 100 + base.items.length * 10 + changed.x;");
	assert r.lastError == "";
	assert r.lastResult.intVal == 113;
}

test "engine: object spread evaluates a call operand once" {
	const r = evalFull("struct S { x: int32; y: int32; } let calls: int32 = 0;"
		+ " function source(): S { calls += 1; return { x: 1, y: 2 }; }"
		+ " const changed: S = { ...source(), x: 3 }; return calls * 10 + changed.x;");
	assert r.lastError == "";
	assert r.lastResult.intVal == 13;
}

test "engine: array spread preserves source ownership" {
	const r = evalFull("const source: Vec<int32> = [1, 2];"
		+ " let extended: Vec<int32> = [...source, 3]; extended[0] = 9;"
		+ " return source[0] * 100 + source.length * 10 + extended.length;");
	assert r.lastError == "";
	assert r.lastResult.intVal == 123;
}

test "engine: a class field with no initializer holds its type's zero value" {
	const vm = evalVM("struct Inner { x: int32; tag: string; }"
		+ " class Box { n: int32; f: float64; flag: boolean; name: string; items: Vec<int32>; inner: Inner; }"
		+ " const b = new Box();"
		+ " console.log(`${b.n} ${b.f} ${b.flag} [${b.name}] ${b.items.length} ${b.inner.x} [${b.inner.tag}]`);");
	assert vm.error == "", vm.error;
	assert vm.output == "0 0 false [] 0 0 []\n", vm.output;
}

test "engine: a method called inside a function binds its receiver as this" {
	const vm = evalVM("class Reg { tag: string = \"reg\"; n: int32 = 3;"
		+ " echo(name: string): string { return this.tag + \":\" + name; }"
		+ " plain(): string { return this.tag; }"
		+ " bump(): int32 { this.n = this.n + 1; return this.n; } }"
		+ " function viaLocal(): string { const r = new Reg(); return r.echo(\"x\") + \" \" + r.plain(); }"
		+ " function viaParam(r: Reg): string { const b = r.bump(); return r.echo(\"y\") + \" \" + b.toString(); }"
		+ " function viaClosure(): string { const r = new Reg(); const inner = (): int32 => r.bump(); inner(); return inner().toString(); }"
		+ " const t = new Reg();"
		+ " console.log(`${t.echo(\"t\")} ${viaLocal()} ${viaParam(new Reg())} ${viaClosure()}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "reg:t reg:x reg reg:y 4 5\n", vm.output;
}

test "engine: super runs the parent constructor and a call through the base runs the override" {
	const vm = evalVM("class A { name: string; constructor(name: string) { this.name = name; }"
		+ " speak(n: int32): string { return this.name + \".\" + n.toString(); }"
		+ " intro(): string { return \"I \" + this.speak(1); } }"
		+ " class B extends A { speak(n: int32): string { return this.name + \"!\" + n.toString(); } }"
		+ " class C extends B { k: int32 = 4; constructor(name: string) { super(name + \"c\"); this.k = 5; } }"
		+ " function talk(a: A): string { return a.speak(2); }"
		+ " const all: A[] = [new A(\"a\"), new B(\"b\"), new C(\"x\")];"
		+ " for (const a of all) { console.log(`${talk(a)} ${a.intro()}`); }");
	assert vm.error == "", vm.error;
	assert vm.output == "a.2 I a.1\nb!2 I b!1\nxc!2 I xc!1\n", vm.output;
}

test "engine: the template of a method with its own type parameters is never compiled" {
	const warnings: CheckerError[] = [];
	const vm = evalVM("class Owner { tag: string = \"o\";"
		+ " wrap<T>(v: T): () => T { return (): T => v; }"
		+ " unused<T>(v: T): int32 { const f = (): int32 => 1; const g = (): T => v; return f(); }"
		+ " both<A, B>(a: A, b: B): () => () => string { return (): () => string => { const inner = (): string => String(a) + String(b); return inner; }; }"
		+ " static count<T>(xs: T[]): () => int32 { return (): int32 => xs.length as int32; } }"
		+ " const o = new Owner();"
		+ " console.log(o.tag);", warnings);
	assert vm.error == "", vm.error;
	assert warnings.length == 0, warnings.length > 0 ? warnings[0].message : "";
	assert vm.output == "o\n", vm.output;
}

test "engine: new Array(n) holds n distinct zero elements" {
	const vm = evalVM("struct E { h: int64; key: string; }"
		+ " let es: Vec<E> = new Array(3); es[2].h = 5;"
		+ " const ns = new Array<int32>(4);"
		+ " console.log(`${es.length} ${es[0].h} [${es[1].key}] ${es[2].h} ${ns.length} ${ns[3]}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "3 0 [] 5 4 0\n", vm.output;
}

test "engine: a BitSet with no initializer holds its representation's zero in every width band" {
	const narrow = evalVM("enum Small { A, B, C, D } let s: BitSet<Small>; return s;");
	assert narrow.error == "", narrow.error;
	assert narrow.exitValue.kind == RaiserValueKind.Int;
	assert narrow.exitValue.intVal == 0;
	const wide = evalVM("enum Wide { A, B, C, D, E, F, G, H, I } class Holder { w: BitSet<Wide>; } return new Holder().w;");
	assert wide.error == "", wide.error;
	assert wide.exitValue.kind == RaiserValueKind.Int;
	assert wide.exitValue.intVal == 0;
	let members = "";
	for (let i = 0; i < 70; i++) members = `${members}M${i}, `;
	const huge = evalVM(`enum Huge { ${members} } enum Small { A, B, C, D }`
		+ " class Holder { s: BitSet<Small>; h: BitSet<Huge>; }"
		+ " let h: BitSet<Huge>; h = h | Huge.M69;"
		+ " const k = new Holder(); k.h = k.h | Huge.M3;"
		+ " console.log(`${h.has(Huge.M69) ? 1 : 0}${h.has(Huge.M0) ? 1 : 0}${k.h.has(Huge.M3) ? 1 : 0}${k.h.has(Huge.M69) ? 1 : 0}${k.s.has(Small.A) ? 1 : 0}`);");
	assert huge.error == "", huge.error;
	assert huge.output == "10100\n", huge.output;
}

test "engine: a global declared without an initializer holds its type's zero value, a local must be assigned before it is read" {
	const vm = evalVM("struct P { x: int32; } let g: int32; let t: string; let v: Vec<int32>; let p: P;"
		+ " function f(c: boolean): int32 { let n: int32; if (c) { n = 4; } else { n = 5; } return n; }"
		+ " console.log(`${g} [${t}] ${v.length} ${p.x} ${f(true)} ${f(false)}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "0 [] 0 0 4 5\n", vm.output;
}

test "engine: a struct literal that omits a field stores the field's zero value" {
	const vm = evalVM("struct Inner { x: int32; }"
		+ " struct E { h: int64; v: int32; ok: boolean; tag: string; items: Vec<int32>; label: string | null; inner: Inner; }"
		+ " const e: E = { v: 1 };"
		+ " console.log(`${e.h} ${e.v} ${e.ok} [${e.tag}] ${e.items.length} ${e.label == null ? \"null\" : \"set\"} ${e.inner.x}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "0 1 false [] 0 null 0\n", vm.output;
}

const RAISER_TIER_SLEEP = "@builtin(\"SleepAsync\") extern function nap(ms: number): Promise<void> from \"msSleepAsync\";";

test "engine: sleepAsync parks the strand for at least its delay" {
	const routines = compileHostRoutines(null);
	const mod = compileLowered(RAISER_TIER_SLEEP + " await nap(30); console.log(\"woke\");", routines);
	const started = performance.now();
	const vm = execModule(mod, routines, false);
	assert vm.error == "", vm.error;
	assert vm.output == "woke\n", vm.output;
	assert performance.now() - started >= 30;
}

test "engine: a sleep armed at the end of a millisecond still waits its whole delay" {
	const vm = evalVM(RAISER_TIER_SLEEP
		+ " extern function now(): number from \"msPerformanceNow\";"
		+ " let early: int32 = 0; let i: int32 = 0;"
		+ " while (i < 40) {"
		+ "   let t = now(); while (t - ((t as int64) as number) < 0.99) { t = now(); }"
		+ "   const started = now(); await nap(2); if (now() - started < 2) { early += 1; }"
		+ "   i += 1;"
		+ " }"
		+ " console.log(`early ${early}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "early 0\n", vm.output;
}

test "engine: several sleepers armed together each wait their own delay" {
	const vm = evalVM(RAISER_TIER_SLEEP
		+ " extern function now(): number from \"msPerformanceNow\";"
		+ " function sleeper(ms: int32): int32 {"
		+ "   let t = now(); while (t - ((t as int64) as number) < 0.99) { t = now(); }"
		+ "   const started = now(); await nap(ms); return now() - started >= ms ? 1 : 0;"
		+ " }"
		+ " let ok: int32 = 0; let round: int32 = 0;"
		+ " while (round < 10) {"
		+ "   const a = spawn(() => sleeper(3)); const b = spawn(() => sleeper(1)); const c = spawn(() => sleeper(2));"
		+ "   ok += (await a) + (await b) + (await c); round += 1;"
		+ " }"
		+ " console.log(`on time ${ok}/30`);");
	assert vm.error == "", vm.error;
	assert vm.output == "on time 30/30\n";
}

test "engine: two sleepers wake in deadline order, not spawn order" {
	const vm = evalVM(RAISER_TIER_SLEEP
		+ " const b = spawn(() => { await nap(200); console.log(\"b\"); return 1; });"
		+ " const a = spawn(() => { await nap(1); console.log(\"a\"); return 1; });"
		+ " const c = spawn(() => { let n: int32 = 0; while (n < 100000) { n += 1; } return 1; });"
		+ " const r = (await b) + (await a) + (await c); console.log(`done ${r}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "a\nb\ndone 3\n";
}

test "engine: awaiting a strand that sleeps is not a deadlock" {
	const vm = evalVM(RAISER_TIER_SLEEP
		+ " const r = await spawn(() => { await nap(10); return 7; }); console.log(`${r}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "7\n";
}

test "engine: sleepAsync is refused in compile-time evaluation" {
	const r = evalFull(RAISER_TIER_SLEEP + " await nap(1); return 1;");
	assert r.lastError.includes("sleepAsync is not available in compile-time evaluation");
}

const RAISER_TIER_TASK = "@builtin(\"SleepTask\") extern function task(ms: number, f: () => void): void from \"msSleepTask\";"
	+ " @builtin(\"SleepCancel\") extern function cancel(f: () => void): void from \"msSleepCancel\";";

test "engine: a cancelled timer task never runs and leaves no timer to wait for" {
	const started = performance.now();
	const vm = evalVM(RAISER_TIER_TASK + " const f = (): void => { console.log(\"never\"); }; task(5000, f); cancel(f); console.log(\"cancelled\");");
	assert vm.error == "", vm.error;
	assert vm.output == "cancelled\n", vm.output;
	assert vm.sched.timers.items.length == 0;
	assert performance.now() - started < 2500;
}

test "engine: a throw out of a timer task is unhandled and stops the program before a later timer" {
	const vm = evalVM(RAISER_TIER_TASK + " class Boom { n: int64 = 1; } task(0, (): void => { throw new Boom(); }); task(20, (): void => { console.log(\"later\"); });");
	assert vm.error.includes("unhandled exception"), vm.error;
	assert vm.output == "", vm.output;
}

test "engine: a due timer runs between timer tasks that keep queueing each other" {
	const vm = evalVM(RAISER_TIER_TASK
		+ " let stop = false; let bounces = 0;"
		+ " function bounce(): void { bounces += 1; if (!stop) task(0, (): void => { bounce(); }); }"
		+ " bounce(); task(10, (): void => { stop = true; console.log(`due after bounces ${bounces > 1}`); });");
	assert vm.error == "", vm.error;
	assert vm.output == "due after bounces true\n", vm.output;
}

const CHILD_SLEEP = platform == "windows" ? "sleep" : "/bin/sleep";

const RAISER_TIER_CHILD = "extern function msProcChildSpawn(path: string, args: string[], cwd: string, mergeStderr: int32): int64; extern function msProcChildKill(h: int64): int32; extern function msProcChildFree(h: int64): void;";

test "engine: spawning a child is refused in compile-time evaluation" {
	const r = evalFull(RAISER_TIER_CHILD + " return msProcChildSpawn(\"/bin/sleep\", [\"5\"], \"\", 0);");
	assert r.lastError.includes("spawn is not available in compile-time evaluation");
}

test "engine: spawning a child runs at run time" {
	const vm = evalVM(RAISER_TIER_CHILD
		+ " const h = msProcChildSpawn(\"" + CHILD_SLEEP + "\", [\"5\"], \"\", 0); const killed = msProcChildKill(h); msProcChildFree(h); console.log(`${h > 0} ${killed}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "true 0\n", vm.output;
}

test "engine: shift left on int64 keeps bits past 31" {
	const r = evalSourceFull("function shl(one: int64, n: int64): int64 { return one << n; } return shl(1, 39);");
	assert r.lastError == "";
	assert r.lastResult.intVal == 549755813888;
}

test "engine: shift left on int32 sign-extends at the type width" {
	const r = evalSourceFull("function shl(one: int32, n: int32): int32 { return one << n; } return shl(1, 31);");
	assert r.lastError == "";
	assert r.lastResult.intVal == -2147483648;
}

test "engine: shift count is taken modulo the type width" {
	const r = evalSourceFull("function shl(one: int32, n: int32): int32 { return one << n; } return shl(1, 39);");
	assert r.lastError == "";
	assert r.lastResult.intVal == 128;
}

test "engine: shift left on uint32 masks to the type width" {
	const r = evalSourceFull("function shl(one: uint32, n: uint32): uint32 { return one << n; } return shl(3, 31);");
	assert r.lastError == "";
	assert r.lastResult.intVal == 2147483648;
}

test "engine: bitwise NOT on uint8 stays in the byte" {
	const r = evalSourceFull("function inv(x: uint8): uint8 { return ~x; } return inv(5);");
	assert r.lastError == "";
	assert r.lastResult.intVal == 250;
}

test "engine: shift right on uint64 is logical" {
	const r = evalSourceFull("function shl(one: uint64, n: uint64): uint64 { return one << n; } function shr(x: uint64, n: uint64): uint64 { return x >> n; } return shr(shl(1, 63), 63);");
	assert r.lastError == "";
	assert r.lastResult.intVal == 1;
}

test "engine: shift right on uint32 is logical" {
	const r = evalSourceFull("function shr(x: uint32, n: uint32): uint32 { return x >> n; } return shr(2147483648, 31);");
	assert r.lastError == "";
	assert r.lastResult.intVal == 1;
}

test "engine: signed arithmetic in range reaches the type's bounds" {
	const ctx = evalVM("function multiply(left: int16, right: int16): int16 { return left * right; }"
		+ " function negate(x: int8): int8 { return -x; } let a: int16 = 32766; a += 1; let b: int8 = -127; b--;"
		+ " let c: int32 = 2147483646; c++; let d: int64 = -9223372036854775807; d -= 1;"
		+ " console.log(`${multiply(181, 181)} ${multiply(-128, 256)} ${negate(-127)} ${a} ${b} ${c} ${d}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "32761 -32768 127 32767 -128 2147483647 -9223372036854775808\n", ctx.output;
}

test "engine: signed overflow stops at every width" {
	const programs = [
		"function multiply(left: int16, right: int16): int16 { return left * right; } console.log(`${multiply(300, 300)}`);",
		"function negate(x: int8): int8 { return -x; } console.log(`${negate(-128)}`);",
		"let a: int16 = 32767; a += 1; console.log(`${a}`);",
		"let b: int8 = 127; b++; console.log(`${b}`);",
		"function add(x: int32, y: int32): int32 { return x + y; } console.log(`${add(2147483647, 1)}`);",
		"function sub(x: int64, y: int64): int64 { return x - y; } console.log(`${sub(-9223372036854775807, 2)}`);",
		"function mul(x: int64, y: int64): int64 { return x * y; } console.log(`${mul(4294967296, 2147483648)}`);",
		"function neg(x: int64): int64 { return -x; } console.log(`${neg(-9223372036854775807 - 1)}`);",
		"function div(x: int8, y: int8): int8 { return x / y; } console.log(`${div(-128, -1)}`);",
	];
	for (const program of programs) {
		const ctx = evalVM(program);
		assert ctx.error.indexOf("over- or underflow") >= 0, program;
		assert ctx.output == "", program;
	}
}

test "engine: a signed integer power past its type stops on overflow, an unsigned one wraps, and a negative exponent stops on range" {
	const overflows = [
		"function p(b: int64, e: int64): int64 { return b ** e; } console.log(`${p(2, 63)}`);",
		"function p(b: int32, e: int32): int32 { return b ** e; } console.log(`${p(3, 20)}`);",
		"let a: int64 = 10; a **= 19; console.log(`${a}`);",
	];
	for (const program of overflows) {
		const ctx = evalVM(program);
		assert ctx.error.indexOf("over- or underflow") >= 0, program;
		assert ctx.output == "", program;
	}
	const wraps = evalVM("function p(b: uint64, e: uint64): uint64 { return b ** e; } function q(b: uint32, e: uint32): uint32 { return b ** e; } console.log(`${p(2, 64)} ${p(3, 50)} ${q(3, 21)}`);");
	assert wraps.output == "0 6048575297968530377 1870418611\n", wraps.output;
	const negative = evalVM("function p(b: int64, e: int64): int64 { return b ** e; } console.log(`${p(2, -1)}`);");
	assert negative.error.indexOf("value -1 not in range 0 .. 9223372036854775807") >= 0, negative.error;
	assert negative.output == "", negative.output;
}

test "engine: a char step past 0 or 255 stops and one onto a bound is kept" {
	const programs = [
		"let c = 255 as char; c++; console.log(`${c as int32}`);",
		"let c = 255 as char; ++c; console.log(`${c as int32}`);",
		"let c = 0 as char; c--; console.log(`${c as int32}`);",
		"let c = 0 as char; --c; console.log(`${c as int32}`);",
	];
	for (const program of programs) {
		const ctx = evalVM(program);
		assert ctx.error.indexOf("over- or underflow") >= 0, program;
		assert ctx.output == "", program;
	}
	const kept = evalVM("let a = 254 as char; a++; let b = 1 as char; b--; console.log(`${a as int32} ${b as int32}`);");
	assert kept.error == "", kept.error;
	assert kept.output == "255 0\n", kept.output;
}

test "engine: unsigned arithmetic wraps at the type width" {
	const ctx = evalVM("function mul(left: uint16, right: uint16): uint16 { return left * right; }"
		+ " function add(left: uint32, right: uint32): uint32 { return left + right; } let u: uint8 = 0; u -= 1;"
		+ " console.log(`${mul(300, 300)} ${add(4294967295, 1)} ${u}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "24464 0 255\n", ctx.output;
}

test "engine: an unsigned field or element update wraps at its type width; a signed one stops" {
	const ctx = evalVM("struct Counter { n: uint8; } const c: Counter = { n: 255 }; c.n++; const xs: uint8[] = [255]; xs[0] += 2;"
		+ " console.log(`${c.n} ${xs[0]}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "0 1\n", ctx.output;
	const field = evalVM("struct Counter { n: int8; } const c: Counter = { n: 127 }; c.n++; console.log(`${c.n}`);");
	assert field.error.indexOf("over- or underflow") >= 0;
	const element = evalVM("const xs: int32[] = [2147483647]; xs[0] *= 2; console.log(`${xs[0]}`);");
	assert element.error.indexOf("over- or underflow") >= 0;
}

test "engine: compound assignment on a float local uses float arithmetic" {
	const ctx = evalVM("let f: number = 1.5; f += 1.25; let h: float32 = 2.5; h *= 2.0;"
		+ " let d: float64 = 9.0; d /= 4.0; d -= 0.25; let m: number = 7.5; m %= 2.0;"
		+ " console.log(`${f} ${h} ${d} ${m}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "2.75 5 2 1.5\n", ctx.output;
}

test "engine: compound assignment on a float field, element or global uses float arithmetic" {
	const ctx = evalVM("struct P { x: number; } let g: number = 10.5;"
		+ " function run(): void { let p: P = { x: 1.5 }; p.x += 0.25; const xs: number[] = [0.5]; xs[0] *= 3.0;"
		+ " g += 0.5; g -= 0.25; console.log(`${p.x} ${xs[0]} ${g}`); } run();");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "1.75 1.5 10.75\n", ctx.output;
}

test "engine: a float32 rounds after every operation that produces one" {
	const ctx = evalVM("let c: float32 = 16777216; c++; const old = c++; const a: float32 = 0.1;"
		+ " let b: float32 = a * 3; b += 0.7; function narrow(v: number): float32 { return v as float32; }"
		+ " const p: float32 = 0.1; const q: float32 = 10; const r: float32 = -1; const big: int64 = 1152921573326323713;"
		+ " console.log(`${c} ${old} ${a} ${b} ${narrow(0.1)} ${p * q + r} ${big as float32}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "16777216 16777216 0.10000000149011612 1 0.10000000149011612 0 1152921642045800400\n", ctx.output;
}

test "engine: a uint64 past int64 compares, divides and prints unsigned" {
	const ctx = evalVM("function big(): uint64 { return 18446744073709551615; } function one(): uint64 { return 1; }"
		+ " const a = big(); const b = one(); let s = 'u='; s += a; let q = a; q /= 3; let m = a; m %= 7;"
		+ " console.log(`${b < a} ${a > b} ${a <= b} ${a >= b} ${a / 2} ${a % 10} ${a} ${a.toString()} ${a as number} ${a as float32} ${s} ${q} ${m}`);"
		+ " console.log(a);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "true true false true 9223372036854775807 5 18446744073709551615 18446744073709551615 18446744073709552000 18446744073709552000 u=18446744073709551615 6148914691236517205 1\n18446744073709551615\n", ctx.output;
}

test "engine: unsigned sums and products past 64 bits wrap as on C" {
	const ctx = evalVM("function mul(a: uint64, b: uint64): uint64 { return a * b; }"
		+ " function add(a: uint64, b: uint64): uint64 { return a + b; }"
		+ " function sub(a: uint64, b: uint64): uint64 { return a - b; }"
		+ " function mul32(a: uint32, b: uint32): uint32 { return a * b; }"
		+ " const u = 0xFFFFFFFFFFFFFFFF as uint64; let k = u; k *= 5 as uint64;"
		+ " console.log(`${mul(u, 3 as uint64)} ${add(u, 2 as uint64)} ${sub(1 as uint64, 2 as uint64)}`"
		+ " + ` ${mul32(4000000000 as uint32, 4000000000 as uint32)} ${k}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "18446744073709551613 1 18446744073709551615 1983905792 18446744073709551611\n", ctx.output;
}

test "engine: increment and decrement on a float step by one" {
	const ctx = evalVM("struct P { x: number; }"
		+ " function run(): void { let p: P = { x: 1.75 }; const xs: number[] = [1.5]; let k: number = 0.5;"
		+ " const before = k++; ++k; k--; p.x++; xs[0]--; console.log(`${before} ${k} ${p.x} ${xs[0]}`); } run();");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "0.5 1.5 2.75 0.5\n", ctx.output;
}

test "engine: a number-typed length shrinks an array before a push" {
	const ctx = evalVM("const a: number[] = [1, 2, 3, 4, 5]; const n: number = a.length; a.setLength(n - 1);"
		+ " const end: number = 3; const start: number = 1; a.setLength(a.length - (end - start)); a.push(9);"
		+ " const s: string[] = ['a', 'b', 'c', 'd']; const m: number = s.length; s.setLength(m - 1); s.push('z');"
		+ " console.log(`${a.length} ${a[0]} ${a[1]} ${a[2]} ${s.length} ${s[2]} ${s[3]}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "3 1 2 9 4 c z\n", ctx.output;
}

test "engine: a fractional number length truncates like the C backend" {
	const ctx = evalVM("const a: number[] = [1, 2, 3, 4]; const n: number = 2.5; a.setLength(n); console.log(`${a.length}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "2\n", ctx.output;
}

test "engine: a not-null comparison yields a boolean" {
	const ctx = evalVM("class Box { n: int32 = 1; } const item: Box | null = new Box(); const none: Box | null = null;"
		+ " const stored: boolean = item !== null; console.log(`${item !== null} ${none != null} ${stored}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "true false true\n", ctx.output;
}

test "engine: a predicate returning a not-null comparison yields a boolean" {
	const ctx = evalVM("class Box { n: int32 = 1; } function isBox(value: unknown): value is Box { return value !== null; }"
		+ " function present(value: unknown): boolean { return value !== null; } const v = new Box() as unknown;"
		+ " console.log(`${isBox(v)} ${present(null)}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "true false\n", ctx.output;
}

test "engine: typeof over a nullable union names the variant the value holds" {
	const ctx = evalVM("function kindOf(value: float32 | string | null): string { return typeof value; }"
		+ " function swapped(value: string | float32 | null): string { return typeof value; }"
		+ " console.log(`${kindOf('x')} ${kindOf(2.5)} ${kindOf(null)} ${swapped('x')} ${swapped(2.5)} ${swapped(null)}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "string number object string number object\n", ctx.output;
}

test "engine: a typeof guard selects the branch of the variant held" {
	const ctx = evalVM("function show(value: int32 | string | boolean): string {"
		+ " if (typeof value === 'string') return 'text'; if (typeof value === 'boolean') return 'flag'; return 'count'; }"
		+ " console.log(`${show('50')} ${show(3)} ${show(true)}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "text count flag\n", ctx.output;
}

test "engine: typeof of a single-type operand is its static tag" {
	const ctx = evalVM("const n: int32 = 4; const s = 'a' + 'b'; const b = n > 2;"
		+ " console.log(`${typeof n} ${typeof s} ${typeof b}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "number string boolean\n", ctx.output;
}

// The single-module engine links no prelude instance; the raiser corpus lane (663-666, stdValueEquality)
// runs the same comparisons program-wide.
test "engine: a struct == is a call to the std equality, not a by-reference compare" {
	const r = evalFull("struct Record { n: int32; text: string; }"
		+ " const a: Record = { n: 1, text: 'm' + 'n' }; const b: Record = { n: 1, text: 'm' + 'n' };"
		+ " return a == b ? 1 : 0;");
	assert r.lastError.indexOf("valueEquals", 0) >= 0;
}

test "engine: a tuple != is the negated std equality call" {
	const r = evalFull("const l: [int32, string] = [1, 'a' + 'b']; const q: [int32, string] = [1, 'a' + 'b']; return l != q ? 1 : 0;");
	assert r.lastError.indexOf("valueEquals", 0) >= 0;
}

test "engine: the hash builtins give the bits of the native 128-bit mix and float layout" {
	const ctx = evalVM("@builtin(\"HiXorLo\") extern function hiXorLo(a: uint64, b: uint64): uint64;"
		+ " @builtin(\"Float64Bits\") extern function float64Bits(d: number): uint64;"
		+ " console.log(`${hiXorLo(0x123456789abcdef0 as uint64, 0xfedcba9876543210 as uint64)}`"
		+ " + ` ${hiXorLo(0xa0761d6478bd642f as uint64, 0xe7037ed1a0b428db as uint64)}`"
		+ " + ` ${hiXorLo(0xFFFFFFFFFFFFFFFF as uint64, 0xFFFFFFFFFFFFFFFF as uint64)}`"
		+ " + ` ${float64Bits(1.5)} ${float64Bits(-1.0)}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "3562955285811542818 2302960717771869484 18446744073709551615"
		+ " 4609434218613702656 13830554455654793216\n";
}

test "engine: the 128-bit mix is one HiXorLo instruction, not an expansion into word operations" {
	const f = gapFunc("@builtin(\"HiXorLo\") extern function hiXorLo(a: uint64, b: uint64): uint64;"
		+ " function mix(a: uint64, b: uint64): uint64 { return hiXorLo(a, b); }"
		+ " console.log(`${mix(0xa0761d6478bd642f as uint64, 0xe7037ed1a0b428db as uint64)}`);", "mix");
	assert countNamed(f, "HiXorLo") == 1 && countNamed(f, "MulU64") == 0, disasmFunc(f);
}

test "engine: the little-endian load builtins read 8 and 4 bytes of a byte view at an offset" {
	const ctx = evalVM("@builtin(\"LoadLE64\") extern function load64(b: Readonly<Span<uint8>>, o: int64): uint64;"
		+ " @builtin(\"LoadLE32\") extern function load32(b: Readonly<Span<uint8>>, o: int64): uint64;"
		+ " const b = 'abcdefghé'.asBytes();"
		+ " console.log(`${load64(b, 0)} ${load64(b, 2)} ${load32(b, 0)} ${load32(b, 6)}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "7523094288207667809 12232735806177240163 1684234849 2848155751\n", ctx.output;
}

test "engine: a little-endian load past the end of the view is an index error" {
	const ctx = evalVM("@builtin(\"LoadLE64\") extern function load64(b: Readonly<Span<uint8>>, o: int64): uint64;"
		+ " const b = 'abcdefghé'.asBytes();"
		+ " console.log(`${load64(b, 3)}`);");
	assert ctx.error != "";
}

test "engine: the bytes of a string reach VM code as a uint8 array, the shape VM code builds for uint8[]" {
	const vm = evalLive("const b = 'héllo'.asBytes(); const copy: uint8[] = []; for (const x of b) copy.push(x); console.log(`${b.length} ${b[1]} ${copy[5]}`);");
	assert vm.error.includes("out of bounds"), vm.error;
	assert vm.output == "6 195 111\n", vm.output;
	let bytes = 0;
	let other = 0;
	const heap = vm.arrayHeap;
	for (const h of heapSeqHandles(heap)) {
		if (heapArrayIsView(heap, h) || heapArrayLen(heap, h) != 6) continue;
		if (heapArrayClass(heap, h) == RaiserRegClass.Word && seqWidth(seqCellOf(h)) == ElemWidth.U8) bytes += 1;
		else other += 1;
	}
	assert bytes == 2 && other == 0, `${bytes} ${other}`;
}

test "engine: hashFarm runs on the host bridge, not as a VM body" {
	const h = compiledFunc("function h(s: string): int64 { return hashFarm(s); } console.log(`${h('abc')}`);", "h");
	assert disasmFunc(h).includes("CallHost"), disasmFunc(h);
	const long = "é0123456789abcdefghijklmnopqrstuvwxyzé0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZé";
	const ctx = evalVM(`console.log(\`\${hashFarm('abc')} \${hashFarm('${long}')}\`);`);
	assert ctx.error == "", ctx.error;
	assert ctx.output == `${hashFarm("abc")} ${hashFarm(long)}\n`, ctx.output;
}

test "orc: correct result + no error on object program" {
	const vm = evalVM("function mk(): { x: number } { return { x: 7 }; } const o = mk(); return o.x;");
	assert vm.error == "", vm.error;
	assert unboxFloat(vm.exitValue) == 7;
}

test "orc: dead objects in loop are reclaimed (free-list grows)" {
	const vm = evalVM("function mk(): { x: number } { return { x: 1 }; } let i = 0; let s = 0; while (i < 40) { const o = mk(); s = s + o.x; i = i + 1; } return s;");
	assert vm.error == "", vm.error;
	assert unboxFloat(vm.exitValue) == 40;
	assert heapObjectCellHandles(vm.arrayHeap).length == 0;
}

test "orc: heap stays bounded under long alloc loop" {
	const vm = evalVM("function mk(): { x: number } { return { x: 1 }; } let i = 0; while (i < 500) { const o = mk(); i = i + 1; } return i;");
	assert vm.error == "", vm.error;
	assert vm.exitValue.intVal == 500;
	// arena would grow objectHeap to ~500; orc recycles dead objects → bounded
	assert vm.arrayHeap.mem.carved < 50, `${vm.arrayHeap.mem.carved}`;
}

test "orc: reference cycles are collected (bounded heap)" {
	// each mkCycle leaks an a<->b cycle that pure ARC can never free; the cycle
	// collector must reclaim them so the heap stays bounded across 2000 iterations.
	const src = "interface CNode { next: CNode; } function mkCycle(): void { const a: CNode = { next: null as unknown as CNode }; const b: CNode = { next: null as unknown as CNode }; a.next = b; b.next = a; } let i = 0; while (i < 2000) { mkCycle(); i = i + 1; } return 0;";
	const vm = evalVM(src);
	assert vm.error == "", vm.error;
	// without cycle collection objectHeap would hold ~4000 leaked objects
	assert vm.arrayHeap.mem.carved < 1000, `${vm.arrayHeap.mem.carved}`;
}

test "orc: shared ref survives (stored in array)" {
	const vm = evalVM("const a: number[] = []; let i = 0; while (i < 5) { a.push(i); i = i + 1; } let sum = 0; for (const v of a) { sum = sum + v; } return sum;");
	assert vm.error == "", vm.error;
	assert unboxFloat(vm.exitValue) == 10;
}

test "untag: an object holds its scalar fields as raw words, a reference as its handle and a union as a value" {
	const vm = evalVM("class P { n: int32 = 0; f: float64 = 0.0; b: boolean = false; s: string = ''; u: int32 | string | null = null; }"
		+ " const p = new P(); p.n = 7; p.f = 2.5; p.b = true; p.s = 'x' + p.n.toString(); p.u = 9;"
		+ " console.log(`${p.n} ${p.f} ${p.b} ${p.s} ${p.u}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "7 2.5 true x7 9\n", vm.output;
	const kinds = classNamed(vm, "P").kinds;
	assert kinds[0] == RaiserRegClass.Word && kinds[1] == RaiserRegClass.Float && kinds[2] == RaiserRegClass.Bool && kinds[3] == RaiserRegClass.Ref && kinds[4] == RaiserRegClass.Dyn;
}

function classNamed(vm: RaiserVM, name: string): RaiserClassType {
	const t = moduleClassNamed(vm.mod, name);
	if (t == null) throw new Error(`internal: no class ${name} in the module`);
	return t;
}

test "template: an object of word fields starts from the class's zero slots and word mask" {
	const vm = evalVM("class W { a: int32 = 0; b: int64 = 0; c: boolean = false; d: float64 = 0.0; } const w = new W(); w.b = 5; w.d = 1.5; console.log(`${w.a} ${w.b} ${w.c} ${w.d}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "0 5 false 1.5\n", vm.output;
	const t = classNamed(vm, "W");
	assert t.zeroSlots.length == 4 && t.zeroWordSlots == 3 && t.zeroRefSlots == 0 && t.dynCount == 0;
}

test "a store loop over a union field writes the field's box in place" {
	const vm = evalVM("class U { n: int32 = 0; u: int32 | string | null = null; }"
		+ " const o = new U(); let total = 0;"
		+ " for (let i = 0; i < 400; i++) { o.u = i; o.n = o.n + 1; if (i % 50 == 0) o.u = 'v' + i.toString(); }"
		+ " console.log(`${o.n} ${o.u}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "400 399\n", vm.output;
	assert vm.arrayHeap.mem.carved < 60, `${vm.arrayHeap.mem.carved}`;
}

test "template: a mixed object numbers its Dyn slots in order and masks its Word and Ref slots" {
	const vm = evalVM("class M { n: int32 = 0; u: int32 | string | null = null; s: string = ''; v: int32 | null = null; f: float64 = 0.0; }"
		+ " const m = new M(); m.u = 'a'; m.v = 3; m.n = 4; m.s = 'q'; console.log(`${m.n} ${m.u} ${m.s} ${m.v} ${m.f}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "4 a q 3 0\n", vm.output;
	const t = classNamed(vm, "M");
	assert t.zeroSlots.join(",") == "0,0,0,1,0", t.zeroSlots.join(",");
	assert t.zeroWordSlots == 1 && t.zeroRefSlots == 4 && t.dynCount == 2, `${t.zeroWordSlots} ${t.zeroRefSlots} ${t.dynCount}`;
}

test "template: a subclass lays its parent's fields first, and a subclass of a parent with a union starts both from nil" {
	const vm = evalVM("class A { x: int32 = 1; u: int32 | string | null = null; } class B extends A { y: string = ''; z: int32 | null = null; }"
		+ " const b = new B(); console.log(`${b.x} ${b.u == null} [${b.y}] ${b.z == null}`); b.z = 8; b.u = 'k'; console.log(`${b.z} ${b.u}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "1 true [] true\n8 k\n", vm.output;
	const t = classNamed(vm, "B");
	assert t.fields.join(",") == "x,u,y,z" && t.zeroSlots.join(",") == "0,0,0,1" && t.zeroWordSlots == 1 && t.zeroRefSlots == 4, `${t.fields.join(",")} ${t.zeroSlots.join(",")}`;
}

test "template: an object reused from the free list holds no field of its last life" {
	const vm = evalVM("class R { n: int32 = 0; s: string = ''; u: int32 | string | null = null; }"
		+ " function churn(i: int32): int32 { const r = new R(); const seen = r.n + r.s.length + (r.u == null ? 0 : 1); r.n = i + 1; r.s = 'x' + i.toString(); r.u = i; return seen; }"
		+ " let total = 0; for (let i = 0; i < 50; i++) total += churn(i); console.log(total);");
	assert vm.error == "", vm.error;
	assert vm.output == "0\n", vm.output;
	assert vm.arrayHeap.mem.carved < 10, `${vm.arrayHeap.mem.carved}`;
}

test "untag: a typed slot opcode reads a slot of another class by name" {
	const vm = evalVM("function add(x: int32, e: { n: int32 }): int32 { return e.n + x; } function env(n) { return { n: n }; } console.log(add(3, env(5)));");
	assert vm.error == "", vm.error;
	assert vm.output == "8\n", vm.output;
}

test "by-name field cache: one union site reads the same field at different slots of classes with different layouts" {
	const vm = evalVM("class A { x: int32 = 1; n: int32 = 10; } class B { p: string = ''; q: int32 = 0; n: int32 = 20; } class C { n: int32 = 30; }"
		+ " function get(e: A | B | C): int32 { return e.n; }"
		+ " const xs: (A | B | C)[] = [new A(), new B(), new C(), new B(), new A()];"
		+ " let total = 0; for (let r = 0; r < 3; r++) { for (const e of xs) total += get(e); }"
		+ " console.log(total);");
	assert vm.error == "", vm.error;
	assert vm.output == "270\n", vm.output;
}

test "by-name field cache: a store through a union lands in each class's own slot, and a field past the layout is found by name" {
	const vm = evalVM("class A { x: int32 = 1; n: int32 = 10; } class B { p: string = ''; n: int32 = 20; }"
		+ " function bump(e: A | B): void { e.n = e.n + 1; }"
		+ " const a = new A(); const b = new B(); for (let i = 0; i < 3; i++) { bump(a); bump(b); }"
		+ " function host(env: { v: int32 }): int32 { return env.v; } function mk(v: int32) { return { v: v }; }"
		+ " let h = 0; for (let i = 0; i < 4; i++) h += host(mk(i));"
		+ " console.log(`${a.x} ${a.n} ${b.n} ${h}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "1 13 23 6\n", vm.output;
}

test "by-name field cache: a union receiver and an object with a field added after its layout" {
	const vm = evalVM("class A { n: int32 = 1; } class B { m: int32 = 0; n: int32 = 2; }"
		+ " function pick(u: A | B): int32 { return u.n; }"
		+ " let t = 0; for (let i = 0; i < 4; i++) { t += pick(i % 2 == 0 ? new A() : new B()); }"
		+ " function late(a: { k: int32 }, b: { k: int32 }): int32 { return a.k + b.k; }"
		+ " console.log(`${t} ${late({ k: 1 }, { k: 2 })}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "6 3\n", vm.output;
}

test "ledger: a reference field and a union field count what they hold through stores, overwrites and self-stores" {
	const vm = evalVM("class N { s: string = ''; u: int32 | string | null = null; next: N | null = null; }"
		+ " const a = new N(); for (let i = 0; i < 3; i++) { a.s = 'v' + i.toString(); a.u = 'w' + i.toString(); a.u = i; a.u = 'z' + i.toString(); }"
		+ " a.s = a.s; a.u = a.u; const b = new N(); b.s = 'b'; b.next = a; a.next = b; a.next = a.next; b.next = null;"
		+ " console.log(`${a.s} ${a.u} ${a.next!.s} ${b.next == null}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "v2 z2 b true\n", vm.output;
}

test "orc: a cycle through a reference field and one through a union field are collected" {
	const vm = evalVM("class C { next: C | null = null; other: C | int32 | null = null; }"
		+ " function ring(): void { const a = new C(); const b = new C(); a.next = b; b.next = a; const c = new C(); const d = new C(); c.other = d; d.other = c; }"
		+ " for (let i = 0; i < 300; i++) ring(); console.log('ok');");
	assert vm.error == "", vm.error;
	assert vm.output == "ok\n", vm.output;
	assert heapBoxLive(vm.arrayHeap) == 0, `${heapBoxLive(vm.arrayHeap)}`;
	assert vm.arrayHeap.mem.carved < 900, `${vm.arrayHeap.mem.carved}`;
	assert vm.objectHeap.objects.length - vm.objectHeap.freeList.length + heapObjectCellHandles(vm.arrayHeap).length == 0, `${vm.objectHeap.objects.length - vm.objectHeap.freeList.length}`;
}

test "orc: a ring through one of two array fields frees each array once" {
	const vm = evalVM("class C { kids: C[] = []; mixed: (C | int32 | null)[] = []; }"
		+ " function ring(): void { const a = new C(); const b = new C(); a.kids.push(b); b.kids.push(a);"
		+ " const c = new C(); const d = new C(); c.mixed.push(d); c.mixed.push(5); d.mixed.push(c); d.mixed.push(null); }"
		+ " for (let i = 0; i < 300; i++) ring(); console.log('ok');");
	assert vm.error == "", vm.error;
	assert vm.output == "ok\n", vm.output;
	assert vm.objectHeap.objects.length - vm.objectHeap.freeList.length + heapObjectCellHandles(vm.arrayHeap).length == 0, `${vm.objectHeap.objects.length - vm.objectHeap.freeList.length}`;
}

test "orc: a ring through three plain array fields whose builder reads it last frees each array once" {
	const vm = evalVM("class C { kids: C[] = []; more: C[] = []; last: C[] = []; }"
		+ " function ring(): int32 { const a = new C(); const b = new C(); a.kids.push(b); b.more.push(a); b.last.push(b);"
		+ " return a.kids.length + b.more.length + b.last.length; }"
		+ " let n = 0; for (let i = 0; i < 300; i++) n += ring(); console.log(`${n}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "900\n", vm.output;
	assert vm.objectHeap.objects.length - vm.objectHeap.freeList.length + heapObjectCellHandles(vm.arrayHeap).length == 0, `${vm.objectHeap.objects.length - vm.objectHeap.freeList.length}`;
}

test "untag: an array holds scalar elements as raw words, references as handles and a union as values" {
	const vm = evalLive("const n: int32[] = [1, 2, 3]; const f: float64[] = [1.5, 2.5]; const b: boolean[] = [true, false]; const s: string[] = ['x' + n.length.toString()]; const u: (int32 | string | null)[] = [7, 'y', null];"
		+ " n.push(4); f[1] = 3.5; const sl = n[1..3];"
		+ " console.log(`${n[3]} ${f[1]} ${b[0]} ${s[0]} ${u[0]} ${u[1]} ${u[2]} ${sl.length} ${sl[0]} ${sl[1]}`);");
	assert vm.error.includes("out of bounds"), vm.error;
	assert vm.output == "4 3.5 true x3 7 y null 2 2 3\n", vm.output;
	let words = 0;
	let floats = 0;
	let bools = 0;
	let refs = 0;
	let dyns = 0;
	const heap = vm.arrayHeap;
	for (const h of heapSeqHandles(heap)) {
		if (heapArrayIsView(heap, h)) continue;
		const cls = heapArrayClass(heap, h);
		const len = heapArrayLen(heap, h);
		if (cls == RaiserRegClass.Word && len == 4) {
			words += 1;
			assert heapArrayGet(heap, h, 0).intVal == 1 && heapArrayGet(heap, h, 3).intVal == 4;
		} else if (cls == RaiserRegClass.Float && len == 2) {
			floats += 1;
			assert raiserToFloat(heapArrayGet(heap, h, 0)) == 1.5 && raiserToFloat(heapArrayGet(heap, h, 1)) == 3.5;
		} else if (cls == RaiserRegClass.Bool && len == 2) {
			bools += 1;
			assert raiserToBool(heap, heapArrayGet(heap, h, 0)) && !raiserToBool(heap, heapArrayGet(heap, h, 1));
		} else if (cls == RaiserRegClass.Ref && len == 1) {
			refs += 1;
			assert heapStringText(heap, heapArrayGet(heap, h, 0)) == "x3";
		} else if (cls == RaiserRegClass.Dyn && len == 3) {
			dyns += 1;
			assert heapArrayGet(heap, h, 0).kind == RaiserValueKind.Int && heapArrayGet(heap, h, 1).kind == RaiserValueKind.String && heapArrayGet(heap, h, 2).kind == RaiserValueKind.Nil;
		}
	}
	assert words == 1 && floats == 1 && bools == 1 && refs == 1 && dyns == 1, `${words} ${floats} ${bools} ${refs} ${dyns}`;
}

test "untag: a store the element class cannot hold through a wider alias stops the run naming the class" {
	const vm = evalVM("const n: int32[] = [1, 2]; const wide: (int32 | string)[] = n as (int32 | string)[]; wide.push('late'); console.log('unreachable');");
	assert vm.error.indexOf("an array of W elements got a value of kind") >= 0, vm.error;
}

test "ledger: reference elements count what they hold through push, store, self-store, truncation, a view and a copy" {
	const vm = evalVM("class N { s: string = ''; }"
		+ " const a: string[] = []; for (let i = 0; i < 4; i++) a.push('v' + i.toString());"
		+ " a[1] = 'w' + a.length.toString(); a[0] = a[0]; a[2] = a[3]; const v = a[1..3]; const vs = `${v[0]} ${v[1]}`; a.setLength(2);"
		+ " const objs: N[] = []; for (let i = 0; i < 3; i++) { const n = new N(); n.s = 'o' + i.toString(); objs.push(n); }"
		+ " objs[0] = objs[2]; const keep = objs[1]; const copy = [...a, 'tail'];"
		+ " console.log(`${a.length} ${a[1]} ${vs} ${objs[0].s} ${keep.s} ${copy.length} ${copy[2]}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "2 w4 w4 v3 o2 o1 3 tail\n", vm.output;
}

test "orc: a cycle through a reference array and one through a union array are collected, and a word array is not traced" {
	const vm = evalVM("class C { kids: C[] = []; mixed: (C | int32 | null)[] = []; }"
		+ " const lookalike: int64[] = [3, 4, 11, 12, 19, 20, 27, 28];"
		+ " function ring(): void { const a = new C(); const b = new C(); a.kids.push(b); b.kids.push(a); const c = new C(); const d = new C(); c.mixed.push(d); c.mixed.push(5); d.mixed.push(c); d.mixed.push(null); }"
		+ " for (let i = 0; i < 300; i++) ring(); console.log(`ok ${lookalike[3]}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "ok 12\n", vm.output;
	assert vm.arrayHeap.mem.carved < 2400, `${vm.arrayHeap.mem.carved}`;
	assert vm.objectHeap.objects.length - vm.objectHeap.freeList.length + heapObjectCellHandles(vm.arrayHeap).length == 0, `${vm.objectHeap.objects.length - vm.objectHeap.freeList.length}`;
	assert heapSeqHandles(vm.arrayHeap).length == 0, `${heapSeqHandles(vm.arrayHeap).length}`;
}

test "untag: the indexed fast paths keep length, bounds, view and reference counts exact in every element class" {
	const vm = evalVM("const w: int64[] = []; const f: float64[] = []; const b: boolean[] = []; const s: string[] = [];"
		+ " for (let i = 0; i < 5; i++) { w.push(i * 3); f.push(i + 0.5); b.push(i % 2 == 0); s.push('s' + i.toString()); }"
		+ " let sum = 0; let fsum = 0.0; let t = 0; for (let i = 0; i < w.length; i++) { w[i] = w[i] + 1; f[i] = f[i] * 2.0; b[i] = !b[i]; s[i] = s[i] + '!'; sum += w[i]; fsum += f[i]; if (b[i]) t++; }"
		+ " s[0] = s[4]; s[4] = s[4]; const v = w[1..4];"
		+ " console.log(`${w.length} ${sum} ${fsum} ${t} ${s[0]} ${s[3]} ${v.length} ${v[2]} ${s.length}`);"
		+ " console.log(w[5]);");
	assert vm.output == "5 35 25 2 s4! s3! 3 10 5\n", vm.output;
	assert vm.error.indexOf("index 5 out of bounds (length 5)") >= 0, vm.error;
}

// --- Phase 3 Integration Tests ---
// These tests verify features that require transforms to work.
test "match expression returns value" {
	const ctx = evalFull("const x = 2; return match (x) { 1 => 10, 2 => 20, _ => 0, };");
	assert ctx.lastResult.intVal == 20;
}

test "match with wildcard" {
	const ctx = evalFull("const x = 99; return match (x) { 1 => 10, _ => 42, };");
	assert ctx.lastResult.intVal == 42;
}

test "match on string" {
	const ctx = evalFull("const s = \"hello\"; return match (s) { \"hello\" => 1, \"world\" => 2, _ => 0, };");
	assert ctx.lastResult.intVal == 1;
}

test "match with when guard" {
	const ctx = evalFull("const x = 2; const flag = true; return match (x) { 2 when flag => 200, 2 => 20, _ => 0, };");
	assert ctx.lastResult.intVal == 200;
}

test "match when guard fails" {
	const ctx = evalFull("const x = 2; const flag = false; return match (x) { 2 when flag => 200, 2 => 20, _ => 0, };");
	assert ctx.lastResult.intVal == 20;
}

test "match simple wildcard default" {
	const ctx = evalFull("const x = 5; return match (x) { 1 => 10, _ => 42, };");
	assert ctx.lastResult.intVal == 42;
}

test "match guarded wildcard" {
	const ctx = evalFull("const x = 5; const flag = true; return match (x) { 1 => 10, _ when flag => 999, _ => 0, };");
	assert ctx.lastResult.intVal == 999;
}

test "existing arithmetic still works" {
	const ctx = evalFull("return 2 + 3 * 4;");
	assert ctx.lastResult.intVal == 14;
}

test "number toString through full pipeline" {
	const ctx = evalFull("return (10).toString() + \"-\" + (20).toString();");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "10-20";
}

// Enum member access through the FULL pipeline: the checker rewrites `Color.Green`
// → Identifier "Color_Green" before codegen. Without resolution of the
// mangled identifier the VM yields nil / 0 and match-on-enum collapses to arm 0.
test "enum member through full pipeline" {
	const ctx = evalFull("enum Color { Red, Green, Blue } return Color.Green as number;");
	assert ctx.lastResult.kind == RaiserValueKind.Float && ctx.lastResult.floatVal == 1.0;
}

test "enum explicit values through full pipeline" {
	const ctx = evalFull("enum Status { Active = 5, Inactive = 2, Pending = 9 } return Status.Pending as number;");
	assert ctx.lastResult.kind == RaiserValueKind.Float && ctx.lastResult.floatVal == 9.0;
}

test "match on enum through full pipeline" {
	const ctx = evalFull("enum Color { Red, Green, Blue } const c = Color.Blue; return match (c) { Color.Red => 10, Color.Green => 20, Color.Blue => 30, };");
	assert ctx.lastResult.intVal == 30;
}

test "function call through transform" {
	const ctx = evalFull("function add(a, b) { return a + b; } return add(10, 20);");
	assert ctx.lastResult.intVal == 30;
}

test "nested function call (full pipeline)" {
	const ctx = evalFull("function dbl(x) { return x * 2; } return dbl(dbl(3));");
	assert unboxFloat(ctx.lastResult) == 12;
}

test "objects through transform" {
	const ctx = evalFull("return { x: 42 };");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const x = heapObjectGetField(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "x");
	assert x.intVal == 42;
}

test "build.ms pattern through transform" {
	const ctx = evalFull("interface Config { root: string; } function defineConfig(config: Config): Config { return config; } export default defineConfig({ root: \"src/main.ms\" });");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const root = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root");
	assert root == "src/main.ms";
}

test "sum 1..100" {
	const ctx = evalFull("function sum(n: number, acc: number): number { if (n <= 0) { return acc; } return sum(n - 1, acc + n); } return sum(100, 0);");
	assert unboxFloat(ctx.lastResult) == 5050;
}

test "arrow no captures" {
	const ctx = evalFull("const f = (x: number): number => x * 2; return f(21);");
	assert unboxFloat(ctx.lastResult) == 42;
}

test "arrow block body no captures" {
	const ctx = evalFull("const f = (a: number, b: number): number => { return a + b; }; return f(10, 20);");
	assert unboxFloat(ctx.lastResult) == 30;
}

test "arrow used in expression" {
	const ctx = evalFull("const dbl = (x: number): number => x * 2; return dbl(3) + dbl(4);");
	assert unboxFloat(ctx.lastResult) == 14;
}

test "arrow passed to function" {
	const ctx = evalFull("function apply(f: (x: number) => number, x: number): number { return f(x); } const dbl = (x: number): number => x * 2; return apply(dbl, 5);");
	assert unboxFloat(ctx.lastResult) == 10;
}

test "multiple arrows" {
	const ctx = evalFull("const add1 = (x: number): number => x + 1; const dbl = (x: number): number => x * 2; return dbl(add1(3));");
	assert unboxFloat(ctx.lastResult) == 8;
}

// --- Continue inside for-of / for-stmt — regression tests ---
// Pre-fix: ContinueStmt jumped to loopStart (before update step), so
// for-of skipped the increment → infinite loop. patchLoopContinues now
// patches each continue placeholder to the update emit point.
test "continue inside for-of advances index" {
	const ctx = evalFull("const arr = [1, 2, 3, 4, 5]; let sum = 0; for (const x of arr) { if (x === 3) continue; sum = sum + x; } return sum;");
	assert ctx.lastResult.intVal == 12;
}

test "continue inside C-style for runs update" {
	const ctx = evalFull("let sum = 0; for (let i = 0; i < 5; i = i + 1) { if (i === 2) continue; sum = sum + i; } return sum;");
	assert ctx.lastResult.intVal == 8;
}

test "continue inside while re-checks condition" {
	const ctx = evalFull("let i = 0; let sum = 0; while (i < 5) { i = i + 1; if (i === 3) continue; sum = sum + i; } return sum;");
	assert ctx.lastResult.intVal == 12;
}

// --- Nil identity check — kind-aware equality (regression) ---
// Pre-fix: `arr !== null` compiled to BneI64 which only checks intVal;
// Array(handle=0) and Nil both have intVal=0, so the comparison returned
// false-equal. IsKind opcode now performs kind-aware identity, as the
// reference VM's nil check does.
test "first-allocated array compares correctly against null" {
	const ctx = evalFull("const arr = [1, 2]; return arr !== null ? 1 : 0;");
	assert ctx.lastResult.intVal == 1;
}

test "first-allocated object compares correctly against null" {
	const ctx = evalFull("const o = { x: 1 }; return o !== null ? 1 : 0;");
	assert ctx.lastResult.intVal == 1;
}

test "null === null is true" {
	const ctx = evalFull("return null === null ? 1 : 0;");
	assert ctx.lastResult.intVal == 1;
}

test "null === 0 is false (kind differs)" {
	const ctx = evalFull("return null === 0 ? 1 : 0;");
	assert ctx.lastResult.intVal == 0;
}

// --- Closure with captures ---

// Helper: parse → check → codegen → execute (no transforms)
function evalRaiserDirect(code: string): RaiserContext {
	const parseResult = parseSource(code, createDefineTable());
	if (!parseResult.ok) {
		unreachable;
		return createContext(null);
	}
	const routines = compileHostRoutines(null);
	const checkerCtx = checkProgram(parseResult.value);
	const mod = generateRaiser(parseResult.value, checkerCtx.dispatchRegistry, routines, stdPathOf(checkerCtx));
	const ctx = createContext(routines);
	load(ctx, mod);
	execute(ctx);
	return ctx;
}

test "a lambda-lifted closure reads a local it captured" {
	const ctx = evalFull("function make(): number { const x = 42; const f = (): number => x; return f(); } return make();");
	assert unboxFloat(ctx.lastResult) == 42;
}

test "a top-level closure reads a module binding" {
	const ctx = evalFull("const x = 99; const f = (): number => { return x; }; return f();");
	assert unboxFloat(ctx.lastResult) == 99;
}

test "a call through a local closure calls the closure, not a routine of the same name" {
	const ctx = evalFull("function add(a: number, b: number): number { return a - b; } function make(k: number): number { const add = (x: number): number => x + k; return add(1); } return make(10);");
	assert ctx.lastError == "", ctx.lastError;
	assert unboxFloat(ctx.lastResult) == 11;
}

test "a call through a closure parameter calls the closure, not a routine of the same name" {
	const ctx = evalFull("function add(a: number, b: number): number { return a - b; } function apply(add: (x: number) => number): number { return add(1); } return apply((x: number): number => x + 40);");
	assert ctx.lastError == "", ctx.lastError;
	assert unboxFloat(ctx.lastResult) == 41;
}

test "a closure made in a for-of reads the binding of its own iteration" {
	const ctx = evalFull("function make(): string { const fs: (() => string)[] = []; for (const j of ['a', 'b']) { fs.push((): string => j); } let out = ''; for (const f of fs) { out = out + f(); } return out; } return make();");
	assert ctx.lastError == "", ctx.lastError;
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "ab";
}

test "a closure made in a for loop that continues reads the counter of its own iteration" {
	const ctx = evalFull("function make(): number { const fs: (() => number)[] = []; for (let i = 0; i < 6; i++) { if (i % 2 == 0) continue; fs.push((): number => i); } let acc: number = 0; for (const f of fs) { acc = acc * 10 + f(); } return acc; } return make();");
	assert ctx.lastError == "", ctx.lastError;
	assert unboxFloat(ctx.lastResult) == 135;
}

test "a function reads the global a module-level destructuring declares" {
	const ctx = evalFull("function pair(): number[] { return [3, 4]; } let [p, q] = pair(); const f = (): number => q; function sum(): number { return p * 10 + q; } q = 5; return sum() * 10 + f();");
	assert ctx.lastError == "", ctx.lastError;
	assert unboxFloat(ctx.lastResult) == 355;
}

test "hand-written closure pair (no transforms)" {
	const ctx = evalRaiserDirect("function lifted(_envP: unknown): number { return _envP.x; } const x = 99; const f = { fn: lifted as unknown, env: { x: x } }; return f();");
	assert ctx.lastResult.intVal == 99;
}

test "closure pair nested fn (no transforms)" {
	const ctx = evalRaiserDirect("function liftedFn(_envP: unknown): number { return _envP.x; } function make(): int32 { const x = 42; const f = { fn: liftedFn as unknown, env: { x: x } }; return f(); } return make();");
	assert ctx.lastResult.intVal == 42;
}

test "closure pair multi-field env (no transforms)" {
	const ctx = evalRaiserDirect("function liftedFn(_envP: unknown): number { return _envP.a + _envP.b; } const a = 10; const b = 32; const f = { fn: liftedFn as unknown, env: { a: a, b: b } }; return f();");
	assert ctx.lastResult.intVal == 42;
}

test "engine: a call through a closure is one CallClosure that reads the pair itself" {
	const f = compiledFunc("function apply(f: (x: int64) => int64, n: int64): int64 { return f(n); } console.log(`${apply((x: int64): int64 => x + 1, 2)}`);", "apply");
	const text = disasmFunc(f);
	assert countNamed(f, "CallClosureTyped") == 1 && countNamed(f, "CallClosure") == 0 && countNamed(f, "CallIndirect") == 0 && countNamed(f, "IsKind") == 0 && !text.includes("LoadSlot"), text;
}

test "engine: a call through a function-typed value takes the typed site for any parameter class, with and without an env" {
	const code = "class P { v: int64 = 4; } function twice(f: (p: P, y: float64, s: string) => string, p: P): string { return f(p, 1.5, 'a') + f(p, 2.5, 'b'); }"
		+ " const k = 7; console.log(twice((p: P, y: float64, s: string): string => s + `${p.v + k} ${y}`, new P()) + twice((p: P, y: float64, s: string): string => s + `${p.v} ${y}`, new P()));";
	const f = compiledFunc(code, "twice");
	assert countNamed(f, "CallClosureTyped") == 2 && countNamed(f, "CallClosure") == 0, disasmFunc(f);
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "a11 1.5b11 2.5a4 1.5b4 2.5\n", vm.output;
}

test "a closure call passes its env or none, reads its callee before the arguments, and lets a throw through" {
	const vm = evalVM("class Boom { n: int64 = 1; } function run(): string { let k: int64 = 3; k = k + 1; let f = (x: int64): int64 => x * k; const g = (x: int64): int64 => x + 100;"
		+ " let out = `${f(2)} ${g(2)}`; out = out + ` ${f(((): int64 => { f = g; return 1; })())} ${f(1)}`;"
		+ " const h = (s: string, y: float64): string => s + `${y}`; out = out + ` ${h('a', 1.5)}`;"
		+ " const boom = (x: int64): int64 => { if (x > 0) { throw new Boom(); } return x; };"
		+ " try { boom(1); } catch (e) { out = out + ' caught'; } return out; } console.log(run());");
	assert vm.error == "", vm.error;
	assert vm.output == "8 102 4 101 a1.5 caught\n", vm.output;
	const deep = evalVM("let rec: (x: int64) => int64 = (x: int64): int64 => x; rec = (x: int64): int64 => rec(x + 1); console.log(`${rec(0)}`);");
	assert deep.error.includes("call stack overflow"), deep.error;
}

// Regression: chained MemberExpr through nested ObjectLiteral.
// Was broken because Raiser's resetTemps used locals.length, assuming locals
// pack at R[0..length-1] — but chained `t.nodeType.kind` allocates an
// intermediate temp at R1 (inner LoadField result) before declaring `k` at R2,
// leaving R1 as a non-local slot. Next stmt's allocReg returned R2, clobbering
// the local. Fix: nextReg = max(local.reg)+1 (context.ms resetTemps).
test "regression: chained MemberExpr through nested ObjectLiteral" {
	const ctx = evalFull(`
const t = { kind: 6, nodeType: { kind: 76, name: "Ref" } };
return t.nodeType.kind;
`);
	assert ctx.lastResult.intVal == 76;
}

test "regression: split MemberExpr through nested ObjectLiteral (control)" {
	const ctx = evalFull(`
const t = { kind: 6, nodeType: { kind: 76, name: "Ref" } };
const nt = t.nodeType;
return nt.kind;
`);
	assert ctx.lastResult.intVal == 76;
}

// Reproduces the original chained-vs-clobber scenario more precisely:
// declare `t` (R0), do chained `k = t.nodeType.kind` (R1 temp, R2=k local with
// R1 gap), then declare another local — pre-fix R2 was clobbered. Verifies
// k's value survives through the next statement.
test "regression: local at non-contiguous register survives next stmt" {
	const ctx = evalFull(`
const t = { kind: 6, nodeType: { kind: 76, name: "Ref" } };
const k = t.nodeType.kind;
const filler = "anything";
return k;
`);
	assert ctx.lastResult.intVal == 76;
}

// bug053 guard: the wrapper's own check errors must survive on-demand helper
// compiles. appendProgramToImage lazily compiles `helper` (a seed from the
// outer ctx) via ensureCompiledIntoEngine, whose nested check's errors used to
// take the wrapper's place before compileMacroIntoEngine
// read them — swallowing the wrapper's member error entirely.
test "engine: macro body errors survive on-demand helper compiles" {
	const outerPr = parseSource("export function helper(x: number): number { return x; }", createDefineTable());
	assert outerPr.ok;
	const outerCtx = checkProgram(outerPr.value);
	const wrapperPr = parseSource(`
function __macroBody(t: string): number {
	const z = t.noSuchMemberAnywhere;
	return helper(1);
}
`, createDefineTable());
	assert wrapperPr.ok;
	const r = compileMacroIntoEngine(wrapperPr.value, outerCtx, "__macroBody", outerCtx);
	let found = false;
	for (const e of r.errors) {
		if (e.message.indexOf("noSuchMemberAnywhere", 0) >= 0) found = true;
	}
	assert found;
}

test "engine: macros called from two modules of one graph share one engine" {
	const outerPr = parseSource("export function helper(x: number): number { return x; }", createDefineTable());
	assert outerPr.ok;
	const first = checkProgram(outerPr.value);
	const otherPr = parseSource("export const other = 1;", createDefineTable());
	assert otherPr.ok;
	const second = checkProgram(otherPr.value);
	const graph = createModuleGraph();
	first.moduleGraph = graph;
	second.moduleGraph = graph;
	const wrapperA = parseSource("function __macroBody(): number { return helper(1); }", createDefineTable());
	assert wrapperA.ok;
	const a = compileMacroIntoEngine(wrapperA.value, first, "__macroBody", first);
	assert a.errors.length == 0;
	const engine = _engine;
	const wrapperB = parseSource("function __macroBody(): number { return helper(2); }", createDefineTable());
	assert wrapperB.ok;
	const b = compileMacroIntoEngine(wrapperB.value, second, "__macroBody", first);
	assert b.errors.length == 0;
	assert _engine == engine;
	assert b.vm == a.vm;
}

test "engine: a slice is a view that writes through to its array" {
	const ctx = evalVM("function bump(xs: Span<int32>): void { xs[0] += 100; }"
		+ " const a: int32[] = [1, 2, 3, 4]; bump(a[1..3]); bump(a[2...3]);"
		+ " const v: Span<int32> = a[1..4]; v[2] = 9; console.log(`${a[1]} ${a[2]} ${a[3]} ${v.length}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "102 103 9 3\n", ctx.output;
}

test "engine: a slice of a slice rebases onto the array" {
	const ctx = evalVM("const a: int32[] = [1, 2, 3, 4, 5]; const v: Span<int32> = a[1..5];"
		+ " const w: Span<int32> = v[1..3]; w[0] = 30; console.log(`${a[2]} ${w.length} ${w[1]}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "30 2 4\n", ctx.output;
}

test "engine: a slice past the end stops with the slice error" {
	const ctx = evalVM("const a: int32[] = [1, 2, 3, 4]; let e = 9; const v: Span<int32> = a[1..e]; console.log('unreachable');");
	assert ctx.error.contains("slice 1..9 out of bounds (length 4)");
	assert ctx.output == "", ctx.output;
}

test "engine: an empty slice passes at any start" {
	const ctx = evalVM("const a: int32[] = [1, 2, 3, 4]; const v: Span<int32> = a[9..9]; console.log(`${v.length}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "0\n", ctx.output;
}

test "engine: a string span views its bytes" {
	const ctx = evalVM("function n(v: Readonly<Span<char>>): int32 { let t = 0; for (let i = 0; i < v.length; i++) t += v[i] as int32; return t; }"
		+ " const s = 'hello'; console.log(`${n(s)} ${n(s[1..4])}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "532 317\n", ctx.output;
}

test "engine: String uses a struct's declared text conversion" {
	const ctx = evalFull("struct Label { text: string; } function toString(this x: Label): string { return 'label:' + x.text; } const x: Label = { text: 'hot' }; console.log(String(x));");
	assert ctx.lastError == "";
	assert ctx.lastOutput == "label:hot\n";
}

test "engine: String uses a class's declared text conversion and preserves primitive conversions" {
	const ctx = evalFull("class Name { text: string = 'node'; } function toString(this x: Name): string { return 'name:' + x.text; } console.log(String(new Name()), String(7), String(true), String('raw'));");
	assert ctx.lastError == "";
	assert ctx.lastOutput == "name:node 7 true raw\n";
}

test "engine: a byte view of a struct span traps instead of reading an element" {
	const ctx = evalVM("struct P { a: uint32; } const ps: P[] = [{ a: 258 }]; const v: Span<P> = ps;"
		+ " const bytes = v as Ptr<void> as Ptr<uint8>; console.log(`${bytes[0]}`);");
	assert ctx.error.includes("on the Raiser VM: no byte representation"), ctx.error;
	assert ctx.output == "", ctx.output;
}

test "engine: a byte view through a typed pointer traps" {
	const ctx = evalVM("struct P { a: uint32; } let p: P = { a: 258 }; const typed = p as Ptr<P>;"
		+ " const bytes = typed as Ptr<uint8>; console.log(`${bytes[0]}`);");
	assert ctx.error.includes("cannot convert Ptr<P> to Ptr<uint8> on the Raiser VM"), ctx.error;
	assert ctx.output == "", ctx.output;
}

test "engine: a same-element span pointer still reads its first element" {
	const ctx = evalVM("struct P { a: uint32; } const ps: P[] = [{ a: 258 }]; const v: Span<P> = ps;"
		+ " const first = v as Ptr<P>; console.log(`${first[0].a}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "258\n", ctx.output;
}

test "engine: a span pointer reaches the struct element it addresses" {
	const ctx = evalVM("struct P { a: uint32; } let ps: P[] = [{ a: 1 }, { a: 2 }]; const v: Span<P> = ps;"
		+ " const p = v as Ptr<P>; p.a = 9; console.log(`${ps[0].a} ${p[0].a} ${p[].a}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "9 9 9\n", ctx.output;
}

test "engine: an empty span has no element to point at" {
	const ctx = evalVM("struct P { a: uint32; } const none: P[] = []; const v: Span<P> = none; const p = v as Ptr<P>; console.log('reached');");
	assert ctx.error.includes("out of bounds"), ctx.error;
	assert ctx.output == "", ctx.output;
}

test "engine: an empty span of pointers has no slot to point at" {
	const ctx = evalVM("struct P { a: uint32; } const none: Ptr<P>[] = []; const v: Span<Ptr<P>> = none;"
		+ " const p = v as Ptr<Ptr<P>>; console.log('reached');");
	assert ctx.error.includes("out of bounds"), ctx.error;
	assert ctx.output == "", ctx.output;
}

test "engine: an object rest binding that holds a string is released with its scope, in a loop, an array and a return" {
	const decl = "interface B { count: int32; label: string; } const bs: B = { count: 3, label: 's' + String(1) };";
	const loop = evalVM(decl + " function f(b: B): void { for (let i = 0; i < 3; i++) { const { count, ...rest } = b; console.log(rest.label + String(i)); } } f(bs);");
	assert loop.error == "", loop.error;
	assert loop.output == "s10\ns11\ns12\n", loop.output;
	const held = evalVM(decl + " function f(b: B): void { const { count, ...rest } = b; const all = [rest]; const again = rest; console.log(all[0].label + again.label); } f(bs);");
	assert held.error == "", held.error;
	assert held.output == "s1s1\n", held.output;
	const alias = evalVM(decl + " function f(b: B): void { const { count, ...rest } = b; const same = rest; same.label = 'z'; console.log(`${rest.label} ${same.label} ${b.label}`); } f(bs);");
	assert alias.error == "", alias.error;
	assert alias.output == "z z s1\n", alias.output;
	const returned = evalVM(decl + " function f(b: B): string { const { count, ...rest } = b; return rest.label; } console.log(f(bs));");
	assert returned.error == "", returned.error;
	assert returned.output == "s1\n", returned.output;
}

test "engine: element pointers compare by identity" {
	const ctx = evalVM("struct P { a: uint32; } let ps: P[] = [{ a: 1 }, { a: 2 }];"
		+ " const p = ps[1] as Ptr<P>; const q = ps[1] as Ptr<P>; const r = ps[0] as Ptr<P>; console.log(`${p == q} ${p == r}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "true false\n", ctx.output;
}

test "engine: a ref scalar parameter writes the caller's variable" {
	const ctx = evalVM("function inc(ref n: int32): void { n = n + 1; n += 2; n++; } let k: int32 = 1; inc(k); console.log(`${k}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "5\n", ctx.output;
}

test "engine: an out parameter forwards to the caller's variable" {
	const ctx = evalVM("function setInt(out v: int32, n: int32): void { v = n; } function forward(out v: int32, n: int32): void { setInt(v, n); }"
		+ " let a: int32 = 0; forward(a, 7); console.log(`${a}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "7\n", ctx.output;
}

test "engine: a ref string, element, field and class reference reach their storage" {
	const ctx = evalVM("class Box { v: int32 = 1; } struct H { n: int32; }"
		+ " function shout(ref s: string): void { s += \"!\"; } function bump(ref v: int32): void { v++; }"
		+ " function swap(ref b: Box): void { b = new Box(); b.v = 9; }"
		+ " let t = \"hi\"; shout(t); let xs: int32[] = [1, 2]; bump(xs[1]); let h: H = { n: 4 }; bump(h.n);"
		+ " let box = new Box(); swap(box); console.log(`${t} ${xs[1]} ${h.n} ${box.v}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "hi! 3 5 9\n", ctx.output;
}

test "engine: a span pointer to a scalar is written through" {
	const ctx = evalVM("let xs: int32[] = [1, 2]; const view: Span<int32> = xs; const p = view as Ptr<int32>; p[] = 5; p[0] += 2; console.log(`${xs[0]} ${p[]}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "7 7\n", ctx.output;
}

test "engine: an integer is not a typed pointer on the vm" {
	const ctx = evalVM("let k: int32 = 1; const p = k as Ptr<int32>; console.log(`${p[]}`);");
	assert ctx.error.includes("cannot convert int32 to Ptr<int32> on the Raiser VM"), ctx.error;
	assert ctx.output == "", ctx.output;
}

test "engine: scalar pointers compare by location" {
	const ctx = evalVM("let xs: int32[] = [1, 2, 3];"
		+ " const a = xs[0..2] as Ptr<int32>; const b = xs[1..3] as Ptr<int32>; const c = xs[0..1] as Ptr<int32>; const d = xs[1..2] as Ptr<int32>;"
		+ " console.log(`${a == b} ${a == c} ${b == d} ${a != b}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "false true true true\n", ctx.output;
}

test "engine: a write through a pointer past its element traps instead of writing element 0" {
	const ctx = evalVM("let bytes: uint8[] = [11, 22, 33]; const view: Span<uint8> = bytes; const p = view as Ptr<uint8>; p[1] = 66; console.log(`${bytes[0]} ${bytes[1]}`);");
	assert ctx.error.includes("cannot index a pointer past the element it addresses on the Raiser VM"), ctx.error;
	assert ctx.output == "", ctx.output;
}

test "engine: a refused pointer read keeps its integer register class under every bitwise operator" {
	const ops = ["&", "|", "^", ">>", "<<"];
	const widths = ["uint8", "uint32", "uint64"];
	for (const op of ops) {
		for (const width of widths) {
			const ctx = evalVM(`function read(p: Ptr<${width}>, i: int64): ${width} { return p[i] ${op} 3; }`
				+ ` let xs: ${width}[] = [1, 2, 3]; const view: Span<${width}> = xs; console.log(\`\${read(view as Ptr<${width}>, 1)}\`);`);
			assert ctx.error.includes("cannot index a pointer past the element it addresses on the Raiser VM"), `${op} ${width}: ${ctx.error}`;
		}
	}
}

test "engine: a struct pointer keeps its object through Ptr<void> on the vm" {
	const ctx = evalVM("struct S { n: int32; } let s: S = { n: 3 }; const raw = s as Ptr<void>; const p = raw as Ptr<S>; p[].n = 4; console.log(`${s.n}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "4\n", ctx.output;
}

// --- Conditions: a comparison in condition position is one compare-and-skip ---

function compiledFunc(code: string, name: string): RaiserFunction {
	return gapFunc(code, name);
}

test "engine: a field of a receiver whose type fixes its layout is read and written at its slot" {
	const step = compiledFunc("class P { x: int64 = 0; y: int64 = 0; } function step(p: P): int64 { p.y = p.y + 1; return p.x; } console.log(`${step(new P())}`);", "step");
	const text = disasmFunc(step);
	assert text.includes("LoadSlot") && text.includes("StoreSlot") && !text.includes("Field"), text;
	const slots: number[] = [];
	for (const inst of step.code) {
		if (carriesSlot(inst.op)) slots.push(inst.slot);
	}
	assert slots.join(",") == "1,1,0", `${slots.join(",")}\n${text}`;
}

test "engine: a macro wire class has no layout, so its fields are read by name, and a user class keeps its own" {
	const pr = parseSource("class Wire { kind: int32 = 0; name: string = ''; } class Plain { kind: int32 = 0; } export interface Opaque { kind: int32; }", createDefineTable());
	assert pr.ok;
	const ctx = checkProgram(pr.value);
	const wire = lookupSymbol(ctx.table, "Wire");
	const plain = lookupSymbol(ctx.table, "Plain");
	const s = createCompState(createFuncMap(ctx.dispatchRegistry, null, stdPathOf(ctx)));
	assert layoutOf(s, wire.symbolType).join(",") == "kind,name" && layoutOf(s, plain.symbolType).join(",") == "kind";
	wire.builtinKind = BuiltinKind.MetaNode;
	assert layoutOf(s, wire.symbolType).length == 0 && slotKindsOf(s, wire.symbolType).length == 0;
	assert layoutOf(s, plain.symbolType).join(",") == "kind";
	wire.builtinKind = BuiltinKind.None;
	wire.modulePath = metaNodeModulePath(stdPathOf(ctx));
	assert layoutOf(s, wire.symbolType).length == 0;
	const opaque = lookupSymbol(ctx.table, "Opaque");
	assert layoutOf(s, opaque.symbolType).join(",") == "kind";
	opaque.modulePath = metaNodeModulePath(stdPathOf(ctx));
	assert layoutOf(s, opaque.symbolType).length == 0;
}

test "engine: index and push keep every element class and width across the payload's growth" {
	const vm = evalVM("const w: int64[] = []; const f: float64[] = []; const s: string[] = []; const n: int32[] = []; const b: boolean[] = [];"
		+ " for (let i: int64 = 0; i < 20; i = i + 1) { w.push(i * 3); f.push((i as float64) + 0.5); s.push(`s${i}`); n.push((i - 10) as int32); b.push(i % 2 == 0); }"
		+ " let sw: int64 = 0; let sf = 0.0; let ss = ''; let sn: int64 = 0; let sb = 0;"
		+ " for (let i = 0; i < 20; i++) { sw = sw + w[i]; sf = sf + f[i]; ss = ss + s[i]; sn = sn + n[i]; if (b[i]) sb++; }"
		+ " console.log(`${w.length} ${sw} ${sf} ${ss.length} ${s[19]} ${sn} ${sb}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "20 570 200 50 s19 -10 10\n", vm.output;
}

test "engine: concat of two string operands uses the typed opcode; a word operand is turned to text by the Dyn opcode first" {
	const code = "function both(a: string, b: string): string { return a + b; } function mixed(a: string, n: int64): string { return a + n; }"
		+ " class O { n: int64 = 7; } const o = new O(); let s = 'ab'; for (let i = 0; i < 5; i++) { s = s + s; }"
		+ " console.log(`${both('x', 'y')} ${mixed('a', 1)} ${'a' + 1} ${s.length} ${s.slice(0, 4)} t${o.n}u`);";
	const both = compiledFunc(code, "both");
	assert countNamed(both, "ConcatStrR") == 1 && countNamed(both, "ConcatStr") == 0, disasmFunc(both);
	const mixed = compiledFunc(code, "mixed");
	assert countNamed(mixed, "ConcatStr") == 1 && countNamed(mixed, "ConcatStrR") == 1, disasmFunc(mixed);
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "xy a1 a1 64 abab t7u\n", vm.output;
}

test "a slot read after the object table grew sees the new objects" {
	const vm = evalVM("class P { x: int64 = 0; next: P | null = null; } function run(): int64 { let head = new P(); let t: int64 = 0; for (let i: int64 = 1; i <= 300; i++) { const p = new P(); p.x = i; p.next = head; head = p; t = t + head.x; } return t; } console.log(`${run()}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "45150\n", vm.output;
}

test "engine: a slot of a word or ref register is read and written by the typed slot opcodes" {
	const code = "class N { v: int64 = 0; name: string = ''; next: N | null = null; f: float64 = 0.5; }"
		+ " function step(a: N, b: N): string { a.v = a.v + b.v; a.name = b.name + '!'; a.next = b; b.next = null; a.f = a.f + 1.0; return `${a.v} ${a.name} ${a.f} ${a.next == null ? 0 : 1}`; }"
		+ " const a = new N(); const b = new N(); b.v = 5; b.name = 'b'; let out = ''; for (let i = 0; i < 3; i++) { out = out + step(a, b) + ';'; } a.next = a; a.next = null; console.log(out);";
	const step = compiledFunc(code, "step");
	const text = disasmFunc(step);
	assert countNamed(step, "LoadSlotW") == 3 && countNamed(step, "StoreSlotW") == 1 && countNamed(step, "LoadSlotR") == 7 && countNamed(step, "StoreSlotR") == 3, text;
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "5 b! 1.5 1;10 b! 2.5 1;15 b! 3.5 1;\n", vm.output;
}

test "engine: a field access carries its byte offset and width in the instruction, and a derived class keeps the base's" {
	const code = "class W { a: int32 = 1; b: float64 = 2.5; c: int8 = 3; } class D extends W { d: int16 = 7; }"
		+ " function run(w: W): float64 { w.a = w.a + 1; w.c = w.c + 1; w.b = w.b + 1.0; return w.b + w.a + w.c; }"
		+ " const w = new W(); const d = new D(); console.log(`${run(w)} ${run(d)} ${d.d}`);";
	const f = compiledFunc(code, "run");
	const text = disasmFunc(f);
	assert text.includes("LoadSlotWN") && text.includes("StoreSlotWN") && text.includes("slot 0 +0 I32") && text.includes("slot 1 +8 I64") && text.includes("slot 2 +16 I8"), text;
	assert countNamed(f, "LoadField") == 0 && countNamed(f, "StoreField") == 0, text;
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "9.5 9.5 7\n", vm.output;
}

test "engine: a scalar nullable field is read and written by part, its value and its present byte, with no box" {
	const code = "class C { count: int64 | null = null; small: int32 | null = null; ratio: float64 | null = null; flag: boolean | null = null; }"
		+ " class D extends C { extra: int8 | null = 5; }"
		+ " function loop(o: C): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 6; i = i + 1) { if (o.count !== null) s = s + o.count; o.count = (i & 1) == 0 ? i : null; } return s; }"
		+ " function rw(o: C): string { o.small = -7; o.ratio = 1.5; o.flag = false; const a = `${o.small} ${o.ratio} ${o.flag}`; o.small = null; o.ratio = null; o.flag = null; return a + `|${o.small} ${o.ratio} ${o.flag}`; }"
		+ " const d = new D(); console.log(`${loop(new C())} ${loop(d)} ${rw(new C())} ${rw(d)} ${d.extra}`);";
	const loop = compiledFunc(code, "loop");
	const loopText = disasmFunc(loop);
	assert countNamed(loop, "Box") == 0 && countNamed(loop, "Unbox") == 0 && countNamed(loop, "LoadField") == 0 && countNamed(loop, "StoreField") == 0 && !loopText.includes(" D"), loopText;
	assert loopText.includes("LoadSlotW") && loopText.includes("StoreSlotW") && loopText.includes("+8 U8"), loopText;
	const rw = compiledFunc(code, "rw");
	const rwText = disasmFunc(rw);
	assert countNamed(rw, "StoreField") == 0 && countNamed(rw, "StoreSlotWN") >= 4 && countNamed(rw, "Box") == 0, rwText;
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "6 6 -7 1.5 false|null null null -7 1.5 false|null null null 5\n", vm.output;
}

test "engine: a union's literal discriminant is read at the slot every member lays it in, and by name when the slots differ" {
	const decl = "type C = { kind: 'circle'; r: float64 }; type R = { kind: 'rect'; w: float64; h: float64 }; type S = C | R;";
	const body = " function area(s: S): float64 { switch (s.kind) { case 'circle': return s.r * s.r; case 'rect': return s.w * s.h; } }"
		+ " function areaIf(s: S): float64 { if (s.kind === 'circle') return s.r; return s.w; }"
		+ " const xs: S[] = [{ kind: 'circle', r: 2 }, { kind: 'rect', w: 3, h: 4 }]; let t = 0.0; for (const s of xs) t += area(s) + areaIf(s); console.log(`${t}`);";
	const aligned = decl + body;
	for (const name of ["area", "areaIf"]) {
		const f = compiledFunc(aligned, name);
		assert countNamed(f, "LoadField") == 0 && countNamed(f, "LoadSlotR") == 1, disasmFunc(f);
	}
	const shifted = "type C = { r: float64; kind: 'circle' }; type R = { kind: 'rect'; w: float64; h: float64 }; type S = C | R;" + body;
	assert countNamed(compiledFunc(shifted, "areaIf"), "LoadField") == 1, disasmFunc(compiledFunc(shifted, "areaIf"));
	for (const code of [aligned, shifted]) {
		const vm = evalVM(code);
		assert vm.error == "", vm.error;
		assert vm.output == "21\n", vm.output;
	}
}

test "engine: a struct is copied into a held struct and zeroed through typed slots, nested and inside an array" {
	const decl = "struct V { x: int64; y: int64; z: int64; } struct B { a: V; n: int64; } let zz: V; let zb: B;";
	const flat = decl + " function f(): string { let p: V = { x: 1, y: 2, z: 3 }; let q: V = { x: 0, y: 0, z: 0 }; q = p; p.x = 9; return `${q.x} ${q.y} ${q.z} ${p.x} ${zz.x}`; } console.log(f());";
	const nested = decl + " function f(): string { let b: B = { a: { x: 1, y: 2, z: 3 }, n: 4 }; let c: B = { a: { x: 0, y: 0, z: 0 }, n: 0 }; c = b; b.a.x = 9; const arr: V[] = [{ x: 5, y: 6, z: 7 }]; let w: V = { x: 0, y: 0, z: 0 }; arr[0] = w; w.y = 1; return `${c.a.x} ${c.n} ${b.a.x} ${arr[0].x} ${arr[0].y} ${zb.a.z} ${zb.n}`; } console.log(f());";
	const out = ["1 2 3 9 0\n", "1 4 9 0 0 0 0\n"];
	const sources = [flat, nested];
	for (let i = 0; i < sources.length; i += 1) {
		const f = compiledFunc(sources[i], "f");
		assert countNamed(f, "LoadField") == 0 && countNamed(f, "StoreField") == 0, disasmFunc(f);
		assert countNamed(f, "StoreSlotW") + countNamed(f, "LoadSlotW") > 0, disasmFunc(f);
		const vm = evalVM(sources[i]);
		assert vm.error == "", vm.error;
		assert vm.output == out[i], vm.output;
	}
}

test "engine: packed locals and subplaces copy into legacy elements without releasing borrowed sources" {
	const code = "struct P { x: int64; y: int64; } struct H { p: P; }"
		+ " function f(): string { let p: P = { x: 2, y: 3 }; const xs: P[] = [{ x: 0, y: 0 }, { x: 6, y: 7 }];"
		+ " xs[0] = p; const snapshot = xs[0]; p.x = 9; xs[1] = xs[0]; xs[0].y = 8;"
		+ " let h: H = { p: { x: 4, y: 5 } }; xs[0] = h.p; h.p.x = 9;"
		+ " return `${snapshot.x} ${snapshot.y} ${xs[1].x} ${xs[1].y} ${xs[0].x} ${xs[0].y} ${p.x} ${h.p.x}`; } console.log(f());";
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "2 3 2 3 4 5 9 9\n", vm.output;
}

function backBranchSpan(f: RaiserFunction): number {
	for (let i = 0; i < f.code.length; i = i + 1) {
		const inst = f.code[i];
		if (inst.op == RaiserOpcode.Jump && getSignedAx(inst) < 0) return -getSignedAx(inst);
		if (opName(inst.op).startsWith("Br") && branchOffset(inst.c) < 0) return -(branchOffset(inst.c) as number);
	}
	return 0;
}

function backJumpSpan(f: RaiserFunction): number {
	for (let i = 0; i < f.code.length; i = i + 1) {
		if (f.code[i].op == RaiserOpcode.Jump && getSignedAx(f.code[i]) < 0) return -getSignedAx(f.code[i]);
	}
	return 0;
}

test "engine: a for loop tests its bound with one compare-and-skip and keeps no old value of i++" {
	const sum = compiledFunc("function sum(n: int64): int64 { let s: int64 = 0; for (let i: int64 = 0; i < n; i++) { s += i; } return s; } console.log(`${sum(10)}`);", "sum");
	const text = disasmFunc(sum);
	assert backJumpSpan(sum) == 0 && countNamed(sum, "ForLtI64") == 1 && countNamed(sum, "AddI64Imm") == 0, text;
	assert !text.includes("; true") && !text.includes("; false"), text;
	const fl = compiledFunc("function sum(n: float64): float64 { let s: float64 = 0.0; for (let i: float64 = 0.0; i < n; i++) { s += i; } return s; } console.log(`${sum(10.0)}`);", "sum");
	assert backJumpSpan(fl) == 6, disasmFunc(fl);
	const wh = compiledFunc("function f(n: int64): int64 { let i: int64 = 0; while (i < n) { i++; } return i; } console.log(`${f(3)}`);", "f");
	assert backJumpSpan(wh) == 0 && countNamed(wh, "ForLtI64") == 1, disasmFunc(wh);
	const st = compiledFunc("function f(a: string, b: string): int64 { let i: int64 = 0; while (a < b && i < 3) { i++; } return i; } console.log(`${f('a', 'b')}`);", "f");
	assert !disasmFunc(st).includes("; true"), disasmFunc(st);
}

function boolShape(body: string, name: string, params: string, args: string): RaiserFunction {
	return gapFunc(`function ${name}(${params}): ${body} console.log(\`\${${name}(${args})}\`);`, name);
}

test "engine: && and || of booleans read as a value branch into one register with no copy per operand" {
	const and2 = boolShape("boolean { return a && b; }", "f", "a: boolean, b: boolean", "true, false");
	assert countNamed(and2, "MoveW") == 0 && countNamed(and2, "LoadConstW") == 2, disasmFunc(and2);
	const range = boolShape("boolean { return x >= 48 && x <= 57; }", "f", "x: int32", "5");
	assert countNamed(range, "MoveW") == 0 && countNamed(range, "LoadConstW") == 2 && range.code.length == 6, disasmFunc(range);
	const word = boolShape("boolean { return (x >= 48 && x <= 57) || (x >= 65 && x <= 90) || x == 95; }", "f", "x: int32", "5");
	assert countNamed(word, "MoveW") == 0 && countNamed(word, "LoadConstW") == 2 && word.code.length == 9, disasmFunc(word);
	const held = boolShape("int32 { const ok = x > 3 || x < -3; if (ok) { return 1; } return 0; }", "f", "x: int32", "5");
	assert countNamed(held, "MoveW") == 0 && held.code.length == 9, disasmFunc(held);
	const call = boolShape("boolean { return x > 3 && x < 9 || x == 0; }", "f", "x: int32", "5");
	assert countNamed(call, "MoveW") == 0 && countNamed(call, "LoadConstW") == 2, disasmFunc(call);
}

test "engine: a negated comparison or logical read as a value inverts its branch and builds no truth value to negate" {
	const notOr = boolShape("boolean { return !(x < 3 || x > 9); }", "f", "x: int32", "5");
	assert countNamed(notOr, "BTruthy") == 0 && countNamed(notOr, "MoveW") == 0 && countNamed(notOr, "LoadConstW") == 2, disasmFunc(notOr);
	const notCmp = boolShape("boolean { return !(x > 3); }", "f", "x: int32", "5");
	assert countNamed(notCmp, "BTruthy") == 0 && countNamed(notCmp, "LoadConstW") == 2, disasmFunc(notCmp);
}

const BOOL_LOGICAL_SOURCE = [
	"let trace = \"\";",
	"function t(tag: string, v: boolean): boolean { trace += tag; return v; }",
	"function n(tag: string, v: int32): int32 { trace += tag; return v; }",
	"function andOr(a: boolean, b: boolean, c: boolean): boolean { return t(\"a\", a) && t(\"b\", b) || t(\"c\", c); }",
	"function orAnd(a: boolean, b: boolean, c: boolean): boolean { return t(\"a\", a) || t(\"b\", b) && t(\"c\", c); }",
	"function range(x: int32): boolean { return n(\"x\", x) >= 48 && n(\"y\", x) <= 57; }",
	"function notOr(x: int32): boolean { return !(n(\"p\", x) < 3 || n(\"q\", x) > 9); }",
	"function notAnd(x: int32): boolean { return !(n(\"p\", x) > 3 && n(\"q\", x) < 9); }",
	"function notCmp(x: int32): boolean { return !(n(\"p\", x) > 3); }",
	"function held(x: int32): int32 { const ok = n(\"p\", x) > 3 || n(\"q\", x) < -3; if (ok) { return 1; } return 0; }",
	"function self(): boolean { let ok = true; ok = ok && t(\"s\", false) || ok; return ok; }",
	"function selfNot(): boolean { let ok = false; ok = !(ok || t(\"s\", false)); return ok; }",
	"function tern(x: int32): boolean { return n(\"c\", x) > 3 ? t(\"m\", x < 9) : t(\"l\", x > -9); }",
	"function nest(x: int32): int32 { return x < 0 ? (x < -5 ? -2 : -1) : (x > 5 ? 2 : 1); }",
	"let counter = 0;",
	"function bump(by: int32): int32 { counter += by; return counter; }",
	"function sideEffect(a: boolean): boolean { counter = 0; const r = a && bump(1) > 0 || bump(10) > 5; return r && counter > 0; }",
	"function mixedInt(a: int32, b: int32): int32 { return a && b; }",
	"function mixedOr(a: int32, b: int32): int32 { return a || b; }",
	"function run(): string {",
	"\tlet out = \"\";",
	"\tfor (const a of [false, true]) for (const b of [false, true]) for (const c of [false, true]) {",
	"\t\ttrace = \"\"; const r1 = andOr(a, b, c); const s1 = trace;",
	"\t\ttrace = \"\"; const r2 = orAnd(a, b, c); const s2 = trace;",
	"\t\tout += `${r1}${s1} ${r2}${s2};`;",
	"\t}",
	"\tfor (const x of [-1, 3, 5, 9, 10, 47, 48, 50, 57, 58]) {",
	"\t\ttrace = \"\";",
	"\t\tconst r = `${range(x)},${notOr(x)},${notAnd(x)},${notCmp(x)},${held(x)},${tern(x)}`;",
	"\t\tout += ` ${x}:${r}:${trace}`;",
	"\t}",
	"\ttrace = \"\";",
	"\tout += ` ${self()} ${selfNot()} ${trace} ${nest(-9)}${nest(-2)}${nest(2)}${nest(9)} ${sideEffect(true)}${sideEffect(false)} ${mixedInt(0, 5)}${mixedInt(2, 5)}${mixedOr(0, 5)}${mixedOr(2, 5)}`;",
	"\treturn out;",
	"}",
	"console.log(run());",
].join("\n");

test "engine: a boolean && || ! read as a value keeps its short-circuit order and its side effects as C and JS run them" {
	const vm = evalVM(BOOL_LOGICAL_SOURCE);
	assert vm.error == "", vm.error;
	assert vm.output == "falseac falseab;trueac falseab;falseac falseabc;trueac trueabc;falseabc truea;trueabc truea;trueab truea;trueab truea; -1:false,false,true,true,0,true:xppppqcl 3:false,true,true,true,0,true:xpqpppqcl 5:false,true,false,false,1,true:xpqpqppcm 9:false,true,true,false,1,false:xpqpqppcm 10:false,false,true,false,1,false:xpqpqppcm 47:false,false,true,false,1,false:xpqpqppcm 48:true,false,true,false,1,false:xypqpqppcm 50:true,false,true,false,1,false:xypqpqppcm 57:true,false,true,false,1,false:xypqpqppcm 58:false,false,true,false,1,false:xypqpqppcm true true ss -2-112 truetrue 0552" + "\n", vm.output;
}

test "engine: a counted for loop steps, counts and tests its bound in one instruction at the bottom" {
	const big = compiledFunc("function f(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 50000000; i = i + 1) { s = s + i; } return s; } console.log(`${f()}`);", "f");
	assert big.code.length == 7 && opName(big.code[2].op) == "LoadConstW" && opName(big.code[3].op) == "BrGeI64" && opName(big.code[5].op) == "ForLtI64", disasmFunc(big);
	assert branchOffset(big.code[5].c) == -2 && countNamed(big, "Jump") == 0, disasmFunc(big);
	const imm = compiledFunc("function f(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 10; ++i) { s += i; } return s; } console.log(`${f()}`);", "f");
	assert countNamed(imm, "ForLtI64Imm") == 1 && countNamed(imm, "Jump") == 0, disasmFunc(imm);
	const kept = [
		"function f(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 10; i += 2) { s += i; } return s; } console.log(`${f()}`);",
		"function f(): int64 { let s: int64 = 0; for (let i: int64 = 0; i <= 10; i++) { s += i; } return s; } console.log(`${f()}`);",
		"function f(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 10; s++) { i++; } return s; } console.log(`${f()}`);",
		"function f(): int64 { let i: int64 = 0; let s: int64 = 0; while (i < 10) { s += 1; if (s % 3 == 0) i++; } return s; } console.log(`${f()}`);",
		"function f(): int64 { let i: int64 = 0; let s: int64 = 0; while (i < 10) { s += 1; if (i == 3) { i += 2; continue; } i++; } return s; } console.log(`${f()}`);",
		"function f(): int64 { let i: int64 = 0; let s: int64 = 0; while (i < 10) { try { s += i; } catch (e) { s = 0; } i++; } return s; } console.log(`${f()}`);",
	];
	for (const program of kept) {
		const f = compiledFunc(program, "f");
		assert countNamed(f, "ForLtI64") + countNamed(f, "ForLtI64Imm") == 0 && backBranchSpan(f) > 0, disasmFunc(f);
	}
	const narrow = compiledFunc("function f(): int32 { let s: int32 = 0; for (let i: int32 = 0; i < 10; i++) { s += i; } return s; } console.log(`${f()}`);", "f");
	assert countNamed(narrow, "ForLtI64Imm") == 1 && countNamed(narrow, "NarrowS") == 1, disasmFunc(narrow);
	const ctx = evalVM("function sum(n: int64): int64 { let s: int64 = 0; for (let i: int64 = 0; i < n; i++) { s += i; } return s; }"
		+ " function grow(): int64 { let n: int64 = 3; let s: int64 = 0; for (let i: int64 = 0; i < n; i++) { if (i == 1) n = 6; s += i; } return s; }"
		+ " function skip(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 10; i++) { if (i % 2 == 0) continue; if (i > 7) break; s += i; } return s; }"
		+ " function nest(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 4; i++) { for (let j: int64 = 0; j < 100000; j++) { if (j > i) break; s += 10 * i + j; } } return s; }"
		+ " function neg(): int64 { let s: int64 = 0; for (let i: int64 = -5; i < -2; i++) { s += i; } for (let i: int64 = 4; i < 2; i++) { s += 100; } return s; }"
		+ " function jumpy(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 20; i++) { s += 1; i = i + 4; } return s; }"
		+ " function partial(): int64 { let i: int64 = 0; let s: int64 = 0; while (i < 10) { s += 1; if (s % 3 == 0) i++; } return s; }"
		+ " function cont(): int64 { let i: int64 = 0; let s: int64 = 0; while (i < 10) { s += 1; if (i == 3) { i += 2; continue; } i++; } return s; }"
		+ " console.log(`${sum(0)} ${sum(1)} ${sum(10)} ${grow()} ${skip()} ${nest()} ${neg()} ${jumpy()} ${partial()} ${cont()}`);");
	assert ctx.error == "" && ctx.output == "0 0 45 15 16 210 -12 4 30 9\n", `${ctx.error} ${ctx.output}`;
	const over = evalVM("function f(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 10; i++) { s += 1; i = 9223372036854775807; } return s; } console.log(`${f()}`);");
	assert over.error.indexOf("over- or underflow") >= 0 && over.output == "", over.error;
	const top = evalVM("let t: int64 = 0; for (let i: int64 = 0; i < 70000; i++) { t += i; } console.log(`${t}`);");
	assert top.error == "" && top.output == "2449965000\n", `${top.error} ${top.output}`;
	const program = "function f(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 100; i++) { s += 1; } return s; } console.log(`${f()}`);";
	const routines = compileHostRoutines(null);
	const fits = createVM(compileLowered(program, routines), routines, false);
	fits.loopLimit = 100;
	execLoop(fits);
	assert fits.error == "" && fits.output == "100\n", `${fits.error} ${fits.output}`;
	const short = createVM(compileLowered(program, routines), routines, false);
	short.loopLimit = 99;
	execLoop(short);
	assert short.error.indexOf("too many iterations (limit 99)") >= 0 && short.loopCount == 100 && short.output == "", short.error;
}

test "engine: an int32 counter below an int32 bound steps without a range check, any other step keeps it" {
	const bounded = compiledFunc("function f(a: int32[]): int64 { let s: int64 = 0; for (let i: int32 = 0; i < a.length; i = i + 1) { s += a[i]; } return s; } console.log(`${f([1, 2])}`);", "f");
	assert countNamed(bounded, "NarrowS") == 0 && countNamed(bounded, "Jump") == 0, disasmFunc(bounded);
	const post = compiledFunc("function f(n: int32): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i++) { s += i; } return s; } console.log(`${f(3)}`);", "f");
	assert countNamed(post, "NarrowS") == 0, disasmFunc(post);
	const loose = compiledFunc("function f(n: int32): int64 { let s: int64 = 0; let i: int32 = 0; while (i < n) { s += 1; i++; } return s; } console.log(`${f(5)}`);", "f");
	assert countNamed(loose, "NarrowS") == 0, disasmFunc(loose);
	const kept = [
		"function f(n: int32): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i++) { if (i == 1) i = 2147483647; s += 1; } return s; } console.log(`${f(5)}`);",
		"function f(n: int64): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i++) { s += 1; } return s; } console.log(`${f(5)}`);",
		"function f(n: int32): int64 { let s: int64 = 0; for (let i: int32 = 0; i <= n; i++) { s += 1; } return s; } console.log(`${f(5)}`);",
		"function f(n: uint32): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i++) { s += 1; } return s; } console.log(`${f(5)}`);",
		"function f(n: int32): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i += 2) { s += 1; } return s; } console.log(`${f(5)}`);",
	];
	for (const program of kept) {
		const f = compiledFunc(program, "f");
		assert countNamed(f, "NarrowS") >= 1, disasmFunc(f);
	}
	const loops = evalVM("function sum(a: int32[]): int64 { let s: int64 = 0; for (let i: int32 = 0; i < a.length; i++) { s += a[i]; } return s; }"
		+ " function wide(a: int64[]): int64 { let s: int64 = 0; for (let i: int64 = 0; i < a.length; i++) { s += a[i]; } return s; }"
		+ " function each(a: int32[]): int64 { let s: int64 = 0; for (const x of a) { s += x; } return s; }"
		+ " function eachWide(a: int64[]): int64 { let s: int64 = 0; for (const x of a) { s += x; } return s; }"
		+ " console.log(`${sum([1, 2, 3])} ${sum([])} ${wide([4, 5])} ${wide([])} ${each([7, 8])} ${each([])} ${eachWide([9, 10, 11])} ${eachWide([])}`);");
	assert loops.error == "" && loops.output == "6 0 9 0 15 0 30 0\n", `${loops.error} ${loops.output}`;
	const jump = evalVM("function f(n: int32): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i++) { if (i == 1) i = 2147483647; s += 1; } return s; } console.log(`${f(5)}`);");
	assert jump.error.indexOf("over- or underflow") >= 0 && jump.output == "", jump.error;
	const wrap = evalVM("function f(): int64 { let s: int64 = 0; for (let i: int32 = 2147483646; i <= 2147483647; i++) { s += 1; } return s; } console.log(`${f()}`);");
	assert wrap.error.indexOf("over- or underflow") >= 0, wrap.error;
	const grown = evalVM("function f(a: int64[]): int64 { let s: int64 = 0; for (const x of a) { s += x; if (x == 1) a.push(9); } return s; } console.log(`${f([1, 2])}`);");
	assert grown.error.indexOf("the length of the array changed while iterating over it") >= 0 && grown.output == "", grown.error;
	const grownByIndex = evalVM("function f(a: int32[]): int64 { let s: int64 = 0; for (let i: int32 = 0; i < a.length; i++) { s += a[i]; if (i < 3) a.push(10); } return s; } console.log(`${f([1])}`);");
	assert grownByIndex.error == "" && grownByIndex.output == "31\n", `${grownByIndex.error} ${grownByIndex.output}`;
}

test "engine: x += literal and x -= literal step with an immediate as i++ does, and keep the range check where no counter proof holds" {
	const same = [
		"function f(a: int32[]): int64 { let s: int64 = 0; for (let i: int32 = 0; i < a.length; i += 1) { s = a[i]; } return s; } console.log(`${f([1, 2])}`);",
		"function f(a: int32[]): int64 { let s: int64 = 0; for (let i = 0; i < a.length; i += 1) { s = a[i]; } return s; } console.log(`${f([1, 2])}`);",
		"function f(n: int32): int64 { let s: int64 = 0; let i: int32 = 0; while (i < n) { s = i; i += 1; } return s; } console.log(`${f(5)}`);",
	];
	for (const program of same) {
		const f = compiledFunc(program, "f");
		assert countNamed(f, "NarrowS") == 0 && countNamed(f, "AddI64") == 0 && countNamed(f, "AddI64Imm") + countNamed(f, "ForLtI64") >= 1, disasmFunc(f);
	}
	const wide = compiledFunc("function f(n: int64): int64 { let s: int64 = 0; for (let i: int64 = 0; i < n; i += 1) { s = i; } return s; } console.log(`${f(3)}`);", "f");
	assert countNamed(wide, "AddI64") == 0 && countNamed(wide, "NarrowS") == 0, disasmFunc(wide);
	const down = compiledFunc("function f(a: int32[]): int64 { let s: int64 = 0; for (let i = a.length - 1; i >= 0; i -= 1) { s = a[i]; } return s; } console.log(`${f([1, 2])}`);", "f");
	assert countNamed(down, "SubI64") == 0 && countNamed(down, "SubI64Imm") >= 2 && countNamed(down, "NarrowS") == 1, disasmFunc(down);
	const kept = [
		"function f(n: int32): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i += 1) { if (i == 1) i = 2147483647; s += 1; } return s; } console.log(`${f(5)}`);",
		"function f(n: int64): int64 { let s: int64 = 0; for (let i: int32 = 0; i < n; i += 1) { s += 1; } return s; } console.log(`${f(5)}`);",
		"function f(n: int32): int64 { let s: int64 = 0; for (let i: int32 = 0; i <= n; i += 1) { s += 1; } return s; } console.log(`${f(5)}`);",
	];
	const downKept = compiledFunc("function f(a: int32[]): int64 { let s: int64 = 0; for (let i = a.length - 1; i >= 0; i -= 1) { s = a[i]; if (s > 100) i = -2147483648; } return s; } console.log(`${f([1, 2])}`);", "f");
	assert countNamed(downKept, "NarrowS") >= 1, disasmFunc(downKept);
	for (const program of kept) {
		const f = compiledFunc(program, "f");
		assert countNamed(f, "NarrowS") >= 1 && countNamed(f, "AddI64") == 0 && countNamed(f, "AddI64Imm") + countNamed(f, "ForLtI64Imm") + countNamed(f, "ForLtI64") >= 1, disasmFunc(f);
	}
	const field = compiledFunc("class C { n: int32 = 0; } function f(c: C): int32 { c.n += 3; c.n -= 1; return c.n; } console.log(`${f(new C())}`);", "f");
	assert countNamed(field, "AddI64") == 0 && countNamed(field, "SubI64") == 0 && countNamed(field, "NarrowS") == 2, disasmFunc(field);
	const ctx = evalVM("function f(): int64 { let s: int64 = 0; let a: int32 = 5; a += 3; a -= 10; s += a; for (let i: int32 = 0; i < 4; i += 1) { s += i; } let d: int32 = 3; d -= 1; return s + d; } console.log(`${f()}`);");
	assert ctx.error == "" && ctx.output == "6\n", `${ctx.error} ${ctx.output}`;
	const up = evalVM("function f(): int32 { let a: int32 = 2147483647; a += 1; return a; } console.log(`${f()}`);");
	assert up.error.indexOf("over- or underflow") >= 0, up.error;
	const dn = evalVM("function f(): int32 { let a: int32 = -2147483648; a -= 1; return a; } console.log(`${f()}`);");
	assert dn.error.indexOf("over- or underflow") >= 0, dn.error;
}

test "engine: a widening integer conversion emits no instruction, a narrowing one keeps its range check" {
	const widen = compiledFunc("function f(a: int32, b: uint8, c: uint32, d: int16): int64 { const x: int64 = a; const y: int64 = b; const z: int64 = c; const w: int32 = d; return x + y + z + w; } console.log(`${f(-1, 2, 3, 4)}`);", "f");
	assert countNamed(widen, "Conv") == 0, disasmFunc(widen);
	const kept = [
		"function f(a: int64): int32 { return a as int32; } console.log(`${f(1)}`);",
		"function f(a: int32): uint32 { return a as uint32; } console.log(`${f(1)}`);",
		"function f(a: uint32): int32 { return a as int32; } console.log(`${f(1)}`);",
		"function f(a: uint64): int64 { return a as int64; } console.log(`${f(1)}`);",
		"function f(a: int32): float64 { return a as float64; } console.log(`${f(1)}`);",
	];
	for (const program of kept) {
		const f = compiledFunc(program, "f");
		assert countNamed(f, "Conv") + countNamed(f, "IntToF64") >= 1, disasmFunc(f);
	}
	const ok = evalVM("function f(a: int32, b: uint8, c: uint32, d: int16): int64 { const x: int64 = a; const y: int64 = b; const z: int64 = c; const w: int32 = d; return x + y + z + w; } console.log(`${f(-1, 2, 4000000000, 4)}`);");
	assert ok.error == "" && ok.output == "4000000005\n", `${ok.error} ${ok.output}`;
	const narrow = evalVM("function f(a: int64): int32 { return a as int32; } console.log(`${f(5000000000)}`);");
	assert narrow.error.indexOf("not in range") >= 0 && narrow.output == "", narrow.error;
	const negative = evalVM("function f(a: uint32): int32 { return a as int32; } console.log(`${f(4000000000)}`);");
	assert negative.error.indexOf("not in range") >= 0 && negative.output == "", negative.error;
}

test "engine: an if on a comparison emits no bool constant and no compare against zero" {
	const f = compiledFunc("function f(a: int64, b: int64): int64 { if (a < b) { return 1; } return 2; } console.log(`${f(1, 2)}`);", "f");
	const text = disasmFunc(f);
	assert opName(f.code[0].op) == "BrGeI64" && countNamed(f, "Jump") == 0 && countNamed(f, "LoadConst") + countNamed(f, "LoadConstW") == 0, text;
}

function condForms(op: string, ty: string, a: string, b: string): string {
	const A = `(a ${op} b)`;
	const variants = [A, `!${A}`, `${A} && t`, `${A} || f`, `t && ${A}`, `f || ${A}`, `!(${A} && t)`, `!(${A} || f)`, `!${A} || f`, `!${A} && t`, `(${A} && t) || f`, `${A} && ${A}`, `${A} || ${A}`, `!!${A}`, `(${A} || f) && (t && ${A})`];
	let body = "";
	for (const c of variants) {
		body = body + ` if (${c}) { r = r + '1'; } else { r = r + '0'; }`
			+ ` r = r + ((${c}) ? '1' : '0');`
			+ ` w = '0'; while (${c}) { w = '1'; break; } r = r + w;`
			+ ` n = 0; do { n = n + 1; } while ((${c}) && n < 3); r = r + (n > 1 ? '1' : '0');`
			+ ` fc = '0'; for (let k = 0; (${c}) && k < 1; k++) { fc = '1'; } r = r + fc;`;
	}
	return `function chk(a: ${ty}, b: ${ty}, t: boolean, f: boolean): string { let r = ''; let w = '0'; let n = 0; let fc = '0';${body} return r; }`
		+ ` const as: ${ty}[] = [${a}]; const bs: ${ty}[] = [${b}];`
		+ ` for (let i = 0; i < as.length; i++) { console.log(chk(as[i], bs[i], true, false)); }`;
}

function expectedForms(truth: boolean): string {
	const negated = [false, true, false, false, false, false, true, true, true, true, false, false, false, false, false];
	let out = "";
	for (const neg of negated) {
		const bit = (truth != neg) ? "1" : "0";
		out = out + bit + bit + bit + bit + bit;
	}
	return out;
}

function condTruth(op: string, a: float64, b: float64): boolean {
	return match (op) {
		"==" => a == b,
		"!=" => a != b,
		"<" => a < b,
		"<=" => a <= b,
		">" => a > b,
		_ => a >= b,
	};
}

function condTruthStr(op: string, a: string, b: string): boolean {
	return match (op) {
		"==" => a == b,
		"!=" => a != b,
		"<" => a < b,
		"<=" => a <= b,
		">" => a > b,
		_ => a >= b,
	};
}

function numericCondsFailure(ty: string, aLits: string[], bLits: string[], aVals: float64[], bVals: float64[]): string {
	for (const op of ["==", "!=", "<", "<=", ">", ">="]) {
		const ctx = evalVM(condForms(op, ty, aLits.join(", "), bLits.join(", ")));
		if (ctx.error != "") return `${ty} ${op}: ${ctx.error}`;
		let want = "";
		for (let i = 0; i < aVals.length; i++) want = want + expectedForms(condTruth(op, aVals[i], bVals[i])) + "\n";
		if (ctx.output != want) return `${ty} ${op}: ${ctx.output}`;
	}
	return "";
}

test "engine: every comparison drives if, ternary, while, do-while, for, &&, || and ! on int64" {
	const failure = numericCondsFailure("int64", ["1", "2", "2", "-1", "5"], ["2", "1", "2", "1", "-5"], [1, 2, 2, -1, 5], [2, 1, 2, 1, -5]);
	assert failure == "", failure;
}

test "engine: every comparison drives every condition form on float64, NaN included" {
	const nan = "(0.0 / 0.0)";
	const failure = numericCondsFailure("float64", ["1.5", "2.5", "2.5", nan, "1.0", nan, "-0.0"], ["2.5", "1.5", "2.5", "1.0", nan, nan, "0.0"],
		[1.5, 2.5, 2.5, 0.0 / 0.0, 1.0, 0.0 / 0.0, -0.0], [2.5, 1.5, 2.5, 1.0, 0.0 / 0.0, 0.0 / 0.0, 0.0]);
	assert failure == "", failure;
}

test "engine: every comparison drives every condition form on narrow unsigned ints" {
	const failure = numericCondsFailure("uint8", ["1", "200", "255", "0"], ["2", "100", "255", "255"], [1, 200, 255, 0], [2, 100, 255, 255]);
	assert failure == "", failure;
}

test "engine: unsigned 64-bit ordering in a condition is unsigned" {
	for (const op of ["<", "<=", ">", ">="]) {
		const ctx = evalVM(condForms(op, "uint64", "1, 0xFFFFFFFFFFFFFFFF, 1", "0xFFFFFFFFFFFFFFFF, 1, 1"));
		assert ctx.error == "", ctx.error;
		const wantTruth = match (op) {
			"<" => [true, false, false],
			"<=" => [true, false, true],
			">" => [false, true, false],
			_ => [false, true, true],
		};
		let want = "";
		for (const w of wantTruth) want = want + expectedForms(w) + "\n";
		assert ctx.output == want, `uint64 ${op}: ${ctx.output}`;
	}
}

test "engine: every comparison drives every condition form on strings" {
	const aVals = ["a", "b", "a", "", "ab"];
	const bVals = ["b", "a", "a", "a", "a"];
	for (const op of ["==", "!=", "<", "<=", ">", ">="]) {
		const ctx = evalVM(condForms(op, "string", aVals.map((x) => `'${x}'`).join(", "), bVals.map((x) => `'${x}'`).join(", ")));
		assert ctx.error == "", `string ${op}: ${ctx.error}`;
		let want = "";
		for (let i = 0; i < aVals.length; i++) want = want + expectedForms(condTruthStr(op, aVals[i], bVals[i])) + "\n";
		assert ctx.output == want, `string ${op}: ${ctx.output}`;
	}
}

test "engine: null comparisons, bool variables and calls drive conditions" {
	const ctx = evalVM("function g(x: string | null, t: boolean): string { let r = '';"
		+ " if (x === null) { r = r + 'a'; } else { r = r + 'b'; }"
		+ " if (x !== null) { r = r + 'c'; } else { r = r + 'd'; }"
		+ " r = r + ((x === null) ? 'e' : 'f');"
		+ " if (x !== null && t) { r = r + 'g'; } else { r = r + 'h'; }"
		+ " if (!(x === null) || !t) { r = r + 'i'; } else { r = r + 'j'; }"
		+ " let n = 0; while (x === null && n < 1) { n = n + 1; } r = r + `${n}`; return r; }"
		+ " function yes(): boolean { return true; } function no(): boolean { return false; }"
		+ " let s: string | null = 's'; let z: string | null = null;"
		+ " console.log(g(z, true)); console.log(g(s, true)); console.log(g(s, false));"
		+ " let q = 0; if (yes() && !no()) { q = q + 1; } if (no() || yes()) { q = q + 1; } if (!yes()) { q = q + 10; } console.log(`${q}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "adehj1\nbcfgi0\nbcfhi0\n2\n", ctx.output;
}

test "engine: an if without an else leaves no jump to the next instruction" {
	const g = compiledFunc("function g(a: int64, b: int64): int64 { if (a < b) { return 1; } return 2; } console.log(`${g(1, 2)}`);", "g");
	for (const inst of g.code) {
		assert !(inst.op == RaiserOpcode.Jump && getSignedAx(inst) == 0), disasmFunc(g);
	}
}

test "engine: an update statement keeps no old value and an update used as a value still returns it" {
	const ctx = evalVM("class C { n: int32 = 5; } const c = new C(); const xs: int32[] = [7]; let i = 0;"
		+ " i++; ++i; c.n++; xs[0]--; for (let k = 0; k < 2; k++) { i--; }"
		+ " const a = i++; const b = ++i; const d = c.n++; const e = xs[0]--;"
		+ " console.log(`${i} ${a} ${b} ${c.n} ${d} ${xs[0]} ${e}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "2 0 2 7 6 5 6\n", ctx.output;
	const loop = compiledFunc("function f(n: int64): int64 { let i: int64 = 0; i++; return i; } console.log(`${f(1)}`);", "f");
	for (const inst of loop.code) {
		assert inst.op != RaiserOpcode.Move, disasmFunc(loop);
	}
}

// --- Destinations: a value bound for a known register is computed into it ---

function countOp(f: RaiserFunction, op: RaiserOpcode): number {
	let n = 0;
	for (const inst of f.code) {
		if (inst.op == op) n = n + 1;
	}
	return n;
}

function countMoves(f: RaiserFunction): number {
	return countOp(f, RaiserOpcode.Move) + countOp(f, RaiserOpcode.MoveW) + countOp(f, RaiserOpcode.MoveR) + countOp(f, RaiserOpcode.MoveD);
}

test "engine: a call argument, a local assignment and a branch value land without a Move" {
	const fib = compiledFunc("function fib(n: int32): int32 { if (n < 2) return n; return fib(n - 1) + fib(n - 2); } console.log(`${fib(10)}`);", "fib");
	assert countMoves(fib) == 0, disasmFunc(fib);
	const asg = compiledFunc("function f(a: int64, b: int64): int64 { let x: int64 = 1; x = a + b; x = x + a; return x; } console.log(`${f(1, 2)}`);", "f");
	assert countMoves(asg) == 0, disasmFunc(asg);
	const tern = compiledFunc("function f(a: int64, b: int64): int64 { let x: int64 = 0; x = a < b ? a + 1 : b + 2; return x; } console.log(`${f(1, 2)}`);", "f");
	assert countMoves(tern) == 1, disasmFunc(tern);
	const glob = compiledFunc("let g: int64 = 5; function h(a: int64, b: int64): int64 { return a + b; } function f(a: int64): int64 { return h(g, a * 2); } console.log(`${f(1)}`);", "f");
	assert countMoves(glob) == 0, disasmFunc(glob);
}

test "engine: a condition on a float, a string or a negated value jumps on its ToBoolean" {
	const ctx = evalVM("function t(x: float64, s: string): string {"
		+ " let r = ''; if (x) r = r + 'x'; if (s) r = r + 's'; if (!x) r = r + 'X'; if (!s) r = r + 'S';"
		+ " if (x || s) r = r + 'o'; if (x && s) r = r + 'a'; let n = 0; while (x) { n = n + 1; x = 0.0; }"
		+ " do { n = n + 10; } while (s && n < 5); return `${r} ${n}`; }"
		+ " const zero = 0.0; console.log(t(zero / zero, '')); console.log(t(0.5, 'a'));");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "XS 10\nxsoa 11\n", ctx.output;
}

test "engine: a destination the expression reads, or a merge of branches, keeps its value" {
	const ctx = evalVM("function h(a: int64, b: int64, c: int64): int64 { return a * 100 + b * 10 + c; }"
		+ " function k(a: int64, b: int64): int64 { return a - b; }"
		+ " function t(a: int64, b: int64, p: boolean, q: boolean): string {"
		+ " let x: int64 = a; x = b + x; let y: int64 = a; y = k(y, b); let z: int64 = a; z = p ? z + 1 : z + 2;"
		+ " let u: int64 = b; u = (p && q) ? u : u * 2; let w: boolean = p; w = q || p; let v: int64 = a; v = k(v, v) + v;"
		+ " return `${x} ${y} ${z} ${u} ${w} ${v} ${h(a, a + b, p ? b : a)} ${h(b, k(a, b), a - b)}`; }"
		+ " let g1: int64 = 3; let g2: float64 = 2.5; let ff: float64 = 1.5; ff = g2 * ff;"
		+ " console.log(t(1, 2, true, false)); console.log(t(4, 3, false, true)); console.log(`${h(g1, g1 + 1, g1 * 2)} ${ff}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "3 -1 2 4 true 1 132 189\n7 1 6 6 true 4 474 311\n346 3.75\n", ctx.output;
}

test "engine: a void return and a statement clearing a field to null read the frame's nil register, unguarded or after a finally" {
	const src = "class Link { next: Link | null = null; n: int64 = 0; }"
		+ " function clear(a: Link, b: Link, deep: boolean): void { a.next = null; if (deep) { b.next = null; return; } b.n = 1; }"
		+ " function guarded(a: Link): void { try { a.next = null; return; } finally { a.n = a.n + 10; } }"
		+ " const a = new Link(); const b = new Link(); a.next = b; b.next = a; clear(a, b, true); clear(b, a, false);"
		+ " const c = new Link(); c.next = c; guarded(c);"
		+ " console.log(`${a.next == null} ${b.next == null} ${a.n} ${b.n} ${c.next == null} ${c.n}`);";
	for (const name of ["clear", "guarded"]) {
		const f = compiledFunc(src, name);
		assert !disasmFunc(f).includes("; null"), disasmFunc(f);
	}
	const ctx = evalVM(src);
	assert ctx.error == "", ctx.error;
	assert ctx.output == "true true 1 0 true 10\n", ctx.output;
}

test "engine: a body ending in return has no second return, one a jump can reach keeps it" {
	const plain = compiledFunc("function f(a: int64): int64 { return a + 1; } console.log(`${f(1)}`);", "f");
	assert plain.code[plain.code.length - 1].op == RaiserOpcode.Ret && countOp(plain, RaiserOpcode.Ret) == 1, disasmFunc(plain);
	const early = compiledFunc("function f(a: int64): int64 { if (a < 0) { return 0; } return a; } console.log(`${f(1)}`);", "f");
	assert countOp(early, RaiserOpcode.Ret) == 2, disasmFunc(early);
	const ctx = evalVM("function loopy(a: int64): int64 { while (a < 10) { if (a == 7) { return a; } a = a + 1; } return -1; }"
		+ " function onElse(a: int64): int64 { if (a > 0) { return 1; } else { return 2; } }"
		+ " function noRet(a: int64): void { if (a > 0) { console.log('pos'); } }"
		+ " function tried(a: int64): int64 { try { return a; } catch (e) { return -2; } }"
		+ " console.log(`${loopy(1)} ${loopy(8)} ${onElse(1)} ${onElse(-1)} ${tried(5)}`); noRet(1); noRet(-1);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "7 -1 1 2 5\npos\n", ctx.output;
}

// --- A load whose destination holds the last reference to its source ---

test "engine: a field load into the register holding the only reference to its object reads the field first" {
	const link = "class Link { v: int32; next: Link | null = null; constructor(v: int32) { this.v = v; } } function chain(): Link { const a = new Link(1); const b = new Link(2); b.next = new Link(3); a.next = b; return a; }";
	const moved = evalVM(`${link} function walk(): int32 { let cur: Link | null = chain(); let seen: int32 = 0; while (cur != null) { seen = seen * 10 + cur.v; cur = move cur.next; } return seen; } console.log(\`\${walk()}\`);`);
	assert moved.error == "" && moved.output == "123\n", `${moved.error} ${moved.output}`;
	const plain = evalVM(`${link} function walk(): int32 { let cur: Link | null = chain(); let seen: int32 = 0; while (cur != null) { seen = seen * 10 + cur.v; cur = cur.next; } return seen; } console.log(\`\${walk()}\`);`);
	assert plain.error == "" && plain.output == "123\n", `${plain.error} ${plain.output}`;
}

test "engine: an element load into the register holding the only reference to its array reads the element first" {
	const ctx = evalVM("function inner(): int64 { let a: int64[][] = [[7, 8]]; let b: int64[] = a[0]; return b[1]; } function nest(): number { let g: number[][][] = [[[5]]]; let h: number[][] = g[0]; let k: number[] = h[0]; return k[0]; } console.log(`${inner()} ${nest()}`);");
	assert ctx.error == "" && ctx.output == "8 5\n", `${ctx.error} ${ctx.output}`;
}

function slotLoadsThenMoved(f: RaiserFunction): number {
	let n = 0;
	for (let i = 1; i < f.code.length; i += 1) {
		const moved = opName(f.code[i].op);
		if ((moved == "MoveR" || moved == "MoveW") && opName(f.code[i - 1].op).startsWith("LoadSlot") && f.code[i - 1].a == f.code[i].b) n += 1;
	}
	return n;
}

test "engine: a slot load into a local lands in the local's register, whether it holds a reference, a word or a narrow field" {
	const decl = "class P { next: P | null = null; n: int64 = 0; m: int32 = 0; }";
	const refs = decl + " function walk(o: P): int64 { let cur: P | null = o; let t: int64 = 0; while (cur != null) { t += cur.n; cur = cur.next; } return t; } console.log(`${walk(new P())}`);";
	const words = decl + " function wordMove(o: P): int64 { let n: int64 = 0; n = o.n; return n; } function narrowMove(o: P): int32 { let n: int32 = 0; n = o.m; return n; } console.log(`${wordMove(new P())} ${narrowMove(new P())}`);";
	assert slotLoadsThenMoved(compiledFunc(refs, "walk")) == 0, disasmFunc(compiledFunc(refs, "walk"));
	for (const name of ["wordMove", "narrowMove"]) {
		const f = compiledFunc(words, name);
		assert slotLoadsThenMoved(f) == 0 && countNamed(f, "LoadInt") == 0, disasmFunc(f);
	}
	const vm = evalVM(decl + " function walk(o: P): int64 { let cur: P | null = o; let t: int64 = 0; while (cur != null) { t += cur.n; cur = cur.next; } return t; }"
		+ " const a = new P(); a.n = 4; const b = new P(); b.n = 5; b.next = a; console.log(`${walk(b)}`);");
	assert vm.error == "" && vm.output == "9\n", `${vm.error} ${vm.output}`;
}

test "engine: a slot load into a Dyn local keeps its move, because a Dyn write reuses a shell only the register it lands in holds" {
	const rows = "class N { k: int32 = 0; } class Row { start: unknown | null = null; end: unknown | null = null; parent: unknown | null = null; }"
		+ " function moveLike(r: Row, parent: unknown, before: unknown | null): number { const start = r.start; if (start === null || before === start) { return 0; }"
		+ " r.parent = parent; const end = r.end; let node: unknown | null = start; let n = 0; while (node !== null) { const cur = node as unknown; if (cur === end) { return n; } n += 1; node = r.end; } return n; }"
		+ " const row = new Row(); row.start = new N(); row.end = new N(); console.log(`${moveLike(row, new N(), null)}`);";
	const f = compiledFunc(rows, "moveLike");
	let load = 0;
	while (opName(f.code[load].op) != "LoadSlot") load += 1;
	assert opName(f.code[load + 1].op) == "MoveD", disasmFunc(f);
	const vm = evalVM(rows);
	assert vm.error == "" && vm.output == "1\n", `${vm.error} ${vm.output}`;
}

test "engine: the old value of a field a store replaces is released from the register its load wrote, and a local's from a copy" {
	const decl = "class P { next: P | null = null; n: int64 = 0; s: string = \"\"; f: (() => void) | null = null; onDestroy(): void { console.log(`drop ${this.n}`); } }";
	const prog = decl + " function setNext(a: P, b: P): void { a.next = b; } function setStr(a: P, v: string): void { a.s = v; } function setFn(a: P, k: int64): void { a.f = (): void => { console.log(`f ${k}`); }; } function rebindLocal(a: P, b: P): int64 { let x: P = a; x = b; return x.n; }"
		+ " function mk(n: int64): P { const p = new P(); p.n = n; return p; }"
		+ " function fill(a: P): void { a.next = mk(5); console.log('x'); a.next = mk(6); console.log('y'); }"
		+ " const a = mk(1); fill(a); setNext(a, mk(9)); setStr(a, 'u'); setStr(a, 'v'); setFn(a, 3); setFn(a, 4); a.f!(); console.log(a.s); console.log(`${rebindLocal(mk(7), mk(8))}`);";
	for (const name of ["setNext", "fill", "setStr", "setFn"]) assert slotLoadsThenMoved(compiledFunc(prog, name)) == 0, disasmFunc(compiledFunc(prog, name));
	assert countNamed(compiledFunc(prog, "rebindLocal"), "MoveR") >= 1, disasmFunc(compiledFunc(prog, "rebindLocal"));
	const vm = evalVM(prog);
	assert vm.error == "" && vm.output.startsWith("x\ndrop 5\ny\ndrop 6\nf 4\nv\n"), `${vm.error} ${vm.output}`;
}

test "engine: a nil a frame already holds is not loaded at entry, and one a loop or a parameter can reach is" {
	const decl = "class P { next: P | null = null; n: int64 = 0; }";
	const entry = decl + " function twoRefs(a: P | null, b: P | null): int64 { let x: P | null = null; let y: P | null = null; if (a != null) x = a; if (b != null) y = b; return (x != null ? 1 : 0) + (y != null ? 2 : 0); }"
		+ " function guarded(o: P): int64 { let q: P | null = null; try { q = o.next; } finally { o.n = 1; } return q == null ? 0 : 1; }"
		+ " function loops(o: P, k: int64): int64 { let t: int64 = 0; do { let q: P | null = null; if (t > 1) q = o.next; if (q != null) t += 5; t += 1; } while (t < k); return t; }"
		+ " console.log(`${twoRefs(new P(), new P())} ${twoRefs(null, new P())} ${guarded(new P())} ${loops(new P(), 4)}`);";
	assert countNamed(compiledFunc(entry, "twoRefs"), "LoadConst") == 0, disasmFunc(compiledFunc(entry, "twoRefs"));
	assert countNamed(compiledFunc(entry, "guarded"), "LoadConst") == 0, disasmFunc(compiledFunc(entry, "guarded"));
	assert countNamed(compiledFunc(entry, "loops"), "LoadConst") == 1, disasmFunc(compiledFunc(entry, "loops"));
	const vm = evalVM(entry);
	assert vm.error == "" && vm.output == "3 2 0 4\n", `${vm.error} ${vm.output}`;
	const gen = evalVM(decl + " function* items(o: P): Iterator<int32> { let q: P | null = null; q = o.next; yield q == null ? 0 : 1; const r: P | null = o; yield r == null ? 5 : 6; }"
		+ " let out = ''; for (const v of items(new P())) out += `${v} `; console.log(out);");
	assert gen.error == "" && gen.output == "0 6 \n", `${gen.error} ${gen.output}`;
}

// --- Immediate operands: an integer literal that fits the 16-bit field rides in the instruction ---

function countNamed(f: RaiserFunction, name: string): number {
	let n = 0;
	for (const inst of f.code) {
		if (opName(inst.op) == name) n = n + 1;
	}
	return n;
}

// The code of routine `name`, kept a routine: a call to it from the probe would otherwise be inlined and leave nothing to read.
function gapFunc(code: string, name: string, routines: HostRoutines = compileHostRoutines(null)): RaiserFunction {
	const mod = compileLowered(code.replace(`function ${name}(`, `@noinline function ${name}(`), routines);
	let names = "";
	for (const f of mod.functions) {
		if (f.name == name) return f;
		names = names + " " + f.name;
	}
	throw new Error(`no function ${name} among${names}`);
	return mod.functions[0];
}

const tdzReaders = "class P { x: int64 = 0; constructor(x: int64) { this.x = x; } } function make(): int64 { return 1; } const k = make();"
	+ " const readers = [readObj, readInt]; const origin = new P(3); let counter: int64 = 2;"
	+ " function readObj(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 3; i = i + 1) s = s + origin.x; return s; }"
	+ " function readInt(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 3; i = i + 1) { s = s + counter; s = s + counter; } return s; }";

test "engine: a guarded module binding read is checked by a statement before it and stays a borrow" {
	const obj = gapFunc(tdzReaders + " console.log(`${readObj()} ${readInt()}`);", "readObj");
	assert countNamed(obj, "Try") == 0 && countNamed(obj, "RcInc") == 0 && countNamed(obj, "RcDec") == 0 && countNamed(obj, "LoadGlobal") == 2, disasmFunc(obj);
	const int = gapFunc(tdzReaders + " console.log(`${readObj()} ${readInt()}`);", "readInt");
	assert countNamed(int, "Try") == 0 && countNamed(int, "MoveW") == 0 && countNamed(int, "LoadGlobal") == 4, disasmFunc(int);
	const vm = evalVM(tdzReaders + " console.log(`${readObj()} ${readInt()}`);");
	assert vm.error == "" && vm.output == "9 12\n", `${vm.error} ${vm.output}`;
}

test "engine: a checked read of a scalar or null tests for nil and unboxes, with no host call" {
	const code = "function geti(k: int64): int64 { const v: int64 | null = k > 3 ? null : k * 10; if (v !== null) return v; return -1; }"
		+ " function getf(v: float64 | null): float64 { if (v !== null) return v; return -1.5; }"
		+ " function forced(v: int64 | null): int64 { return v as int64; }"
		+ " console.log(`${geti(3)} ${geti(4)} ${getf(2.5)} ${getf(null)} ${forced(7)}`);";
	for (const name of ["geti", "getf", "forced"]) {
		const f = gapFunc(code, name);
		assert countNamed(f, "CallHost") == 0, disasmFunc(f);
	}
	const vm = evalVM(code);
	assert vm.error == "" && vm.output == "30 -1 2.5 -1.5 7\n", `${vm.error} ${vm.output}`;
	const absent = evalVM("function forced(v: int64 | null): int64 { return v as int64; } console.log(`${forced(null)}`);");
	assert absent.error.includes("member 'int64' is not accessible for type 'int64 | null' using 'null'"), absent.error;
}

function decodedUnionPlans(f: RaiserFunction): number {
	let n = 0;
	for (const p of f.unionPlans) {
		if (p != null) n = n + 1;
	}
	return n;
}

const variantReads = "enum K { Num, Str } type D = match (kind: K) { K.Num => { value: float64 }, K.Str => { text: string } };"
	+ " class Box { d: D = { kind: K.Str, text: \"hi\" }; }"
	+ " function setNum(x: Box): void { x.d = { kind: K.Num, value: 2.5 }; }"
	+ " @noinline function read(b: Box): string { let s = \"\"; for (let i = 0; i < 3; i += 1) { if (b.d.kind == K.Str) s = s + b.d.text; } return s; }"
	+ " const b = new Box(); console.log(read(b)); if (b.d.kind == K.Str) { setNum(b); console.log(b.d.text); }";

test "engine: a variant read through a narrowed union decodes its check once and refuses the other variant by name" {
	const routines = compileHostRoutines(null);
	const mod = compileLowered(variantReads, routines);
	const vm = execModule(mod, routines, false);
	assert vm.output == "hihihi\n", vm.output;
	assert vm.error.includes("field 'text' is not accessible for type 'D' using 'kind = Num'"), vm.error;
	const read = mod.functions.find((f: RaiserFunction): boolean => f.name == "read");
	assert read != null && countNamed(read, "UnionConv") == 1 && decodedUnionPlans(read) == 1, read == null ? "no read" : disasmFunc(read);
}

const classOrNumber = "class Row { value: int32; constructor(value: int32) { this.value = value; } }"
	+ " function pick(k: int32): number | Row | null { if (k == 0) return new Row(7); if (k == 1) return null; return 9; }"
	+ " @noinline function rowOf(k: int32): Row | null { return pick(k) as Row | null; }"
	+ " const r = rowOf(0); console.log(`${r == null ? -1 : r.value} ${rowOf(1) == null}`); console.log(rowOf(2) == null);";

test "engine: a checked as out of a class and number union keeps the class and null and refuses the number by name" {
	const routines = compileHostRoutines(null);
	const mod = compileLowered(classOrNumber, routines);
	const vm = execModule(mod, routines, false);
	assert vm.output == "7 true\n", vm.output;
	assert vm.error.includes("member 'Row' is not accessible for type 'Row | number' using 'number'"), vm.error;
	const rowOf = mod.functions.find((f: RaiserFunction): boolean => f.name == "rowOf");
	assert rowOf != null && decodedUnionPlans(rowOf) == 1, rowOf == null ? "no rowOf" : disasmFunc(rowOf);
}

test "engine: an integer converted to uint64 and int64Bits keep their bits and emit nothing" {
	const code = "import { int64Bits } from \"std/core/struct\"; function wide(i: int64): uint64 { return i as uint64; } function narrow(i: int32): uint64 { return i as uint64; }"
		+ " function bits(u: uint64): int64 { return int64Bits(u); }"
		+ " console.log(`${wide(-1)} ${narrow(-2)} ${bits(18446744073709551615)} ${bits(wide(-9223372036854775807 - 1))} ${bits(7)}`);";
	for (const name of ["wide", "narrow", "bits"]) {
		const f = gapFunc(code, name);
		assert countNamed(f, "Conv") == 0 && countNamed(f, "CallDirect") == 0, disasmFunc(f);
	}
	const vm = evalVM(code);
	assert vm.error == "" && vm.output == "18446744073709551615 18446744073709551614 -1 -9223372036854775808 7\n", `${vm.error} ${vm.output}`;
}

test "engine: a constructor stores no zero a fresh object's word, float or bool slot already holds" {
	const code = "class P { x: int64; y: float64; b: boolean; s: string; n: int32 = 4; constructor(x: int64) { this.x = x; } }"
		+ " const p = new P(3); console.log(`${p.x} ${p.y} ${p.b} [${p.s}] ${p.n}`);";
	const f = gapFunc(code, "P_new");
	assert countNamed(f, "StoreSlot") + countNamed(f, "StoreSlotW") + countNamed(f, "StoreSlotWN") + countNamed(f, "StoreSlotR") + countNamed(f, "StoreField") == 3, disasmFunc(f);
	const vm = evalVM(code);
	assert vm.error == "" && vm.output == "3 0 false [] 4\n", `${vm.error} ${vm.output}`;
}

test "engine: a literal loop condition is no test" {
	const code = "function w(n: int64): int64 { let i: int64 = 0; while (true) { i = i + 1; if (i >= n) break; } return i; }"
		+ " function d(n: int64): int64 { let i: int64 = n; do { i = i + 1; } while (false); while (true) { if (i > 9) return i; i = i * 2; } return 0; }"
		+ " console.log(`${w(3)} ${d(2)}`);";
	for (const name of ["w", "d"]) {
		const f = gapFunc(code, name);
		assert countNamed(f, "BTruthy") == 0 && countNamed(f, "LoadConst") == 0, disasmFunc(f);
	}
	const vm = evalVM(code);
	assert vm.error == "" && vm.output == "3 12\n", `${vm.error} ${vm.output}`;
}

test "engine: fib, a counting loop and a while on zero use the immediate forms" {
	const fib = compiledFunc("function fib(n: int64): int64 { if (n < 2) return n; return fib(n - 1) + fib(n - 2); } console.log(`${fib(10)}`);", "fib");
	assert countNamed(fib, "LoadConst") + countNamed(fib, "LoadConstW") == 0 && countNamed(fib, "BrGeI64Imm") == 1 && countNamed(fib, "SubI64Imm") == 2, disasmFunc(fib);
	assert fib.code.length == 8, disasmFunc(fib);
	const run = compiledFunc("function run(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 5000000; i = i + 1) { s = s + i; } return s; } console.log(`${run()}`);", "run");
	assert countNamed(run, "LoadInt") == 2 && countNamed(run, "ForLtI64") == 1, disasmFunc(run);
	assert countNamed(run, "LoadConstW") == 1 && countNamed(run, "BrGeI64") == 1, disasmFunc(run);
	const wh = compiledFunc("function w(x: int64): int64 { let n: int64 = 0; while (x != 0) { x = x - 1; n++; } return n; } console.log(`${w(3)}`);", "w");
	assert countNamed(wh, "LoadConst") + countNamed(wh, "LoadConstW") == 0 && countNamed(wh, "BrEqI64Imm") == 1 && countNamed(wh, "SubI64Imm") == 1 && countNamed(wh, "AddI64Imm") == 1, disasmFunc(wh);
	assert countNamed(wh, "Jump") == 0 && backBranchSpan(wh) == 3, disasmFunc(wh);
	const ctx = evalVM("function fib(n: int64): int64 { if (n < 2) return n; return fib(n - 1) + fib(n - 2); }"
		+ " function w(x: int64): int64 { let n: int64 = 0; while (x != 0) { x = x - 1; n++; } return n; } console.log(`${fib(15)} ${w(7)}`);");
	assert ctx.error == "" && ctx.output == "610 7\n", `${ctx.error} ${ctx.output}`;
}

test "engine: an immediate at the field bound is kept and one past it falls back to the register form" {
	const f = compiledFunc("function f(y: int64): int64 { return (y + 32767) + (y + 32768) + (y - -32768) + (y - -32769); } console.log(`${f(1)}`);", "f");
	assert countNamed(f, "AddI64Imm") == 1 && countNamed(f, "SubI64Imm") == 1 && countNamed(f, "AddI64") == 4 && countNamed(f, "SubI64") == 1, disasmFunc(f);
	const c = compiledFunc("function c(x: int64): int64 { let r: int64 = 0; if (x == 32767) r += 1; if (x == 32768) r += 2; if (x > -32768) r += 4; if (x > -32769) r += 8; return r; } console.log(`${c(1)}`);", "c");
	assert countNamed(c, "BrNeI64Imm") == 1 && countNamed(c, "BrNeI64") == 1 && countNamed(c, "BrLeI64Imm") == 1 && countNamed(c, "BrLeI64") == 1, disasmFunc(c);
	const ctx = evalVM("function f(y: int64): int64 { return (y + 32767) + (y + 32768) + (y - -32768) + (y - -32769); }"
		+ " function c(x: int64): int64 { let r: int64 = 0; if (x == 32767) r += 1; if (x == 32768) r += 2; if (x > -32768) r += 4; if (x > -32769) r += 8; return r; }"
		+ " console.log(`${f(1)} ${c(32767)} ${c(32768)} ${c(-32768)} ${c(-32769)} ${c(-32770)}`);");
	assert ctx.error == "" && ctx.output == "131076 13 14 8 0 0\n", `${ctx.error} ${ctx.output}`;
}

test "engine: an immediate add or sub stops on overflow at int64 and at the narrow width, and takes a negative operand" {
	const programs = [
		"function f(x: int64): int64 { return x + 1; } console.log(`${f(9223372036854775807)}`);",
		"function f(x: int64): int64 { return x - 1; } console.log(`${f(-9223372036854775807 - 1)}`);",
		"function f(x: int64): int64 { return x - -1; } console.log(`${f(9223372036854775807)}`);",
		"function f(x: int32): int32 { return x + 1; } console.log(`${f(2147483647)}`);",
		"function f(x: int8): int8 { return x - 1; } console.log(`${f(-128)}`);",
	];
	for (const program of programs) {
		const ctx = evalVM(program);
		assert ctx.error.indexOf("over- or underflow") >= 0, program;
		assert ctx.output == "", program;
	}
	const f = compiledFunc("function f(x: int32): int32 { return x + 1; } console.log(`${f(1)}`);", "f");
	assert countNamed(f, "AddI64Imm") == 1 && countNamed(f, "NarrowS") == 1, disasmFunc(f);
	const ctx = evalVM("function a(x: int64): int64 { return x + -5; } function b(x: int64): int64 { return x - -5; } function c(x: int32): int32 { return x + 1; }"
		+ " console.log(`${a(10)} ${b(10)} ${c(2147483646)} ${a(9223372036854775807)} ${b(-9223372036854775807 - 1)}`);");
	assert ctx.error == "" && ctx.output == "5 15 2147483647 9223372036854775802 -9223372036854775803\n", `${ctx.error} ${ctx.output}`;
}

test "engine: an unsigned operand keeps its wrapping add and its unsigned compare beside an immediate" {
	const f = compiledFunc("function f(x: uint64, y: uint32): boolean { const z = y + 1; return x < 5 || z == 0; } console.log(`${f(1, 2)}`);", "f");
	assert countNamed(f, "BltU64") == 1 && countNamed(f, "BltI64Imm") == 0 && countNamed(f, "AddU64") == 1 && countNamed(f, "AddI64Imm") == 0, disasmFunc(f);
	assert countNamed(f, "BrEqI64Imm") == 1 && countNamed(f, "BeqI64Imm") == 0, disasmFunc(f);
	const ctx = evalVM("function lt(x: uint64): boolean { return x < 5; } function wrap(y: uint32): uint32 { return y + 1; } function zero(x: uint64): boolean { return x == 0; }"
		+ " console.log(`${lt(18446744073709551615)} ${lt(4)} ${wrap(4294967295)} ${zero(0)} ${zero(18446744073709551615)}`);");
	assert ctx.error == "" && ctx.output == "false true 0 true false\n", `${ctx.error} ${ctx.output}`;
}

// --- Compare-and-branch: an integer condition is one instruction carrying its jump target ---

test "engine: an integer condition branches in one instruction and a float one keeps its skip and jump" {
	const fib = compiledFunc("function fib(n: int64): int64 { if (n < 2) return n; return fib(n - 1) + fib(n - 2); } console.log(`${fib(10)}`);", "fib");
	assert countNamed(fib, "Jump") == 0 && countNamed(fib, "BrGeI64Imm") == 1 && countNamed(fib, "BltI64Imm") == 0, disasmFunc(fib);
	assert fib.code.length == 8, disasmFunc(fib);
	const g = compiledFunc("function g(a: int64, b: int64): int64 { if (a < b) { return 1; } return 2; } console.log(`${g(1, 2)}`);", "g");
	assert opName(g.code[0].op) == "BrGeI64" && countNamed(g, "Jump") == 0, disasmFunc(g);
	const dw = compiledFunc("function f(): int64 { let n: int64 = 0; do { n++; } while (n < 10); return n; } console.log(`${f()}`);", "f");
	assert countNamed(dw, "BrLtI64Imm") == 1 && countNamed(dw, "Jump") == 0, disasmFunc(dw);
	const mix = compiledFunc("function f(a: int64, b: int64, c: int64): int64 { if (a < b || c == 3) { return 1; } return 2; } console.log(`${f(1, 2, 3)}`);", "f");
	assert countNamed(mix, "Jump") == 0, disasmFunc(mix);
	const val = compiledFunc("function f(a: int64, b: int64): boolean { return a < b; } console.log(`${f(1, 2)}`);", "f");
	assert countNamed(val, "BltI64") == 1 && countNamed(val, "BrGeI64") == 0, disasmFunc(val);
	const fl = compiledFunc("function f(a: float64, b: float64): int64 { if (a < b) { return 1; } return 2; } console.log(`${f(1.0, 2.0)}`);", "f");
	assert countNamed(fl, "BltF64") == 1 && countNamed(fl, "Jump") == 1, disasmFunc(fl);
}

test "engine: a branch over more than 32768 instructions keeps its target and a do-while branches back" {
	const source = "function f(x: int64): int64 { let s: int64 = 0; if (x < 5) { const a: int64[] = [" + "0,".repeat(20000) + "0]; s = s + a.length; } return s; }"
		+ " function g(): int64 { let n: int64 = 0; do { n++; } while (n < 20); return n; } console.log(`${f(1)} ${f(9)} ${g()}`);";
	const f = compiledFunc(source, "f");
	let span: int64 = 0;
	for (const inst of f.code) {
		if (opName(inst.op) == "BrGeI64Imm") span = branchOffset(inst.c);
	}
	assert span > 32768, `${span}`;
	const ctx = evalVM(source);
	assert ctx.error == "" && ctx.output == "20001 0 20\n", `${ctx.error} ${ctx.output}`;
}

// --- Strings on the string heap ---

test "orc: strings built and dropped in a loop leave the string heap bounded" {
	const vm = evalVM("let n = 0; for (let i = 0; i < 300; i++) { const s = `item ${i}` + \"-\" + `${i}`; n = n + s.length; } console.log(`${n}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "3380\n", vm.output;
	assert heapStringLive(vm.arrayHeap) < 30;
}

test "orc: strings dropped with their array and overwritten in an object field are released" {
	const vm = evalVM("function run(): string { let a: string[] = []; const o = { s: \"\" }; for (let i = 0; i < 200; i++) { a.push(`v${i}`); o.s = `f${i}`; } a = []; return o.s; } console.log(run());");
	assert vm.error == "", vm.error;
	assert vm.output == "f199\n", vm.output;
	assert heapStringLive(vm.arrayHeap) < 20;
}

test "orc: a string written into the register of its only source keeps its value" {
	const vm = evalVM("let s = \"\"; for (let i = 0; i < 50; i++) { s = s + \"x\"; } console.log(`${s.length}`);"
		+ " let t = \"abcdefgh\"; while (t.length > 3) { t = t.slice(1); } console.log(t);"
		+ " const o = { s: \"a\" }; for (let i = 0; i < 3; i++) { o.s = o.s + \"b\"; } console.log(o.s);"
		+ " const arr = [\"wxyz\", \"k\"]; arr[0] = arr[0].slice(2); arr[1] = arr[1] + arr[1]; console.log(arr[0] + \",\" + arr[1]);"
		+ " let c = \"q\"; c = c.charAt(0) + c; console.log(c);");
	assert vm.error == "", vm.error;
	assert vm.output == "50\nfgh\nabbb\nyz,kk\nqq\n", vm.output;
}

test "orc: non-ASCII strings keep their bytes through the string tier" {
	const vm = evalVM("let m = \"naïve\"; for (let i = 0; i < 2; i++) { m = \"é\" + m; }"
		+ " console.log(`${m}|日本${\"··\"}`);"
		+ " for (const p of [\"a\", \"é\", \"日\"]) { console.log(\"--\" + p); }");
	assert vm.error == "", vm.error;
	assert vm.output == "éénaïve|日本··\n--a\n--é\n--日\n", vm.output;
}

test "orc: a string a spawned strand extends leaves the sender's copy unchanged" {
	const vm = evalVM("const box = { text: \"abc\", tags: [\"é\", \"x\"] };"
		+ " const f = spawn(() => { let t = box.text; t = t + \"Z\"; let u = box.tags[0]; u = u + \"日\"; return t + u + box.tags[1]; });"
		+ " const r = await f; console.log(box.text + \"|\" + box.tags[0] + \"|\" + r);"
		+ " const word = \"né\"; const g = spawn(() => { let w = word; for (let i = 0; i < 3; i++) { w = w + word; } return w; });"
		+ " console.log((await g) + \"|\" + word);");
	assert vm.error == "", vm.error;
	assert vm.output == "abc|é|abcZé日x\nnénénéné|né\n", vm.output;
}

test "orc: string equality, ordering and switch are by text, not by handle" {
	const vm = evalVM("const a = \"ab\" + \"c\"; const b = \"abc\";"
		+ " console.log(`${a == b} ${a != b} ${a < \"abd\"} ${a <= b} ${a > \"abb\"} ${a >= \"abd\"}`);"
		+ " function kind(x: string): number { switch (x) { case \"abc\": return 1; case \"é\": return 2; default: return 3; } }"
		+ " console.log(`${kind(a)} ${kind(\"é\")} ${kind(\"zz\")} ${kind(\"a\" + \"bc\")}`);"
		+ " const k = [\"x\", \"y\"]; console.log(`${k[0] == \"x\"} ${k[1] == \"x\"}`);"
		+ " const e = { n: \"x\" + \"y\" }; console.log(`${e.n == \"xy\"} ${e.n < \"xz\"}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "true false true true true false\n1 2 3 1\ntrue false\ntrue true\n", vm.output;
}

// --- Run-time strings never enter the process-wide constant table ---

test "arena: strings built and dropped in a loop leave the string heap bounded" {
	const vm = evalVM("let s = \"\"; let n = 0; for (let i = 0; i < 100000; i++) { s = `k${i}` + \"x\"; n = n + s.length; } console.log(`${n}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "688890\n", vm.output;
	assert heapStringLive(vm.arrayHeap) < 30, `${heapStringLive(vm.arrayHeap)}`;
}

const heldByContainer = "const o = { s: `f${1}` }; const a = [`g${2}`];"
	+ " let t = o.s; t = \"x\" + \"y\"; let u = a[0]; u = \"z\" + \"w\";"
	+ " console.log(o.s + a[0] + t + u);";

test "orc: a string a container holds survives the register that read it being overwritten" {
	const vm = evalVM(heldByContainer);
	assert vm.error == "", vm.error;
	assert vm.output == "f1g2xyzw\n", vm.output;
}

test "arena: a string a container holds survives the register that read it being overwritten" {
	const vm = evalVM(heldByContainer);
	assert vm.error == "", vm.error;
	assert vm.output == "f1g2xyzw\n", vm.output;
}

test "a string a host function stores in the array it builds is held by that array, comptime or not" {
	const routines = compileHostRoutines(null);
	const mod = makeTestModule(
		[raiserABC(RaiserOpcode.CallHost, 0, 0, 0), raiserABC(RaiserOpcode.Halt, 0, 0, 0)],
		["msProcessArgv"]
	);
	for (const comptime of [false, true]) {
		const vm = createVM(mod, routines, comptime);
		vm.programArgv = ["a.ms", "b c"];
		execLoop(vm);
		assert vm.error == "", vm.error;
		const argvArray = vm.exitValue.intVal;
		assert heapArrayLen(vm.arrayHeap, argvArray) == 2;
		for (let i = 0; i < 2; i++) {
			const item = heapArrayGet(vm.arrayHeap, argvArray, i);
			assert stringHandleRc(item.intVal) == 1, `${comptime} ${i}`;
		}
	}
}

test "orc: appending to a string held once leaves no string live" {
	const vm = evalVM(selfAppend);
	assert vm.error == "", vm.error;
	assert vm.output == "ok\n", vm.output;
	assert heapStringLive(vm.arrayHeap) == 0, `${heapStringLive(vm.arrayHeap)}`;
	assert vm.arrayHeap.mem.allocations == 26, `${vm.arrayHeap.mem.allocations}`;
}

test "arena: appending to a string held once leaves no string live" {
	const vm = evalVM(selfAppend);
	assert vm.error == "", vm.error;
	assert vm.output == "ok\n", vm.output;
	assert heapStringLive(vm.arrayHeap) == 0, `${heapStringLive(vm.arrayHeap)}`;
	assert vm.arrayHeap.mem.allocations == 26, `${vm.arrayHeap.mem.allocations}`;
}

// --- A self-append extends the register's own string in place ---


const selfAppend = "function grow(): number { let s = \"\"; for (let i = 0; i < 20000; i++) { s = s + \"ab\"; } return s.length; }"
	+ " console.log(grow() == 40000 ? \"ok\" : \"bad\");";

const sharedAppend = "function f(): string { let s = \"a\" + `${1}`; const t = s; s = s + \"x\"; s = s + s; const o = { v: s }; s = s + \"y\"; return t + \"|\" + s + \"|\" + o.v; }"
	+ " console.log(f());";

test "orc: appending to a string another holder shares leaves the holder unchanged" {
	const vm = evalVM(sharedAppend);
	assert vm.error == "", vm.error;
	assert vm.output == "a1|a1xa1xy|a1xa1x\n", vm.output;
}

test "arena: appending to a string another holder shares leaves the holder unchanged" {
	const vm = evalVM(sharedAppend);
	assert vm.error == "", vm.error;
	assert vm.output == "a1|a1xa1xy|a1xa1x\n", vm.output;
}

test "orc: a bare return in a constructor still yields the object" {
	const vm = evalVM("class Early { f: string = 'none'; constructor(v: string, skip: boolean) { if (skip) return; this.f = v; } }"
		+ " class Base { tag: string = 'b'; constructor(t: string) { if (t == '') return; this.tag = t; } }"
		+ " class Kid extends Base { k: number = 0; constructor(t: string, skip: boolean) { super(t); if (skip) return; this.k = 2; } }"
		+ " class Guarded { n: number = 0; constructor(skip: boolean) { try { if (skip) return; this.n = 1; } finally { this.n = this.n + 10; } } }"
		+ " const a = new Early('x', true); const b = new Early('y', false); const c = new Kid('', true); const d = new Kid('t', false);"
		+ " const g = new Guarded(true); const h = new Guarded(false);"
		+ " console.log(`${a.f} ${b.f} ${c.tag}${c.k} ${d.tag}${d.k} ${g.n} ${h.n}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "none y b0 t2 10 11\n", vm.output;
}

test "orc: a throw in a finally replaces the raise, and a catch inside it keeps the raise in flight" {
	const vm = evalVM(finallyInFlight);
	assert vm.error == "", vm.error;
	assert vm.output == finallyInFlightOut, vm.output;
}


const finallyInFlight = "let log = ''; function note(s: string): void { log = log + s + '|'; } class Boom { n: number; constructor(n: number) { this.n = n; } } function boom(m: number): void { throw new Boom(m); }"
	+ " function ownCatch(): void { try { boom(9); } catch (e) { note('own'); } }"
	+ " function replaced(): void { try { try { boom(1); } finally { note('f'); boom(2); } } catch (e) { note(String((e as Boom).n)); } }"
	+ " function viaCall(): void { try { try { boom(3); } finally { ownCatch(); } } catch (e) { note(String((e as Boom).n)); } }"
	+ " function sameFrame(): void { try { try { boom(3); } finally { try { boom(9); } catch (e) { note('own'); } } } catch (e) { note(String((e as Boom).n)); } }"
	+ " function returns(): number { try { return 7; } finally { ownCatch(); try { boom(8); } catch (e) { note('own2'); } } }"
	+ " function normal(): void { try { note('body'); } finally { ownCatch(); note('fin'); } }"
	+ " function twoLevels(): void { try { try { try { boom(4); } finally { ownCatch(); note('f1'); } } finally { ownCatch(); note('f2'); } } catch (e) { note(String((e as Boom).n)); } }"
	+ " function cancelled(): number { try { try { boom(5); } finally { return 3; } } catch (e) { return 4; } }"
	+ " replaced(); viaCall(); sameFrame(); note(`${returns()}`); normal(); twoLevels(); note(`${cancelled()}`); console.log(log);";
const finallyInFlightOut = "f|2|own|3|own|3|own|own2|7|body|own|fin|own|f1|own|f2|4|3|\n";

test "arena: a throw in a finally replaces the raise, and a catch inside it keeps the raise in flight" {
	const vm = evalVM(finallyInFlight);
	assert vm.error == "", vm.error;
	assert vm.output == finallyInFlightOut, vm.output;
}

test "placed: a break or continue out of a finally entered by a raise drops that raise, with an enclosing catch or without" {
	const vm = evalVM("class Boom { n: number; constructor(n: number) { this.n = n; } } function boom(m: number): void { throw new Boom(m); }"
		+ " function acrossCatch(): number { let n = 0; while (n < 3) { n += 1; try { try { boom(n); } finally { break; } } catch (e) { return -1; } } return n; }"
		+ " function cont(): number { let n = 0; let k = 0; while (n < 3) { n += 1; try { boom(n); } finally { continue; } k += 1; } return n * 10 + k; }"
		+ " console.log(`${acrossCatch()} ${cont()}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "1 30\n", vm.output;
}

test "placed: a return inside try carries the value read at the return through the finally bodies" {
	const vm = evalVM("class Boom { n: number; constructor(n: number) { this.n = n; } }"
		+ " function str(): string { let s = ''; try { return s; } finally { s += 'x'; } }"
		+ " function num(): int32 { let n: int32 = 1; try { return n; } finally { n = 5; } }"
		+ " function nest(): string { let s = ''; try { try { return s; } finally { s += 'a'; } } finally { s += 'b'; } }"
		+ " function viaCatch(): int32 { let n: int32 = 2; try { throw new Boom(1); } catch (e) { return n; } finally { n = 9; } }"
		+ " console.log(`[${str()}] ${num()} [${nest()}] ${viaCatch()}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "[] 1 [] 2\n", vm.output;
}

test "engine: == and != on a union compare the held member with EqVal and NeVal, never the payload word" {
	const eq = compiledFunc("function f(a: string | number, b: string | number): boolean { return a == b; } console.log(`${f('a', 1)}`);", "f");
	assert countNamed(eq, "EqVal") == 1 && countNamed(eq, "BeqI64") == 0 && countNamed(eq, "BrNeI64") == 0, disasmFunc(eq);
	const ne = compiledFunc("function f(a: string | number, b: string | number): boolean { return a !== b; } console.log(`${f('a', 1)}`);", "f");
	assert countNamed(ne, "NeVal") == 1 && countNamed(ne, "BneI64") == 0 && countNamed(ne, "BrEqI64") == 0, disasmFunc(ne);
	const mixed = compiledFunc("function f(a: string | number): int64 { if (a == 3) { return 1; } return 2; } console.log(`${f(3)}`);", "f");
	assert countNamed(mixed, "EqVal") == 1 && countNamed(mixed, "BrNeI64Imm") == 0 && countNamed(mixed, "BrEqI64Imm") == 0, disasmFunc(mixed);
}

test "engine: two equal strings in a union are equal and two different floats in a union are not" {
	const ctx = evalVM("function t(s: string): string | number { return s + 'b'; } function r(n: number): string | number { return n * 1.5; }"
		+ " console.log(`${t('a') == t('a')} ${t('a') == t('x')} ${r(2) == r(2)} ${r(2) == r(3)} ${t('a') == r(2)} ${r(2) == 3}`);");
	assert ctx.error == "", ctx.error;
	assert ctx.output == "true false true false false true\n", ctx.output;
}

// --- Register classes: a slot's class is fixed by what its declared type holds ---

function classTable(f: RaiserFunction): string {
	let table = "";
	for (const cls of f.regClasses) table = table + regClassLetter(cls);
	return table;
}

function funcNamed(code: string, prefix: string): RaiserFunction {
	const mod = compileLowered(code, compileHostRoutines(null));
	for (const f of mod.functions) {
		if (f.name.indexOf(prefix) == 0) return f;
	}
	unreachable;
	return mod.functions[0];
}

test "register classes: a parameter takes the class of its declared type" {
	const f = compiledFunc("function p(a: number, s: string, o: { x: number } | null, n: number | null, u: number | string, b: boolean, c: () => number): number { return a; }"
		+ " console.log(`${p(1, \"s\", null, null, 1, true, (): number => 1)}`);", "p");
	assert f.arity == 7 && f.paramWords == 8;
	assert f.callShape != null && f.callShape.params.length == 7;
	for (let i = 0; i < f.callShape!.params.length; i += 1) {
		const shape = f.callShape!.params[i];
		assert shape.block == (i == 3) && shape.words == (i == 3 ? 2 : 1);
	}
	assert classTable(f) == "FRR" + "WW" + "DBR", classTable(f);
}

test "register classes: a local takes the class of its declared type, not of its initializer" {
	const code = "function l(): number { let k: number = 1; let s: string = \"a\"; let o: { x: number } | null = null; let n: number | null = null; let u: number | string = 1; return k + s.length; }"
		+ " console.log(`${l()}`);";
	const f = compiledFunc(code, "l");
	const table = classTable(f);
	assert table == "FRR" + "WW" + "FDWFF", table;
	const text = disasmFunc(f);
	assert countNamed(f, "ZeroN") == 1, text;
	assert countNamed(f, "Box") == 1, text;
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "2\n", vm.output;
}

test "register classes: a number local never assigned on the path read reads as zero" {
	const code = "function u(k: number): number { let z: number; if (k > 5) { z = 2; } return z; } console.log(`${u(1)} ${u(9)}`);";
	assert classTable(compiledFunc(code, "u")).slice(0, 2) == "FF", classTable(compiledFunc(code, "u"));
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "0 2\n", vm.output;
}

test "register classes: a number accumulator is a float, a for-of counter and length are words, its element takes the element class" {
	const code = "function fo(xs: number[], ss: string[]): number { let t: number = 0; for (const v of xs) { t += v; } for (const w of ss) { t += w.length; } return t; } console.log(`${fo([1, 2], [\"ab\"])}`);";
	const f = compiledFunc(code, "fo");
	const table = classTable(f);
	assert table.slice(0, 3) == "RRF", table;
	assert disasmFunc(f).indexOf("AddI64Imm R") < 0, disasmFunc(f);
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "5\n", vm.output;
}

test "register classes: a try/finally route register is a word and its catch register is dyn" {
	const code = "function tf(): number { let r = 0; try { r = 1; } finally { r = 2; } return r; } console.log(`${tf()}`);";
	const table = classTable(compiledFunc(code, "tf"));
	assert table.slice(0, 3) == "WWD", table;
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "2\n", vm.output;
}

test "register classes: this and the environment of a closure inside a loop inside a method" {
	const code = "class C { n: number = 1; get(): number { return this.n; }"
		+ " mk(): number { let t: number = 0; for (let i = 0; i < 3; i++) { const f = (): number => i + this.n; t += f(); } return t; } }"
		+ " console.log(`${new C().get() + new C().mk()}`);";
	assert classTable(compiledFunc(code, "C_get")).charAt(0) == "R", classTable(compiledFunc(code, "C_get"));
	assert classTable(funcNamed(code, "$lifted_anon")).charAt(0) == "R", classTable(funcNamed(code, "$lifted_anon"));
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "7\n", vm.output;
}

test "register classes: a call through a closure whose environment is null passes no environment" {
	const ctx = evalFull("const f = (x: number): number => x * 2; return f(21);");
	assert ctx.lastError == "", ctx.lastError;
	assert unboxFloat(ctx.lastResult) == 42;
}

test "register classes: arithmetic assigned to a union local boxes the result" {
	const vm = evalVM("let x: number | null = null; for (let i = 0; i < 3; i++) { x = (x == null ? 0 : x) + 1.5; } console.log(`${x}`);");
	assert vm.error == "", vm.error;
	assert vm.output == "4.5\n", vm.output;
}

test "register classes: a union equality compares the payload of both boxes" {
	const code = "type NamedU = int32 | string; function g(a: NamedU, b: NamedU): boolean { return a == b; } function num(n: int32): NamedU { return n; } function str(s: string): NamedU { return s; }"
		+ " console.log(`${g(num(3), num(3))} ${g(num(3), num(4))} ${g(str('a'), str('a'))} ${g(str('a'), num(3))}`);";
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "true false true false\n", vm.output;
}

test "register classes: a borrowed class reference parameter reads through its address" {
	const vm = evalVM("class C { text: string; constructor(text: string) { this.text = text; } } function read(p: Borrow<C>): string { return p.text; } console.log(read(new C('x') as Borrow<C>));");
	assert vm.error == "", vm.error;
	assert vm.output == "x\n", vm.output;
}

test "engine: a ref result leaves its callee once, whether the callee made it, was handed it or returns through a finally" {
	const code = "class B { n: int64; constructor(n: int64) { this.n = n; } }"
		+ " function make(n: int64): B { const b = new B(n); return b; }"
		+ " function same(b: B): B { return b; }"
		+ " function label(n: int64): string { return 'n' + `${n}`; }"
		+ " function guarded(n: int64): B { try { if (n > 1) return make(n); return same(make(0)); } finally { label(n); } }"
		+ " function deep(n: int64): B { return n == 0 ? make(7) : deep(n - 1); }"
		+ " let t: int64 = 0; let s = '';"
		+ " for (let i: int64 = 0; i < 3; i++) { const b = make(i); t = t + same(b).n + guarded(i).n + deep(i).n; s = s + label(i); }"
		+ " console.log(`${t} ${s}`);";
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "26 n0n1n2\n", vm.output;
}

test "engine: a host call keeps its argument order and takes one register twice" {
	const code = "function probe(a: number, b: number): string { return `${Math.atan2(a, b) > 0.5} ${Math.atan2(b, a) > 0.5} ${Math.atan2(a, a)} ${Math.atan2(b, b)}`; }"
		+ " console.log(probe(3, 1)); console.log(probe(0, 0));";
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "true false 0.7853981633974483 0.7853981633974483\nfalse false 0 0\n", vm.output;
}

test "engine: an else-if condition with a call on the right of && or || reads nothing while an earlier branch is taken" {
	const code = "function same(a: int32, b: int32): boolean { return a == b; }"
		+ " class K { v: int32; constructor(v: int32) { this.v = v; } is(n: int32): boolean { return this.v == n; } }"
		+ " function free(slot: int32, e: int32[]): int32 { if (slot == -2) { return 1; } else if (e[slot] == 5 && same(slot, 0)) { return 2; } return 0; }"
		+ " function method(slot: int32, e: int32[], k: K): int32 { if (slot == -2) { return 1; } else if (e[slot] == 5 && k.is(5)) { return 2; } return 0; }"
		+ " function deeper(slot: int32, e: int32[]): int32 { if (slot == -2) { return 1; } else if (slot == -3) { return 3; } else if (e[slot] == 5 || same(e[slot], 6)) { return 2; } return 0; }"
		+ " const e: int32[] = [5, 6, 7]; const k = new K(5);"
		+ " console.log(`${free(-2, e)} ${free(0, e)} ${method(-2, e, k)} ${method(0, e, k)} ${deeper(-2, e)} ${deeper(-3, e)} ${deeper(1, e)}`);";
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "1 2 1 2 1 3 2\n", vm.output;
}

test "engine: a string index read leaves no string behind, as charAt does" {
	const vm = evalVM("function show(v: string): void { console.log('[' + v + ']'); } function main(): void { const s = 'Hello'; show(s[1]); show(s.charAt(0)); } main();");
	assert vm.error == "", vm.error;
	assert vm.output == "[e]\n[H]\n", vm.output;
}

const leafCalls = "class S { w: int64; h: int64; constructor(w: int64, h: int64) { this.w = w; this.h = h; } }"
	+ " function inc(x: int64): int64 { return x + 1; }"
	+ " function half(x: float64): float64 { return x * 0.5 + 1.0; }"
	+ " function area(s: S): int64 { return s.w * s.h; }"
	+ " function rim(this s: S): int64 { return 2 * (s.w + s.h); }"
	+ " function twice(x: int64): int64 { return inc(x) * 2; }"
	+ " function digits(n: int64): int64 { const t = `${n}`; return t.length; }"
	+ " @noinline function kept(x: int64): int64 { return x - 1; }"
	+ " function run(): int64 { let s: int64 = 0; for (let i: int64 = 0; i < 1000; i = i + 1) s = s + inc(i); return s; }"
	+ " function mixed(n: int64, f: float64): float64 { const box = new S(n, 3); const a = area(box) + box.rim() + twice(n); return half(f) + (a as float64); }"
	+ " function refused(n: int64): int64 { return digits(n) + kept(n); }"
	+ " console.log(`${run()} ${mixed(4, 3.0)} ${refused(1234)}`);";

test "engine: a call to a small leaf routine is its body over the arguments, with no call left" {
	const run = gapFunc(leafCalls, "run");
	assert countNamed(run, "CallDirect") == 0 && countNamed(run, "Call") == 0 && run.code.length == 7 && opName(run.code[5].op) == "ForLtI64Imm", disasmFunc(run);
	const mixed = gapFunc(leafCalls, "mixed");
	assert countNamed(mixed, "CallDirect") + countNamed(mixed, "Call") == 1, disasmFunc(mixed);
	const refused = gapFunc(leafCalls, "refused");
	assert countNamed(refused, "CallDirect") + countNamed(refused, "Call") == 2, disasmFunc(refused);
	const vm = evalVM(leafCalls);
	assert vm.error == "" && vm.output == "500500 38.5 1237\n", `${vm.error} ${vm.output}`;
}

test "engine: an overflow in an inlined routine traces the frames its calls would have had" {
	const callee = "function bump(x: int64): int64 { return x + 1; }\nfunction step(n: int64): int64 { return bump(n) * 1; }"
		+ "\nfunction go(n: int64): int64 { return step(n); }\nconsole.log(`${go(9223372036854775807)}`);";
	const inlined = evalVM(callee);
	const kept = evalVM(callee.replace("function bump", "@noinline function bump").replace("function step", "@noinline function step"));
	assert countNamed(gapFunc(callee, "go"), "CallDirect") == 0, disasmFunc(gapFunc(callee, "go"));
	assert inlined.error != "" && inlined.error == kept.error, `${inlined.error} | ${kept.error}`;
	assert vmDumpStack(inlined) == vmDumpStack(kept), `${vmDumpStack(inlined)}\n--\n${vmDumpStack(kept)}`;
	const keptTrace = vmDumpStack(kept);
	assert keptTrace.indexOf("go\n") > 0 && keptTrace.indexOf("go\n") < keptTrace.indexOf("step\n") && keptTrace.endsWith("bump (current)"), keptTrace;
	const lifted = callee.replace("console.log(`${go(", "const g = (n: int64): int64 => go(n); console.log(`${g(");
	const liftedKept = lifted.replace("function bump", "@noinline function bump").replace("function step", "@noinline function step");
	const viaLambda = evalVM(lifted);
	assert viaLambda.error != "" && vmDumpStack(viaLambda) == vmDumpStack(evalVM(liftedKept)), vmDumpStack(viaLambda);
}

test "engine: a task returning a view of a module const returns it counted, because the awaiter owns the result" {
	const code = "class Leaf { n: int32 = 1; } class Node { next: Node | null = null; leaf: Leaf = new Leaf(); }"
		+ " function chain(): Node { const a = new Node(); a.next = new Node(); return a; }"
		+ " const EMPTY: Readonly<Node> = chain();"
		+ " const next = spawn((): Readonly<Node> | null => EMPTY.next);"
		+ " console.log((await next) === EMPTY.next);";
	const thunks = compileLowered(code, compileHostRoutines(null)).functions.map((f) => disasmFunc(f)).filter((d) => d.contains("$fn_anon") && d.contains("LoadGlobal"));
	assert thunks.length == 1, thunks.join("\n");
	const body = thunks[0];
	assert body.contains("RcInc") && body.indexOf("RcInc") < body.indexOf("Ret "), body;
	const vm = evalVM(code);
	assert vm.error == "", vm.error;
	assert vm.output == "true\n", vm.output;
}

const takeProbe = "class Tag { n: int64 = 0; constructor(n: int64) { this.n = n; } }"
	+ " struct Slot { w: int64; tag: Tag; }"
	+ " extern function takeAt<T>(this arr: T[], i: int64): T from \"&msGenericArrayTake\";"
	+ " function run(): int64 { const a: Slot[] = [{ w: 5, tag: new Tag(1) }, { w: 7, tag: new Tag(2) }]; const x = a.takeAt(1); return x.w * 100 + x.tag.n * 10 + a[1].w; }"
	+ " function keep(): int64 { const a: Slot[] = [{ w: 5, tag: new Tag(1) }, { w: 7, tag: new Tag(2) }]; const x = a[1]; return x.w * 100 + x.tag.n * 10 + a[1].w; }"
	+ " console.log(`${run()} ${keep()}`);";

test "engine: taking an element out reads it and stores the typed zero in its slot, with no host call and no array of its own" {
	const run = gapFunc(takeProbe, "run");
	const keep = gapFunc(takeProbe, "keep");
	assert countNamed(run, "CallHost") == 0 && countNamed(run, "NewArray") == countNamed(keep, "NewArray"), disasmFunc(run);
	const vm = evalVM(takeProbe);
	assert vm.error == "" && vm.output == "720 727\n", `${vm.error} ${vm.output}`;
}

test "engine: an out or ref argument of a member that satisfies keeps writes into the field" {
	const decl = "type T = { v: string | number }; const it = { v: 7 } satisfies T;"
		+ " function setN(out x: number): void { x = 9; } function bump(ref x: number): void { x = x + 1; }";
	const vm = evalVM(decl + " setN(it.v); console.log(it.v * 2); bump(it.v); console.log(it.v * 2);");
	assert vm.error == "" && vm.output == "18\n20\n", `${vm.error} ${vm.output}`;
}

const unionArmDecl = "struct Named { name: string } struct Holder { v: Named | int32, n: int32 }"
	+ " function mk(k: int32): Holder { return { v: k == 0 ? { name: 'a' } : k, n: k }; }"
	+ " struct S { kind: 's'; n: int32 } interface R { kind: 'r'; name: string } type U = S | R;"
	+ " function setS(out x: S): void { x = { kind: 's', n: 42 }; } function bumpS(ref x: S): void { x.n = x.n + 1; }";

test "engine: a scalar widened into a union keeps its own register beside a struct arm" {
	const vm = evalVM(unionArmDecl + " console.log(mk(1).n, mk(0).n);");
	assert vm.error == "" && vm.output == "1 0\n", `${vm.error} ${vm.output}`;
}

test "engine: a struct arm of a union narrowed by its kind is written through ref" {
	const vm = evalVM(unionArmDecl + " let u: U = { kind: 's', n: 5 }; if (u.kind === 's') { bumpS(u); } console.log(u.kind === 's' ? u.n : -1);");
	assert vm.error == "" && vm.output == "6\n", `${vm.error} ${vm.output}`;
}

test "engine: a struct arm of a union narrowed by its kind is written through out" {
	const vm = evalVM(unionArmDecl + " let u: U = { kind: 's', n: 5 }; if (u.kind === 's') { setS(u); } console.log(u.kind === 's' ? u.n : -1);");
	assert vm.error == "" && vm.output == "42\n", `${vm.error} ${vm.output}`;
}

const NULLABLE_HOST = "extern function probeInt(x: int64): int64 | null from \"test.nullInt\";"
	+ " extern function probeFloat(x: float64): float64 | null from \"test.nullFloat\";"
	+ " function pick(x: int64): int64 { const r = probeInt(x); return r == null ? -1 : r; }"
	+ " function pickFloat(x: float64): float64 { const r = probeFloat(x); return r == null ? -100.25 : r; }"
	+ " console.log(`${pick(4)} ${pick(-3)} ${pick(0)} ${pickFloat(3.0)} ${pickFloat(-2.0)}`);";

function nullableHosts(inPlace: boolean): HostRoutines {
	const routines = compileHostRoutines(null);
	if (inPlace) {
		storeInPlaceHostIn(routines, "test.nullInt", (call: HostCall): void => {
			const n = hostArgInt(call, 0);
			if (n < 0) hostReturnNull(call);
			else hostReturnInt(call, n * 2 + 1);
		}, HostCapability.Pure, false);
		storeInPlaceHostIn(routines, "test.nullFloat", (call: HostCall): void => {
			const x = hostArgFloat(call, 0);
			if (x < 0.0) hostReturnNull(call);
			else hostReturnFloat(call, x * 0.5);
		}, HostCapability.Pure, false);
	} else {
		storeHostIn(routines, "test.nullInt", (call: HostCall, args: RaiserValue[]): RaiserValue => args[0].intVal < 0 ? raiserNil() : raiserInt(args[0].intVal * 2 + 1), HostCapability.Pure, false);
		storeHostIn(routines, "test.nullFloat", (call: HostCall, args: RaiserValue[]): RaiserValue => args[0].floatVal < 0.0 ? raiserNil() : raiserFloat(args[0].floatVal * 0.5), HostCapability.Pure, false);
	}
	return routines;
}

test "engine: an in-place host call returning int64 | null or float64 | null writes its block in place, with no box after the call" {
	const routines = nullableHosts(true);
	for (const name of ["pick", "pickFloat"]) {
		const f = gapFunc(NULLABLE_HOST, name, routines);
		const text = disasmFunc(f);
		let dyn = 0; // the one Dyn register left is the nil register the function's unreachable implicit return reads
		for (const cls of f.regClasses) if (cls == RaiserRegClass.Dyn) dyn += 1;
		assert countNamed(f, "CallHost") == 1 && countNamed(f, "Box") == 0 && countNamed(f, "Unbox") == 0 && dyn <= 1 && !text.includes("LoadConst D"), text;
		assert text.includes("result block words 2"), text;
	}
	const vm = evalVM(NULLABLE_HOST, [], routines);
	assert vm.error == "", vm.error;
	assert vm.output == "9 -1 1 1.5 -100.25\n", vm.output;
}

const COUNTED_LOCAL = "struct Tag { name: string; n: int64 } const names: string[] = ['ab', 'cd'];"
	+ " function loop(): int64 { let s: int64 = 0; let t: Tag = { name: names[0], n: 0 };"
	+ " for (let i: int64 = 0; i < 4; i = i + 1) { t = { name: names[i & 1] + 'x', n: i }; s = s + t.name.length + t.n; } return s; }"
	+ " function takes(t: Tag): int64 { return t.name.length + t.n; }"
	+ " function passes(): int64 { const t: Tag = { name: 'p' + names[1], n: 5 }; return takes(t) + t.n; }"
	+ " console.log(loop(), passes());";

test "engine: a local struct with a string, used only by its literals and field reads, is a frame block with no cell" {
	const f = gapFunc(COUNTED_LOCAL, "loop");
	const text = disasmFunc(f);
	assert countNamed(f, "NewObject") == 0 && countNamed(f, "Box") == 0 && countNamed(f, "MoveN") >= 1 && text.includes("LoadFrame R"), text;
	const vm = evalVM(COUNTED_LOCAL);
	assert vm.error == "" && vm.output == "18 13\n", `${vm.error} ${vm.output}`;
}

test "engine: a local struct with a string that is passed by value stays a frame block, copied as words into the call" {
	const f = gapFunc(COUNTED_LOCAL, "passes");
	assert countNamed(f, "NewObject") == 0 && countNamed(f, "MoveN") >= 1, disasmFunc(f);
}

const COUNTED_CAPTURED = "struct Tag { name: string; n: int64 } const names: string[] = ['ab', 'cd'];"
	+ " function takes(t: Tag): int64 { return t.name.length + t.n; }"
	+ " function holds(): int64 { const t: Tag = { name: 'p' + names[1], n: 5 }; const f = (): int64 => t.name.length; return takes(t) + f(); }"
	+ " console.log(holds());";

test "engine: a local struct with a string that a closure captures keeps its cell and is packed into a borrowed block at the call" {
	const f = gapFunc(COUNTED_CAPTURED, "holds");
	assert countNamed(f, "NewObject") >= 1, disasmFunc(f);
	const vm = evalVM(COUNTED_CAPTURED);
	assert vm.error == "" && vm.output == "11\n", `${vm.error} ${vm.output}`;
}

test "engine: a boxed host function returning int64 | null or float64 | null fills the same block" {
	const vm = evalVM(NULLABLE_HOST, [], nullableHosts(false));
	assert vm.error == "", vm.error;
	assert vm.output == "9 -1 1 1.5 -100.25\n", vm.output;
}

test "engine: a host result of int64 | null stored in an array or passed on as a value keeps both cases" {
	const vm = evalVM("extern function probeInt(x: int64): int64 | null from \"test.nullInt\";"
		+ " function show(v: int64 | null): string { return v == null ? 'null' : `${v}`; }"
		+ " const all: (int64 | null)[] = [probeInt(1), probeInt(-1), probeInt(5)];"
		+ " console.log(`${show(all[0])} ${show(all[1])} ${show(all[2])} ${show(probeInt(-9))} ${show(probeInt(2))}`);", [], nullableHosts(true));
	assert vm.error == "", vm.error;
	assert vm.output == "3 null 11 null 5\n", vm.output;
}

test "registers: the temporaries of a statement in a block are reusable by the next" {
	let steps = "";
	for (let i = 0; i < 300; i += 1) steps = steps + "t = t + one(1) + one(2) + one(3) + one(4) + one(5) + one(6) + one(7) + one(8);";
	const flat = evalFull("function one(n: int64): int64 { return n; } function run(): int64 { let t: int64 = 0; { " + steps + " } return t; } return run();");
	assert flat.lastError == "", flat.lastError;
	assert flat.lastResult.intVal == 10800;
}

const HOISTED_FIELD_CLASS = "class N { children: N[] = []; tag: number = 0; } @noinline function grow(n: N): void { n.children.push(new N()); } @noinline function reset(n: N): void { n.children = []; } @noinline function tagOf(n: N): number { return n.tag; } ";

function fieldLoop(body: string): string {
	return HOISTED_FIELD_CLASS + `function f(p: N, x: N): number { let n: number = 0; for (let i = 0; i < p.children.length; i += 1) { ${body} } return n; } console.log(\`\${f(new N(), new N())}\`);`;
}

test "engine: a loop that reads an array field and its length makes both reads once when nothing in the loop can change them" {
	const same = compiledFunc(fieldLoop("if (p.children[i] === x) { n += 1; }"), "f");
	assert countNamed(same, "LoadSlotR") == 1 && countNamed(same, "ArrayLen") == 1, disasmFunc(same);
	const clean = compiledFunc(fieldLoop("n += tagOf(p.children[i]);"), "f");
	assert countNamed(clean, "LoadSlotR") == 1 && countNamed(clean, "ArrayLen") == 1, disasmFunc(clean);
}

test "engine: a loop keeps the field read where its body stores the field or calls a routine that may" {
	const stored = compiledFunc(fieldLoop("if (i == 1) { p.children = []; } n += 1;"), "f");
	assert countNamed(stored, "LoadSlotR") > 1 && countNamed(stored, "ArrayLen") > 1, disasmFunc(stored);
	const called = compiledFunc(fieldLoop("reset(p); n += 1;"), "f");
	assert countNamed(called, "LoadSlotR") > 1 && countNamed(called, "ArrayLen") > 1, disasmFunc(called);
}

test "engine: a loop keeps the length read where its body grows, shrinks or resizes the array" {
	for (const body of ["grow(p); n += 1;", "p.children.push(x); n += 1;", "p.children.pop(); n += 1;"]) {
		const f = compiledFunc(fieldLoop(body), "f");
		assert countNamed(f, "LoadSlotR") == 1 && countNamed(f, "ArrayLen") > 1, `${body}\n${disasmFunc(f)}`;
	}
}

test "engine: a loop that writes the field it reads through an alias, a callee or a callback sees the write" {
	const vm = evalVM(HOISTED_FIELD_CLASS
		+ " function viaAlias(): number { const p = new N(); p.children = [new N(), new N(), new N()]; p.children[0].tag = 1; p.children[1].tag = 2; p.children[2].tag = 3; const q = p; let seen: number = 0;"
		+ " for (let i = 0; i < p.children.length; i += 1) { seen += p.children[i].tag; if (i == 1) q.children = [new N(), new N(), new N(), new N(), new N()]; } return seen * 100 + p.children.length; }"
		+ " function viaCallee(): number { const p = new N(); p.children = [new N(), new N()]; let passes = 0; for (let i = 0; i < p.children.length && i < 20; i += 1) { if (p.children.length < 6) grow(p); passes += 1; } return passes; }"
		+ " function viaReset(): number { const p = new N(); p.children = [new N(), new N(), new N()]; let passes = 0; for (let i = 0; i < p.children.length; i += 1) { reset(p); passes += 1; } return passes; }"
		+ " function viaPop(): number { const p = new N(); p.children = [new N(), new N(), new N(), new N()]; let passes = 0; for (let i = 0; i < p.children.length; i += 1) { p.children.pop(); passes += 1; } return passes; }"
		+ " function viaCallback(cb: (n: N) => void): number { const p = new N(); p.children = [new N()]; let passes = 0; for (let i = 0; i < p.children.length && i < 20; i += 1) { if (p.children.length < 6) cb(p); passes += 1; } return passes; }"
		+ " console.log(`${viaAlias()} ${viaCallee()} ${viaReset()} ${viaPop()} ${viaCallback(grow)}`);");
	assert vm.error == "" && vm.output == "305 6 1 2 6\n", `${vm.error} ${vm.output}`;
}

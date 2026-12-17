import { Node, Type, TypeFlag, TypeKind, Symbol, SymbolKind } from "../ast/node";
import { CModuleOutput } from "../codegen/c/index";
import { forEachChild } from "../ast/visitor";
import { CheckSession, createCheckSession } from "../checker/orchestrator";
import { instanceArgsOf } from "../checker/instantiate";
import { swapCtorRoutines, CtorRoutinesState } from "../checker/ctorRoutine";
import { swapDefaultsCheckedAtDeclaration, DefaultsCheckedState } from "../checker/context";
import { KeptRaiseWalk } from "../checker/raisesState";
import { swapDuVariantRegistry, DuVariantRegistry, swapHeldTypes, TypeHold, swapWellKnownTypes, clearHeldNoteLog } from "../checker/types";
import { swapDuHashes, DuHashesState } from "../analyzer/classify";
import { swapLinkState, LinkState } from "../utils/linkState";
import { swapLiftedOps, LiftedOpsState } from "../transform/lowering/destructorLifting";
import { CheckedWrite, undoCheckedWrites } from "../transform/context";
import { swapTakenOverDecls, TakenOverDeclsState } from "../transform/util";
import { swapReachMemo, ReachMemoState } from "../checker/places";
import { swapSummaryDigests, SummaryDigestsState } from "../analyzer/writeEffects";
import { swapModuleFlags, ModuleFlagsState } from "../transform/lowering/moduleTdz";
import { swapWireDeclared, WireDeclaredState } from "./meta/bridge";
import { swapExpansionState, ExpansionState } from "./meta/expand";
import { swapLowerKeyMemos, LowerKeyMemosState } from "./transam/lowerReads";
import { swapEngine, ComptimeEngine } from "../codegen/raiser/eval";
import { ModuleError } from "../module/graph";
import { monoTypeKey } from "../monomorphize/registry";
import { HcrIndirectModule, HcrStorageEntry } from "../transform/native/hcrIndirect";
import { TaText, createText, hS, hI, hNull, textOf, nodeText } from "./transam/hash";
import { sha256 } from "std/crypto/sha256";
import { KeyedOp, swapOpMemos, OpMemosState } from "../codegen/c/types";
import { buildModuleNameRoots, rootedModuleKey } from "../codegen/c/names";
import { ContractClaim } from "../analyzer/writeEffects";
import { sameType } from "../checker/compat";
import { hasSymbolKey, symbolKey, swapHeldSymbols } from "../checker/symbol";
import { CheckerContext, CheckerError } from "../checker/context";
import { RaiserChunk } from "../raiser/chunk";
import { HeldBody } from "../raiser/artifact";
import { RaiserFunctionNote, ChunkDeclRows } from "../codegen/raiser/chunks";
import { CheckedDecl } from "../transform/context";
import { PublishedOffers } from "../transform/lowering/iterInline";
import { HostRoutines, createHostRoutines } from "../raiser/hostRegistry";

export enum BuildStatus {
	Built,
	UpToDate,
	Stale,
}

export interface LowerClaims {
	ops: KeyedOp[];
	contracts: ContractClaim[];
}

export function sameClaims(a: LowerClaims, b: LowerClaims): boolean {
	if (a.ops.length != b.ops.length || a.contracts.length != b.contracts.length) return false;
	for (let i = 0; i < a.ops.length; i += 1) {
		if (a.ops[i].key != b.ops[i].key || a.ops[i].sym.name != b.ops[i].sym.name) return false;
	}
	for (let i = 0; i < a.contracts.length; i += 1) {
		if (!sameContract(a.contracts[i], b.contracts[i])) return false;
	}
	return true;
}

function sameRoutine(a: Symbol | null, b: Symbol | null): boolean {
	if (a == null || b == null) return a == null && b == null;
	return a.modulePath == b.modulePath && a.name == b.name && a.disamb == b.disamb;
}

function sameContract(a: ContractClaim, b: ContractClaim): boolean {
	if (!sameRoutine(a.fn, b.fn) || !sameRoutine(a.clone, b.clone) || a.params.length != b.params.length || a.slots.length != b.slots.length) return false;
	for (let i = 0; i < a.params.length; i += 1) {
		if (a.params[i] != b.params[i]) return false;
	}
	for (let i = 0; i < a.slots.length; i += 1) {
		const x = a.holders[i];
		const y = b.holders[i];
		if (a.slots[i] != b.slots[i] || (x == null) != (y == null) || (x != null && x !== y && !sameType(x!, y!))) return false;
	}
	return true;
}

export interface PrepareMemo {
	program: Node;
	alive: string;
	writes: string[];
}

export interface DirectiveHit {
	source: string;
	dependencyFile: string;
	oFile: string;
}

export interface EmitMemo {
	program: Node;
	key: string;
	output: CModuleOutput;
	compileCmd: string;
	baseFp: string;
}

// What binding a reloadable module to the image indirection made of it, held while the module's tree and everything the binding read are the same.
export interface BindMemo {
	program: Node;
	key: string;
	lowered: Node;
	imports: string[];
	boundNames: string[];
}

export interface StorageMemo {
	program: Node;
	key: string;
	entries: HcrStorageEntry[];
}

export interface CoreUseMemo {
	program: Node;
	key: string;
}

export interface DispatchFamilyRead {
	owner: Symbol;
	method: string;
	overrides: string;
}

export class RaiserUnitMemo {
	ctx: CheckerContext;
	shape: string;
	instances: Node[] = [];
	unanalyzed: Node;
	analyzed: Node;
	ops: KeyedOp[] = [];
	offers: PublishedOffers;
	leafKeys: string[] = [];
	leafBodies: Node[] = [];
	pointed: CheckedDecl[] = [];
	errors: CheckerError[] = [];
	contracts: ContractClaim[] = [];
	clones: Symbol[] = [];
	clonedFns: Symbol[] = [];
	calls: Node[] = [];
	raises: string = "";
	raiseWalk: KeptRaiseWalk | null = null; // the raise walk and settled verdicts of `unanalyzed`, taken again while this memo is reused
	dispatch: DispatchFamilyRead[] = [];
	reads: string[] = [];                // the modules whose bodies or lowered facts its lowering, analysis and chunk read
	chunk: RaiserChunk | null = null;
	notes: RaiserFunctionNote[] = [];
	declRows: ChunkDeclRows | null = null;
	built: int32 = 0;
	readOutputs: string[] = [];          // per read module, the `output` it had when this memo was kept
	readAnalyzed: string[] = [];         // per read module, the `analyzedOutput` it had when this memo was kept
	readDecls: boolean[] = [];           // per read module, whether only what its routine declarations settle was read, so its `settled` and `analyzedSettled` stand in for its outputs
	entries: string[] = [];              // the entries whose last build kept this reading
	arena: CompileArena | null = null;   // the generation that holds the Symbols and Types its lowering, analysis and chunk made
	output: string = "";                 // its lowered tree, lifted ops and offered bodies, as its readers' lowering reads them
	source: string = "";                 // the text it was checked from
	facts: string = "";                  // what its lowered routines settle to for a caller, "" until its source first changes
	analyzedFacts: string = "";          // the same of its analyzed routines
	settled: string = "";                // the first output of its path that settled to these facts, as the readers that took only facts read it
	analyzedSettled: string = "";        // the same of its analyzed output
	analyzedOutput: string = "";         // its analyzed tree and callback contracts, as its readers' analysis reads them
	constructor(ctx: CheckerContext, shape: string, unanalyzed: Node, analyzed: Node) {
		this.ctx = ctx;
		this.shape = shape;
		this.unanalyzed = unanalyzed;
		this.analyzed = analyzed;
		this.offers = new PublishedOffers();
	}
}

export class CompileArena {
	symbols: Symbol[] = [];
	types: TypeHold = new TypeHold();
	uses: CompileArena[] = [];  // a lowering generation's: the generations whose kept units its build lowered beside
	nodes: Node[] = [];         // a lowering generation's: what its passes took out of a unit's tree that its symbols still name
}

// A generation lives while a memo it lowered or a later generation that reused one of its memos lives: anything that
// names its Symbols, Types or nodes across builds must hold it the same way. The check's stay in the session's hold.
export function beginLoweringGeneration(session: BuildSession): void {
	const gen = new CompileArena();
	gen.types.members = new HashSet<Type>();
	gen.types.outer = [session.arena.types];
	session.lowering = gen;
	swapHeldSymbols(gen.symbols);
	swapHeldTypes(gen.types);
}

export function heldCounts(session: BuildSession): int32[] {
	const gens = new HashSet<CompileArena>();
	const reach = (gen: CompileArena | null): void => {
		if (gen == null || gens.has(gen)) return;
		gens.add(gen);
		for (const used of gen.uses) reach(used);
	};
	reach(session.lowering);
	for (const held of session.raiserVariants.values()) for (const memo of held) reach(memo.arena);
	const counts: int32[] = [session.arena.symbols.length as int32, session.arena.types.types.length as int32, 0, 0];
	for (const gen of gens) {
		counts[2] += gen.symbols.length as int32;
		counts[3] += gen.types.types.length as int32;
	}
	return counts;
}

export function readsGeneration(gen: CompileArena, used: CompileArena | null): void {
	if (used == null || used === gen || gen.uses.includes(used)) return;
	gen.uses.push(used);
	gen.types.outer.splice(gen.types.outer.length - 1, 0, used.types);
	for (const deeper of used.uses) readsGeneration(gen, deeper);
}

export class BuildSession {
	keep: boolean;
	arena: CompileArena;
	lowering: CompileArena | null;  // the generation of the last Raiser build's lowering
	check: CheckSession;
	lowerFingerprints: HashMap<string, string>;
	lowerDiagnostics: HashMap<string, ModuleError[]>;
	lowerClaims: HashMap<string, LowerClaims>;
	analysedCursors: HashMap<string, Symbol[]>; // per module: the locals its last analysis inferred as cursors, cleared before it is lowered again
	loweredWrites: HashMap<string, CheckedWrite[]>; // per module: what its last lowering rewrote of the check's Symbols and Types, replayed where that lowering is kept
	appliedWrites: CheckedWrite[][]; // this build's logged writes in the order they were made, undone in reverse before the next build checks
	hcrTypeLayouts: HashMap<string, string>;
	hcrCoreModules: string[];
	staleReason: string;
	moduleCount: int32;
	lastBuilt: boolean;
	loweredCount: int32;
	instanceFingerprints: HashMap<Node, string>;
	typeShapes: HashMap<Type, string>;
	layoutDigests: HashMap<Type, string>;
	prepareMemos: HashMap<string, PrepareMemo>;
	emitMemos: HashMap<string, EmitMemo>;
	bindMemos: HashMap<string, BindMemo>;
	storageMemos: HashMap<string, StorageMemo>;
	coreUseMemos: HashMap<string, CoreUseMemo>;
	directiveMemos: HashMap<string, DirectiveHit[]>;
	raiserUnits: HashMap<string, RaiserUnitMemo>;
	raiserVariants: HashMap<string, RaiserUnitMemo[]>; // per path, the memos of the readings kept, the one last used first
	raiserBuilds: int32;
	raiserBodies: HashMap<RaiserChunk, HeldBody>;
	raiseWalks: HashMap<Node, KeptRaiseWalk>; // per kept tree after analysis: what the raise inference's walk of it added, taken again while the tree is kept
	checkSettledRaises: boolean;
	setAside: BuildState | null;
	nameRoot: string; // the project root its builds spelled module names from, "" before the first
}

export function createBuildSession(keep: boolean, routines: HostRoutines = createHostRoutines()): BuildSession {
	return {
		keep,
		arena: new CompileArena(),
		lowering: null,
		check: createCheckSession(keep, routines),
		lowerFingerprints: new HashMap<string, string>(),
		lowerDiagnostics: new HashMap<string, ModuleError[]>(),
		lowerClaims: new HashMap<string, LowerClaims>(),
		analysedCursors: new HashMap<string, Symbol[]>(),
		loweredWrites: new HashMap<string, CheckedWrite[]>(),
		appliedWrites: [],
		hcrTypeLayouts: new HashMap<string, string>(),
		hcrCoreModules: [],
		staleReason: "",
		moduleCount: 0,
		lastBuilt: false,
		loweredCount: 0,
		instanceFingerprints: new HashMap<Node, string>(),
		typeShapes: new HashMap<Type, string>(),
		layoutDigests: new HashMap<Type, string>(),
		prepareMemos: new HashMap<string, PrepareMemo>(),
		emitMemos: new HashMap<string, EmitMemo>(),
		bindMemos: new HashMap<string, BindMemo>(),
		storageMemos: new HashMap<string, StorageMemo>(),
		coreUseMemos: new HashMap<string, CoreUseMemo>(),
		directiveMemos: new HashMap<string, DirectiveHit[]>(),
		raiserUnits: new HashMap<string, RaiserUnitMemo>(),
		raiserVariants: new HashMap<string, RaiserUnitMemo[]>(),
		raiserBuilds: 0,
		raiserBodies: new HashMap<RaiserChunk, HeldBody>(),
		raiseWalks: new HashMap<Node, KeptRaiseWalk>(),
		checkSettledRaises: false,
		setAside: null,
		nameRoot: "",
	};
}

export class BuildState {
	ctorRoutines: CtorRoutinesState;
	defaultsChecked: DefaultsCheckedState;
	duVariants: DuVariantRegistry;
	duHashes: DuHashesState;
	link: LinkState;
	takenOver: TakenOverDeclsState;
	lifted: LiftedOpsState;
	opMemos: OpMemosState;
	reach: ReachMemoState;
	digests: SummaryDigestsState;
	moduleFlags: ModuleFlagsState;
	wire: WireDeclaredState;
	expansion: ExpansionState;
	lowerKeys: LowerKeyMemosState;
	wellKnown: Type[];
	engine: ComptimeEngine | null;
}

export function swapBuildState(next: BuildState | null): BuildState {
	return {
		ctorRoutines: swapCtorRoutines(next != null ? next.ctorRoutines : null),
		defaultsChecked: swapDefaultsCheckedAtDeclaration(next != null ? next.defaultsChecked : null),
		duVariants: swapDuVariantRegistry(next != null ? next.duVariants : null),
		duHashes: swapDuHashes(next != null ? next.duHashes : null),
		link: swapLinkState(next != null ? next.link : null),
		takenOver: swapTakenOverDecls(next != null ? next.takenOver : null),
		lifted: swapLiftedOps(next != null ? next.lifted : null),
		opMemos: swapOpMemos(next != null ? next.opMemos : null),
		reach: swapReachMemo(next != null ? next.reach : null),
		digests: swapSummaryDigests(next != null ? next.digests : null),
		moduleFlags: swapModuleFlags(next != null ? next.moduleFlags : null),
		wire: swapWireDeclared(next != null ? next.wire : null),
		expansion: swapExpansionState(next != null ? next.expansion : null),
		lowerKeys: swapLowerKeyMemos(next != null ? next.lowerKeys : null),
		wellKnown: swapWellKnownTypes(next != null ? next.wellKnown : null),
		engine: swapEngine(next != null ? next.engine : null),
	};
}

export function resetBuildState(): void {
	swapBuildState(null);
}

let _buildStateOwner: BuildSession | null = null;

function takeBuildState(session: BuildSession | null, next: BuildState | null): void {
	const outgoing = swapBuildState(next);
	if (_buildStateOwner != null) _buildStateOwner.setAside = outgoing;
	_buildStateOwner = session;
}

// A kept session's check, lifted ops, unit memos and chunks carry module names spelled from the root of the build that
// made them, so a build whose entry names modules from another root starts from a fresh session.
export function enterNameRoot(session: BuildSession, root: string): void {
	if (session.nameRoot != "" && session.nameRoot != root) {
		for (let i = session.appliedWrites.length - 1; i >= 0; i -= 1) undoCheckedWrites(session.appliedWrites[i]);
		const fresh = createBuildSession(session.keep);
		session.arena = fresh.arena;
		session.lowering = fresh.lowering;
		session.check = fresh.check;
		session.lowerFingerprints = fresh.lowerFingerprints;
		session.lowerDiagnostics = fresh.lowerDiagnostics;
		session.lowerClaims = fresh.lowerClaims;
		session.analysedCursors = fresh.analysedCursors;
		session.loweredWrites = fresh.loweredWrites;
		session.appliedWrites = fresh.appliedWrites;
		session.hcrTypeLayouts = fresh.hcrTypeLayouts;
		session.hcrCoreModules = fresh.hcrCoreModules;
		session.staleReason = fresh.staleReason;
		session.moduleCount = fresh.moduleCount;
		session.lastBuilt = fresh.lastBuilt;
		session.loweredCount = fresh.loweredCount;
		session.instanceFingerprints = fresh.instanceFingerprints;
		session.typeShapes = fresh.typeShapes;
		session.layoutDigests = fresh.layoutDigests;
		session.prepareMemos = fresh.prepareMemos;
		session.emitMemos = fresh.emitMemos;
		session.bindMemos = fresh.bindMemos;
		session.storageMemos = fresh.storageMemos;
		session.coreUseMemos = fresh.coreUseMemos;
		session.directiveMemos = fresh.directiveMemos;
		session.raiserUnits = fresh.raiserUnits;
		session.raiserVariants = fresh.raiserVariants;
		session.raiserBuilds = fresh.raiserBuilds;
		session.raiserBodies = fresh.raiserBodies;
		session.raiseWalks = fresh.raiseWalks;
		session.setAside = fresh.setAside;
	}
	session.nameRoot = root;
}

export function startSessionBuild(session: BuildSession): void {
	swapHeldSymbols(session.arena.symbols);
	swapHeldTypes(session.arena.types);
	if (_buildStateOwner != session) {
		if (session.check.db != null && session.setAside == null) throw new Error("internal: a kept build session resumes without the build state it set aside");
		takeBuildState(session, session.check.db != null ? session.setAside : null);
		session.setAside = null;
	} else if (session.check.db == null) resetBuildState();
	clearHeldNoteLog();
	for (let i = session.appliedWrites.length - 1; i >= 0; i -= 1) undoCheckedWrites(session.appliedWrites[i]);
	session.appliedWrites = [];
	session.staleReason = "";
	session.moduleCount = 0;
	session.loweredCount = 0;
	session.typeShapes = new HashMap<Type, string>();
	session.layoutDigests = new HashMap<Type, string>();
}

export function startSessionlessBuild(): void {
	swapHeldSymbols(null);
	swapHeldTypes(null);
	takeBuildState(null, null);
}

function typeShape(session: BuildSession, t: Type | null): string {
	if (t == null) return "_";
	const memo = session.typeShapes.get(t);
	if (memo != null) return memo;
	const shape = monoTypeKey(t) + "!" + String(t.typeFlags.excl(TypeFlag.HasAsgn).excl(TypeFlag.HasGenericParam) as uint64);
	session.typeShapes.set(t, shape);
	return shape;
}

function peelToDeclaration(t: Type): Type {
	let body = t;
	const passed = new HashSet<Type>();
	while ((body.kind == TypeKind.Alias || body.kind == TypeKind.Ref) && body.typeReturn != null) {
		if (passed.has(body)) throw new Error("internal: alias cycle while peeling " + monoTypeKey(t));
		passed.add(body);
		body = body.typeReturn;
	}
	return body;
}

function layoutDigest(session: BuildSession, t: Type | null): string {
	if (t == null) return "_";
	const memo = session.layoutDigests.get(t);
	if (memo != null) return memo;
	const body = peelToDeclaration(t);
	let digest = typeShape(session, body);
	if (body.kind == TypeKind.Struct) {
		digest = digest + "{";
		for (let i = 0; i < body.typeNames.length; i += 1) {
			digest = digest + body.typeNames[i] + ":" + (i < body.typeChildren.length ? monoTypeKey(body.typeChildren[i]) : "void") + ",";
		}
		digest = digest + "}";
	} else if (body.kind == TypeKind.Enum) {
		digest = digest + "{";
		for (let i = 0; i < body.typeNames.length; i += 1) {
			digest = digest + body.typeNames[i] + (i < body.typeChildren.length ? "=" + String(body.typeChildren[i].typeValue) : "") + ",";
		}
		digest = digest + "}";
	}
	session.layoutDigests.set(t, digest);
	return digest;
}

function isWrapperKind(kind: TypeKind): boolean {
	return kind == TypeKind.Alias || kind == TypeKind.Ref || kind == TypeKind.Ptr || kind == TypeKind.Borrow || kind == TypeKind.Var
		|| kind == TypeKind.Array || kind == TypeKind.Span || kind == TypeKind.Set || kind == TypeKind.Sink || kind == TypeKind.Lent;
}

function collectLayouts(session: BuildSession, t: Type | null, direct: boolean, visited: HashSet<Type>, out: string[]): void {
	if (t == null) return;
	const kind = t.kind;
	if (isWrapperKind(kind)) {
		if (direct && !visited.has(t)) {
			visited.add(t);
			collectLayouts(session, t.typeReturn, true, visited, out);
		}
		return;
	}
	if (kind == TypeKind.GenericInstance) {
		if (direct && !visited.has(t)) {
			visited.add(t);
			for (const arg of t.typeChildren) collectLayouts(session, arg, true, visited, out);
		}
		return;
	}
	if (kind == TypeKind.Enum) {
		if (!visited.has(t)) {
			visited.add(t);
			out.push(layoutDigest(session, t));
		}
		return;
	}
	if (kind == TypeKind.Struct) {
		if ((direct || t.typeFlags.has(TypeFlag.IsStruct)) && !visited.has(t)) {
			visited.add(t);
			out.push(layoutDigest(session, t));
			for (const field of t.typeChildren) collectLayouts(session, field, false, visited, out);
		}
		return;
	}
	if (kind == TypeKind.Union || kind == TypeKind.Tuple || kind == TypeKind.Distinct) {
		if (!visited.has(t)) {
			visited.add(t);
			for (const member of t.typeChildren) collectLayouts(session, member, direct, visited, out);
			collectLayouts(session, t.typeReturn, direct, visited, out);
		}
		return;
	}
	if (kind == TypeKind.SizedArray) {
		if (!visited.has(t)) {
			visited.add(t);
			collectLayouts(session, t.typeReturn, direct, visited, out);
		}
	}
}

function argFingerprint(session: BuildSession, arg: Type): string {
	const layouts: string[] = [];
	collectLayouts(session, arg, true, new HashSet<Type>(), layouts);
	return typeShape(session, arg) + "<" + layouts.join(";") + ">";
}

function writeTypes(session: BuildSession, node: Node, into: TaText): void {
	hS(into, typeShape(session, node.nodeType));
	const sym = node.resolvedSym;
	if (sym == null) hNull(into);
	else {
		hS(into, sym.name);
		hS(into, rootedModuleKey(buildModuleNameRoots(), sym.modulePath));
		hI(into, sym.disamb);
		hS(into, typeShape(session, sym.symbolType));
	}
	const children: Node[] = [];
	forEachChild(node, (child: Node): void => { children.push(child); });
	hI(into, children.length);
	for (const child of children) writeTypes(session, child, into);
}

function instanceFingerprint(session: BuildSession, node: Node): string {
	const memo = session.instanceFingerprints.get(node);
	if (memo != null) return memo;
	let identity = "";
	const sym = node.resolvedSym;
	if (sym != null && sym.instantiatedFrom != null) {
		const generic = sym.instantiatedFrom;
		identity = symbolKey(generic);
		for (const arg of instanceArgsOf(sym)) identity = identity + "|" + argFingerprint(session, arg);
	}
	const text = createText();
	hS(text, nodeText(node));
	writeTypes(session, node, text);
	const fingerprint = identity + "#" + sha256(textOf(text).asBytes()).toHex();
	session.instanceFingerprints.set(node, fingerprint);
	return fingerprint;
}

// False for an instance of a generic local to its module, which no other module can name: its fingerprint has no content key.
export function instanceIsKeyable(node: Node): boolean {
	const sym = node.resolvedSym;
	return sym == null || sym.instantiatedFrom == null || hasSymbolKey(sym.instantiatedFrom);
}

export function instancesFingerprint(session: BuildSession, instances: Node[] | null): string {
	if (instances == null) return "";
	let joined = "";
	for (const node of instances) joined = joined + instanceFingerprint(session, node) + ";";
	return joined;
}

export function hcrTypeLayouts(session: BuildSession, modules: HcrIndirectModule[]): HashMap<string, string> {
	const layouts = new HashMap<string, string>();
	for (const m of modules) {
		layouts.set(m.modulePath, m.moduleId + "|" + m.typeInfos.join(",") + "|" + m.typeKeys.join(",") + "\n" + projectTypesFingerprint(session, [m.modulePath]));
	}
	return layouts;
}


function isTypeDeclaration(kind: SymbolKind): boolean {
	return kind == SymbolKind.Class || kind == SymbolKind.Interface || kind == SymbolKind.TypeAlias
		|| kind == SymbolKind.Enum || kind == SymbolKind.Struct || kind == SymbolKind.Actor;
}

export function projectTypesFingerprint(session: BuildSession, paths: string[]): string {
	const shapes: string[] = [];
	for (const path of paths) {
		const ctx = session.check.checks.get(path);
		if (ctx == null || ctx.table == null || ctx.table.current == null) continue;
		for (const sym of ctx.table.current.symbols.values()) {
			if (sym.modulePath != path || !isTypeDeclaration(sym.symbolKind)) continue;
			shapes.push(path + "::" + sym.name + "=" + layoutDigest(session, sym.symbolType));
		}
	}
	shapes.sort();
	return shapes.join("\n");
}

import { NodeKind, createNodeAt, makeLoc } from "../ast/node";
import { makeSymbol } from "../checker/symbol";
import { int32Type, stringType, createStruct, createEnum, createTuple } from "../checker/types";

function slotReference(disamb: int32): Node {
	const sym = makeSymbol("slot", SymbolKind.Variable, int32Type(), false);
	sym.modulePath = "/m.ms";
	sym.disamb = disamb;
	const ref = createNodeAt(NodeKind.Identifier, { name: "slot" }, makeLoc(1, 1));
	ref.resolvedSym = sym;
	return ref;
}

function genericIn(modulePath: string, disamb: int32, item: int32): Symbol {
	const generic = makeSymbol("f", SymbolKind.Function, null, false);
	generic.modulePath = modulePath;
	generic.disamb = disamb;
	generic.item = item;
	return generic;
}

function instanceOver(arg: Type): Node {
	return instanceOfGeneric(genericIn("/g.ms", 0, 0), arg);
}

test "an instance fingerprint tells two same-named symbols of one module apart" {
	const session = createBuildSession(true);
	assert instancesFingerprint(session, [slotReference(1)]) != instancesFingerprint(session, [slotReference(2)]);
}

function declared(t: Type, kind: SymbolKind): Type {
	const sym = makeSymbol(t.typeName, kind, t, false);
	sym.modulePath = "/m.ms";
	t.sym = sym;
	return t;
}

function classB(fieldType: Type): Type {
	return declared(createStruct("B", ["x"], [fieldType], false), SymbolKind.Class);
}

function instanceOfGeneric(generic: Symbol, arg: Type): Node {
	const sym = makeSymbol("f", SymbolKind.Function, int32Type(), false);
	sym.modulePath = "/m.ms";
	sym.instantiatedFrom = generic;
	sym.instanceArgs = [arg];
	const ref = createNodeAt(NodeKind.Identifier, { name: "f" }, makeLoc(1, 1));
	ref.resolvedSym = sym;
	return ref;
}

test "a type shape of a diamond chain stays flat" {
	const session = createBuildSession(true);
	let level = declared(createStruct("L0", ["v"], [int32Type()], false), SymbolKind.Class);
	for (let i = 1; i <= 14; i += 1) level = declared(createStruct("L" + String(i), ["a", "b"], [level, level], false), SymbolKind.Class);
	assert typeShape(session, level).length < 200;
}

test "an instance over a diamond chain fingerprints in linear size" {
	const session = createBuildSession(true);
	let level = declared(createStruct("L0", ["v"], [int32Type()], false), SymbolKind.Struct);
	level.typeFlags = level.typeFlags.incl(TypeFlag.IsStruct);
	for (let i = 1; i <= 14; i += 1) {
		level = declared(createStruct("L" + String(i), ["a", "b"], [level, level], false), SymbolKind.Struct);
		level.typeFlags = level.typeFlags.incl(TypeFlag.IsStruct);
	}
	assert instancesFingerprint(session, [instanceOver(level)]).length < 8000;
}

test "an instance identity is its generic's declaration, not its process-local item" {
	const session = createBuildSession(true);
	const arg = int32Type();
	const base = instancesFingerprint(session, [instanceOfGeneric(genericIn("/g.ms", 0, 5), arg)]);
	assert base == instancesFingerprint(session, [instanceOfGeneric(genericIn("/g.ms", 0, 9), arg)]);
	assert base != instancesFingerprint(session, [instanceOfGeneric(genericIn("/h.ms", 0, 5), arg)]);
	assert base != instancesFingerprint(session, [instanceOfGeneric(genericIn("/g.ms", 1, 5), arg)]);
}

test "an instance fingerprint changes when the argument class changes a field type" {
	const session = createBuildSession(true);
	assert instancesFingerprint(session, [instanceOver(classB(int32Type()))]) != instancesFingerprint(session, [instanceOver(classB(stringType()))]);
}

test "an instance fingerprint changes when a by-value member of the argument changes" {
	const session = createBuildSession(true);
	const first = declared(createStruct("P", ["n"], [int32Type()], true), SymbolKind.Struct);
	first.typeFlags = first.typeFlags.incl(TypeFlag.IsStruct);
	const second = declared(createStruct("P", ["n"], [stringType()], true), SymbolKind.Struct);
	second.typeFlags = second.typeFlags.incl(TypeFlag.IsStruct);
	const a = declared(createStruct("B", ["p"], [first], false), SymbolKind.Class);
	const b = declared(createStruct("B", ["p"], [second], false), SymbolKind.Class);
	assert instancesFingerprint(session, [instanceOver(a)]) != instancesFingerprint(session, [instanceOver(b)]);
	assert instancesFingerprint(session, [instanceOver(createTuple([first]))]) != instancesFingerprint(session, [instanceOver(createTuple([second]))]);
}

test "an enum layout changes with a member name or a member value" {
	const session = createBuildSession(true);
	const base = declared(createEnum("E", ["A", "B"], [0, 1]), SymbolKind.Enum);
	const renamed = declared(createEnum("E", ["A", "C"], [0, 1]), SymbolKind.Enum);
	const revalued = declared(createEnum("E", ["A", "B"], [0, 2]), SymbolKind.Enum);
	assert layoutDigest(session, base) != layoutDigest(session, renamed);
	assert layoutDigest(session, base) != layoutDigest(session, revalued);
}

function named(name: string): Node {
	return createNodeAt(NodeKind.Identifier, { name }, makeLoc(1, 1));
}

function callingRoutine(name: string): Node {
	const ref = named("callee");
	const sym = makeSymbol(name, SymbolKind.Function, int32Type(), false);
	sym.modulePath = "/m.ms";
	ref.resolvedSym = sym;
	return ref;
}

function typedAs(className: string): Node {
	const ref = named("v");
	ref.nodeType = classB(int32Type());
	ref.nodeType!.typeName = className;
	return ref;
}

test "an instance fingerprint tells apart two bodies whose names differ by a pair that collides in a 31-bit fold" {
	const session = createBuildSession(true);
	assert instancesFingerprint(session, [named("Az")]) != instancesFingerprint(session, [named("BY")]);
}

test "an instance fingerprint tells apart two call targets whose names differ by a pair that collides in a 31-bit fold" {
	const session = createBuildSession(true);
	assert instancesFingerprint(session, [callingRoutine("Az")]) != instancesFingerprint(session, [callingRoutine("BY")]);
}

test "an instance fingerprint tells apart two node types whose shapes differ by a pair that collides in a 31-bit fold" {
	const session = createBuildSession(true);
	const a = typedAs("Az");
	const b = typedAs("BY");
	assert typeShape(session, a.nodeType) != typeShape(session, b.nodeType);
	assert instancesFingerprint(session, [a]) != instancesFingerprint(session, [b]);
}

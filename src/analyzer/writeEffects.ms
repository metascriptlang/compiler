// A parameter or a cursor is a borrow of a location, so a write to that location frees what
// the borrow still reads. A routine's summary names the locations it may write, closed over
// its callees, the overrides it dispatches to and the lifecycle hooks the values it handles
// run; borrowedArgsToCopy picks the arguments the caller must keep alive, and mayWrite tells
// cursor inference which statements end a borrow.

import { Node, NodeKind, NodeFlag, ObjectLiteralData, ArrayLiteralData, Symbol, SymbolKind, SourceLocation, Type, TypeFlag, TypeKind, makeLoc, BinaryExprData, BlockStmtData, CallExprData, ClassDeclData, ConditionalExprData, ConstructorDeclData, IfStmtData, DecoratedDeclData, HiddenDerefData, MemberExprData, MoveExprData, NewExprData, OutExprData, PropertyDeclData, ArrayAccessData, IdentifierData, ProgramData, StringLiteralData, ExportDeclData, FunctionDeclData, ReturnStmtData, UpdateExprData, VariableDeclData } from "../ast/node";
import { InstantiationState } from "../checker/instantiationState";
import { forEachChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { isScopeBoundary } from "../ast/shape";
import { RoutineFlag, SymbolFlag, findOverloadImpl, hasFlag, hasSymbolKey, makeSymbol, parentClassSymOf, routineFlagSet, setFlag } from "../checker/symbol";
import { CheckerContext, DispatchRegistry, addOnce, createDispatchRegistry, LIFECYCLE_HOOK_NAMES, dispatchEntryFor, routineSuspends, dispatchOverridesFor, extReceiverSym, findAllExtensionsByName, lifecycleHookOp, nominalTypeSym, instantiationOf } from "../checker/context";
import { calledRoutine, calledRoutineType, isViewCall, returnsView, routineBody as declaredBody, receiverOf, viewCallSources } from "../checker/effects";
import { lookupInstanceHook, pickBodyCtx } from "../checker/instantiate";
import { isMutatingArrayMethod } from "../checker/paramMutationAnalysis";
import { containsPointer } from "../checker/varPartitions";
import { pathText } from "../checker/places";
import { skipConvDfa } from "./alias";
import { RcInfo, RcKind, noRcInfo } from "./classify";
import { opKeyOfSym, returnsBorrow } from "../codegen/c/types";
import { makeNumber, makeString } from "../checker/literalNodes";
import { isClassOrArrayRef, genericParamsOf, instantiateGenericBody, isAwaitable, typeDisplayName, boundElement, declaredFieldType, isViewType, peelTransparentInstance, skipModifier, isUncountedElement, isSinkTypeForParam, isStructType, isUnownedRef, unownedElementOf, unwrapRefNullUnion, withoutUnowned, heldBeyond, opensToHeld, classDistance, enterSpeculation, leaveSpeculation, createArray, createFunction, createGenericParam, createSizedArray, createUnion, int32Type, nullType, isReadonlyView, isSendableFunction, stringType, withoutReadonlyView } from "../checker/types";
import { isAssignable, sameType } from "../checker/compat";
import { generatedRef, isRuntimeProcSym, makeAssign, makeBlock, makeCall, makeCallResolved, makeExprStmt, makeFnDecl, makeIdentResolved, makeHiddenStdConv, makeMember, makeReturn, makeArrayAccess } from "../transform/util";
import { cloneTargetIfPure } from "../transform/place";
import { isOpenClass } from "../transform/cycles";
import { spanSources } from "../transform/lowering/spanLower";
import { replaceInExpr } from "../transform/walker";
import { cloneNodeKeepSem } from "../monomorphize/clone";
import { cstringSource } from "../transform/native/cstringConvLower";
import { recordBodyRead, recordDeclRead } from "../checker/bodyReads";
import { lowerDigest, lowerNodeDigest, sinkFormalsText, lowerOracleOn, lowerReadsOn, lowerRowsOn, settleFromRows, lowerSymKey, lowerSymKeyOf, lowerTypeKey, recordLowerRead, recordUnitFacts } from "../compiler/transam/lowerReads";
import { flowStart, flowStop } from "../compiler/flows";

const ELEMENT_SLOT = "E";
// An append moves the elements a value borrow copied out, so it can only strand a borrow that
// holds an element's address; such a borrow reads APPEND_SLOT besides ELEMENT_SLOT.
export const APPEND_SLOT = "+E";
export const ANY_HEAP_SLOT = "*";
export const UNOWNED_TARGET_SLOT = "U";
const REF_PARAM_ROOT_SLOT = "&";

enum SummaryKind {
	Routine,
	Construction,
	Hooks,
	Closure,
	Contract,
}

interface Edge {
	call: Node | null;
	callee: Cursor<WriteSummary>;
}

class WriteSummary {
	kind: SummaryKind;
	sym: Symbol | null;
	literal: Node | null;
	hooks: Symbol[];
	hooksUnit: string;
	slots: string[];
	slotSet: HashSet<string>;
	refParamWrites: int32;
	refParamElementWrites: int32;
	returnsFresh: boolean;
	fresh: HashSet<Symbol> | null;
	unknown: boolean;
	paramCalls: Symbol[];
	paramsAssigned: HashSet<Symbol>;
	edgeReads: Type[];
	callsOpenValue: boolean;
	refTargets: (Type | null)[] | null;
	edges: Edge[];
	forwards: Symbol[];
	linked: HashSet<Cursor<WriteSummary>>;
	reads: HashSet<string>;
	index: int32;
	low: int32;
	onStack: boolean;
	done: boolean;
}

export interface RoutineDecls {
	decls: HashMap<Symbol, Node>;
	unitRoutines: HashMap<string, Symbol[]>;
	routineUnits: HashMap<Symbol, string>;
}

export function createRoutineDecls(): RoutineDecls {
	return { decls: new HashMap<Symbol, Node>(), unitRoutines: new HashMap<string, Symbol[]>(), routineUnits: new HashMap<Symbol, string>() };
}

export interface WriteSummaries {
	dispatchRegistry: DispatchRegistry;
	routineDecls: RoutineDecls;
	reloadableUnits: string[];
	routineSummaries: HashMap<Symbol, WriteSummary>;
	closureSummaries: HashMap<Node, WriteSummary>;
	retainedParams: HashMap<Symbol, int32>;
	retainedIndex: HashMap<Symbol, int32>;
	retainedLow: HashMap<Symbol, int32>;
	retainedOpen: HashSet<Symbol>;
	retainedStack: Symbol[];
	retainedPath: Symbol[];
	constructionSummaries: HashMap<Symbol, WriteSummary>;
	hookSummaries: HashMap<string, HashMap<Type, WriteSummary>>;
	hookless: HashMap<string, HashSet<Type>>;
	ownerHookCache: HashMap<Symbol, Symbol[]>;
	viewReturns: HashMap<Symbol, string[]>;
	viewReturnsUnknown: HashSet<Symbol>;
	viewReturnsOpen: Symbol[];
	viewReturnsReach: int32;
	slotHolders: Type[];
	slotHolderIds: HashMap<Type, int32>;
	freesNothingGlobals: HashSet<string>;
	globalSlotTypes: HashMap<string, Type>;
	calleeFormals: HashMap<Symbol, string>;
	calleeFormalsDiffer: HashSet<Symbol>;
	ownMemo: HashMap<Type, HashMap<Type, int32>>;
	deathSeenMemo: HashMap<Type, int32>;
	heldMemo: HashMap<Type, Type[]>;
	unitClosures: HashMap<string, HashSet<string>>;
	stack: WriteSummary[];
	nextIndex: int32;
	contracts: HashMap<Symbol, CallbackContract>;
	cloneContracts: HashMap<Symbol, CallbackContract>;
	unitContracts: HashMap<string, CallbackContract[]>;
	pendingClones: HashMap<string, PendingClones>;
	reusedClones: HashMap<Symbol, Symbol>;
	reusedCloneDisambs: HashMap<string, int32>;   // a routine's identity → the disambiguator its clone had when an earlier lowering minted it
	lending: Lending;
	envStores: HashMap<string, HashMap<Type, HashMap<string, Node[]>>>;
	literalFrames: HashMap<Node, LocalDefs>;
	unloweredWritesAnything: boolean;
	valueCells: boolean;
	jsArrayResizes: boolean;
	programEdgeReads: Type[] | null;
	programWrittenFields: HashMap<string, (Type | null)[]> | null;
	needsProgramFacts: boolean;
	writeRows: WriteRows | null;
	declRows: DeclRows | null;
	factViews: HashMap<string, HashSet<string>>;
	published: HashMap<string, UnitFacts>;
	unitGlobals: HashMap<string, Symbol[]>;
	publishedValues: HashMap<string, string>;
	settledUnits: string[];
	declKeys: HashMap<string, Symbol>;
	typeKeys: HashMap<string, Symbol>;
	unkeyedSyms: Symbol[];
	unkeyedTypes: Symbol[];
}

class UnitFacts {
	summaries: HashMap<Symbol, WriteSummary>;
	constructions: HashMap<Symbol, WriteSummary>;
	retained: HashMap<Symbol, int32>;
	viewSlots: HashMap<Symbol, string[]>;
	viewsUnknown: HashSet<Symbol>;
	storage: HashMap<Symbol, StoragePath[]>;
	contracts: HashMap<Symbol, CallbackContract>;
}

export class StoragePath {
	param: int32;
	thisFirst: boolean;
	steps: string[];
	indexes: (Node | null)[];
	types: (Type | null)[];
}

// What every unit's decl rows say together: a declaration's digest by its unit, kind and key (a hook's copies share a key across units, a class and its constructor within one), and the units that gave rows.
class DeclRows {
	digests: HashMap<string, string>;
	units: HashSet<string>;
}

export function createWriteSummaries(routineDecls: RoutineDecls, reloadableUnits: string[], dispatchRegistry: DispatchRegistry): WriteSummaries {
	return {
		routineDecls, reloadableUnits, dispatchRegistry,
		routineSummaries: new HashMap<Symbol, WriteSummary>(), closureSummaries: new HashMap<Node, WriteSummary>(), retainedParams: new HashMap<Symbol, int32>(), retainedIndex: new HashMap<Symbol, int32>(), retainedLow: new HashMap<Symbol, int32>(), retainedOpen: new HashSet<Symbol>(), retainedStack: [], retainedPath: [], constructionSummaries: new HashMap<Symbol, WriteSummary>(),
		hookSummaries: new HashMap<string, HashMap<Type, WriteSummary>>(), hookless: new HashMap<string, HashSet<Type>>(), ownerHookCache: new HashMap<Symbol, Symbol[]>(),
		viewReturns: new HashMap<Symbol, string[]>(), viewReturnsUnknown: new HashSet<Symbol>(), viewReturnsOpen: [], viewReturnsReach: 0,
		slotHolders: [], slotHolderIds: new HashMap<Type, int32>(), freesNothingGlobals: new HashSet<string>(), globalSlotTypes: new HashMap<string, Type>(), calleeFormals: new HashMap<Symbol, string>(), calleeFormalsDiffer: new HashSet<Symbol>(), ownMemo: new HashMap<Type, HashMap<Type, int32>>(), deathSeenMemo: new HashMap<Type, int32>(), heldMemo: new HashMap<Type, Type[]>(), unitClosures: new HashMap<string, HashSet<string>>(), stack: [], nextIndex: 0,
		contracts: new HashMap<Symbol, CallbackContract>(), cloneContracts: new HashMap<Symbol, CallbackContract>(), unitContracts: new HashMap<string, CallbackContract[]>(), pendingClones: new HashMap<string, PendingClones>(),
		reusedClones: new HashMap<Symbol, Symbol>(), reusedCloneDisambs: new HashMap<string, int32>(), lending: { callbacks: [], contract: null, held: null }, valueCells: false, jsArrayResizes: false,
		envStores: new HashMap<string, HashMap<Type, HashMap<string, Node[]>>>(), literalFrames: new HashMap<Node, LocalDefs>(), unloweredWritesAnything: false, programEdgeReads: null, programWrittenFields: null, needsProgramFacts: false, writeRows: null, declRows: null,
		factViews: new HashMap<string, HashSet<string>>(), published: new HashMap<string, UnitFacts>(), unitGlobals: new HashMap<string, Symbol[]>(), publishedValues: new HashMap<string, string>(), settledUnits: [], declKeys: new HashMap<string, Symbol>(), typeKeys: new HashMap<string, Symbol>(), unkeyedSyms: [], unkeyedTypes: [],
	};
}

export interface WriteEffects {
	tables: WriteSummaries;
	checker: CheckerContext | null;
	unit: string;
	rcOf: (t: Type | null) => RcInfo;
	aliasMemo: HashMap<Type, HashMap<Type, int32>>;
}

export function noteRoutineDecls(w: WriteEffects, program: Node): void {
	noteUnitDecls(w.tables, w.unit, program);
	noteUnitFacts(w, program);
}

// What a unit's declarations and node types settle before any write is visited: a module-state slot's type and whether it frees nothing, the hook list of each node type, and the formals each call through a variable or field runs.
function noteUnitFacts(w: WriteEffects, program: Node): void {
	const globals: Symbol[] = [];
	const seen = new HashSet<Symbol>();
	w.tables.unitGlobals.set(w.unit, globals);
	const visit = (n: Node): void => {
		const sym = n.resolvedSym;
		if (sym != null) {
			if (isModuleState(sym)) {
				declareGlobal(w, sym);
				if (!seen.has(sym)) {
					seen.add(sym);
					globals.push(sym);
				}
			}
			if (n.kind == NodeKind.CallExpr && sym.symbolKind != SymbolKind.Function) noteCalleeFormals(w.tables, n, sym);
		}
		if (n.nodeType != null) hookSummaryOf(w, n.nodeType, w.unit);
		forEachChild(n, visit);
	};
	visit(program);
}

// A call through a variable or field runs the function type its callee has at the call: the symbol's own, or the narrowing of a `Maybe` one. One variable called at two narrowed types has no one answer.
function noteCalleeFormals(tables: WriteSummaries, call: Node, sym: Symbol): void {
	const callee = (call.data as CallExprData).callee;
	const type = sym.symbolType != null && sym.symbolType.kind == TypeKind.Function ? sym.symbolType : callee != null && callee.nodeType != null && callee.nodeType.kind == TypeKind.Function ? callee.nodeType : null;
	if (type == null) return;
	const text = sinkFormalsText(type.typeChildren);
	const known = tables.calleeFormals.get(sym);
	if (known == null) tables.calleeFormals.set(sym, text);
	else if (known != text) tables.calleeFormalsDiffer.add(sym);
}

function declareGlobal(w: WriteEffects, sym: Symbol): string {
	const slot = globalSlot(sym);
	if (sym.symbolType == null || w.tables.globalSlotTypes.has(slot)) return slot;
	w.tables.globalSlotTypes.set(slot, sym.symbolType!);
	if (freesNothingSlot(w, sym)) w.tables.freesNothingGlobals.add(slot);
	return slot;
}

function freesNothingSlot(w: WriteEffects, sym: Symbol): boolean {
	return freesNothing(w, sym.symbolType) && !(w.tables.valueCells && isValueStruct(sym.symbolType));
}

function unitDecls(program: Node): Node[] {
	const found: Node[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) {
		let decl = unpackDecl(stmt);
		if (decl != null && decl.kind == NodeKind.ExportDecl) decl = unpackDecl((decl.data as ExportDeclData).exportedDecl);
		if (decl == null || decl.resolvedSym == null || (decl.kind != NodeKind.FunctionDecl && decl.kind != NodeKind.ClassDecl)) continue;
		found.push(decl);
	}
	return found;
}

export function noteUnitDecls(tables: WriteSummaries, unit: string, program: Node): void {
	const decls = unitDecls(program);
	noteUnitDeclSymbols(tables, unit, decls.map((decl: Node): Symbol => decl.resolvedSym!), unitOwnerSymbols(program));
	for (const decl of decls) tables.routineDecls.decls.set(decl.resolvedSym!, decl);
}

// A unit noted by the symbols its stored unit lists gains its declaration nodes when its tree is decoded; the unit each routine belongs to, and so the symbol each key names, stay as noted.
export function noteUnitDeclNodes(tables: WriteSummaries, unit: string, program: Node): void {
	const noted = tables.routineDecls.unitRoutines.get(unit);
	const listed = new HashSet<Symbol>();
	if (noted != null) for (const sym of noted) listed.add(sym);
	for (const decl of unitDecls(program)) {
		if (!listed.has(decl.resolvedSym!)) throw new Error(`internal: the tree of ${unit} declares '${decl.resolvedSym!.name}', which the routines noted for it from its stored unit do not hold`);
		tables.routineDecls.decls.set(decl.resolvedSym!, decl);
	}
}

// The routines and owner types a unit's tree declares at its top, in the order its statements give them: what `noteUnitDecls` notes of a tree other than its declaration nodes.
export function unitDeclSymbols(program: Node): Symbol[][] {
	return [unitDecls(program).map((decl: Node): Symbol => decl.resolvedSym!), unitOwnerSymbols(program)];
}

function unitOwnerSymbols(program: Node): Symbol[] {
	const owners: Symbol[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) {
		let decl = unpackDecl(stmt);
		if (decl != null && decl.kind == NodeKind.ExportDecl) decl = unpackDecl((decl.data as ExportDeclData).exportedDecl);
		const sym = decl != null ? decl.resolvedSym : null;
		if (sym != null && OWNER_KINDS.includes(sym.symbolKind)) owners.push(sym);
	}
	return owners;
}

// A unit whose tree is not decoded is noted by the symbols its stored unit lists: which unit owns each routine, without its declaration node, which no other unit reads in the unit build.
export function noteUnitDeclSymbols(tables: WriteSummaries, unit: string, routines: Symbol[], owners: Symbol[]): void {
	const decls = tables.routineDecls;
	tables.envStores.delete(unit);
	const previous = decls.unitRoutines.get(unit);
	if (previous != null) {
		for (const sym of previous) {
			decls.decls.delete(sym);
			decls.routineUnits.delete(sym);
		}
	}
	for (const sym of routines) decls.routineUnits.set(sym, unit);
	decls.unitRoutines.set(unit, routines);
	if (tables.reloadableUnits.length == 0) return;
	for (const sym of routines) tables.unkeyedSyms.push(sym);
	for (const sym of owners) tables.unkeyedTypes.push(sym);
}

const OWNER_KINDS: readonly SymbolKind[] = [SymbolKind.Class, SymbolKind.Actor, SymbolKind.Interface, SymbolKind.Struct, SymbolKind.Enum];

// A unit's decl rows, `D kind key digest` for each routine or class its tree declares once the contract clones are in it: the digest a reader of the routine's body records.
// Under the reads oracle each body read is checked against the digest the rows settle for its key.
export function noteProgramDecls(tables: WriteSummaries, trees: Node[], unitPaths: string[]): void {
	if (!lowerRowsOn() || unitPaths.length != trees.length) return;
	const settled: DeclRows = { digests: new HashMap<string, string>(), units: new HashSet<string>() };
	for (let unit = 0; unit < trees.length; unit += 1) {
		const list: string[] = [];
		for (const decl of unitDecls(trees[unit])) list.push(`D\t${decl.kind as number}\t${lowerSymKey(decl.resolvedSym)}\t${lowerNodeDigest(decl)}`);
		list.sort();
		let at = 0;
		for (let i = 0; i < list.length; i += 1) if (i == 0 || list[i] != list[i - 1]) list[at++] = list[i];
		list.length = at;
		recordUnitFacts("decls", unitPaths[unit], list);
		settled.units.add(unitPaths[unit]);
		for (const row of list) {
			const f = row.split("\t");
			const at = `${unitPaths[unit]}\t${f[1]}\t${f[2]}`;
			const known = settled.digests.get(at);
			if (known != null && known != f[3]) throw new Error(`internal: decl rows of ${unitPaths[unit]} give '${f[2]}' as ${known} and as ${f[3]}`);
			settled.digests.set(at, f[3]);
		}
	}
	if (lowerOracleOn()) tables.declRows = settled;
}

function checkDeclRow(w: WriteEffects, sym: Symbol, decl: Node | null): void {
	const rows = w.tables.declRows;
	if (rows == null || !w.tables.routineDecls.decls.has(sym)) return;
	const key = lowerSymKey(sym);
	const kind = decl!.kind as number;
	const fromRows = rows.digests.get(`${bodyUnit(w, sym)}\t${kind}\t${key}`) ?? "absent";
	const trees = lowerNodeDigest(decl);
	if (fromRows != trees) throw new Error(`internal: decl rows settle '${key}' as ${fromRows}, its trees as ${trees}`);
}

function unitOf(w: WriteEffects, s: WriteSummary): string {
	if (s.kind == SummaryKind.Hooks) return s.hooksUnit;
	return s.sym != null ? (w.tables.routineDecls.routineUnits.get(s.sym!) ?? w.unit) : w.unit;
}

function reloadsApart(w: WriteEffects, caller: WriteSummary, callee: WriteSummary): boolean {
	return callee.sym != null && symReloadsApart(w, caller, callee.sym!);
}

function symReloadsApart(w: WriteEffects, caller: WriteSummary, sym: Symbol): boolean {
	if (w.tables.reloadableUnits.length == 0) return false;
	const unit = bodyUnit(w, sym);
	return w.tables.reloadableUnits.includes(unit) && unit != unitOf(w, caller);
}

function publishedFacts(w: WriteEffects, asker: string, sym: Symbol): UnitFacts | null {
	const owner = w.tables.routineDecls.routineUnits.get(sym);
	const view = w.tables.factViews.get(asker);
	if (owner == null || view == null || !view.has(owner)) return null;
	const facts = w.tables.published.get(owner);
	if (facts == null) throw new Error(`internal: unit ${asker} reads the facts of '${sym.name}' in ${owner}, whose analysis has not run in this build`);
	return facts;
}

function unpublished(sym: Symbol, fact: string): Error {
	return new Error(`internal: the facts ${sym.modulePath} published hold no ${fact} of '${sym.name}'`);
}

function publishedSummary(w: WriteEffects, caller: WriteSummary, kind: SummaryKind, sym: Symbol): WriteSummary | null {
	const facts = publishedFacts(w, unitOf(w, caller), sym);
	if (facts == null) return null;
	const found = kind == SummaryKind.Construction ? facts.constructions.get(sym) : facts.summaries.get(sym);
	if (found == null) throw unpublished(sym, "write summary");
	return found;
}

function finishedCopy(w: WriteEffects, s: WriteSummary, params: Symbol[] | null): WriteSummary {
	const c = newSummary(s.kind, s.sym, []);
	c.unknown = s.unknown;
	c.callsOpenValue = s.callsOpenValue;
	c.refParamWrites = s.refParamWrites;
	c.refParamElementWrites = s.refParamElementWrites;
	c.returnsFresh = s.returnsFresh;
	for (const slot of s.slots) addSlot(c, slot);
	for (const p of s.paramCalls) c.paramCalls.push(p);
	for (const t of s.edgeReads) c.edgeReads.push(t);
	c.refTargets = (params ?? []).map((p: Symbol): Type | null => p.symbolType != null ? p.symbolType!.typeReturn : null);
	c.index = 0;
	c.low = 0;
	c.done = true;
	if (lowerReadsOn()) _summaryDigests.set(c, summaryDigest(w, s));
	return c;
}

function apartBody(w: WriteEffects, sym: Symbol): boolean {
	if (w.tables.reloadableUnits.length == 0) return false;
	const unit = bodyUnit(w, sym);
	return unit != w.unit && w.tables.reloadableUnits.includes(unit);
}

function notLoweredYet(w: WriteEffects, s: WriteSummary): boolean {
	if (!w.tables.unloweredWritesAnything || s.sym == null) return false;
	const decls = w.tables.routineDecls;
	const absent = !decls.decls.has(s.sym!) && !decls.unitRoutines.has(s.sym!.modulePath);
	if (lowerReadsOn()) recordLowerRead(s.sym!.modulePath, "lowered", s.sym!.modulePath, absent ? "absent" : "present");
	return absent;
}

function newSummary(kind: SummaryKind, sym: Symbol | null, hooks: Symbol[]): WriteSummary {
	return {
		kind, sym, literal: null, hooks, hooksUnit: "", slots: [], slotSet: new HashSet<string>(), refParamWrites: 0, refParamElementWrites: 0, returnsFresh: false, fresh: null, unknown: false, paramCalls: [], paramsAssigned: new HashSet<Symbol>(), edgeReads: [], callsOpenValue: false, refTargets: null,
		edges: [], forwards: [], linked: new HashSet<Cursor<WriteSummary>>(), reads: new HashSet<string>(), index: -1, low: -1, onStack: false, done: false,
	};
}

function addSlot(s: WriteSummary, slot: string): boolean {
	if (s.slotSet.has(slot)) return false;
	s.slotSet.add(slot);
	s.slots.push(slot);
	return true;
}

function markUnknown(s: WriteSummary): boolean {
	if (s.unknown) return false;
	s.unknown = true;
	return true;
}

function addEdgeRead(s: WriteSummary, t: Type): boolean {
	if (s.edgeReads.includes(t)) return false;
	s.edgeReads.push(t);
	return true;
}

function unpackDecl(decl: Node | null): Node | null {
	if (decl != null && decl.kind == NodeKind.DecoratedDecl) return (decl.data as DecoratedDeclData).decoratedNode;
	return decl;
}

function routineBody(decl: Node | null): Node | null {
	if (decl != null && decl.kind == NodeKind.FunctionDecl && routineFlagSet((decl.data as FunctionDeclData).fnFlags).has(RoutineFlag.Extern)) return null;
	return declaredBody(decl);
}

function routineDecl(w: WriteEffects, sym: Symbol): Node | null {
	if (apartBody(w, sym)) throw new Error(`internal: unit ${w.unit} read the body of ${sym.name} in unit ${bodyUnit(w, sym)}`);
	readBodyOf(w, bodyUnit(w, sym));
	const decl = w.tables.routineDecls.decls.get(sym) ?? unpackDecl(sym.declNode);
	if (lowerReadsOn()) recordLowerRead(bodyUnit(w, sym), "writeBody", lowerSymKey(sym), lowerNodeDigest(decl));
	checkDeclRow(w, sym, decl);
	return decl;
}

function bodyUnit(w: WriteEffects, sym: Symbol): string {
	return w.tables.routineDecls.routineUnits.get(sym) ?? sym.modulePath;
}

function readBodyOf(w: WriteEffects, unit: string): void {
	if (unit != w.unit) recordDeclRead(unit);
}

function readBodies(w: WriteEffects, s: WriteSummary): void {
	for (const unit of s.reads) readBodyOf(w, unit);
}

function outsideClosure(w: WriteEffects, s: WriteSummary, override: Symbol): boolean {
	const viewer = unitOf(w, s);
	const closure = w.tables.unitClosures.get(viewer);
	if (closure == null) return false;
	const unit = bodyUnit(w, override);
	return unit != viewer && !closure.has(unit);
}

function summaryDecl(w: WriteEffects, s: WriteSummary): Node | null {
	return s.kind == SummaryKind.Closure ? s.literal : routineDecl(w, s.sym!);
}

function isModuleState(sym: Symbol): boolean {
	return hasFlag(sym, SymbolFlag.Global) || hasFlag(sym, SymbolFlag.StaticLocal);
}

function globalSlot(sym: Symbol): string {
	return `G:${sym.modulePath}|${sym.name}|${sym.disamb}`;
}

// A `ref` parameter's root names the type it points at, so a write elsewhere ends a borrow through it only
// when the written slot could hold that place.
function rootSlot(w: WriteEffects, sym: Symbol): string | null {
	if (isModuleState(sym)) return globalSlot(sym);
	return sym.symbolType != null && sym.symbolType.kind == TypeKind.Var ? heldSlot(w, REF_PARAM_ROOT_SLOT, sym.symbolType) : null;
}

// Seen from a call or an assignment inside the routine, a write through its `ref` parameter lands where
// that parameter points, which any other `ref` parameter, module variable or held object may also reach.
function writesThroughRef(w: WriteEffects, target: Type | null): boolean {
	return !freesNothing(w, target) || isValueStruct(target);
}

function fieldSlot(property: string): string {
	return "F:" + property;
}

// A field or element slot names the type of the object that holds it, because a location can be
// part of another only when its holder's type can be the other's: the same type, a class and its
// ancestor, or arrays whose elements can be. A holder of unknown or generic type keeps the bare
// slot, which every write to that field or element may hit.
const HOLDER_MARK = "@";

export function holderType(t: Type | null): Type | null {
	let cur = t;
	for (let depth = 0; cur != null && depth < 16; depth += 1) {
		if ((cur.kind == TypeKind.Ref || cur.kind == TypeKind.Var || cur.kind == TypeKind.Sink || cur.kind == TypeKind.Lent
				|| cur.kind == TypeKind.Alias || cur.kind == TypeKind.Distinct) && cur.typeReturn != null) {
			cur = cur.typeReturn;
			continue;
		}
		if (isReadonlyView(cur)) {
			cur = withoutReadonlyView(cur);
			continue;
		}
		if (cur.kind == TypeKind.GenericInstance) {
			if (cur.typeReturn == null && !isAwaitable(cur)) {
				const decl = genericParamsOf(cur);
				if (decl != "") instantiateGenericBody(cur, decl);
				if (cur.typeReturn == null) throw new Error(`internal: holderType: generic instance '${typeDisplayName(cur)}' has no body`);
			}
			const next = cur.typeReturn ?? cur.typeExtra;
			if (next != null) {
				cur = next;
				continue;
			}
		}
		return cur.kind == TypeKind.Struct || cur.kind == TypeKind.Array ? cur : null;
	}
	return null;
}

function heldSlot(w: WriteEffects, slot: string, holder: Type | null): string {
	const t = holderType(holder);
	if (t == null) return slot;
	const known = w.tables.slotHolderIds.get(t);
	if (known != null) return slot + HOLDER_MARK + known;
	const id = w.tables.slotHolders.length as int32;
	w.tables.slotHolders.push(t);
	w.tables.slotHolderIds.set(t, id);
	return slot + HOLDER_MARK + id;
}

function isSizedArrayValue(t: Type | null): boolean {
	let at = t;
	while (at != null && (at.kind == TypeKind.Var || at.kind == TypeKind.Alias || at.kind == TypeKind.Distinct) && at.typeReturn != null) at = at.typeReturn;
	if (at != null && isReadonlyView(at)) at = withoutReadonlyView(at);
	return at != null && at.kind == TypeKind.SizedArray;
}

function isValueStruct(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Struct && !isClassType(t);
}

// A value array is held inline by what holds it, as a value struct's fields are, so a view of its holder reads
// its elements and a store into one changes that view even when it frees nothing.
function isValueArray(t: Type | null): boolean {
	let at = t;
	while (at != null && (at.kind == TypeKind.Var || at.kind == TypeKind.Ptr || at.kind == TypeKind.Alias || at.kind == TypeKind.Distinct) && at.typeReturn != null) at = at.typeReturn;
	return at != null && (at.kind == TypeKind.Array || at.kind == TypeKind.SizedArray);
}

// A view of a value struct reads every field it holds, so a write to any field of it, scalar or not,
// changes what the view shows. A struct argument is such a view on every backend; a struct local is one
// only where the backend makes structs counted cells (valueCells).
export function valueFieldSlots(w: WriteEffects, t: Type | null, out: string[]): void {
	if (!w.tables.valueCells) return;
	valueFieldSlotsAt(w, holderType(t), out, 0);
}

function valueFieldSlotsAt(w: WriteEffects, holder: Type | null, out: string[], depth: int32): void {
	if (!isValueStruct(holder) || depth > 4) return;
	for (let i = 0; i < holder!.typeNames.length && i < holder!.typeChildren.length; i += 1) {
		const field = holder!.typeChildren[i];
		out.push(heldSlot(w, fieldSlot(holder!.typeNames[i]), holder));
		if (isValueArray(field)) {
			out.push(heldSlot(w, ELEMENT_SLOT + "<V:" + fieldSlot(holder!.typeNames[i]) + ">", field));
			valueFieldSlotsAt(w, holderType(arrayElementType(field)), out, depth + 1);
		} else {
			valueFieldSlotsAt(w, holderType(field), out, depth + 1);
		}
	}
}

function bareSlot(slot: string): string {
	const at = slot.indexOf(HOLDER_MARK);
	return at < 0 ? slot : slot.slice(0, at);
}

function slotHolder(w: WriteEffects, slot: string): Type | null {
	const at = slot.indexOf(HOLDER_MARK);
	return at < 0 ? null : w.tables.slotHolders[parseInt(slot.slice(at + 1)) as int32];
}

function mayBePartOf(w: WriteEffects, a: Type | null, b: Type | null, depth: int32): boolean {
	if (a == null || b == null || a === b || depth > 8) return true;
	if (a.kind == TypeKind.Array && b.kind == TypeKind.Array) return elementsMayAlias(w, a.typeReturn, b.typeReturn, depth + 1);
	if (a.kind == TypeKind.Struct && b.kind == TypeKind.Struct) {
		if (isClassType(a) && isClassType(b)) return a.sym === b.sym || sameType(a, b) || classDistance(a, b) >= 0 || classDistance(b, a) >= 0;
		return mayHoldEither(w, a, b);
	}
	return false;
}

// A structural holder can be an object of the other type exactly when one is assignable to the
// other; a class that is extended may hide a subclass that is, and an open type may be anything.
// Two declared types share a place when they are the same type or one was given to a slot the other reaches.
function mayHoldEither(w: WriteEffects, a: Type, b: Type): boolean {
	if (isExtendedClass(a) || isExtendedClass(b) || a.typeFlags.has(TypeFlag.HasGenericParam) || b.typeFlags.has(TypeFlag.HasGenericParam)) return true;
	if (sharesHeld(w, a, b)) return true;
	if (isStructType(a) && isStructType(b)) return sameType(a, b);
	enterSpeculation();
	defer leaveSpeculation();
	return isAssignable(a, b) || isAssignable(b, a);
}

function heldClosure(w: WriteEffects, t: Type): Type[] {
	const known = w.tables.heldMemo.get(t);
	if (known != null) return known;
	const out: Type[] = [t];
	for (let i = 0; i < out.length; i += 1) {
		for (const held of heldBeyond(out[i])) {
			if (!out.includes(held)) out.push(held);
		}
	}
	w.tables.heldMemo.set(t, out);
	return out;
}

function sharesHeld(w: WriteEffects, a: Type, b: Type): boolean {
	if (!opensToHeld(a) && !opensToHeld(b)) return false;
	const givenToA = heldClosure(w, a);
	const givenToB = heldClosure(w, b);
	if (givenToA.length == 1 && givenToB.length == 1) return false;
	for (const x of givenToA) {
		for (const y of givenToB) {
			if (x === a && y === b) continue;
			if (x === y || sameType(x, y)) return true;
			if (isClassType(x) && isClassType(y) && (classDistance(x, y) >= 0 || classDistance(y, x) >= 0)) return true;
		}
	}
	return false;
}

function isExtendedClass(t: Type): boolean {
	return isClassType(t) && isOpenClass(t);
}

function isClassType(t: Type): boolean {
	return t.sym != null && t.sym.symbolKind == SymbolKind.Class;
}

function elementsMayAlias(w: WriteEffects, a: Type | null, b: Type | null, depth: int32): boolean {
	if (a == null || b == null || a === b || depth > 8) return true;
	if (a.kind == TypeKind.Cursor || b.kind == TypeKind.Cursor) return a.kind == b.kind && elementsMayAlias(w, a.typeReturn, b.typeReturn, depth + 1);
	if (a.kind == TypeKind.Union || b.kind == TypeKind.Union) {
		const union = a.kind == TypeKind.Union ? a : b;
		const other = a.kind == TypeKind.Union ? b : a;
		if (union.typeChildren.length == 0) return true;
		for (const member of union.typeChildren) {
			if (member == null || elementsMayAlias(w, member, other, depth + 1)) return true;
		}
		return false;
	}
	const ha = holderType(a);
	const hb = holderType(b);
	if (ha != null && hb != null) return mayBePartOf(w, ha, hb, depth);
	if (ha != null || hb != null) return isOpenType(ha != null ? b : a);
	return isOpenType(a) || isOpenType(b) || sameType(a, b);
}

function isOpenType(t: Type): boolean {
	return t.kind == TypeKind.GenericParam || t.kind == TypeKind.GenericInstance || t.kind == TypeKind.Unknown || t.kind == TypeKind.Inferred
		|| t.kind == TypeKind.Union || t.kind == TypeKind.TypeReference || t.kind == TypeKind.Error;
}

export function canAlias(w: WriteEffects, arg: Type | null, ret: Type | null): boolean {
	if (arg == null || ret == null) return true;
	let byRet = new HashMap<Type, int32>();
	const known = w.aliasMemo.get(arg);
	if (known != null) byRet = known;
	else w.aliasMemo.set(arg, byRet);
	const hit = byRet.get(ret);
	if (hit != null) return hit == 1;
	const result = canAliasIn(w, arg, ret, new HashSet<Type>(), false);
	byRet.set(ret, result ? 1 : 0);
	return result;
}

export function canOwn(w: WriteEffects, arg: Type | null, ret: Type | null): boolean {
	if (arg == null || ret == null) return true;
	if (arg.kind == TypeKind.Union) return arg.typeChildren.some((member: Type): boolean => member.kind != TypeKind.Null && canOwn(w, member, ret));
	let byRet = new HashMap<Type, int32>();
	const known = w.tables.ownMemo.get(arg);
	if (known != null) byRet = known;
	else w.tables.ownMemo.set(arg, byRet);
	const hit = byRet.get(ret);
	if (hit != null) return hit == 1;
	const result = canAliasIn(w, arg, ret, new HashSet<Type>(), true);
	byRet.set(ret, result ? 1 : 0);
	return result;
}

function canAliasIn(w: WriteEffects, arg: Type | null, ret: Type | null, seen: HashSet<Type>, owning: boolean): boolean {
	if (arg == null || ret == null) return true;
	if (seen.has(ret)) return false;
	seen.add(ret);
	if (ret.kind == TypeKind.Ptr || (owning && (isUnownedRef(ret) || ret.kind == TypeKind.Cursor))) return false;
	const a = holderType(arg);
	if (a == null) return containsPointer(arg, 0);
	const r = holderType(ret);
	if (r != null && mayBePartOf(w, a, r, 0)) return true;
	const t = r ?? ret;
	match (t.kind) {
		TypeKind.Struct => {
			if (isExtendedClass(t) || t.typeFlags.has(TypeFlag.HasGenericParam)) return true;
			for (const field of t.typeChildren) {
				if (canAliasIn(w, arg, field, seen, owning)) return true;
			}
			return t.typeExtra != null && canAliasIn(w, arg, t.typeExtra, seen, owning);
		},
		TypeKind.Array | TypeKind.SizedArray | TypeKind.Span | TypeKind.Borrow | TypeKind.Cursor => { return canAliasIn(w, arg, t.typeReturn, seen, owning); },
		TypeKind.Union | TypeKind.Tuple => {
			for (const member of t.typeChildren) {
				if (canAliasIn(w, arg, member, seen, owning)) return true;
			}
			return false;
		},
		TypeKind.GenericInstance => { return t.typeReturn == null || canAliasIn(w, arg, t.typeReturn, seen, owning); },
		TypeKind.Function | TypeKind.GenericParam | TypeKind.Unknown | TypeKind.Inferred | TypeKind.TypeReference | TypeKind.Error => { return true; },
		_ => { return false; },
	};
}

function slotMayHit(w: WriteEffects, write: string, read: string): boolean {
	const meet = isAppendSlot(write) && isAppendSlot(read) ? appendsMayMeet(bareSlot(write), bareSlot(read))
		: isElementSlot(write) && isElementSlot(read) ? elementsMayMeet(bareSlot(write), bareSlot(read)) : bareSlot(write) == bareSlot(read);
	if (!meet) return false;
	const writtenHolder = slotHolder(w, write);
	const readHolder = slotHolder(w, read);
	return writtenHolder == null || readHolder == null || mayBePartOf(w, writtenHolder, readHolder, 0);
}

// An append slot names the array it grows when the array's kind is known: "+E<S>" a shared array, "+E<V:G:…>"
// or "+E<V:F:…>" a value array held by a module variable or a field, "+E<V>" a value array reached otherwise.
// A value array's buffer belongs to the one place that holds it, so appends to two named places, or to a
// value array and a shared one, never move the same buffer; a bare "+E" may be any of them.
function withoutAddress(t: Type | null): Type | null {
	let cur = t;
	while (cur != null && (cur.kind == TypeKind.Var || cur.kind == TypeKind.Ptr) && cur.typeReturn != null) cur = cur.typeReturn;
	return cur;
}

function isSharedArray(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn!.kind == TypeKind.Array;
}

function derefsSharedArray(base: Node): boolean {
	let e = skipConvDfa(base);
	while (e.kind == NodeKind.HiddenAddr) e = skipConvDfa((e.data as HiddenDerefData).expr);
	return e.kind == NodeKind.HiddenDeref && isSharedArray(withoutAddress((e.data as HiddenDerefData).expr.nodeType));
}

function appendSlot(w: WriteEffects, base: Node): string {
	let e = skipConvDfa(base);
	while (e.kind == NodeKind.HiddenAddr) e = skipConvDfa((e.data as HiddenDerefData).expr);
	const t = withoutAddress(e.nodeType);
	if (t == null || t.typeFlags.has(TypeFlag.HasGenericParam)) return heldSlot(w, APPEND_SLOT, base.nodeType);
	const derefsShared = derefsSharedArray(e);
	if (isSharedArray(t) || (t.kind == TypeKind.Array && derefsShared)) return heldSlot(w, APPEND_SLOT + "<S>", base.nodeType);
	if (t.kind != TypeKind.Array || e.kind == NodeKind.HiddenDeref) return heldSlot(w, APPEND_SLOT, base.nodeType);
	return heldSlot(w, APPEND_SLOT + "<V" + valueArrayPlace(base) + ">", base.nodeType);
}

// The place a value array lives in, as an append or element slot names it: ":G:…" a module variable, ":F:…" the
// field holding it, "" a place known otherwise.
function valueArrayPlace(base: Node): string {
	const place = baseLocal(base);
	let at = "";
	if (place.kind == NodeKind.Identifier && place.resolvedSym != null && isModuleState(place.resolvedSym!)) at = ":" + globalSlot(place.resolvedSym!);
	else if (place.kind == NodeKind.MemberExpr) at = ":" + fieldSlot((place.data as MemberExprData).property);
	return at.split(HOLDER_MARK).join("%");
}

// An element store into a value array held by a module variable or a field names that place, "E<V:…>", because
// the buffer belongs to that one place: a view of a struct reads its own value arrays' elements by field name, and
// a store into another place's array never reaches them. A plain "E" read, as a path or a borrow makes, meets both.
function elementSlotAt(w: WriteEffects, base: Node, array: Type | null): string {
	const at = isValueArray(array) ? valueArrayPlace(base) : "";
	return heldSlot(w, at == "" ? ELEMENT_SLOT : ELEMENT_SLOT + "<V" + at + ">", array);
}

function isElementSlot(slot: string): boolean {
	const bare = bareSlot(slot);
	return bare == ELEMENT_SLOT || bare.startsWith(ELEMENT_SLOT + "<");
}

function elementsMayMeet(a: string, b: string): boolean {
	return a == ELEMENT_SLOT || b == ELEMENT_SLOT || a == b;
}

function isAppendSlot(slot: string): boolean {
	return slot.startsWith(APPEND_SLOT);
}

function appendsMayMeet(a: string, b: string): boolean {
	if (a == APPEND_SLOT || b == APPEND_SLOT) return true;
	const kindA = a.slice(APPEND_SLOT.length + 1, APPEND_SLOT.length + 2);
	const kindB = b.slice(APPEND_SLOT.length + 1, APPEND_SLOT.length + 2);
	if (kindA != kindB) return false;
	const placeA = a.slice(APPEND_SLOT.length + 2, a.length - 1);
	const placeB = b.slice(APPEND_SLOT.length + 2, b.length - 1);
	return placeA == "" || placeB == "" || placeA == placeB;
}

function paramIndex(params: Symbol[] | null, sym: Symbol): int32 {
	if (params == null) return -1;
	for (let i = 0; i < params.length; i += 1) {
		if (params[i] === sym) return i as int32;
	}
	return -1;
}

function writeChildren(w: WriteEffects, s: WriteSummary, t: Node, params: Symbol[] | null, inCtor: boolean, fresh: HashSet<Symbol> | null): boolean {
	let changed = false;
	forEachChild(t, (child: Node): void => { if (writeTarget(w, s, child, params, inCtor, fresh)) changed = true; });
	return changed;
}

// jsVarParamLower passes a `ref` to `object.field` as `[object, "field"]` with `object` untyped; a write
// through it writes that field, as on C, not the variable naming the object.
function jsFieldPairName(n: Node): string | null {
	const elements = (n.data as ArrayLiteralData).elements;
	if (elements.length != 2 || elements[0] == null || elements[1] == null || elements[0]!.nodeType != null) return null;
	const key = skipConvDfa(elements[1]!);
	return key.kind == NodeKind.StringLiteral ? (key.data as StringLiteralData).value : null;
}

function jsPairObjectType(object: Node): Type | null {
	const t = baseLocal(jsCellPlace(object) ?? object);
	if (t.kind != NodeKind.Identifier) return t.nodeType;
	const sym = t.resolvedSym;
	return sym != null && !hasFlag(sym!, SymbolFlag.JsCell) ? sym!.symbolType : null;
}

function writeTarget(w: WriteEffects, s: WriteSummary, target: Node | null, params: Symbol[] | null, inCtor: boolean, fresh: HashSet<Symbol> | null): boolean {
	if (target == null) return false;
	const t = skipConvDfa(target);
	match (t.kind) {
		NodeKind.Identifier => {
			const sym = t.resolvedSym;
			if (sym == null) return false;
			if (isModuleState(sym)) {
				const slot = declareGlobal(w, sym);
				noteGlobal(w, sym, slot, freesNothingSlot(w, sym));
				return addSlot(s, slot);
			}
			const k = paramIndex(params, sym);
			if (sym.symbolType == null || sym.symbolType.kind != TypeKind.Var) return false;
			if (k < 0) return params == null && writesThroughRef(w, sym.symbolType!.typeReturn) && addSlot(s, REF_PARAM_ROOT_SLOT);
			if (k >= 31) return markUnknown(s);
			if ((s.refParamWrites & (1 << k)) != 0) return false;
			s.refParamWrites = s.refParamWrites | (1 << k);
			return true;
		},
		NodeKind.MemberExpr => {
			const md = t.data as MemberExprData;
			if ((inCtor && isThis(md.object)) || freshBase(md.object, fresh)) return false;
			const field = (!freesNothing(w, t.nodeType) || isValueStruct(holderType(md.object.nodeType))) && addSlot(s, heldSlot(w, fieldSlot(md.property), md.object.nodeType));
			const elements = md.property == "length" && addSlot(s, heldSlot(w, ELEMENT_SLOT, md.object.nodeType));
			const resized = md.property == "length" && resizeThroughRef(w, s, md.object, params);
			const shrunkOrGrown = md.property == "length" && w.tables.jsArrayResizes && addSlot(s, appendSlot(w, md.object));
			return field || elements || resized || shrunkOrGrown;
		},
		NodeKind.ArrayAccess => {
			const cell = jsCellPlace(t);
			if (cell != null) return writeTarget(w, s, cell, params, inCtor, fresh);
			const array = (t.data as ArrayAccessData).array;
			const through = refParamAt(array, params);
			if (through >= 0) return elementWriteThrough(w, s, params, through, t.nodeType);
			return !freshBase(array, fresh) && !ownsItsElements(array, params) && (!freesNothing(w, t.nodeType) || isValueArray(array.nodeType)) && addSlot(s, elementSlotAt(w, array, array.nodeType));
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => { return writeTarget(w, s, (t.data as HiddenDerefData).expr, params, inCtor, fresh); },
		NodeKind.ArrayLiteral => {
			const field = jsFieldPairName(t);
			if (field == null) return writeChildren(w, s, t, params, inCtor, fresh);
			const object = (t.data as ArrayLiteralData).elements[0]!;
			if ((inCtor && isThis(object)) || freshBase(object, fresh)) return false;
			return addSlot(s, heldSlot(w, fieldSlot(field), jsPairObjectType(object)));
		},
		_ => {
			let changed = isGeneratedProc(t.resolvedSym) && loweredElementWrite(w, s, t, params);
			forEachChild(t, (child: Node): void => { if (writeTarget(w, s, child, params, inCtor, fresh)) changed = true; });
			return changed;
		},
	};
}

const LOWERED_ELEMENT_READS: readonly string[] = ["msArrayAccess", "msArrayAccessUnchecked", "msRefArrayAccess", "msRefArrayAccessUnchecked", "msSizedArrayAccess",
	"msSizedArrayAccessUnchecked", "msSpanAccess", "msSpanAccessUnchecked", "msNumberArrayAccess", "msStringArrayAccess", "msUint8ArrayAccess"];
const LOWERED_INLINE_READS: readonly string[] = ["msVariantAccess", "msVariantAccessVal", "msVariantObject", "msVariantObjectVal", "msMaybeVariantObject", "msMaybeAccess", "msMaybeAccessVal", "msMaybeGet", "msUnionRead", "msUnionReadMaybe"];

function loweredAccessStep(call: Node): string | null {
	const sym = call.resolvedSym;
	if (sym == null || (call.data as CallExprData).arguments.length == 0) return null;
	if (!isGeneratedProc(sym) && !hasFlag(sym, SymbolFlag.CompilerProc)) return null;
	if (LOWERED_ELEMENT_READS.includes(sym.name)) return ELEMENT_SLOT;
	return LOWERED_INLINE_READS.includes(sym.name) ? "" : null;
}

function loweredElementWrite(w: WriteEffects, s: WriteSummary, access: Node, params: Symbol[] | null): boolean {
	const args = access.kind == NodeKind.CallExpr ? (access.data as CallExprData).arguments : [];
	if (args.length == 0) return addSlot(s, ELEMENT_SLOT);
	const through = refParamAt(args[0], params);
	if (through >= 0) return elementWriteThrough(w, s, params, through, access.nodeType);
	if (ownsItsElements(args[0], params)) return false;
	const cell = isCellProc(access.resolvedSym);
	const container = cell ? cellContainerType(args[0]) : args[0].nodeType;
	const element = cell ? (container != null ? container.typeReturn : null) : access.nodeType;
	return (!freesNothing(w, element) || isValueArray(container)) && addSlot(s, elementSlotAt(w, args[0], container));
}

// jsVarParamLower passes a `ref` to an element of an array or span as a call that returns the element's cell: the
// call itself writes nothing, and its own type is not the element's, so the container's is read instead.
function isCellProc(sym: Symbol | null): boolean {
	return isRuntimeProcSym(sym, "msSpanCell") || isRuntimeProcSym(sym, "msArrayCell");
}

// The cell call is typed `unknown`, which reads as a function value passed along, though it is only a pair.
function isCellCall(n: Node): boolean {
	const t = skipConvDfa(n);
	return t.kind == NodeKind.CallExpr && isCellProc(t.resolvedSym);
}

function cellContainerType(arg: Node): Type | null {
	const t = arg.nodeType ?? (arg.kind == NodeKind.Identifier && arg.resolvedSym != null ? arg.resolvedSym!.symbolType : null);
	return t == null ? null : skipModifier(t);
}

function isRoutineSym(sym: Symbol | null): boolean {
	return sym != null && (sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Method);
}

function mayBeFunctionValue(t: Type | null): boolean {
	return t != null && (t.kind == TypeKind.Function || t.kind == TypeKind.Unknown || t.kind == TypeKind.GenericParam);
}

function passesFunctionValue(call: Node): boolean {
	for (const a of (call.data as CallExprData).arguments) {
		if (a != null && mayBeFunctionValue(a.nodeType) && !isCellCall(a)) return true;
	}
	return false;
}

function hasKnownSignature(sym: Symbol): boolean {
	const t = sym.symbolType;
	return t != null && t.kind == TypeKind.Function;
}

function isGeneratedProc(sym: Symbol | null): boolean {
	return sym != null && sym.symbolType == null && sym.declNode == null && hasFlag(sym, SymbolFlag.ImportC);
}

function runsNativeOnC(w: WriteEffects, sym: Symbol): boolean {
	if (apartBody(w, sym)) return hasFlag(sym, SymbolFlag.ImportC) || routineBody(unpackDecl(sym.declNode)) == null;
	return hasFlag(sym, SymbolFlag.ImportC) || routineBody(routineDecl(w, sym)) == null;
}

function elementWrite(w: WriteEffects, s: WriteSummary, base: Node, stores: Node[] | null): void {
	if (freesNothing(w, arrayElementType(base.nodeType)) && !isValueArray(base.nodeType)) return;
	if (stores != null) stores.push(base);
	else addSlot(s, elementSlotAt(w, base, base.nodeType));
}

function appendWrite(w: WriteEffects, s: WriteSummary, base: Node, appends: Node[] | null): void {
	if (appends != null) appends.push(base);
	else addSlot(s, appendSlot(w, base));
}

function isAppend(name: string): boolean {
	return name == "push" || name == "unshift" || name == "append";
}

// A slot whose value needs no cleanup frees nothing when it is overwritten or removed.
function freesNothing(w: WriteEffects, t: Type | null): boolean {
	if (t == null || t.typeFlags.has(TypeFlag.HasGenericParam)) return false;
	if (t.kind == TypeKind.GenericParam || t.kind == TypeKind.Unknown || t.kind == TypeKind.Inferred || t.kind == TypeKind.TypeReference || t.kind == TypeKind.Error) return false;
	return !w.rcOf(t).needsCleanup;
}

// A slot list read through an element's address: the borrow also reads what an append moves.
export function addressSlots(slots: string[]): string[] {
	const out: string[] = [];
	for (const slot of slots) {
		out.push(slot);
		if (bareSlot(slot) == ELEMENT_SLOT) out.push(APPEND_SLOT + slot.slice(ELEMENT_SLOT.length));
	}
	return out;
}

function arrayElementType(t: Type | null): Type | null {
	let at = t;
	while (at != null && (at.kind == TypeKind.Var || at.kind == TypeKind.Ref || at.kind == TypeKind.Ptr) && at.typeReturn != null) at = at.typeReturn;
	return at != null && at.kind == TypeKind.Array ? at.typeReturn : null;
}

function nativeEffect(w: WriteEffects, s: WriteSummary, call: Node, sym: Symbol, stores: Node[] | null, appends: Node[] | null, argsLinked: boolean): void {
	if (isGeneratedProc(sym)) {
		if (!argsLinked && passesFunctionValue(call)) markUnknown(s);
		return;
	}
	const recv = receiverOf(call);
	const args = (call.data as CallExprData).arguments;
	if (recv != null && hasFlag(sym, SymbolFlag.ImportC) && isArrayStorage(recv.nodeType)) {
		resizeWrite(w, s, call, recv, stores, appends);
	}
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] == null || !isArrayStorage(args[i].nodeType)) continue;
		if (i == 0) resizeWrite(w, s, call, args[i], stores, appends);
		else elementWrite(w, s, args[i], stores);
	}
	if (recv != null && !hasFlag(sym, SymbolFlag.ImportC)) {
		const name = sym.name;
		if (isAppend(name) && isArrayStorage(recv.nodeType)) appendWrite(w, s, recv, appends);
		else if (isMutatingArrayMethod(name) || name == "set" || name == "delete" || name == "clear" || name == "add") elementWrite(w, s, recv, stores);
		return;
	}
	if (sym.symbolKind == SymbolKind.Method && !hasFlag(sym, SymbolFlag.NativeMethod)) {
		markUnknown(s);
		return;
	}
	if (!hasKnownSignature(sym) || (!argsLinked && passesFunctionValue(call))) markUnknown(s);
}

// A lifecycle op the analyzer inserted writes its first argument: the destination of a copy
// or a sink, the value a destroy frees or a move leaves empty.
function isLifecycleOp(w: WriteEffects, call: Node): boolean {
	const sym = call.resolvedSym;
	if (sym == null) return false;
	if (hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.DestroyOp) || hasFlag(sym, SymbolFlag.WasMovedOp)) return true;
	const args = (call.data as CallExprData).arguments;
	if (args.length == 0 || args[0] == null) return false;
	const dest = args[0].kind == NodeKind.HiddenAddr ? (args[0].data as HiddenDerefData).expr : args[0];
	const rc = w.rcOf(dest.nodeType);
	return sym === rc.sinkFn || sym === rc.copyFn;
}

function constructionsOf(w: WriteEffects, n: Node): WriteSummary[] {
	const out: WriteSummary[] = [];
	const cls = (n.data as NewExprData).newCallee.resolvedSym;
	if (cls != null && cls.symbolKind == SymbolKind.Class) out.push(constructionSummary(w, cls));
	const init = n.resolvedSym;
	if (init != null && hasFlag(init, SymbolFlag.ClassInit)) out.push(routineSummary(w, init));
	return out;
}

// A call through a function a lifted closure captured from its frame's parameter: the one store into
// that environment field is the parameter itself, so the callee is the function each caller of the
// frame passes, whose writes those callers already count.
function capturedParamCalled(w: WriteEffects, s: WriteSummary, callee: Node): Symbol | null {
	const t = skipConvDfa(callee);
	if (t.kind != NodeKind.MemberExpr) return null;
	const md = t.data as MemberExprData;
	const env = holderType(md.object.nodeType);
	if (env == null || env.sym == null || !hasFlag(env.sym, SymbolFlag.ClosureEnv)) return null;
	const stores = envStoresOf(w, unitOf(w, s), env).get(md.property);
	if (stores == null || stores.length != 1) return null;
	const stored = skipConvDfa(stores[0].kind == NodeKind.MoveExpr ? (stores[0].data as MoveExprData).moveArg : stores[0]);
	const sym = stored.kind == NodeKind.Identifier ? stored.resolvedSym : null;
	if (sym == null || sym.symbolKind != SymbolKind.Parameter || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return null;
	return sym;
}

function envStoresOf(w: WriteEffects, unit: string, env: Type): HashMap<string, Node[]> {
	let byEnv = w.tables.envStores.get(unit);
	if (byEnv == null) {
		const found = new HashMap<Type, HashMap<string, Node[]>>();
		byEnv = found;
		const note = (envType: Type | null, field: string, value: Node): void => {
			const held = holderType(envType);
			if (held == null || held.sym == null || !hasFlag(held.sym, SymbolFlag.ClosureEnv)) return;
			let fields = found.get(held);
			if (fields == null) {
				fields = new HashMap<string, Node[]>();
				found.set(held, fields);
			}
			const values = fields.get(field);
			if (values == null) fields.set(field, [value]);
			else values.push(value);
		};
		const scan = (n: Node): void => {
			if (n.kind == NodeKind.BinaryExpr) {
				const bd = n.data as BinaryExprData;
				const left = skipConvDfa(bd.left);
				if (isAssignOp(bd.operator) && left.kind == NodeKind.MemberExpr) {
					const md = left.data as MemberExprData;
					note(md.object.nodeType, md.property, bd.operator == "=" ? bd.right : n);
				}
			} else if (n.kind == NodeKind.ObjectLiteral) {
				const od = n.data as ObjectLiteralData;
				for (let i = 0; i < od.keys.length; i += 1) note(n.nodeType, od.keys[i], od.properties[i]);
			}
			forEachChild(n, scan);
		};
		for (const sym of w.tables.routineDecls.unitRoutines.get(unit) ?? []) {
			const decl = w.tables.routineDecls.decls.get(sym);
			if (decl != null) scan(decl);
		}
		w.tables.envStores.set(unit, byEnv);
	}
	return byEnv.get(env) ?? new HashMap<string, Node[]>();
}

const JS_ARRAY_RESIZERS: readonly string[] = ["push", "pop", "shift", "unshift", "splice", "setLength", "shrink"];

function jsArrayResize(w: WriteEffects, s: WriteSummary, call: Node, sym: Symbol, stores: Node[] | null, appends: Node[] | null): boolean {
	const generic = sym.instantiatedFrom ?? sym;
	if (!w.tables.jsArrayResizes || !JS_ARRAY_RESIZERS.includes(generic.name) || !generic.modulePath.includes("core/array")) return false;
	const args = (call.data as CallExprData).arguments;
	const passed = receiverOf(call) ?? (args.length > 0 ? args[0] : null);
	const array = passed != null ? jsBoxedVariable(passed) ?? passed : null;
	if (array == null || !isArrayStorage(array.nodeType)) return false;
	appendWrite(w, s, array, appends);
	if (generic.name != "push") elementWrite(w, s, array, stores);
	return true;
}

function calleesOf(w: WriteEffects, call: Node, s: WriteSummary, stores: Node[] | null, appends: Node[] | null, own: OwnCalls | null, defs: LocalDefs | null): WriteSummary[] {
	const sym = call.resolvedSym;
	if (!isRoutineSym(sym)) {
		const callee = (call.data as CallExprData).callee;
		if (callee != null && callee.kind == NodeKind.Identifier && (callee.data as IdentifierData).name == "super") {
			const cls = sym != null && sym.symbolKind == SymbolKind.Class ? sym : null;
			return cls != null ? [constructionSummary(w, cls)] : [];
		}
		if (own != null && sym != null && paramIndex(own.params, sym) >= 0) {
			own.called.push(sym);
			return [];
		}
		if (own == null && sym != null && w.tables.lending.callbacks.includes(sym)) {
			s.callsOpenValue = true;
			return [];
		}
		const known: WriteSummary[] = [];
		if (defs != null && callee != null && routinesOf(w, callee, null, null, defs, 0, known)) return known;
		const captured = own != null && callee != null ? capturedParamCalled(w, s, callee) : null;
		if (captured != null) {
			if (!s.paramCalls.includes(captured)) s.paramCalls.push(captured);
			return [];
		}
		if (callee == null || !sendableWritesNothingHeld(callee.nodeType)) markUnknown(s);
		s.callsOpenValue = true;
		return [];
	}
	const out: WriteSummary[] = [];
	if (jsArrayResize(w, s, call, sym!, stores, appends)) return out;
	if (isCellProc(sym)) return out;
	if (runsNativeOnC(w, sym!)) nativeEffect(w, s, call, sym!, stores, appends, own != null);
	else out.push(routineSummary(w, sym!));
	const entry = dispatchEntryFor(w.tables.dispatchRegistry, sym!);
	if (entry != null) {
		if (entry.overloaded) markUnknown(s);
		else for (const o of dispatchOverridesFor(w.tables.dispatchRegistry, entry.classSym, entry.methodName)) {
			if (outsideClosure(w, s, o.sym)) markUnknown(s);
			else out.push(routineSummary(w, o.sym));
		}
	}
	return out;
}

function sendableWritesNothingHeld(t: Type | null): boolean {
	if (!isSendableFunction(t)) return false;
	for (const p of t!.typeChildren) {
		if (!isReadonlyView(p) && containsPointer(p, 0)) return false;
	}
	return true;
}

function addHook(out: Symbol[], hook: Symbol): void {
	if (!out.includes(hook)) out.push(hook);
}

export function writesInstantiation(w: WriteEffects): InstantiationState {
	return w.checker != null ? instantiationOf(w.checker!) : w.tables.dispatchRegistry.instantiation;
}

function hookRoutines(w: WriteEffects, t: Type, seen: HashSet<Type>, out: Symbol[], byType: HashMap<Type, WriteSummary>, none: HashSet<Type>): void {
	if (seen.has(t) || none.has(t)) return;
	seen.add(t);
	const finished = byType.get(t);
	if (finished != null) {
		for (const h of finished.hooks) addHook(out, h);
		return;
	}
	match (t.kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64 | TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64
			| TypeKind.Float32 | TypeKind.Float64 | TypeKind.Boolean | TypeKind.String | TypeKind.Void | TypeKind.Function => { return; },
		_ => {},
	};
	if (destroysNothingThrough(t)) return;
	for (const name of LIFECYCLE_HOOK_NAMES) {
		const hook = lookupInstanceHook(writesInstantiation(w), t, lifecycleHookOp(name));
		if (hook != null) addHook(out, hook);
	}
	let owner = t.kind == TypeKind.Struct ? nominalTypeSym(t) : null;
	while (owner != null) {
		for (const h of ownerHooks(w, owner)) addHook(out, h);
		owner = owner.symbolKind == SymbolKind.Class ? parentClassSymOf(owner) : null;
	}
	for (const c of t.typeChildren) { if (c != null) hookRoutines(w, c, seen, out, byType, none); }
	if (t.typeReturn != null) hookRoutines(w, t.typeReturn, seen, out, byType, none);
	if (t.typeExtra != null) hookRoutines(w, t.typeExtra, seen, out, byType, none);
}

function destroysNothingThrough(t: Type): boolean {
	return t.kind == TypeKind.Ptr || t.kind == TypeKind.Cursor || isUnownedRef(t);
}

function isHookOfReceiver(w: WriteEffects, s: WriteSummary, params: Symbol[] | null): boolean {
	if (s.sym == null || params == null || params.length == 0 || !LIFECYCLE_HOOK_NAMES.includes(s.sym!.name)) return false;
	let t = params[0].symbolType;
	while (t != null && (t.kind == TypeKind.Var || t.kind == TypeKind.Ref) && t.typeReturn != null) t = t.typeReturn;
	const owner = t != null ? nominalTypeSym(t) : null;
	return owner != null && ownerHooks(w, owner).includes(s.sym!);
}

function ownerHooks(w: WriteEffects, owner: Symbol): Symbol[] {
	const out = ownerHooksOf(w, owner);
	if (lowerReadsOn()) recordLowerRead(owner.modulePath, "ownerHooks", lowerSymKey(owner), out.map((h: Symbol): string => lowerSymKey(h)).join(","));
	return out;
}

function ownerHooksOf(w: WriteEffects, owner: Symbol): Symbol[] {
	const known = w.tables.ownerHookCache.get(owner);
	if (known != null) return known;
	const out: Symbol[] = [];
	const registry = w.checker != null ? pickBodyCtx(owner.modulePath, w.checker!).extensionRegistry : null;
	if (registry != null) {
		for (const name of LIFECYCLE_HOOK_NAMES) {
			for (const ext of findAllExtensionsByName(registry, name)) {
				if (!ext.isStatic && ext.sym != null && extReceiverSym(ext) == owner) out.push(ext.sym);
			}
		}
	}
	w.tables.ownerHookCache.set(owner, out);
	return out;
}

function hookSummary(w: WriteEffects, t: Type, unit: string): WriteSummary | null {
	const s = hookSummaryOf(w, t, unit);
	if (lowerReadsOn()) recordLowerRead("", "hookList", lowerTypeKey(t), hookListText(s));
	return s;
}

function hookListText(s: WriteSummary | null): string {
	return s == null ? "none" : s.hooks.map((h: Symbol): string => lowerSymKey(h)).join(",");
}

// Per unit in the unit build, so every unit records the ownerHooks reads its hook lists stand on.
function hookSummaryOf(w: WriteEffects, t: Type, unit: string): WriteSummary | null {
	const key = w.tables.reloadableUnits.length > 0 ? unit : "";
	let none = w.tables.hookless.get(key);
	if (none == null) {
		none = new HashSet<Type>();
		w.tables.hookless.set(key, none);
	}
	if (none.has(t)) return null;
	let byType = w.tables.hookSummaries.get(key);
	if (byType == null) {
		byType = new HashMap<Type, WriteSummary>();
		w.tables.hookSummaries.set(key, byType);
	}
	const known = byType.get(t);
	if (known != null) return known;
	const hooks: Symbol[] = [];
	hookRoutines(w, t, new HashSet<Type>(), hooks, byType, none);
	if (hooks.length == 0) {
		none.add(t);
		return null;
	}
	const s = newSummary(SummaryKind.Hooks, null, hooks);
	s.hooksUnit = key;
	byType.set(t, s);
	return s;
}

// A field, element or append write is resolved after the walk, once the callees' summaries say which
// calls return a new object: a write into an object this call allocated frees nothing a
// caller borrowed before the call.
function walkBody(w: WriteEffects, s: WriteSummary, body: Node | null, params: Symbol[] | null, inCtor: boolean): HashSet<Symbol> | null {
	if (body == null) return null;
	const targets: Node[] = [];
	const stores: Node[] = [];
	const appends: Node[] = [];
	const fnArgs: Node[] = [];
	const own: OwnCalls = { params, called: [] };
	const d = localDefs(w, body);
	if (s.literal != null) d.outer = w.tables.literalFrames.get(s.literal!) ?? null;
	const passFunctions = (args: Node[]): void => {
		for (const a of args) {
			if (a != null && mayBeFunctionValue(a.nodeType) && !isCellCall(a)) fnArgs.push(a);
		}
	};
	const step = (n: Node): void => {
		if (isScopeBoundary(n)) return;
		if (n.nodeType != null) {
			const hooks = hookSummary(w, n.nodeType, unitOf(w, s));
			if (hooks != null && hooks !== s && !s.linked.has(hooks)) {
				s.linked.add(hooks);
				link(w, s, null, hooks);
			}
		}
		match (n.kind) {
			NodeKind.BinaryExpr => {
				const bd = n.data as BinaryExprData;
				if (isAssignOp(bd.operator)) targets.push(bd.left);
			},
			NodeKind.UpdateExpr => { targets.push((n.data as UpdateExprData).updateArg); },
			NodeKind.CallExpr => {
				const args = (n.data as CallExprData).arguments;
				for (const t of edgeReadsOf(n)) addEdgeRead(s, t);
				if (isLifecycleOp(w, n)) {
					targets.push(args[0]);
				} else {
					for (let i = 0; i < args.length; i += 1) {
						const a = args[i];
						if (a == null || a.kind != NodeKind.HiddenAddr) continue;
						targets.push(a);
						const inner = (a.data as HiddenDerefData).expr;
						if (!isArrayStorage(inner.nodeType) || writesArgumentsBySummary(w, n)) continue;
						if (i == 0 && resizesTo(n)) appendWrite(w, s, inner, appends);
						if (!(i == 0 && appendsTo(n))) stores.push(inner);
					}
					passFunctions(args);
					for (const c of calleesOf(w, n, s, stores, appends, own, d)) link(w, s, n, c);
				}
			},
			NodeKind.NewExpr => {
				passFunctions((n.data as NewExprData).newArguments);
				for (const c of constructionsOf(w, n)) link(w, s, null, c);
			},
			_ => {},
		};
		forEachChild(n, step);
	};
	step(body);
	const assigned = assignedParams(targets, params);
	if (params != null) {
		for (const p of params) { if (assigned.has(p)) s.paramsAssigned.add(p); }
	}
	for (const p of own.called) {
		if (assigned.has(p)) markUnknown(s);
	}
	for (const a of fnArgs) linkFunctionValue(w, s, a, params, assigned, d);
	const fresh = freshLocals(w, s, d);
	if (isHookOfReceiver(w, s, params)) fresh.add(params![0]);
	const frame = frameStructLocals(d);
	for (const t of targets) {
		if (!storesIntoFrame(t, frame)) writeTarget(w, s, t, params, inCtor, fresh);
		const captured = capturedLocalWritten(t, d);
		if (captured != null) addSlot(s, capturedSlot(captured));
	}
	for (const b of stores) {
		const cell = jsCellPlace(b);
		if (cell != null) {
			writeTarget(w, s, cell, params, inCtor, fresh);
			continue;
		}
		resizeThroughRef(w, s, b, params);
		const through = refParamAt(b, params);
		if (through >= 0) elementWriteThrough(w, s, params, through, null);
		else if (!freshBase(b, fresh) && !ownsItsElements(b, params) && (!freesNothing(w, arrayElementType(b.nodeType)) || isValueArray(b.nodeType))) addSlot(s, elementSlotAt(w, b, b.nodeType));
	}
	for (const b of appends) {
		const cell = jsCellPlace(b);
		if (cell != null) {
			writeTarget(w, s, cell, params, inCtor, fresh);
			appendThroughCell(w, s, cell, params, fresh);
			continue;
		}
		if (resizeThroughRef(w, s, b, params) || refParamAt(b, params) >= 0) continue;
		if (!freshBase(b, fresh) && !ownsItsBuffer(b, params)) addSlot(s, appendSlot(w, b));
	}
	return fresh;
}

class OwnCalls {
	params: Symbol[] | null;
	called: Symbol[];
}

function assignedParams(targets: Node[], params: Symbol[] | null): HashSet<Symbol> {
	const out = new HashSet<Symbol>();
	for (const t of targets) {
		const b = baseLocal(t);
		if (b.kind == NodeKind.Identifier && b.resolvedSym != null && paramIndex(params, b.resolvedSym!) >= 0) out.add(b.resolvedSym!);
	}
	return out;
}

function closureRoutine(n: Node): Node | null {
	if (n.kind != NodeKind.ObjectLiteral || !n.flags.has(NodeFlag.Closure)) return null;
	const od = n.data as ObjectLiteralData;
	const k = od.keys.indexOf("fn");
	return k >= 0 ? od.properties[k] : null;
}

function routinesOf(w: WriteEffects, value: Node, params: Symbol[] | null, assigned: HashSet<Symbol> | null, d: LocalDefs | null, depth: int32, out: WriteSummary[]): boolean {
	const t = skipConvDfa(value);
	if (t.kind == NodeKind.NullLiteral) return true;
	const fn = closureRoutine(t);
	if (fn != null) return routinesOf(w, fn, params, assigned, d, depth, out);
	if (t.kind == NodeKind.ArrowFunction || t.kind == NodeKind.FunctionExpr) {
		out.push(closureSummary(w, t));
		return true;
	}
	const sym = t.kind == NodeKind.Identifier ? t.resolvedSym : null;
	if (sym == null) return false;
	if (isRoutineSym(sym) && !runsNativeOnC(w, sym)) {
		out.push(routineSummary(w, sym));
		return true;
	}
	if (assigned != null && paramIndex(params, sym) >= 0 && !assigned.has(sym)) return true;
	if (d == null || depth >= 8 || !isLocal(sym)) return false;
	const k = d.index.get(sym) ?? -1;
	if (k < 0) return routinesOf(w, t, params, assigned, d.outer, depth + 1, out);
	if (d.spoiled.has(sym) && !isConstFunction(sym)) return false;
	for (const src of d.sources[k]) {
		if (!routinesOf(w, src, params, assigned, d, depth + 1, out)) return false;
	}
	return true;
}

function isConstFunction(sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Variable && !hasFlag(sym, SymbolFlag.Mutable) && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function;
}

function linkFunctionValue(w: WriteEffects, s: WriteSummary, value: Node, params: Symbol[] | null, assigned: HashSet<Symbol>, d: LocalDefs): void {
	const out: WriteSummary[] = [];
	if (!routinesOf(w, value, params, assigned, d, 0, out)) {
		markUnknown(s);
		return;
	}
	for (const callee of out) {
		if (callee !== s) link(w, s, null, callee);
	}
}

function isLocal(sym: Symbol | null): boolean {
	return sym != null && (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Temp) && !isModuleState(sym);
}

function capturedSlot(sym: Symbol): string {
	return `K:${sym.modulePath}|${sym.name}|${sym.disamb}`;
}

function capturedLocalWritten(target: Node, d: LocalDefs): Symbol | null {
	const t = skipConvDfa(target);
	const sym = t.kind == NodeKind.Identifier ? t.resolvedSym : null;
	if (!isLocal(sym)) return null;
	for (let frame = d.outer; frame != null; frame = frame.outer) {
		if ((frame.index.get(sym!) ?? -1) >= 0) return sym;
	}
	return null;
}

function baseLocal(n: Node): Node {
	let t = skipConvDfa(n);
	while (t.kind == NodeKind.HiddenDeref || t.kind == NodeKind.HiddenAddr) t = skipConvDfa((t.data as HiddenDerefData).expr);
	return t;
}

// A routine that grows, shrinks or empties an array it reaches through its `ref` parameter, by a runtime array
// call or a `length` write, writes through that parameter, as assigning it does, so a caller's view is kept.
function resizeThroughRef(w: WriteEffects, s: WriteSummary, base: Node, params: Symbol[] | null): boolean {
	let t = skipConvDfa(base);
	while (t.kind == NodeKind.HiddenDeref || t.kind == NodeKind.HiddenAddr || t.kind == NodeKind.MemberExpr || t.kind == NodeKind.ArrayAccess) {
		t = skipConvDfa(match (t.kind) {
			NodeKind.MemberExpr => (t.data as MemberExprData).object,
			NodeKind.ArrayAccess => (t.data as ArrayAccessData).array,
			_ => (t.data as HiddenDerefData).expr,
		});
	}
	if (t.kind != NodeKind.Identifier || t.resolvedSym == null || paramIndex(params, t.resolvedSym!) < 0) return false;
	return writeTarget(w, s, t, params, false, null);
}

// A value array in a local of this routine that is not a cursor owns its buffer, since giving the local
// another array copies it, so no other routine can view or grow that buffer, even when the local was
// passed by address.
function ownsItsBuffer(n: Node, params: Symbol[] | null): boolean {
	const kind = ownedLocalKind(n, params);
	return kind == TypeKind.Array || kind == TypeKind.SizedArray;
}

// A sized array in such a local lives in this call's frame, so no caller sees a store into its elements, however
// the body fills it: lowering turns `let a: T[N] = [x]` into stores, and its summary must stay the declaration's.
function ownsItsElements(n: Node, params: Symbol[] | null): boolean {
	return ownedLocalKind(n, params) == TypeKind.SizedArray;
}

function ownedLocalKind(n: Node, params: Symbol[] | null): TypeKind | null {
	const t = baseLocal(n);
	const sym = t.kind == NodeKind.Identifier ? t.resolvedSym : null;
	if (sym == null || !isLocal(sym) || hasFlag(sym!, SymbolFlag.Cursor) || paramIndex(params, sym!) >= 0 || sym!.symbolType == null) return null;
	return sym!.symbolType!.kind;
}

// A `ref Vec<T>` parameter also takes a `T[]`'s payload, so a write through it resizes and rewrites that shared
// array, not the variable holding it.
function refParamWriteAt(w: WriteEffects, s: WriteSummary, arg: Node | null, params: Symbol[] | null, fresh: HashSet<Symbol> | null): boolean {
	if (arg == null) return false;
	let t = skipConvDfa(arg);
	while (t.kind == NodeKind.HiddenAddr || t.kind == NodeKind.HiddenDeref) t = skipConvDfa((t.data as HiddenDerefData).expr);
	if (!isSharedArray(withoutAddress(t.nodeType))) return writeTarget(w, s, arg, params, false, null);
	if (fresh != null && freshBase(t, fresh)) return false;
	const before = s.slots.length;
	appendWrite(w, s, t, null);
	elementWrite(w, s, t, null);
	return s.slots.length != before;
}

// The index of the `ref` parameter whose array an element store writes, read through the parameter on C or
// through its cell on JS, or -1.
function refParamAt(array: Node, params: Symbol[] | null): int32 {
	if (params == null) return -1;
	let t = skipConvDfa(array);
	const cell = t.kind == NodeKind.ArrayAccess ? jsCellPlace(t) : null;
	if (cell != null) t = cell;
	while (t.kind == NodeKind.HiddenDeref || t.kind == NodeKind.HiddenAddr) t = skipConvDfa((t.data as HiddenDerefData).expr);
	const sym = t.kind == NodeKind.Identifier ? t.resolvedSym : null;
	if (sym == null || sym.symbolType == null || (sym.symbolType!.kind != TypeKind.Var && sym.symbolType!.kind != TypeKind.Span)) return -1;
	return paramIndex(params, sym!);
}

// A store through a `Span` parameter writes the elements of the caller's view, as one through a `ref` parameter
// writes the caller's array: it is charged to the parameter, and a call maps it onto its argument. A span of
// elements that free nothing records no store, as a store into any array of them records none.
function elementWriteThrough(w: WriteEffects, s: WriteSummary, params: Symbol[] | null, k: int32, element: Type | null): boolean {
	if (params![k].symbolType!.kind == TypeKind.Span && freesNothing(w, element)) return false;
	return elementWriteThroughRef(s, k);
}

// An element store through a `ref` parameter writes the elements of the caller's argument, so it is charged to
// that parameter and mapped onto the argument at each call, not to every array of its type.
function elementWriteThroughRef(s: WriteSummary, k: int32): boolean {
	if (k >= 31) return markUnknown(s);
	if ((s.refParamElementWrites & (1 << k)) != 0) return false;
	s.refParamElementWrites = s.refParamElementWrites | (1 << k);
	return true;
}

// Where a call's argument receives the element stores its callee makes through a `ref` parameter: the caller's
// own `ref` parameter passes them on, a local array of the caller's (params given) keeps them inside the caller,
// and any other place, or any argument seen at the call itself, has its elements written.
function elementWritesAt(w: WriteEffects, s: WriteSummary, arg: Node, params: Symbol[] | null, formal: Type | null): boolean {
	const through = refParamAt(arg, params);
	if (through >= 0) return elementWriteThroughRef(s, through);
	const boxed = jsBoxedVariable(arg);
	if (params != null && (boxed != null ? !isModuleState(boxed.resolvedSym!) && ownsItsBuffer(boxed, params) : ownsItsBuffer(arg, params))) return false;
	let t = skipConvDfa(arg);
	while (t.kind == NodeKind.HiddenAddr) t = skipConvDfa((t.data as HiddenDerefData).expr);
	const array = t.nodeType != null && t.kind != NodeKind.ArrayLiteral ? t.nodeType : formal;
	return (!freesNothing(w, arrayElementType(array)) || isValueArray(array)) && addSlot(s, elementSlotAt(w, t, array));
}

// On JS a variable passed by `ref` from its box arrives as the pair `[box, 0]`; the variable is the box's name.
function jsBoxedVariable(arg: Node): Node | null {
	const t = skipConvDfa(arg);
	if (t.kind != NodeKind.ArrayLiteral) return null;
	const elements = (t.data as ArrayLiteralData).elements;
	if (elements.length != 2 || elements[0] == null) return null;
	const box = skipConvDfa(elements[0]);
	if (box.kind != NodeKind.Identifier || box.nodeType != null || box.resolvedSym == null || !hasFlag(box.resolvedSym!, SymbolFlag.JsCell)) return null;
	const named = makeIdentResolved(box.resolvedSym!, box.location);
	named.nodeType = box.resolvedSym!.symbolType;
	return named;
}

// The type a routine's `ref` parameter k points at, the array its element stores write.
function refParamTarget(w: WriteEffects, c: WriteSummary, k: int32): Type | null {
	if (c.refTargets != null) return k < c.refTargets!.length ? c.refTargets![k] : null;
	const decl = summaryDecl(w, c);
	const params = decl != null ? decl.paramSyms : null;
	if (params == null || k >= params.length || params[k].symbolType == null) return null;
	return params[k].symbolType!.kind == TypeKind.Span ? params[k].symbolType : params[k].symbolType!.typeReturn;
}

function takesRefParams(c: WriteSummary): boolean {
	return c.kind == SummaryKind.Routine || c.kind == SummaryKind.Closure;
}

// Seen with no call to map them onto, the element stores a routine makes through its `ref` parameters write
// elements of arrays of those parameters' types.
function elementWritesOfType(w: WriteEffects, s: WriteSummary, c: WriteSummary): boolean {
	let changed = false;
	for (let k = 0; k < 31; k += 1) {
		if ((c.refParamElementWrites & (1 << k)) == 0) continue;
		const array = refParamTarget(w, c, k);
		if ((!freesNothing(w, arrayElementType(array)) || isValueArray(array)) && addSlot(s, heldSlot(w, ELEMENT_SLOT, array))) changed = true;
	}
	return changed;
}

// On JS a `ref` parameter is read as `p[0][p[1]]` and a variable taken by `ref` as `x[0]`, both built from untyped
// names; a write through either is a write of that variable, as the `ref` is on C, not an element of an array.
function jsCellPlace(n: Node): Node | null {
	const t = skipConvDfa(n);
	if (t.kind != NodeKind.ArrayAccess) return null;
	const outer = t.data as ArrayAccessData;
	const holder = skipConvDfa(outer.array);
	if (holder.kind == NodeKind.Identifier && holder.nodeType == null && holder.resolvedSym != null && hasFlag(holder.resolvedSym!, SymbolFlag.JsCell)) return holder;
	if (holder.kind != NodeKind.ArrayAccess) return null;
	const pair = skipConvDfa((holder.data as ArrayAccessData).array);
	const sym = pair.kind == NodeKind.Identifier && pair.nodeType == null ? pair.resolvedSym : null;
	if (sym == null || sym.symbolType == null || (sym.symbolType!.kind != TypeKind.Var && sym.symbolType!.kind != TypeKind.Borrow)) return null;
	const index = skipConvDfa(outer.index);
	if (index.kind != NodeKind.ArrayAccess || skipConvDfa((index.data as ArrayAccessData).array).resolvedSym !== sym) return null;
	return pair;
}

// An append through a variable's JS cell grows the array the variable holds, as on C: its append slot is the
// array's besides the variable's own write.
function appendThroughCell(w: WriteEffects, s: WriteSummary, pair: Node, params: Symbol[] | null, fresh: HashSet<Symbol> | null): boolean {
	const sym = pair.resolvedSym!;
	if (paramIndex(params, sym) >= 0) return false;
	const named = makeIdentResolved(sym, pair.location);
	named.nodeType = sym.symbolType;
	return !freshBase(named, fresh) && !ownsItsBuffer(named, params) && isArrayStorage(named.nodeType) && addSlot(s, appendSlot(w, named));
}

function heldInline(t: Type | null): boolean {
	return t != null && t.kind != TypeKind.Var && t.kind != TypeKind.Ref && t.kind != TypeKind.Ptr && t.kind != TypeKind.Sink && t.kind != TypeKind.Lent && isValueStruct(holderType(t));
}

function frameStructLocals(d: LocalDefs): HashSet<Symbol> {
	const frame = new HashSet<Symbol>();
	for (const sym of d.syms) {
		if (isLocal(sym) && !d.spoiled.has(sym) && heldInline(sym.symbolType)) frame.add(sym);
	}
	return frame;
}

function storesIntoFrame(target: Node, frame: HashSet<Symbol>): boolean {
	let t = skipConvDfa(target);
	if (t.kind != NodeKind.MemberExpr) return false;
	while (t.kind == NodeKind.MemberExpr) {
		t = skipConvDfa((t.data as MemberExprData).object);
		if (!heldInline(t.nodeType)) return false;
	}
	return t.kind == NodeKind.Identifier && t.resolvedSym != null && frame.has(t.resolvedSym!);
}

function freshBase(n: Node, fresh: HashSet<Symbol> | null): boolean {
	const t = baseLocal(n);
	if (t.kind == NodeKind.ArrayLiteral && jsBoxedVariable(t) == null) return true;
	if (fresh == null) return false;
	return t.kind == NodeKind.Identifier && t.resolvedSym != null && fresh.has(t.resolvedSym!);
}

export class LocalDefs {
	syms: Symbol[];
	index: HashMap<Symbol, int32>;
	sources: Node[][];
	spoiled: HashSet<Symbol>;
	outer: LocalDefs | null;
}

function addDef(d: LocalDefs, target: Node | null, source: Node): void {
	if (target == null) return;
	const t = skipConvDfa(target);
	const sym = t.kind == NodeKind.Identifier || t.kind == NodeKind.VariableDecl ? t.resolvedSym : null;
	if (!isLocal(sym)) return;
	let k: int32 = d.index.get(sym!) ?? -1;
	if (k < 0) {
		d.syms.push(sym!);
		d.sources.push([]);
		k = (d.syms.length - 1) as int32;
		d.index.set(sym!, k);
	}
	d.sources[k].push(source);
}

function spoilLocal(d: LocalDefs, n: Node | null): void {
	if (n == null) return;
	const t = baseLocal(n);
	if (t.kind == NodeKind.Identifier && isLocal(t.resolvedSym)) d.spoiled.add(t.resolvedSym!);
}

// A local a nested routine names, a local passed by address and a local given a compound
// assignment can change behind the definitions this walk sees, so none of them is fresh. The address
// of the object a local holds (`&*xs`, as an in-place resize of a `T[]` takes it) leaves the local
// holding that object.
function collectDefs(w: WriteEffects, d: LocalDefs, n: Node, nested: boolean): void {
	if (!nested && (n.kind == NodeKind.ArrowFunction || n.kind == NodeKind.FunctionExpr)) w.tables.literalFrames.set(n, d);
	if (nested || isScopeBoundary(n)) {
		if (n.kind == NodeKind.Identifier) spoilLocal(d, n);
		forEachChild(n, (c: Node): void => { collectDefs(w, d, c, true); });
		return;
	}
	match (n.kind) {
		NodeKind.VariableDecl => {
			const init = (n.data as VariableDeclData).initializer;
			if (init != null) addDef(d, n, init);
		},
		NodeKind.BinaryExpr => {
			const bd = n.data as BinaryExprData;
			if (bd.operator == "=") addDef(d, bd.left, bd.right);
			else if (isAssignOp(bd.operator)) spoilLocal(d, bd.left);
		},
		NodeKind.CallExpr => {
			const args = (n.data as CallExprData).arguments;
			if (isLifecycleOp(w, n) && args.length > 0 && args[0] != null && args[0].kind == NodeKind.HiddenAddr) {
				if (args.length > 1 && args[1] != null) addDef(d, (args[0].data as HiddenDerefData).expr, args[1]);
				for (let i = 1; i < args.length; i += 1) {
					if (args[i] != null) collectDefs(w, d, args[i], false);
				}
				return;
			}
		},
		NodeKind.HiddenAddr => { if (!borrowsReferenceValue(n.nodeType) && !addressesHeldObject(n)) spoilLocal(d, n); },
		NodeKind.OutExpr => spoilLocal(d, (n.data as OutExprData).outArg),
		_ => {},
	};
	forEachChild(n, (c: Node): void => { collectDefs(w, d, c, false); });
}

function addressesHeldObject(addr: Node): boolean {
	return skipConvDfa((addr.data as HiddenDerefData).expr).kind == NodeKind.HiddenDeref;
}

function returnsNewObject(w: WriteEffects, s: WriteSummary, call: Node): boolean {
	const sym = call.resolvedSym;
	if (!isRoutineSym(sym) || runsNativeOnC(w, sym!) || dispatchEntryFor(w.tables.dispatchRegistry, sym!) != null) return false;
	if (symReloadsApart(w, s, sym!)) {
		const facts = publishedSummary(w, s, SummaryKind.Routine, sym!);
		return facts != null && settled(w, facts).returnsFresh;
	}
	const callee = w.tables.routineSummaries.get(sym!);
	if (callee != null) readBodies(w, callee);
	return callee != null && callee.done && callee.returnsFresh;
}

function isFreshExpr(w: WriteEffects, s: WriteSummary, e: Node | null, fresh: HashSet<Symbol>): boolean {
	if (e == null) return false;
	const t = skipConvDfa(e);
	match (t.kind) {
		NodeKind.NewExpr | NodeKind.ObjectLiteral | NodeKind.ArrayLiteral | NodeKind.NullLiteral => { return true; },
		NodeKind.Identifier => { return t.resolvedSym != null && fresh.has(t.resolvedSym!); },
		NodeKind.ConditionalExpr => {
			const cd = t.data as ConditionalExprData;
			return isFreshExpr(w, s, cd.ternaryConsequent, fresh) && isFreshExpr(w, s, cd.ternaryAlternate, fresh);
		},
		NodeKind.MoveExpr => { return isFreshExpr(w, s, (t.data as MoveExprData).moveArg, fresh); },
		NodeKind.CallExpr => { return returnsNewObject(w, s, t); },
		_ => { return false; },
	};
}

// A local is fresh when every value it is given is an object allocated during this call:
// a construction, a literal, a call that returns a new object, or another fresh local.
function localDefs(w: WriteEffects, body: Node): LocalDefs {
	const d: LocalDefs = { syms: [], index: new HashMap<Symbol, int32>(), sources: [], spoiled: new HashSet<Symbol>(), outer: null };
	collectDefs(w, d, body, false);
	return d;
}

function freshLocals(w: WriteEffects, s: WriteSummary, d: LocalDefs): HashSet<Symbol> {
	const fresh = new HashSet<Symbol>();
	for (const sym of d.syms) {
		if (!d.spoiled.has(sym)) fresh.add(sym);
	}
	let changed = true;
	while (changed) {
		changed = false;
		for (let k = 0; k < d.syms.length; k += 1) {
			if (!fresh.has(d.syms[k])) continue;
			for (const src of d.sources[k]) {
				if (!isFreshExpr(w, s, src, fresh)) {
					fresh.delete(d.syms[k]);
					changed = true;
					break;
				}
			}
		}
	}
	return fresh;
}

function returnsFreshObject(w: WriteEffects, s: WriteSummary, body: Node, fresh: HashSet<Symbol>): boolean {
	let sawFresh = false;
	let allFresh = true;
	const step = (n: Node): void => {
		if (!allFresh || isScopeBoundary(n)) return;
		if (n.kind == NodeKind.ReturnStmt) {
			const arg = (n.data as ReturnStmtData).argument;
			if (arg != null && containsPointer(arg.nodeType, 0)) {
				if (isFreshExpr(w, s, arg, fresh)) sawFresh = true;
				else allFresh = false;
			}
		}
		forEachChild(n, step);
	};
	step(body);
	return sawFresh && allFresh;
}

function calleeFormals(call: Node): readonly Unowned<Type>[] | null {
	const sym = call.resolvedSym;
	return sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function ? sym.symbolType.typeChildren : null;
}

function writesValueArrayInPlace(formal: Type | null, a: Node | null): boolean {
	const shared = formal != null ? skipModifier(formal) ?? formal : null;
	if (shared == null || shared.kind != TypeKind.Ref || shared.typeReturn == null || shared.typeReturn.kind != TypeKind.Array) return false;
	return a != null && a.nodeType != null && peelTransparentInstance(a.nodeType).kind == TypeKind.Array;
}

function addressWrites(w: WriteEffects, s: WriteSummary, call: Node, params: Symbol[] | null, inCtor: boolean): void {
	const args = (call.data as CallExprData).arguments;
	const formals = calleeFormals(call);
	for (let i = 0; i < args.length; i += 1) {
		const a = args[i];
		if (a == null) continue;
		if (a.kind != NodeKind.HiddenAddr) {
			if (formals != null && i < formals.length && writesValueArrayInPlace(formals[i], a)) writeTarget(w, s, a, params, inCtor, null);
			continue;
		}
		writeTarget(w, s, a, params, inCtor, null);
		const storage = (a.data as HiddenDerefData).expr.nodeType;
		if (!isArrayStorage(storage)) continue;
		const array = (a.data as HiddenDerefData).expr;
		if (i == 0 && resizesTo(call)) addSlot(s, appendSlot(w, array));
		if (!(i == 0 && appendsTo(call))) addSlot(s, elementSlotAt(w, array, storage));
	}
}

function nativeNamed(call: Node, suffixes: string[]): boolean {
	const sym = call.resolvedSym;
	if (sym == null) return false;
	const name = sym.nativeName.startsWith("&") ? sym.nativeName.slice(1) : sym.nativeName;
	return name.startsWith("ms") && suffixes.some((suffix: string): boolean => name.endsWith(suffix));
}

// The runtime's array push grows the storage in place and leaves every element it held alive.
function appendsTo(call: Node): boolean {
	return nativeNamed(call, ["ArrayPush"]);
}

function resizesTo(call: Node): boolean {
	return nativeNamed(call, ["ArrayPush", "ArrayPop", "ArrayShift", "ArraySplice", "ArraySplice3", "ArraySetLen", "ArrayShrink"]);
}

function resizeWrite(w: WriteEffects, s: WriteSummary, call: Node, array: Node, stores: Node[] | null, appends: Node[] | null): void {
	if (resizesTo(call)) appendWrite(w, s, array, appends);
	if (!appendsTo(call)) elementWrite(w, s, array, stores);
}

function isThis(n: Node): boolean {
	let t = skipConvDfa(n);
	if (t.kind == NodeKind.HiddenDeref) t = skipConvDfa((t.data as HiddenDerefData).expr);
	return t.kind == NodeKind.Identifier && (t.data as IdentifierData).name == "this";
}

function isArrayStorage(t: Type | null): boolean {
	let at = t;
	while (at != null && (at.kind == TypeKind.Var || at.kind == TypeKind.Ref || at.kind == TypeKind.Ptr) && at.typeReturn != null) at = at.typeReturn;
	return at != null && at.kind == TypeKind.Array;
}

function link(w: WriteEffects, s: WriteSummary, call: Node | null, target: WriteSummary): void {
	const callee = reloadsApart(w, s, target) ? publishedSummary(w, s, target.kind, target.sym!) : target;
	if (callee == null) {
		markUnknown(s);
		return;
	}
	if (callee !== target && lowerReadsOn()) noteSummaryRead(w, callee);
	s.edges.push({ call, callee });
	if (callee.index < 0) {
		visit(w, callee);
		if (callee.low < s.low) s.low = callee.low;
	} else if (callee.onStack && callee.index < s.low) {
		s.low = callee.index;
	}
}

function enterWalkUnit(w: WriteEffects, s: WriteSummary): string {
	const rows = w.tables.writeRows;
	if (rows == null) return "";
	const outer = rows.walkUnit;
	if ((s.kind == SummaryKind.Routine || s.kind == SummaryKind.Construction) && s.sym != null) rows.walkUnit = bodyUnit(w, s.sym!);
	return outer;
}

function leaveWalkUnit(w: WriteEffects, outer: string): void {
	const rows = w.tables.writeRows;
	if (rows != null) rows.walkUnit = outer;
}

function walkSummary(w: WriteEffects, s: WriteSummary): void {
	const outer = enterWalkUnit(w, s);
	walkSummaryIn(w, s);
	leaveWalkUnit(w, outer);
}

function walkSummaryIn(w: WriteEffects, s: WriteSummary): void {
	if (s.sym != null && s.kind != SummaryKind.Hooks) s.reads.add(bodyUnit(w, s.sym!));
	if (notLoweredYet(w, s)) {
		markUnknown(s);
		return;
	}
	match (s.kind) {
		SummaryKind.Routine | SummaryKind.Closure => {
			const decl = summaryDecl(w, s);
			const body = routineBody(decl);
			const fresh = walkBody(w, s, body, decl != null ? decl.paramSyms : null, (decl != null && decl.kind == NodeKind.ConstructorDecl) || (s.sym != null && hasFlag(s.sym!, SymbolFlag.ClassInit)));
			s.fresh = fresh;
			if (body != null && fresh != null) s.returnsFresh = returnsFreshObject(w, s, body, fresh);
		},
		SummaryKind.Construction => {
			const decl = routineDecl(w, s.sym!);
			if (decl == null || decl.kind != NodeKind.ClassDecl) return;
			for (const m of (decl.data as ClassDeclData).classBody) {
				const member = unpackDecl(m);
				if (member == null) continue;
				if (member.kind == NodeKind.PropertyDecl && !(member.data as PropertyDeclData).propIsStatic) {
					walkBody(w, s, (member.data as PropertyDeclData).propInitializer, null, true);
				} else if (member.kind == NodeKind.ConstructorDecl) {
					walkBody(w, s, (member.data as ConstructorDeclData).ctorBody, member.paramSyms, true);
				}
			}
			const parent = parentClassSymOf(s.sym!);
			if (parent != null) link(w, s, null, constructionSummary(w, parent));
		},
		SummaryKind.Hooks => {
			for (const h of s.hooks) {
				const unit = bodyUnit(w, h);
				if ((unit != s.hooksUnit && w.tables.reloadableUnits.includes(unit)) || routineBody(routineDecl(w, h)) != null) link(w, s, null, routineSummary(w, h));
			}
		},
		SummaryKind.Contract => {
			for (const target of s.forwards) {
				const c = w.tables.contracts.get(target);
				if (c != null && c.reads !== s) link(w, s, null, c.reads);
			}
		},
	};
}

// Tarjan: a routine's summary is final once its strongly connected component is, and the
// members of a recursive component share writes until none changes.
function visit(w: WriteEffects, s: WriteSummary): void {
	s.index = w.tables.nextIndex;
	s.low = w.tables.nextIndex;
	w.tables.nextIndex += 1;
	w.tables.stack.push(s);
	s.onStack = true;
	walkSummary(w, s);
	if (w.tables.writeRows != null) captureLocal(w, w.tables.writeRows!, s);
	if (s.low != s.index) return;
	const members: WriteSummary[] = [];
	let m: WriteSummary;
	do {
		m = w.tables.stack.pop()!;
		m.onStack = false;
		members.push(m);
	} while (m !== s);
	let changed = true;
	while (changed) {
		changed = false;
		for (const member of members) {
			for (const e of member.edges) {
				if (absorb(w, member, e)) changed = true;
			}
		}
	}
	for (const member of members) member.done = true;
}

function absorb(w: WriteEffects, s: WriteSummary, e: Edge): boolean {
	const c = e.callee;
	let changed = false;
	if (c.unknown && markUnknown(s)) changed = true;
	if (c.callsOpenValue && !s.callsOpenValue) {
		s.callsOpenValue = true;
		changed = true;
	}
	for (const t of c.edgeReads) {
		if (addEdgeRead(s, t)) changed = true;
	}
	for (const unit of c.reads) {
		if (!s.reads.has(unit)) {
			s.reads.add(unit);
			changed = true;
		}
	}
	for (const p of c.paramCalls) {
		const decl = (s.kind == SummaryKind.Routine || s.kind == SummaryKind.Closure) && (s.sym != null || s.literal != null) ? summaryDecl(w, s) : null;
		if (decl != null && decl.paramSyms != null && decl.paramSyms!.includes(p)) {
			if (s.paramsAssigned.has(p) && markUnknown(s)) changed = true;
		} else if (!s.paramCalls.includes(p)) {
			s.paramCalls.push(p);
			changed = true;
		}
	}
	for (const slot of c.slots) {
		if (addSlot(s, slot)) changed = true;
	}
	if (e.call != null && (c.refParamWrites != 0 || c.refParamElementWrites != 0) && (s.kind == SummaryKind.Routine || s.kind == SummaryKind.Closure)) {
		const outer = enterWalkUnit(w, s);
		const decl = summaryDecl(w, s);
		const params = decl != null ? decl.paramSyms : null;
		const args = (e.call.data as CallExprData).arguments;
		for (let i = 0; i < args.length && i < 31; i += 1) {
			if ((c.refParamWrites & (1 << i)) != 0 && refParamWriteAt(w, s, args[i], params, s.fresh)) changed = true;
			if ((c.refParamElementWrites & (1 << i)) != 0 && args[i] != null && elementWritesAt(w, s, args[i], params, refParamTarget(w, c, i))) changed = true;
		}
		leaveWalkUnit(w, outer);
	} else if (e.call == null && c.refParamElementWrites != 0 && elementWritesOfType(w, s, c)) {
		changed = true;
	}
	if (e.call != null && e.call.kind == NodeKind.CallExpr) {
		const own = s.kind == SummaryKind.Routine || s.kind == SummaryKind.Closure ? summaryDecl(w, s) : null;
		if (vecResizedByAddress(w, s, e.call, c, own != null ? own.paramSyms : null)) changed = true;
	}
	return changed;
}

function vecResizedByAddress(w: WriteEffects, s: WriteSummary, call: Node, c: WriteSummary, params: Symbol[] | null): boolean {
	const shared = c.slots.filter((slot: string): boolean => isAppendSlot(slot) && !slot.startsWith(APPEND_SLOT + "<V"));
	if (shared.length == 0) return false;
	let changed = false;
	const args = (call.data as CallExprData).arguments;
	const formals = calleeFormals(call);
	for (let i = 0; i < args.length; i += 1) {
		const a = args[i];
		if (a == null) continue;
		const array = a.kind == NodeKind.HiddenAddr ? (a.data as HiddenDerefData).expr : formals != null && i < formals.length && writesValueArrayInPlace(formals[i], a) ? a : null;
		if (array == null || !isArrayStorage(array.nodeType) || !isValueArray(array.nodeType) || ownsItsBuffer(array, params)) continue;
		const mine = appendSlot(w, array);
		if (shared.some((slot: string): boolean => mayBePartOf(w, slotHolder(w, slot), slotHolder(w, mine), 0)) && addSlot(s, mine)) changed = true;
	}
	return changed;
}

function routineSummary(w: WriteEffects, sym: Symbol): WriteSummary {
	const known = w.tables.routineSummaries.get(sym);
	if (known != null) return known;
	const s = newSummary(SummaryKind.Routine, sym, []);
	w.tables.routineSummaries.set(sym, s);
	return s;
}

function closureSummary(w: WriteEffects, literal: Node): WriteSummary {
	const known = w.tables.closureSummaries.get(literal);
	if (known != null) return known;
	const s = newSummary(SummaryKind.Closure, null, []);
	s.literal = literal;
	w.tables.closureSummaries.set(literal, s);
	return s;
}

function constructionSummary(w: WriteEffects, cls: Symbol): WriteSummary {
	const known = w.tables.constructionSummaries.get(cls);
	if (known != null) return known;
	const s = newSummary(SummaryKind.Construction, cls, []);
	w.tables.constructionSummaries.set(cls, s);
	return s;
}

let _summaryDigests = new HashMap<WriteSummary, string>();

export function resetSummaryDigests(): void {
	_summaryDigests = new HashMap<WriteSummary, string>();
}

export class SummaryDigestsState {
	digests: HashMap<WriteSummary, string>;
}

export function swapSummaryDigests(next: SummaryDigestsState | null): SummaryDigestsState {
	const prev: SummaryDigestsState = { digests: _summaryDigests };
	resetSummaryDigests();
	if (next != null) {
		_summaryDigests = next.digests;
	}
	return prev;
}

function slotKey(w: WriteEffects, slot: string): string {
	const holder = slotHolder(w, slot);
	return holder == null ? slot : bareSlot(slot) + HOLDER_MARK + lowerTypeKey(holder);
}

function summaryDigest(w: WriteEffects, s: WriteSummary): string {
	const memo = _summaryDigests.get(s);
	if (memo != null) return memo;
	const edges = new HashSet<string>();
	for (const t of s.edgeReads) edges.add(lowerTypeKey(t));
	const calls = new HashSet<string>();
	for (const p of s.paramCalls) calls.add(lowerSymKey(p));
	const digest = lowerDigest(`${s.unknown}|${s.callsOpenValue}|${s.refParamWrites}|${s.refParamElementWrites}|${s.returnsFresh}|${slotsText(w, s.slots)}|${sortedText(edges)}|${sortedText(calls)}|${sortedText(s.reads)}`);
	if (s.done) _summaryDigests.set(s, digest);
	return digest;
}

function summaryReadKey(s: WriteSummary): string | null {
	if (s.kind == SummaryKind.Hooks) return `hooks:${s.hooks.map((h: Symbol): string => lowerSymKey(h)).join(",")}`;
	if (s.sym != null && s.kind != SummaryKind.Closure && s.kind != SummaryKind.Contract) return `${s.kind as number}:${lowerSymKey(s.sym)}`;
	return null;
}

function noteSummaryRead(w: WriteEffects, s: WriteSummary): void {
	const key = summaryReadKey(s);
	if (key != null) recordLowerRead(s.kind == SummaryKind.Hooks ? "" : unitOf(w, s), "writeSummary", key, summaryDigest(w, s));
}

function settled(w: WriteEffects, s: WriteSummary): WriteSummary {
	if (s.index < 0) visit(w, s);
	readBodies(w, s);
	if (lowerReadsOn()) noteSummaryRead(w, s);
	return s;
}

export function settleUnitFacts(w: WriteEffects): void {
	if (w.tables.pendingClones.has(w.unit)) throw new Error(`internal: the callback readers of ${w.unit} were prepared and never settled before its facts`);
	w.tables.settledUnits.push(w.unit);
	const decls = w.tables.routineDecls;
	const facts: UnitFacts | null = w.tables.factViews.has(w.unit) ? newUnitFacts() : null;
	for (const sym of decls.unitRoutines.get(w.unit) ?? []) {
		const decl = decls.decls.get(sym);
		if (decl == null) continue;
		if (decl.kind != NodeKind.FunctionDecl) {
			const made = settled(w, constructionSummary(w, sym));
			if (facts != null) facts.constructions.set(sym, finishedCopy(w, made, null));
			if (facts == null || !isRoutineSym(sym)) continue;
		}
		const summary = settled(w, routineSummary(w, sym));
		retainsParam(w, sym, 0);
		const native = runsNativeOnC(w, sym);
		if (!native && dispatchEntryFor(w.tables.dispatchRegistry, sym) == null) routineReturnSlots(w, sym);
		if (facts != null) publishRoutine(w, facts, sym, summary, decl, native);
	}
	if (facts != null) {
		for (const c of w.tables.unitContracts.get(w.unit) ?? []) facts.contracts.set(c.fn, c);
		w.tables.published.set(w.unit, facts);
		for (const [key, value] of publishedValuesOf(w, facts)) w.tables.publishedValues.set(key, value);
	}
	const rows = w.tables.writeRows;
	if (rows != null) {
		rows.settledUnits += 1;
		if (rows.settledUnits == rows.units.length) checkWriteRows(w, rows);
	}
}

function publishRoutine(w: WriteEffects, facts: UnitFacts, sym: Symbol, summary: WriteSummary, decl: Node, native: boolean): void {
	facts.summaries.set(sym, finishedCopy(w, summary, decl.paramSyms));
	const bits = w.tables.retainedParams.get(sym);
	if (bits != null) facts.retained.set(sym, bits);
	const slots = w.tables.viewReturns.get(sym);
	if (slots != null) facts.viewSlots.set(sym, slots);
	else facts.viewsUnknown.add(sym);
	if (native || !mayReturnView(sym)) return;
	const paths = storagePaths(w, sym);
	if (paths != null) facts.storage.set(sym, paths);
}

function newUnitFacts(): UnitFacts {
	return {
		summaries: new HashMap<Symbol, WriteSummary>(), constructions: new HashMap<Symbol, WriteSummary>(), retained: new HashMap<Symbol, int32>(),
		viewSlots: new HashMap<Symbol, string[]>(), viewsUnknown: new HashSet<Symbol>(), storage: new HashMap<Symbol, StoragePath[]>(), contracts: new HashMap<Symbol, CallbackContract>(),
	};
}

export interface FactClaim {
	sym: Symbol;
	construction: boolean;
	digest: string;
	flags: int32;
	refParamWrites: int32;
	refParamElementWrites: int32;
	slots: string[];
	holders: (Type | null)[];
	paramCalls: Symbol[];
	edgeReads: Type[];
	refTargets: (Type | null)[];
	retained: int32;
	views: string[];
	viewHolders: (Type | null)[];
	storage: StoragePath[];
}

const CLAIM_UNKNOWN: int32 = 1;
const CLAIM_OPEN: int32 = 2;
const CLAIM_FRESH: int32 = 4;
const CLAIM_RETAINED: int32 = 8;
const CLAIM_VIEWS: int32 = 16;
const CLAIM_STORAGE: int32 = 32;

function claimOf(w: WriteEffects, facts: UnitFacts, sym: Symbol, s: WriteSummary, construction: boolean): FactClaim {
	let flags: int32 = (s.unknown ? CLAIM_UNKNOWN : 0) | (s.callsOpenValue ? CLAIM_OPEN : 0) | (s.returnsFresh ? CLAIM_FRESH : 0);
	const claim: FactClaim = {
		sym, construction, digest: summaryDigest(w, s), flags: 0, refParamWrites: s.refParamWrites, refParamElementWrites: s.refParamElementWrites,
		slots: s.slots.map((x: string): string => bareSlot(x)), holders: s.slots.map((x: string): Type | null => slotHolder(w, x)), paramCalls: s.paramCalls.slice(), edgeReads: s.edgeReads.slice(),
		refTargets: s.refTargets ?? [], retained: 0, views: [], viewHolders: [], storage: [],
	};
	if (!construction) {
		const bits = facts.retained.get(sym);
		if (bits != null) {
			flags = flags | CLAIM_RETAINED;
			claim.retained = bits;
		}
		const views = facts.viewSlots.get(sym);
		if (views != null) {
			flags = flags | CLAIM_VIEWS;
			claim.views = views.map((x: string): string => bareSlot(x));
			claim.viewHolders = views.map((x: string): Type | null => slotHolder(w, x));
		}
		const paths = facts.storage.get(sym);
		if (paths != null) {
			flags = flags | CLAIM_STORAGE;
			claim.storage = paths;
		}
	}
	claim.flags = flags;
	return claim;
}

export function factClaims(tables: WriteSummaries, unit: string): FactClaim[] {
	const facts = tables.published.get(unit);
	if (facts == null) throw new Error(`internal: the facts of ${unit} are stored before its analysis published them`);
	const w = onTables(tables);
	const out: FactClaim[] = [];
	for (const sym of tables.routineDecls.unitRoutines.get(unit) ?? []) {
		const made = facts.constructions.get(sym);
		if (made != null) out.push(claimOf(w, facts, sym, made, true));
		const summary = facts.summaries.get(sym);
		if (summary != null) out.push(claimOf(w, facts, sym, summary, false));
	}
	return out;
}

export function unitGlobalsOf(tables: WriteSummaries, unit: string): Symbol[] {
	return tables.unitGlobals.get(unit) ?? [];
}

export function unitGlobalFreesOf(tables: WriteSummaries, unit: string): int32[] {
	return unitGlobalsOf(tables, unit).map((g: Symbol): int32 => tables.freesNothingGlobals.has(globalSlot(g)) ? 1 : 0);
}

export function restoreFacts(tables: WriteSummaries, unit: string, claims: FactClaim[], contracts: ContractClaim[], globals: Symbol[], frees: int32[]): void {
	if (tables.published.has(unit)) throw new Error(`internal: ${unit} is read from its stored analysis after its facts were published`);
	const w = onTables(tables);
	const decls = tables.routineDecls;
	let homed = decls.unitRoutines.get(unit);
	if (homed == null) {
		homed = [];
		decls.unitRoutines.set(unit, homed);
	}
	for (const c of claims) {
		const owner = decls.routineUnits.get(c.sym);
		if (owner == null) {
			decls.routineUnits.set(c.sym, unit);
			homed.push(c.sym);
		} else if (owner != unit) throw new Error(`internal: the stored facts of ${unit} claim '${c.sym.name}' of ${owner}`);
		tables.unkeyedSyms.push(c.sym);
	}
	const facts = factsOfClaims(w, claims, contracts);
	for (const c of facts.contracts.values()) {
		tables.contracts.set(c.fn, c);
		if (c.clone != null) tables.cloneContracts.set(c.clone!, c);
	}
	if (frees.length != globals.length) throw new Error(`internal: the stored facts of ${unit} give ${frees.length} frees flags for ${globals.length} module-state slots`);
	for (let i = 0; i < globals.length; i += 1) {
		const slot = globalSlot(globals[i]);
		if (globals[i].symbolType == null || tables.globalSlotTypes.has(slot)) continue;
		tables.globalSlotTypes.set(slot, globals[i].symbolType!);
		if (frees[i] == 1) tables.freesNothingGlobals.add(slot);
	}
	tables.unitGlobals.set(unit, globals);
	tables.published.set(unit, facts);
	for (const [key, value] of publishedValuesOf(w, facts)) tables.publishedValues.set(key, value);
}

function factsOfClaims(w: WriteEffects, claims: FactClaim[], contracts: ContractClaim[]): UnitFacts {
	const facts = newUnitFacts();
	for (const c of claims) {
		const s = newSummary(c.construction ? SummaryKind.Construction : SummaryKind.Routine, c.sym, []);
		s.unknown = (c.flags & CLAIM_UNKNOWN) != 0;
		s.callsOpenValue = (c.flags & CLAIM_OPEN) != 0;
		s.returnsFresh = (c.flags & CLAIM_FRESH) != 0;
		s.refParamWrites = c.refParamWrites;
		s.refParamElementWrites = c.refParamElementWrites;
		for (let i = 0; i < c.slots.length; i += 1) addSlot(s, heldSlot(w, c.slots[i], c.holders[i]));
		for (const p of c.paramCalls) s.paramCalls.push(p);
		for (const t of c.edgeReads) s.edgeReads.push(t);
		s.refTargets = c.refTargets;
		s.index = 0;
		s.low = 0;
		s.done = true;
		_summaryDigests.set(s, c.digest);
		if (c.construction) {
			facts.constructions.set(c.sym, s);
			continue;
		}
		facts.summaries.set(c.sym, s);
		if ((c.flags & CLAIM_RETAINED) != 0) facts.retained.set(c.sym, c.retained);
		if ((c.flags & CLAIM_VIEWS) != 0) {
			const views: string[] = [];
			for (let i = 0; i < c.views.length; i += 1) views.push(heldSlot(w, c.views[i], c.viewHolders[i]));
			facts.viewSlots.set(c.sym, views);
		} else facts.viewsUnknown.add(c.sym);
		if ((c.flags & CLAIM_STORAGE) != 0) facts.storage.set(c.sym, c.storage);
	}
	for (const claim of contracts) {
		const reads = newSummary(SummaryKind.Contract, null, []);
		for (let i = 0; i < claim.slots.length; i += 1) addSlot(reads, heldSlot(w, claim.slots[i], claim.holders[i]));
		reads.index = 0;
		reads.low = 0;
		reads.done = true;
		facts.contracts.set(claim.fn, { fn: claim.fn, params: claim.params, reads, clone: claim.clone });
	}
	return facts;
}

export function storedFactsDiffer(tables: WriteSummaries, unit: string, claims: FactClaim[], contracts: ContractClaim[]): string {
	const fresh = tables.published.get(unit);
	if (fresh == null) throw new Error(`internal: ${unit} was analysed and published no facts to compare with its stored ones`);
	const w = onTables(tables);
	const now = publishedValuesOf(w, fresh);
	const stored = publishedValuesOf(w, factsOfClaims(w, claims, contracts));
	const differ: string[] = [];
	for (const [key, value] of now) {
		const held = stored.get(key);
		if (held != value) differ.push(`${key.replace("\t", " ")}: stored ${held ?? "nothing"}, analysed ${value}`);
	}
	for (const key of stored.keys()) if (!now.has(key)) differ.push(`${key.replace("\t", " ")}: stored, not analysed`);
	differ.sort();
	return differ.slice(0, 6).join("; ");
}

function publishedValuesOf(w: WriteEffects, facts: UnitFacts): HashMap<string, string> {
	const values = new HashMap<string, string>();
	const note = (s: WriteSummary): void => {
		const key = summaryReadKey(s);
		if (key != null) values.set(`writeSummary\t${key}`, summaryDigest(w, s));
	};
	for (const s of facts.constructions.values()) note(s);
	for (const [sym, s] of facts.summaries) {
		note(s);
		const key = lowerSymKey(sym);
		const bits = facts.retained.get(sym);
		if (bits != null) values.set(`retainedParams\t${key}`, `${bits}`);
		const views = facts.viewSlots.get(sym);
		values.set(`viewReturns\t${key}`, views == null ? "null" : slotsText(w, views));
		values.set(`contract\t${key}`, contractText(w, facts.contracts.get(sym) ?? null));
		values.set(`returnedStorage\t${key}`, storageText(w, facts.storage.get(sym) ?? null));
	}
	return values;
}

// What a unit's routines settle to for their callers, as one digest, with the types of the variables they write; whether a routine has a body and is async is read from its declaration alone.
export function unitFactsText(w: WriteEffects, unit: string): string {
	w.unit = unit;
	w.tables.factViews.set(unit, new HashSet<string>());
	settleUnitFacts(w);
	const rows: string[] = [];
	const facts = w.tables.published.get(unit)!;
	for (const [key, value] of publishedValuesOf(w, facts)) rows.push(`${key}\t${value}`);
	const globals = new HashSet<string>();
	for (const made of [facts.summaries, facts.constructions]) for (const summary of made.values()) for (const slot of summary.slots) if (slot.startsWith("G:")) globals.add(slot);
	for (const slots of facts.viewSlots.values()) for (const slot of slots) if (slot.startsWith("G:")) globals.add(slot);
	for (const slot of globals) rows.push(`global\t${slot}\t${globalDeclValue(w, slot)}`);
	for (const sym of w.tables.routineDecls.unitRoutines.get(unit) ?? []) {
		const decl = w.tables.routineDecls.decls.get(sym)!;
		rows.push(`decl\t${lowerSymKey(sym)}\t${routineBody(decl) != null}|${decl.flags.has(NodeFlag.WasAsync)}`);
	}
	rows.sort();
	return lowerDigest(rows.join("\n"));
}

// The routine of a key among the top-level declarations of every unit noted so far, for rows a unit stores naming another unit's routine.
export function routineOfKey(tables: WriteSummaries, key: string): Symbol | null {
	return declOfKey(tables, key, false);
}

function declOfKey(tables: WriteSummaries, key: string, owner: boolean): Symbol | null {
	for (const sym of tables.unkeyedSyms) {
		const key = lowerSymKey(sym);
		if (!tables.declKeys.has(key) || (sym.symbolType != null && sym.symbolType.kind == TypeKind.Function)) tables.declKeys.set(key, sym);
	}
	tables.unkeyedSyms.length = 0;
	for (const sym of tables.unkeyedTypes) tables.typeKeys.set(lowerSymKey(sym), sym);
	tables.unkeyedTypes.length = 0;
	return (owner ? tables.typeKeys.get(key) : tables.declKeys.get(key)) ?? null;
}

function storageText(w: WriteEffects, paths: StoragePath[] | null): string {
	if (paths == null) return "null";
	return paths.map((p: StoragePath): string => `${p.param}|${p.thisFirst ? 1 : 0}|${p.steps.join(".")}|${p.indexes.map((n: Node | null): string => n == null ? "-" : lowerNodeDigest(n)).join(".")}|${p.types.map((t: Type | null): string => lowerTypeKey(t)).join(".")}`).join(",");
}

export const TURN_READ_KINDS = ["writeSummary", "retainedParams", "viewReturns", "contract", "returnedStorage", "globalSlotType", "hookList", "ownerHooks", "sinkFormals"];

// A hook list and a summary of hooks follow from the type, held by the unit's key, and from reads compared apart (ownerHooks, the hooks' summaries).
// A module-state slot the tables do not hold yet is declared by the asking unit itself, from its own tree.
// The sink formals of a local callee follow from the type its key names, and those of a field from the class the unit's tree names, whose identity the turn compares.
// A routine no published record holds (an overload signature, a body not analysed yet in this order) gives the value a reader takes without facts, as it did when the read was stored.
export function turnReadHolds(tables: WriteSummaries, checker: CheckerContext, kind: string, key: string, stored: string): boolean {
	if (kind == "hookList" || (kind == "writeSummary" && key.startsWith("hooks:"))) return true;
	if (kind == "globalSlotType") return !tables.globalSlotTypes.has(key) || globalDeclValue(onTables(tables), key) == stored;
	if (kind == "sinkFormals" && (key.startsWith("L:") || key.startsWith("field:"))) return true;
	if (kind == "ownerHooks" || kind == "sinkFormals") {
		const sym = declOfKey(tables, key, kind == "ownerHooks");
		if (sym == null) return false;
		if (kind == "sinkFormals") return sym.symbolType != null && sym.symbolType.kind == TypeKind.Function && sinkFormalsText(sym.symbolType.typeChildren) == stored;
		const w: WriteEffects = { tables, checker, unit: "", rcOf: (t: Type | null): RcInfo => noRcInfo(), aliasMemo: new HashMap<Type, HashMap<Type, int32>>() };
		return ownerHooksOf(w, sym).map((h: Symbol): string => lowerSymKey(h)).join(",") == stored;
	}
	const now = tables.publishedValues.get(`${kind}\t${key}`);
	if (now == null) return stored == FACTLESS_VALUES.get(kind);
	return now == stored;
}

const FACTLESS_VALUES = new HashMap<string, string>([["viewReturns", "null"], ["returnedStorage", "null"], ["contract", "none"]]);

export const SETTLED_READ_KINDS = ["contract", "writeSummary", "hookList", "writeBody", "globalSlotType", "sinkFormals"];

// What the tables the settle loop filled give for the reads of SETTLED_READ_KINDS, in the text the recorder writes. A fact the tables do not hold is not answered (null), except a contract: every contract is opened while its module is prepared and settled before the first analysis, so a routine without one reads none. A global slot enters its table from the declarations its units name, before any write is visited, so a slot no unit names is not answered.
export class SettledReads {
	w: WriteEffects;
	values: HashMap<string, string>;
	bodies: HashMap<string, Symbol>;
}

export function settledReadsOf(tables: WriteSummaries): SettledReads {
	const w = onTables(tables);
	const values = new HashMap<string, string>();
	const bodies = new HashMap<string, Symbol>();
	for (const [fn, contract] of tables.contracts) values.set(`contract\t${lowerSymKey(fn)}`, contractText(w, contract));
	const noteSummary = (s: WriteSummary): void => {
		const key = summaryReadKey(s);
		if (key != null && s.done) values.set(`writeSummary\t${key}`, summaryDigest(w, s));
	};
	for (const s of tables.routineSummaries.values()) noteSummary(s);
	for (const s of tables.constructionSummaries.values()) noteSummary(s);
	const programHooks = tables.hookSummaries.get("") ?? new HashMap<Type, WriteSummary>();
	for (const s of programHooks.values()) noteSummary(s);
	for (const [t, s] of programHooks) values.set(`hookList\t${lowerTypeKey(t)}`, hookListText(s));
	for (const t of tables.hookless.get("") ?? new HashSet<Type>()) values.set(`hookList\t${lowerTypeKey(t)}`, hookListText(null));
	for (const sym of tables.routineDecls.decls.keys()) {
		bodies.set(lowerSymKey(sym), sym);
		if (sym.symbolType != null && sym.symbolType.kind == TypeKind.Function) values.set(`sinkFormals\t${lowerSymKey(sym)}`, sinkFormalsText(sym.symbolType.typeChildren));
	}
	for (const [sym, text] of tables.calleeFormals) if (!tables.calleeFormalsDiffer.has(sym)) values.set(`sinkFormals\t${lowerSymKey(sym)}`, text);
	for (const slot of tables.globalSlotTypes.keys()) values.set(`globalSlotType\t${slot}`, globalDeclValue(w, slot));
	return { w, values, bodies };
}

export function settledReadNow(r: SettledReads, kind: string, key: string): string | null {
	if (kind == "contract") return r.values.get(`contract\t${key}`) ?? "none";
	if (kind == "writeBody") {
		const sym = r.bodies.get(key);
		return sym == null ? null : lowerNodeDigest(r.w.tables.routineDecls.decls.get(sym) ?? unpackDecl(sym.declNode));
	}
	return r.values.get(`${kind}\t${key}`) ?? null;
}

class EffectPart {
	arg: int32;
	slots: string[];
	refParamWrites: int32;
	unknown: boolean;
}

class ElementEffectPart {
	arg: int32;
	slots: string[];
	refParamElementWrites: int32;
	unknown: boolean;
}

class TypeElementPart {
	param: int32;
	slot: string;
}

class EdgePart {
	callee: WriteSummary;
	effects: EffectPart[];
	elementEffects: ElementEffectPart[];
	typeElements: TypeElementPart[];
}

class LocalPart {
	s: WriteSummary;
	unknown: boolean;
	callsOpenValue: boolean;
	returnsFresh: boolean;
	refParamWrites: int32;
	refParamElementWrites: int32;
	slots: string[];
	edgeReads: Type[];
	paramCalls: Symbol[];
	paramsAssigned: Symbol[];
	reads: string[];
	edges: EdgePart[];
}

class RetainedDep {
	param: int32;
	callee: Symbol;
	formal: int32;
}

class RetainedPart {
	sym: Symbol;
	local: int32;
	deps: RetainedDep[];
}

class ViewPart {
	sym: Symbol;
	fail: boolean;
	slots: string[];
	callees: Symbol[];
}

export class WriteRows {
	units: string[];
	unitAt: HashMap<string, int32>;
	parts: LocalPart[];
	retained: RetainedPart[];
	views: ViewPart[];
	viewSeen: HashSet<Symbol>;
	viewStack: ViewPart[];
	globals: GlobalPart[];
	writtenGlobals: HashSet<string>;
	contracts: ContractPart[];
	walkUnit: string;
	closed: boolean;
	settledUnits: int32;
}

class ContractPart {
	unit: string;
	contract: CallbackContract;
	clone: Symbol;
	held: string[];
	forwards: Symbol[];
}

class GlobalPart {
	unit: string;
	slot: string;
	type: string;
	frees: boolean;
}

// The first unit of that path, -1 when no unit has it, as `indexOf` answers.
function rowUnitAt(rows: WriteRows, unit: string): int32 {
	return rows.unitAt.get(unit) ?? -1;
}

export function openWriteRows(units: string[]): WriteRows {
	const unitAt = new HashMap<string, int32>();
	for (let i = 0; i < units.length; i += 1) if (!unitAt.has(units[i])) unitAt.set(units[i], i as int32);
	return { units, unitAt, parts: [], retained: [], views: [], viewSeen: new HashSet<Symbol>(), viewStack: [], globals: [], writtenGlobals: new HashSet<string>(), contracts: [], walkUnit: "", closed: false, settledUnits: 0 };
}

function ownParams(w: WriteEffects, s: WriteSummary): Symbol[] | null {
	if (s.kind != SummaryKind.Routine && s.kind != SummaryKind.Closure) return null;
	const decl = s.kind == SummaryKind.Closure ? s.literal : s.sym != null ? w.tables.routineDecls.decls.get(s.sym!) ?? unpackDecl(s.sym!.declNode) : null;
	return decl != null ? decl.paramSyms : null;
}

function captureLocal(w: WriteEffects, rows: WriteRows, s: WriteSummary): void {
	if (s.kind == SummaryKind.Contract) return;
	const params = ownParams(w, s);
	const edges: EdgePart[] = [];
	for (const e of s.edges) {
		const effects: EffectPart[] = [];
		const elementEffects: ElementEffectPart[] = [];
		const typeElements: TypeElementPart[] = [];
		if (e.call != null && (s.kind == SummaryKind.Routine || s.kind == SummaryKind.Closure)) {
			const args = (e.call.data as CallExprData).arguments;
			for (let i = 0; i < args.length && i < 31; i += 1) {
				const scratch = newSummary(SummaryKind.Routine, null, []);
				refParamWriteAt(w, scratch, args[i], params, s.fresh);
				if (scratch.slots.length > 0 || scratch.refParamWrites != 0 || scratch.unknown) effects.push({ arg: i, slots: scratch.slots.map((x: string): string => x), refParamWrites: scratch.refParamWrites, unknown: scratch.unknown });
				if (args[i] == null) continue;
				const element = newSummary(SummaryKind.Routine, null, []);
				elementWritesAt(w, element, args[i], params, takesRefParams(e.callee) ? refParamTarget(w, e.callee, i) : null);
				if (element.slots.length > 0 || element.refParamElementWrites != 0 || element.unknown) elementEffects.push({ arg: i, slots: element.slots.map((x: string): string => x), refParamElementWrites: element.refParamElementWrites, unknown: element.unknown });
			}
		} else if (e.call == null && takesRefParams(e.callee)) {
			for (let k = 0; k < 31; k += 1) {
				const array = refParamTarget(w, e.callee, k);
				if (array == null || !(!freesNothing(w, arrayElementType(array)) || isValueArray(array))) continue;
				typeElements.push({ param: k, slot: heldSlot(w, ELEMENT_SLOT, array) });
			}
		}
		edges.push({ callee: e.callee, effects, elementEffects, typeElements });
	}
	const reads: string[] = [];
	for (const unit of s.reads) reads.push(unit);
	rows.parts.push({
		s, unknown: s.unknown, callsOpenValue: s.callsOpenValue, returnsFresh: s.returnsFresh, refParamWrites: s.refParamWrites, refParamElementWrites: s.refParamElementWrites, slots: s.slots.map((x: string): string => x), edgeReads: s.edgeReads.map((t: Type): Type => t),
		paramCalls: s.paramCalls.map((p: Symbol): Symbol => p), paramsAssigned: (() => { const out: Symbol[] = []; for (const p of s.paramsAssigned) out.push(p); return out; })(), reads, edges,
	});
}

function symBaseKey(w: WriteEffects, sym: Symbol): string {
	const op = hasSymbolKey(sym) ? null : opKeyOfSym(sym);
	return `${bodyUnit(w, sym)}#${op != null ? `O:${op}` : lowerSymKeyOf(sym)}`;
}

class WriteRowKeys {
	byPart: HashMap<WriteSummary, string>;
	unitOfPart: HashMap<WriteSummary, string>;
	partOf: HashMap<WriteSummary, LocalPart>;
	owners: HashMap<Symbol, WriteSummary>;
	indexes: HashMap<Symbol, int32>;
	checkKey: HashMap<WriteSummary, string>;
	checkUnit: HashMap<WriteSummary, string>;
	symKeys: HashMap<Symbol, string>;
}

function rowKeys(w: WriteEffects, rows: WriteRows): WriteRowKeys {
	const keys: WriteRowKeys = { byPart: new HashMap<WriteSummary, string>(), unitOfPart: new HashMap<WriteSummary, string>(), partOf: new HashMap<WriteSummary, LocalPart>(), owners: new HashMap<Symbol, WriteSummary>(), indexes: new HashMap<Symbol, int32>(), checkKey: new HashMap<WriteSummary, string>(), checkUnit: new HashMap<WriteSummary, string>(), symKeys: new HashMap<Symbol, string>() };
	const bySymKey = new HashMap<string, Symbol[]>();
	const noteSym = (sym: Symbol): void => {
		const base = symBaseKey(w, sym);
		const named = bySymKey.get(base);
		if (named == null) bySymKey.set(base, [sym]);
		else if (!named.includes(sym)) named.push(sym);
	};
	for (const part of rows.parts) {
		if (part.s.sym != null) noteSym(part.s.sym!);
		for (const h of part.s.hooks) noteSym(h);
	}
	for (const part of rows.retained) {
		noteSym(part.sym);
		for (const dep of part.deps) noteSym(dep.callee);
	}
	for (const part of rows.views) {
		noteSym(part.sym);
		for (const callee of part.callees) noteSym(callee);
	}
	for (const part of rows.contracts) {
		noteSym(part.contract.fn);
		for (const f of part.forwards) noteSym(f);
	}
	for (const base of bySymKey.keys()) {
		const named = bySymKey.get(base)!;
		const spelled = new HashSet<string>();
		for (const sym of named) {
			const key = named.length == 1 ? base : `${base}~${lowerTypeKey(sym.symbolType)}`;
			if (spelled.has(key)) throw new Error(`internal: write rows: two routines share the key '${key}'`);
			spelled.add(key);
			keys.symKeys.set(sym, key);
		}
	}
	for (const part of rows.parts) {
		const s = part.s;
		keys.partOf.set(s, part);
		if (s.kind == SummaryKind.Routine || s.kind == SummaryKind.Construction) {
			keys.unitOfPart.set(s, bodyUnit(w, s.sym!));
			keys.byPart.set(s, `${s.kind as number}:${keys.symKeys.get(s.sym!)!}`);
		} else if (s.kind == SummaryKind.Hooks) {
			keys.byPart.set(s, `2:${s.hooks.map((h: Symbol): string => keys.symKeys.get(h)!).join(",")}`);
		}
		const params = ownParams(w, s);
		if (params == null) continue;
		for (let i = 0; i < params.length; i += 1) {
			keys.owners.set(params[i], s);
			keys.indexes.set(params[i], i as int32);
		}
	}
	return keys;
}

function keyIn(keys: WriteRowKeys, s: WriteSummary, unit: string): string {
	return s.kind == SummaryKind.Closure ? `3:${unit}#${s.literal!.location.line}:${s.literal!.location.column}` : keys.byPart.get(s)!;
}

function paramRowId(keys: WriteRowKeys, p: Symbol, unit: string): string {
	const owner = keys.owners.get(p);
	if (owner == null) throw new Error(`internal: write rows: parameter '${p.name}' belongs to no summarised routine`);
	return `${keyIn(keys, owner, unit)}#${keys.indexes.get(p)!}`;
}

function partRows(w: WriteEffects, keys: WriteRowKeys, part: LocalPart, unit: string): string[] {
	const k = keyIn(keys, part.s, unit);
	const out: string[] = [`S\t${k}\t${part.unknown ? 1 : 0}${part.callsOpenValue ? 1 : 0}${part.returnsFresh ? 1 : 0}\t${part.refParamWrites}\t${part.refParamElementWrites}`];
	for (const slot of part.slots) out.push(`W\t${k}\t${slotKey(w, slot)}`);
	for (const t of part.edgeReads) out.push(`E\t${k}\t${lowerTypeKey(t)}`);
	for (const p of part.paramCalls) out.push(`C\t${k}\t${paramRowId(keys, p, unit)}`);
	for (const p of part.paramsAssigned) out.push(`A\t${k}\t${paramRowId(keys, p, unit)}`);
	for (const read of part.reads) out.push(`R\t${k}\t${read}`);
	for (const e of part.edges) {
		if (e.callee.kind != SummaryKind.Closure && !keys.byPart.has(e.callee)) throw new Error(`internal: write rows: '${k}' calls a summary of no recorded routine`);
		const callee = keyIn(keys, e.callee, unit);
		out.push(`L\t${k}\t${callee}`);
		for (const x of e.effects) out.push(`X\t${k}\t${callee}\t${x.arg}\t${x.refParamWrites}\t${x.unknown ? 1 : 0}\t${x.slots.map((slot: string): string => slotKey(w, slot)).join("\t")}`);
		for (const x of e.elementEffects) out.push(`Y\t${k}\t${callee}\t${x.arg}\t${x.refParamElementWrites}\t${x.unknown ? 1 : 0}\t${x.slots.map((slot: string): string => slotKey(w, slot)).join("\t")}`);
		for (const x of e.typeElements) out.push(`Z\t${k}\t${callee}\t${x.param}\t${slotKey(w, x.slot)}`);
	}
	return out;
}

function unitRowLists(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys): string[][] {
	const lists: string[][] = [];
	const rootsOf = new HashMap<string, WriteSummary[]>();
	const partsOf = new HashMap<WriteSummary, LocalPart[]>();
	for (const part of rows.parts) {
		const held = partsOf.get(part.s);
		if (held == null) partsOf.set(part.s, [part]);
		else held.push(part);
		const home = keys.unitOfPart.get(part.s);
		if (home == null) continue;
		const roots = rootsOf.get(home);
		if (roots == null) rootsOf.set(home, [part.s]);
		else roots.push(part.s);
	}
	for (const unit of rows.units) {
		const own = new HashSet<WriteSummary>();
		const include = (s: WriteSummary): void => {
			if (own.has(s)) return;
			own.add(s);
			if (s.kind != SummaryKind.Routine && s.kind != SummaryKind.Construction && !keys.checkKey.has(s)) { keys.checkKey.set(s, keyIn(keys, s, unit)); keys.checkUnit.set(s, unit); }
			for (const e of keys.partOf.get(s)!.edges) {
				if (e.callee.kind == SummaryKind.Hooks || e.callee.kind == SummaryKind.Closure) include(e.callee);
			}
		};
		for (const root of rootsOf.get(unit) ?? []) include(root);
		const seen = new HashSet<string>();
		const list: string[] = [];
		for (const s of own) {
			for (const part of partsOf.get(s)!) {
				for (const line of partRows(w, keys, part, unit)) {
					if (seen.has(line)) continue;
					seen.add(line);
					list.push(line);
				}
			}
		}
		list.sort();
		lists.push(list);
	}
	return lists;
}

class RowSummary {
	unknown: boolean;
	callsOpenValue: boolean;
	returnsFresh: boolean;
	refParamWrites: int32;
	refParamElementWrites: int32;
	slots: HashSet<string>;
	edgeReads: HashSet<string>;
	paramCalls: HashSet<string>;
	paramsAssigned: HashSet<string>;
	reads: HashSet<string>;
	callees: string[];
	effects: HashMap<string, string[][]>;
	elementEffects: HashMap<string, string[][]>;
	typeElements: HashMap<string, string[][]>;
}

function addRow(set: HashSet<string>, value: string): void {
	set.add(value);
}

function settleWriteRows(lists: string[][]): HashMap<string, RowSummary> {
	const all = new HashMap<string, RowSummary>();
	const of = (key: string): RowSummary => {
		const known = all.get(key);
		if (known != null) return known;
		const made: RowSummary = { unknown: false, callsOpenValue: false, returnsFresh: false, refParamWrites: 0, refParamElementWrites: 0, slots: new HashSet<string>(), edgeReads: new HashSet<string>(), paramCalls: new HashSet<string>(), paramsAssigned: new HashSet<string>(), reads: new HashSet<string>(), callees: [], effects: new HashMap<string, string[][]>(), elementEffects: new HashMap<string, string[][]>(), typeElements: new HashMap<string, string[][]>() };
		all.set(key, made);
		return made;
	};
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			const r = of(f[1]);
			match (f[0]) {
				"S" => {
					r.unknown = r.unknown || f[2].charAt(0) == "1";
					r.callsOpenValue = r.callsOpenValue || f[2].charAt(1) == "1";
					r.returnsFresh = r.returnsFresh || f[2].charAt(2) == "1";
					r.refParamWrites = r.refParamWrites | (parseInt(f[3]) as int32);
					r.refParamElementWrites = r.refParamElementWrites | (parseInt(f[4]) as int32);
				},
				"W" => { addRow(r.slots, f[2]); },
				"E" => { addRow(r.edgeReads, f[2]); },
				"C" => { addRow(r.paramCalls, f[2]); },
				"A" => { addRow(r.paramsAssigned, f[2]); },
				"R" => { addRow(r.reads, f[2]); },
				"L" => { if (!r.callees.includes(f[2])) r.callees.push(f[2]); },
				"X" => {
					const list = r.effects.get(f[2]);
					if (list == null) r.effects.set(f[2], [f.slice(3)]);
					else list.push(f.slice(3));
				},
				"Y" => {
					const list = r.elementEffects.get(f[2]);
					if (list == null) r.elementEffects.set(f[2], [f.slice(3)]);
					else list.push(f.slice(3));
				},
				"Z" => {
					const list = r.typeElements.get(f[2]);
					if (list == null) r.typeElements.set(f[2], [f.slice(3)]);
					else list.push(f.slice(3));
				},
				_ => { throw new Error(`internal: write rows: unknown row '${f[0]}'`); },
			};
		}
	}
	for (const key of all.keys()) {
		for (const callee of all.get(key)!.callees) {
			if (!all.has(callee)) throw new Error(`internal: write rows: '${key}' calls '${callee}', which no unit's rows give`);
		}
	}
	settleRowComponents(all);
	return all;
}

// Tarjan over the rows' call graph, as `visit` does over the summaries: a component settles once, after every component it calls, its members absorbing one another until none changes.
function settleRowComponents(all: HashMap<string, RowSummary>): void {
	const index = new HashMap<string, int32>();
	const low = new HashMap<string, int32>();
	const onStack = new HashSet<string>();
	const stack: string[] = [];
	let next: int32 = 0;
	for (const root of all.keys()) {
		if (index.has(root)) continue;
		const frames: { key: string, at: int32 }[] = [{ key: root, at: 0 }];
		index.set(root, next);
		low.set(root, next);
		next += 1;
		stack.push(root);
		onStack.add(root);
		while (frames.length > 0) {
			const top = frames[frames.length - 1];
			const callees = all.get(top.key)!.callees;
			if (top.at < callees.length) {
				const callee = callees[top.at];
				top.at += 1;
				if (!index.has(callee)) {
					index.set(callee, next);
					low.set(callee, next);
					next += 1;
					stack.push(callee);
					onStack.add(callee);
					frames.push({ key: callee, at: 0 });
				} else if (onStack.has(callee) && index.get(callee)! < low.get(top.key)!) {
					low.set(top.key, index.get(callee)!);
				}
				continue;
			}
			frames.pop();
			if (frames.length > 0) {
				const parent = frames[frames.length - 1].key;
				if (low.get(top.key)! < low.get(parent)!) low.set(parent, low.get(top.key)!);
			}
			if (low.get(top.key)! != index.get(top.key)!) continue;
			const members: string[] = [];
			let m: string;
			do {
				m = stack.pop()!;
				onStack.delete(m);
				members.push(m);
			} while (m != top.key);
			let changed = true;
			while (changed) {
				changed = false;
				for (const member of members) {
					const r = all.get(member)!;
					for (const calleeKey of r.callees) {
						if (absorbRow(r, member, all.get(calleeKey)!, calleeKey)) changed = true;
					}
				}
			}
		}
	}
}

function absorbRow(r: RowSummary, key: string, c: RowSummary, calleeKey: string): boolean {
	let changed = false;
	const carries = key.startsWith("0:") || key.startsWith("3:");
	if (c.unknown && !r.unknown) { r.unknown = true; changed = true; }
	if (c.callsOpenValue && !r.callsOpenValue) { r.callsOpenValue = true; changed = true; }
	for (const t of c.edgeReads) if (!r.edgeReads.has(t)) { r.edgeReads.add(t); changed = true; }
	for (const unit of c.reads) if (!r.reads.has(unit)) { r.reads.add(unit); changed = true; }
	for (const p of c.paramCalls) {
		if (carries && p.slice(0, p.lastIndexOf("#")) == key) {
			if (r.paramsAssigned.has(p) && !r.unknown) { r.unknown = true; changed = true; }
		} else if (!r.paramCalls.has(p)) {
			r.paramCalls.add(p);
			changed = true;
		}
	}
	for (const slot of c.slots) if (!r.slots.has(slot)) { r.slots.add(slot); changed = true; }
	if (c.refParamWrites != 0 && carries) {
		for (const x of r.effects.get(calleeKey) ?? []) {
			if ((c.refParamWrites & (1 << (parseInt(x[0]) as int32))) == 0) continue;
			const bits = r.refParamWrites | (parseInt(x[1]) as int32);
			if (bits != r.refParamWrites) { r.refParamWrites = bits; changed = true; }
			if (x[2] == "1" && !r.unknown) { r.unknown = true; changed = true; }
			for (let i = 3; i < x.length; i += 1) if (x[i] != "" && !r.slots.has(x[i])) { r.slots.add(x[i]); changed = true; }
		}
	}
	if (c.refParamElementWrites != 0 && carries) {
		for (const x of r.elementEffects.get(calleeKey) ?? []) {
			if ((c.refParamElementWrites & (1 << (parseInt(x[0]) as int32))) == 0) continue;
			const bits = r.refParamElementWrites | (parseInt(x[1]) as int32);
			if (bits != r.refParamElementWrites) { r.refParamElementWrites = bits; changed = true; }
			if (x[2] == "1" && !r.unknown) { r.unknown = true; changed = true; }
			for (let i = 3; i < x.length; i += 1) if (x[i] != "" && !r.slots.has(x[i])) { r.slots.add(x[i]); changed = true; }
		}
	}
	if (c.refParamElementWrites != 0) {
		for (const x of r.typeElements.get(calleeKey) ?? []) {
			if ((c.refParamElementWrites & (1 << (parseInt(x[0]) as int32))) == 0) continue;
			if (!r.slots.has(x[1])) { r.slots.add(x[1]); changed = true; }
		}
	}
	return changed;
}

function slotsText(w: WriteEffects, slots: string[]): string {
	const keys = new HashSet<string>();
	for (const x of slots) keys.add(slotKey(w, x));
	return sortedText(keys);
}

function sortedText(set: HashSet<string>): string {
	const out: string[] = [];
	for (const x of set) out.push(x);
	return out.sort().join(",");
}

function rowSummaryText(r: RowSummary): string {
	return `${r.unknown ? 1 : 0}${r.callsOpenValue ? 1 : 0}${r.returnsFresh ? 1 : 0}|${r.refParamWrites}|${r.refParamElementWrites}|${sortedText(r.slots)}|${sortedText(r.edgeReads)}|${sortedText(r.paramCalls)}|${sortedText(r.reads)}`;
}

function checkWriteRows(w: WriteEffects, rows: WriteRows): void {
	const keys = rowKeys(w, rows);
	const fLists = flowStart();
	const lists = unitRowLists(w, rows, keys);
	for (let i = 0; i < rows.units.length; i += 1) recordUnitFacts("writes", rows.units[i], lists[i]);
	flowStop("a.writeRows.lists", fLists);
	if (lowerOracleOn()) compareWriteRows(w, rows, keys, lists);
	checkRetainedRows(w, rows, keys);
	checkViewRows(w, rows, keys);
	checkContractRows(w, rows, keys);
	checkGlobalRows(w, rows);
}

function compareWriteRows(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys, lists: string[][]): void {
	const fSettle = flowStart();
	const settledRows = settleWriteRows(lists);
	flowStop("a.writeRows.settle", fSettle);
	for (const part of rows.parts) {
		const s = part.s;
		const key = s.kind == SummaryKind.Routine || s.kind == SummaryKind.Construction ? keys.byPart.get(s)! : keys.checkKey.get(s);
		if (key == null) throw new Error(`internal: write rows: a ${s.kind == SummaryKind.Closure ? "closure" : "hook"} summary is linked from no routine`);
		const fromRows = settledRows.get(key);
		if (fromRows == null) throw new Error(`internal: write rows give no summary for '${key}'`);
		const trees: RowSummary = {
			unknown: s.unknown, callsOpenValue: s.callsOpenValue, returnsFresh: s.returnsFresh, refParamWrites: s.refParamWrites, refParamElementWrites: s.refParamElementWrites, slots: new HashSet<string>(), edgeReads: new HashSet<string>(), paramCalls: new HashSet<string>(), paramsAssigned: new HashSet<string>(), reads: new HashSet<string>(), callees: [], effects: new HashMap<string, string[][]>(), elementEffects: new HashMap<string, string[][]>(), typeElements: new HashMap<string, string[][]>(),
		};
		for (const slot of s.slots) trees.slots.add(slotKey(w, slot));
		for (const t of s.edgeReads) trees.edgeReads.add(lowerTypeKey(t));
		for (const p of s.paramCalls) trees.paramCalls.add(paramRowId(keys, p, keys.unitOfPart.get(s) ?? keys.checkUnit.get(s)!));
		for (const unit of s.reads) trees.reads.add(unit);
		const a = rowSummaryText(fromRows);
		const b = rowSummaryText(trees);
		if (a != b) throw new Error(`internal: write rows settle '${key}' as ${a}, its trees as ${b}`);
	}
}

function contractRowLists(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys): string[][] {
	const lists: string[][] = rows.units.map((unit: string): string[] => []);
	const keyOf = (sym: Symbol): string => {
		const key = keys.symKeys.get(sym);
		if (key == null) throw new Error(`internal: contract rows: '${sym.name}' has no row key`);
		return key;
	};
	for (const part of rows.contracts) {
		const list = lists[rowUnitAt(rows, unitOfRoutine(w, rows, part.contract.fn, "contract"))];
		const k = keyOf(part.contract.fn);
		list.push(`C\t${k}\t${part.contract.params.join(",")}\t${k}$lent`);
		for (const slot of part.held) list.push(`H\t${k}\t${slotKey(w, slot)}`);
		for (const f of part.forwards) list.push(`F\t${k}\t${keyOf(f)}`);
	}
	for (const list of lists) {
		list.sort();
		let at = 0;
		for (let i = 0; i < list.length; i += 1) if (i == 0 || list[i] != list[i - 1]) list[at++] = list[i];
		list.length = at;
	}
	return lists;
}

// Every contract sees every other: the contracts are settled once all of them are open, so the answer is a function of the rows.
function settleContractRows(lists: string[][]): HashMap<string, string> {
	const own = new HashMap<string, HashSet<string>>();
	const forwards = new HashMap<string, string[]>();
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			if (f[0] == "C") {
				own.set(f[1], new HashSet<string>());
				forwards.set(f[1], []);
			}
		}
	}
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			if (f[0] == "H") own.get(f[1])!.add(f[2]);
			else if (f[0] == "F") forwards.get(f[1])!.push(f[2]);
		}
	}
	let changed = true;
	while (changed) {
		changed = false;
		for (const k of own.keys()) {
			const mine = own.get(k)!;
			for (const target of forwards.get(k)!) {
				const theirs = own.get(target);
				if (target == k || theirs == null) continue;
				for (const slot of theirs) {
					if (!mine.has(slot)) {
						mine.add(slot);
						changed = true;
					}
				}
			}
		}
	}
	const out = new HashMap<string, string>();
	for (const k of own.keys()) out.set(k, `${own.get(k)!.size > 0 ? 1 : 0}|${sortedText(own.get(k)!)}`);
	return out;
}

function checkContractRows(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys): void {
	if (rows.contracts.length == 0) return;
	const lists = contractRowLists(w, rows, keys);
	for (let i = 0; i < rows.units.length; i += 1) recordUnitFacts("contracts", rows.units[i], lists[i]);
	if (!lowerOracleOn()) return;
	const settledRows = settleContractRows(lists);
	for (const part of rows.contracts) {
		const c = part.contract;
		const key = keys.symKeys.get(c.fn)!;
		const fromRows = settledRows.get(key);
		if (fromRows == null) throw new Error(`internal: contract rows give no contract for '${key}'`);
		const slots = new HashSet<string>();
		for (const slot of c.reads.slots) slots.add(slotKey(w, slot));
		const trees = `${c.clone != null ? 1 : 0}|${sortedText(slots)}`;
		if (fromRows != trees) throw new Error(`internal: contract rows settle '${key}' as ${fromRows}, its trees as ${trees}`);
		if (part.clone.name != `${c.fn.name}$lent` || part.clone.modulePath != c.fn.modulePath) throw new Error(`internal: contract rows name the clone of '${key}' '${key}$lent', its trees '${part.clone.name}'`);
		if (w.tables.contracts.get(c.fn) !== c) throw new Error(`internal: contract rows settle '${key}' as a contract the tables do not hold`);
		const held = w.tables.cloneContracts.get(part.clone);
		if ((c.clone != null) != (held === c) || (held != null && held !== c)) throw new Error(`internal: contract rows settle '${key}' with clone choice ${fromRows.charAt(0)}, the tables hold the clone for ${held == null ? "no contract" : "another contract"}`);
	}
}

function globalDeclValue(w: WriteEffects, slot: string): string {
	const type = w.tables.globalSlotTypes.get(slot);
	return type == null ? "absent" : `${lowerTypeKey(type)}|${w.tables.freesNothingGlobals.has(slot) ? 1 : 0}`;
}

function noteGlobalRead(w: WriteEffects, slot: string): void {
	if (lowerReadsOn()) recordLowerRead("", "globalSlotType", slot, globalDeclValue(w, slot));
}

function noteGlobal(w: WriteEffects, sym: Symbol, slot: string, frees: boolean): void {
	if (!lowerReadsOn()) return;
	const type = sym.symbolType == null ? "-" : lowerTypeKey(sym.symbolType);
	recordLowerRead("", "globalSlotType", slot, `${type}|${frees ? 1 : 0}`);
	const rows = w.tables.writeRows;
	if (rows != null && !rows.closed) {
		rows.writtenGlobals.add(slot);
		rows.globals.push({ unit: rows.walkUnit != "" ? rows.walkUnit : w.unit, slot, type, frees });
	}
}

function checkGlobalRows(w: WriteEffects, rows: WriteRows): void {
	const lists: string[][] = rows.units.map((unit: string): string[] => []);
	for (const g of rows.globals) {
		const at = rowUnitAt(rows, g.unit);
		if (at < 0) throw new Error(`internal: globals rows: '${g.slot}' is written by unit '${g.unit}', which has no rows`);
		lists[at].push(`G\t${g.slot}\t${g.type}\t${g.frees ? 1 : 0}`);
	}
	for (let i = 0; i < lists.length; i += 1) {
		const list = lists[i];
		list.sort();
		let at = 0;
		for (let k = 0; k < list.length; k += 1) if (k == 0 || list[k] != list[k - 1]) list[at++] = list[k];
		list.length = at;
		recordUnitFacts("globals", rows.units[i], list);
	}
	if (!lowerOracleOn()) return;
	const settled = new HashMap<string, string>();
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			const value = `${f[2]}|${f[3]}`;
			const known = settled.get(f[1]);
			if (known != null && known != value) throw new Error(`internal: globals rows give '${f[1]}' as ${known} and as ${value}`);
			settled.set(f[1], value);
		}
	}
	for (const slot of rows.writtenGlobals) {
		if (w.tables.globalSlotTypes.has(slot) && !settled.has(slot)) throw new Error(`internal: globals rows lack '${slot}', which its trees write as ${globalDeclValue(w, slot)}`);
	}
	for (const [slot, fromRows] of settled) {
		const trees = w.tables.globalSlotTypes.has(slot) ? globalDeclValue(w, slot) : "-|" + (w.tables.freesNothingGlobals.has(slot) ? "1" : "0");
		if (fromRows != trees) throw new Error(`internal: globals rows settle '${slot}' as ${fromRows}, its trees as ${trees}`);
	}
	rows.closed = true;
}

function unitOfRoutine(w: WriteEffects, rows: WriteRows, sym: Symbol, kind: string): string {
	const unit = bodyUnit(w, sym);
	if (!rows.units.includes(unit)) throw new Error(`internal: ${kind} rows: '${sym.name}' belongs to unit '${unit}', which has no rows`);
	return unit;
}

function retainedRowLists(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys): string[][] {
	const lists: string[][] = rows.units.map((unit: string): string[] => []);
	for (const part of rows.retained) {
		const k = keys.symKeys.get(part.sym)!;
		const list = lists[rowUnitAt(rows, unitOfRoutine(w, rows, part.sym, "retained"))];
		list.push(`B\t${k}\t${part.local}`);
		for (const dep of part.deps) list.push(`D\t${k}\t${dep.param}\t${keys.symKeys.get(dep.callee)!}\t${dep.formal}`);
	}
	for (const list of lists) list.sort();
	return lists;
}

function bitOf(k: int32): int32 {
	return k < 31 ? 1 << k : -1;
}

class RetainedNode {
	local: int32;
	deps: string[][];
	index: int32;
	low: int32;
	onStack: boolean;
	bits: int32;
	done: boolean;
}

function settleRetainedRows(lists: string[][]): HashMap<string, RetainedNode> {
	const nodes = new HashMap<string, RetainedNode>();
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			if (f[0] != "B") continue;
			nodes.set(f[1], { local: parseInt(f[2]) as int32, deps: [], index: -1, low: -1, onStack: false, bits: 0, done: false });
		}
	}
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			if (f[0] == "D") nodes.get(f[1])!.deps.push([f[2], f[3], f[4]]);
		}
	}
	let next: int32 = 0;
	const stack: string[] = [];
	const comp = new HashMap<string, int32>();
	let comps: int32 = 0;
	for (const root of nodes.keys()) {
		if (nodes.get(root)!.index >= 0) continue;
		const frames: { key: string, at: int32 }[] = [{ key: root, at: 0 }];
		const open = (key: string): void => {
			const n = nodes.get(key)!;
			n.index = next;
			n.low = next;
			next += 1;
			stack.push(key);
			n.onStack = true;
		};
		open(root);
		while (frames.length > 0) {
			const top = frames[frames.length - 1];
			const n = nodes.get(top.key)!;
			if (top.at < n.deps.length) {
				const calleeKey = n.deps[top.at][1];
				top.at += 1;
				const c = nodes.get(calleeKey);
				if (c == null) throw new Error(`internal: retained rows: '${top.key}' passes a parameter to '${calleeKey}', which no unit's rows give`);
				if (c.index < 0) {
					open(calleeKey);
					frames.push({ key: calleeKey, at: 0 });
				} else if (c.onStack && c.index < n.low) {
					n.low = c.index;
				}
				continue;
			}
			frames.pop();
			if (frames.length > 0) {
				const parent = nodes.get(frames[frames.length - 1].key)!;
				if (n.low < parent.low) parent.low = n.low;
			}
			if (n.low != n.index) continue;
			const members: string[] = [];
			let m: string;
			do {
				m = stack.pop()!;
				nodes.get(m)!.onStack = false;
				comp.set(m, comps);
				members.push(m);
			} while (m != top.key);
			for (const member of members) {
				const node = nodes.get(member)!;
				let bits = node.local;
				for (const dep of node.deps) {
					const k = parseInt(dep[0]) as int32;
					const calleeNode = nodes.get(dep[1])!;
					if (comp.get(dep[1]) == comps || (calleeNode.bits & (1 << (parseInt(dep[2]) as int32))) != 0) bits = bits | bitOf(k);
				}
				node.bits = bits;
				node.done = true;
			}
			comps += 1;
		}
	}
	return nodes;
}

function checkRetainedRows(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys): void {
	const lists = retainedRowLists(w, rows, keys);
	for (let i = 0; i < rows.units.length; i += 1) recordUnitFacts("retained", rows.units[i], lists[i]);
	if (!lowerOracleOn()) return;
	const settledRows = settleRetainedRows(lists);
	for (const part of rows.retained) {
		const key = keys.symKeys.get(part.sym)!;
		const fromRows = settledRows.get(key)!.bits;
		const known = w.tables.retainedParams.get(part.sym);
		if (known == null || known != fromRows) throw new Error(`internal: retained rows settle '${key}' as ${fromRows}, its trees as ${known}`);
	}
}

function viewRowLists(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys): string[][] {
	const lists: string[][] = rows.units.map((unit: string): string[] => []);
	for (const part of rows.views) {
		const k = keys.symKeys.get(part.sym)!;
		const list = lists[rowUnitAt(rows, unitOfRoutine(w, rows, part.sym, "view"))];
		list.push(`V\t${k}\t${part.fail ? 1 : 0}`);
		for (const slot of part.slots) list.push(`S\t${k}\t${slotKey(w, slot)}`);
		for (const callee of part.callees) list.push(`E\t${k}\t${keys.symKeys.get(callee)!}`);
	}
	for (const list of lists) {
		list.sort();
		let at = 0;
		for (let i = 0; i < list.length; i += 1) if (i == 0 || list[i] != list[i - 1]) list[at++] = list[i];
		list.length = at;
	}
	return lists;
}

class ViewNode {
	unknown: boolean;
	slots: HashSet<string>;
	callees: string[];
}

function settleViewRows(lists: string[][]): HashMap<string, ViewNode> {
	const nodes = new HashMap<string, ViewNode>();
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			if (f[0] == "V") nodes.set(f[1], { unknown: f[2] == "1", slots: new HashSet<string>(), callees: [] });
		}
	}
	const callers = new HashMap<string, string[]>();
	for (const list of lists) {
		for (const row of list) {
			const f = row.split("\t");
			if (f[0] == "S") nodes.get(f[1])!.slots.add(f[2]);
			else if (f[0] == "E") {
				if (!nodes.has(f[2])) throw new Error(`internal: view rows: '${f[1]}' returns through '${f[2]}', which no unit's rows give`);
				nodes.get(f[1])!.callees.push(f[2]);
				const list2 = callers.get(f[2]);
				if (list2 == null) callers.set(f[2], [f[1]]);
				else list2.push(f[1]);
			}
		}
	}
	const pending: string[] = [];
	for (const key of nodes.keys()) pending.push(key);
	while (pending.length > 0) {
		const key = pending.pop()!;
		const n = nodes.get(key)!;
		let changed = false;
		for (const calleeKey of n.callees) {
			const c = nodes.get(calleeKey)!;
			if (c.unknown && !n.unknown) { n.unknown = true; changed = true; }
			for (const slot of c.slots) if (!n.slots.has(slot)) { n.slots.add(slot); changed = true; }
		}
		if (changed) for (const caller of callers.get(key) ?? []) pending.push(caller);
	}
	return nodes;
}

function checkViewRows(w: WriteEffects, rows: WriteRows, keys: WriteRowKeys): void {
	const lists = viewRowLists(w, rows, keys);
	for (let i = 0; i < rows.units.length; i += 1) recordUnitFacts("views", rows.units[i], lists[i]);
	if (!lowerOracleOn()) return;
	const settledRows = settleViewRows(lists);
	for (const part of rows.views) {
		const key = keys.symKeys.get(part.sym)!;
		const memo = w.tables.viewReturns.get(part.sym);
		const unknown = w.tables.viewReturnsUnknown.has(part.sym);
		if (memo == null && !unknown) continue;
		const n = settledRows.get(key)!;
		const fromRows = n.unknown ? "unknown" : sortedText(n.slots);
		const trees = new HashSet<string>();
		if (memo != null) for (const slot of memo) trees.add(slotKey(w, slot));
		const fromTrees = unknown ? "unknown" : sortedText(trees);
		if (fromRows != fromTrees) throw new Error(`internal: view rows settle '${key}' as ${fromRows}, its trees as ${fromTrees}`);
	}
}

// A callee with a body writes the elements of an argument it takes by address only as its summary says: the
// element stores, resizes and rebindings it makes through that `ref` parameter, mapped onto the argument, and
// the typed slots it writes. A native or unknown callee may write anything it is handed by address.
function writesArgumentsBySummary(w: WriteEffects, call: Node): boolean {
	const sym = call.resolvedSym;
	return isRoutineSym(sym) && !runsNativeOnC(w, sym!);
}

// A view of the array an argument passes by address is stranded only when the callee rebinds or resizes that
// array, which its summary records as a write through the `ref` parameter; writing elements leaves the buffer.
function rebindsByAddress(w: WriteEffects, call: Node, parts: WriteSummary[], at: int32): boolean {
	if (!writesArgumentsBySummary(w, call) || at >= 31) return true;
	return parts.some((p: WriteSummary): boolean => p.unknown || p.paramCalls.length > 0 || (p.refParamWrites & (1 << at)) != 0);
}

function callWriteParts(w: WriteEffects, call: Node, defs: LocalDefs | null, bySummary: boolean = false, ownView: int32 = -1): WriteSummary[] {
	const s = newSummary(SummaryKind.Routine, null, []);
	const parts = [s];
	if (call.kind == NodeKind.CallExpr && isLifecycleOp(w, call)) return parts;
	if (call.kind == NodeKind.CallExpr && !(bySummary && writesArgumentsBySummary(w, call))) addressWrites(w, s, call, null, false);
	const callees = call.kind == NodeKind.NewExpr ? constructionsOf(w, call) : calleesOf(w, call, s, null, null, null, defs);
	for (const a of call.kind == NodeKind.NewExpr ? (call.data as NewExprData).newArguments : (call.data as CallExprData).arguments) {
		if (a != null && mayBeFunctionValue(a.nodeType) && !isCellCall(a) && !isLentCallback(w, a) && !routinesOf(w, a, null, null, defs, 0, callees)) markUnknown(s);
	}
	const args = call.kind == NodeKind.CallExpr ? (call.data as CallExprData).arguments : [];
	for (const each of callees) {
		const known = reloadsApart(w, s, each) ? publishedSummary(w, s, each.kind, each.sym!) : each;
		if (known == null) {
			markUnknown(s);
			continue;
		}
		const c = settled(w, known);
		parts.push(c);
		for (let i = 0; i < args.length && i < 31; i += 1) {
			if ((c.refParamWrites & (1 << i)) != 0 && args[i] != null) refParamWriteAt(w, s, args[i], null, null);
			if (i != ownView && (c.refParamElementWrites & (1 << i)) != 0 && args[i] != null) elementWritesAt(w, s, args[i], null, refParamTarget(w, c, i));
		}
		if (call.kind == NodeKind.CallExpr) vecResizedByAddress(w, s, call, c, null);
	}
	return parts;
}

function partsMayWrite(w: WriteEffects, parts: WriteSummary[], slots: string[]): boolean {
	for (const p of parts) {
		if (mayWriteAny(w, p, slots)) return true;
	}
	return false;
}

const SUBMITS_JOINED_BEFORE_FRAME_EXIT: readonly string[] = ["msSpawnSlotSubmit", "msSpawnTaskSubmit", "msSpawnHeldSubmit", "msSpawnIntoHeldSubmit"];

const ARG_RETAINED: int32 = -1;
const ARG_NOT_RETAINED: int32 = -2;

// The formal a call's argument lands in when the callee's answer decides whether the argument is
// retained, else ARG_RETAINED or ARG_NOT_RETAINED.
function retentionFormal(call: Node, ai: int32): int32 {
	const called = call.resolvedSym;
	if (!isRoutineSym(called)) return ARG_RETAINED;
	if (SUBMITS_JOINED_BEFORE_FRAME_EXIT.some((name: string): boolean => isRuntimeProcSym(called, name))) return ARG_NOT_RETAINED;
	const sym = findOverloadImpl(called!) ?? called!;
	const fi = ai + (call.flags.has(NodeFlag.ExtCall) ? 1 : 0);
	const formals = sym.symbolType != null && sym.symbolType.kind == TypeKind.Function ? sym.symbolType.typeChildren : null;
	if (formals == null || fi >= formals.length || formals[fi] == null || isSinkTypeForParam(formals[fi])) return ARG_RETAINED;
	return fi;
}

function retentionCallee(call: Node): Symbol {
	const called = call.resolvedSym!;
	return findOverloadImpl(called) ?? called;
}

export function retainsArg(w: WriteEffects, call: Node, ai: int32): boolean {
	const fi = retentionFormal(call, ai);
	if (fi == ARG_RETAINED) return true;
	if (fi == ARG_NOT_RETAINED) return false;
	return retainsParam(w, retentionCallee(call), fi);
}

function paramAlwaysRetained(w: WriteEffects, sym: Symbol, i: int32): boolean {
	return i < 0 || i >= 31 || runsNativeOnC(w, sym) || dispatchEntryFor(w.tables.dispatchRegistry, sym) != null || suspendsAcrossLowering(w, sym);
}

// A parameter that reaches a routine of its own recursive component is taken as retained, so the answer
// for every member is the same whichever member is asked first: a member finished while the component is
// still open keeps the bits it computed, and the component's readers see them only once its root is done.
export function retainsParam(w: WriteEffects, sym: Symbol, i: int32): boolean {
	if (paramAlwaysRetained(w, sym, i)) return true;
	if (apartBody(w, sym)) {
		const facts = publishedFacts(w, w.unit, sym);
		if (facts == null) return true;
		const bits = facts.retained.get(sym);
		if (bits == null) throw unpublished(sym, "retained parameters");
		if (lowerReadsOn()) recordLowerRead(bodyUnit(w, sym), "retainedParams", lowerSymKey(sym), `${bits}`);
		return (bits & (1 << i)) != 0;
	}
	const tables = w.tables;
	const known = tables.retainedParams.get(sym);
	readBodyOf(w, bodyUnit(w, sym));
	if (known != null) {
		if (lowerReadsOn()) recordLowerRead(bodyUnit(w, sym), "retainedParams", lowerSymKey(sym), `${known}`);
		if (!tables.retainedOpen.has(sym)) return (known & (1 << i)) != 0;
		if (tables.retainedPath.length > 0) {
			const from = tables.retainedPath[tables.retainedPath.length - 1];
			const reach = tables.retainedIndex.get(sym)!;
			if (reach < tables.retainedLow.get(from)!) tables.retainedLow.set(from, reach);
		}
		return true;
	}
	const index = tables.retainedIndex.size as int32;
	tables.retainedIndex.set(sym, index);
	tables.retainedLow.set(sym, index);
	tables.retainedStack.push(sym);
	tables.retainedPath.push(sym);
	tables.retainedOpen.add(sym);
	tables.retainedParams.set(sym, -1);
	const decl = routineDecl(w, sym);
	const body = routineBody(decl);
	const rows = w.tables.writeRows;
	const part: RetainedPart = { sym, local: -1, deps: [] };
	const bits = body != null && decl!.paramSyms != null ? retainedParams(w, body, decl!.paramSyms!, rows != null ? part : null) : -1;
	if (rows != null) rows.retained.push(part);
	tables.retainedParams.set(sym, bits);
	tables.retainedPath.pop();
	const low = tables.retainedLow.get(sym)!;
	if (lowerReadsOn()) recordLowerRead(bodyUnit(w, sym), "retainedParams", lowerSymKey(sym), `${bits}`);
	if (low < index) {
		if (tables.retainedPath.length > 0) {
			const parent = tables.retainedPath[tables.retainedPath.length - 1];
			if (low < tables.retainedLow.get(parent)!) tables.retainedLow.set(parent, low);
		}
		return true;
	}
	let member: Symbol;
	do {
		member = tables.retainedStack.pop()!;
		tables.retainedOpen.delete(member);
	} while (member !== sym);
	return (bits & (1 << i)) != 0;
}

function suspendsAcrossLowering(w: WriteEffects, sym: Symbol): boolean {
	if (routineSuspends(sym)) return true;
	if (apartBody(w, sym)) return sym.declNode != null && sym.declNode.flags.has(NodeFlag.WasAsync);
	const decl = routineDecl(w, sym);
	return decl != null && decl.flags.has(NodeFlag.WasAsync);
}

function retainedParams(w: WriteEffects, body: Node, params: Symbol[], part: RetainedPart | null): int32 {
	let bits: int32 = 0;
	let local: int32 = 0;
	const retain = (n: Node): void => {
		if (n.kind == NodeKind.Identifier && n.resolvedSym != null) {
			const k = paramIndex(params, n.resolvedSym!);
			if (k >= 0) {
				bits = bits | (k < 31 ? 1 << k : -1);
				local = local | (k < 31 ? 1 << k : -1);
			}
		}
		forEachChild(n, retain);
	};
	const step = (n: Node): void => {
		if (isScopeBoundary(n) || n.kind == NodeKind.Identifier) {
			retain(n);
			return;
		}
		if (n.kind != NodeKind.CallExpr) {
			forEachChild(n, step);
			return;
		}
		const cd = n.data as CallExprData;
		const callee = cd.callee != null ? skipConvDfa(cd.callee) : null;
		if (callee != null && !(callee.kind == NodeKind.Identifier && callee.resolvedSym != null && paramIndex(params, callee.resolvedSym!) >= 0)) step(callee);
		for (let ai = 0; ai < cd.arguments.length; ai += 1) {
			const a = cd.arguments[ai];
			if (a == null) continue;
			const t = skipConvDfa(a);
			if (t.kind == NodeKind.Identifier && t.resolvedSym != null && paramIndex(params, t.resolvedSym!) >= 0) {
				const retained = retainsArg(w, n, ai as int32);
				const fi = part != null ? retentionFormal(n, ai as int32) : ARG_RETAINED;
				if (fi >= 0 && !paramAlwaysRetained(w, retentionCallee(n), fi)) {
					const k = paramIndex(params, t.resolvedSym!);
					part!.deps.push({ param: k as int32, callee: retentionCallee(n), formal: fi });
					if (retained) bits = bits | (k < 31 ? 1 << k : -1);
					continue;
				}
				if (!retained) continue;
			}
			step(a);
		}
	};
	step(body);
	if (part != null) part.local = local;
	return bits;
}

// The slots a view call's result is reached through below its arguments: the steps every
// return of the callee takes from a parameter or a Readonly module constant, closed over the
// view calls it returns through. Null when a return is not such a path or the callee's body
// is unknown, so the caller keeps treating the result as reachable from any heap slot.
export function viewReturnSlots(w: WriteEffects, call: Node): string[] | null {
	const sym = calledRoutine(call);
	if (sym == null || runsNativeOnC(w, sym) || dispatchEntryFor(w.tables.dispatchRegistry, sym) != null) return null;
	const rows = w.tables.writeRows;
	if (rows != null && rows.viewStack.length > 0) {
		const frame = rows.viewStack[rows.viewStack.length - 1];
		if (!frame.callees.includes(sym)) frame.callees.push(sym);
	}
	const slots = routineReturnSlots(w, sym);
	if (lowerReadsOn()) recordLowerRead(bodyUnit(w, sym), "viewReturns", lowerSymKey(sym), slots == null ? "null" : slotsText(w, slots));
	return slots;
}

function routineReturnSlots(w: WriteEffects, sym: Symbol): string[] | null {
	if (apartBody(w, sym)) {
		const facts = publishedFacts(w, w.unit, sym);
		if (facts == null || facts.viewsUnknown.has(sym)) return null;
		const slots = facts.viewSlots.get(sym);
		if (slots == null) throw unpublished(sym, "view-return slots");
		return slots;
	}
	const known = w.tables.viewReturns.get(sym);
	readBodyOf(w, bodyUnit(w, sym));
	if (known != null) return known;
	if (w.tables.viewReturnsUnknown.has(sym)) return null;
	const open = w.tables.viewReturnsOpen.indexOf(sym);
	if (open >= 0) {
		if (open < w.tables.viewReturnsReach) w.tables.viewReturnsReach = open as int32;
		return [];
	}
	const decl = routineDecl(w, sym);
	const body = routineBody(decl);
	const rows = w.tables.writeRows;
	const frame: ViewPart = { sym, fail: decl == null || body == null, slots: [], callees: [] };
	if (rows != null && !rows.viewSeen.has(sym)) {
		rows.viewSeen.add(sym);
		rows.views.push(frame);
	}
	if (decl == null || body == null) return null;
	if (rows != null) rows.viewStack.push(frame);
	const depth = w.tables.viewReturnsOpen.length as int32;
	const outerReach = w.tables.viewReturnsReach;
	w.tables.viewReturnsReach = depth;
	w.tables.viewReturnsOpen.push(sym);
	const out: string[] = [];
	const ok = returnArmsSlots(w, body, decl.paramSyms, localDefs(w, body), out);
	if (rows != null) rows.viewStack.pop();
	w.tables.viewReturnsOpen.pop();
	if (w.tables.viewReturnsReach >= depth) {
		if (ok) w.tables.viewReturns.set(sym, out);
		else w.tables.viewReturnsUnknown.add(sym);
	}
	w.tables.viewReturnsReach = w.tables.viewReturnsReach < outerReach ? w.tables.viewReturnsReach : outerReach;
	return ok ? out : null;
}

function returnArmsSlots(w: WriteEffects, n: Node, params: Symbol[] | null, d: LocalDefs, out: string[]): boolean {
	if (isScopeBoundary(n)) return true;
	if (n.kind == NodeKind.ReturnStmt) {
		const arg = (n.data as ReturnStmtData).argument;
		return arg == null || pathFromParams(w, arg, params, d, new HashSet<Symbol>(), out);
	}
	let ok = true;
	forEachChild(n, (c: Node): void => { if (ok && !returnArmsSlots(w, c, params, d, out)) ok = false; });
	return ok;
}

function pathFromParams(w: WriteEffects, n: Node, params: Symbol[] | null, d: LocalDefs, seen: HashSet<Symbol>, out: string[]): boolean {
	const t = skipConvDfa(n);
	match (t.kind) {
		NodeKind.NullLiteral => { return true; },
		NodeKind.ConditionalExpr => {
			const cd = t.data as ConditionalExprData;
			return pathFromParams(w, cd.ternaryConsequent, params, d, seen, out) && pathFromParams(w, cd.ternaryAlternate, params, d, seen, out);
		},
		NodeKind.BinaryExpr => {
			const bd = t.data as BinaryExprData;
			if (bd.operator != "??") return viewFail(w);
			return pathFromParams(w, bd.left, params, d, seen, out) && pathFromParams(w, bd.right, params, d, seen, out);
		},
		NodeKind.MemberExpr => {
			viewSlot(w, out, stepSlot(w, t)!);
			return pathFromParams(w, (t.data as MemberExprData).object, params, d, seen, out);
		},
		NodeKind.ArrayAccess => {
			viewSlot(w, out, stepSlot(w, t)!);
			return pathFromParams(w, (t.data as ArrayAccessData).array, params, d, seen, out);
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => { return pathFromParams(w, (t.data as HiddenDerefData).expr, params, d, seen, out); },
		NodeKind.MoveExpr => { return pathFromParams(w, (t.data as MoveExprData).moveArg, params, d, seen, out); },
		NodeKind.CallExpr => {
			if (readsUnownedEdge(t)) {
				viewSlot(w, out, UNOWNED_TARGET_SLOT);
				return pathFromParams(w, (t.data as CallExprData).arguments[0], params, d, seen, out);
			}
			const projected = loweredAccessStep(t);
			if (projected != null) {
				if (projected == ELEMENT_SLOT) viewSlot(w, out, heldSlot(w, ELEMENT_SLOT, (t.data as CallExprData).arguments[0].nodeType));
				return pathFromParams(w, (t.data as CallExprData).arguments[0], params, d, seen, out);
			}
			if (!isViewCall(t)) return viewFail(w);
			const inner = viewReturnSlots(w, t);
			if (inner == null) {
				const callee = calledRoutine(t);
				if (callee == null || runsNativeOnC(w, callee) || dispatchEntryFor(w.tables.dispatchRegistry, callee) != null) viewFail(w);
				return false;
			}
			for (const slot of inner) out.push(slot);
			const sources: Node[] = [];
			viewCallSources(t, sources);
			for (const a of sources) {
				if (containsPointer(a.nodeType, 0) && !pathFromParams(w, a, params, d, seen, out)) return false;
			}
			return true;
		},
		NodeKind.Identifier => {
			const sym = t.resolvedSym;
			if (sym == null) return (t.data as IdentifierData).name == "this" || viewFail(w);
			if (paramIndex(params, sym) >= 0 || (t.data as IdentifierData).name == "this") return true;
			if (isModuleState(sym)) {
				viewSlot(w, out, globalSlot(sym));
				return true;
			}
			if (!isLocal(sym) || d.spoiled.has(sym)) return viewFail(w);
			if (seen.has(sym)) return true;
			seen.add(sym);
			const k = d.index.get(sym) ?? -1;
			if (k < 0) return viewFail(w);
			for (const src of d.sources[k]) {
				if (!pathFromParams(w, src, params, d, seen, out)) return false;
			}
			return true;
		},
		_ => { return viewFail(w); },
	};
}

function viewFail(w: WriteEffects): boolean {
	const rows = w.tables.writeRows;
	if (rows != null && rows.viewStack.length > 0) rows.viewStack[rows.viewStack.length - 1].fail = true;
	return false;
}

function viewSlot(w: WriteEffects, out: string[], slot: string): void {
	out.push(slot);
	const rows = w.tables.writeRows;
	if (rows != null && rows.viewStack.length > 0) rows.viewStack[rows.viewStack.length - 1].slots.push(slot);
}

export function stepSlot(w: WriteEffects, n: Node): string | null {
	match (n.kind) {
		NodeKind.Identifier => { return n.resolvedSym != null ? rootSlot(w, n.resolvedSym!) : null; },
		NodeKind.MemberExpr => { return heldSlot(w, fieldSlot((n.data as MemberExprData).property), (n.data as MemberExprData).object.nodeType); },
		NodeKind.ArrayAccess => { return heldSlot(w, ELEMENT_SLOT, (n.data as ArrayAccessData).array.nodeType); },
		_ => { return null; },
	};
}

export function mayWrite(w: WriteEffects, n: Node, slots: string[], defs: LocalDefs | null): boolean {
	if (n.kind != NodeKind.BinaryExpr) return partsMayWrite(w, callWriteParts(w, n, defs), slots);
	if (!isAssignOp((n.data as BinaryExprData).operator)) return false;
	const writes = newSummary(SummaryKind.Routine, null, []);
	const target = (n.data as BinaryExprData).left;
	writeTarget(w, writes, target, null, false, null);
	const hooks = target.nodeType != null ? hookSummary(w, target.nodeType!, w.unit) : null;
	if (hooks != null) absorb(w, writes, { call: null, callee: settled(w, hooks) });
	return mayWriteAny(w, writes, slots);
}

export function callerDefsOf(w: WriteEffects, body: Node): LocalDefs {
	return localDefs(w, body);
}

export function callsPlainRoutine(call: Node): boolean {
	return isRoutineSym(call.resolvedSym);
}

export function reachesModuleState(w: WriteEffects, call: Node, defs: LocalDefs | null): boolean {
	for (const writes of callWriteParts(w, call, defs)) {
		if (writes.unknown || writes.paramCalls.length > 0) return true;
		for (const slot of writes.slots) {
			if (slot.startsWith("G:")) return true;
		}
	}
	return false;
}

export function runsHooks(w: WriteEffects, target: Node): boolean {
	return target.nodeType != null && hookSummary(w, target.nodeType!, w.unit) != null;
}

// A `ref` parameter may point at any location, so a borrow read through one is ended by any write that can
// release a value; a write of a value that frees nothing (a number, a struct of numbers) releases none. A
// struct borrow names its own fields among the slots it reads, so it still sees such a write.
function mayRelease(w: WriteEffects, written: string): boolean {
	if (written.startsWith("G:")) {
		noteGlobalRead(w, written);
		return !w.tables.freesNothingGlobals.has(written);
	}
	const value = slotValueType(w, written);
	return value == null || !freesNothing(w, value);
}

// The value a written slot replaces, or for an append the elements it moves, holds the place a `ref` parameter
// points at only when that value can own one of the place's type.
function mayHoldPlace(w: WriteEffects, written: string, place: Type | null): boolean {
	if (place == null) return true;
	const holder = slotHolder(w, written);
	const value = isAppendSlot(written) ? (holder != null && holder.kind == TypeKind.Array ? holder.typeReturn : null) : slotValueType(w, written);
	return value == null || canOwn(w, place, value);
}

function mayWriteAny(w: WriteEffects, writes: WriteSummary, slots: string[]): boolean {
	if (writes.unknown || writes.paramCalls.length > 0) return true;
	if (slots.length > 0 && writes.slotSet.has(REF_PARAM_ROOT_SLOT)) return true;
	for (const slot of slots) {
		if (bareSlot(slot) == REF_PARAM_ROOT_SLOT) {
			const place = slotHolder(w, slot);
			if (writes.slots.some((written: string): boolean => mayRelease(w, written) && mayHoldPlace(w, written, place))) return true;
			continue;
		}
		if (slot == ANY_HEAP_SLOT ? writes.slots.length > 0 : writes.slotSet.has(slot)) return true;
		if (slot == ANY_HEAP_SLOT) continue;
		for (const written of writes.slots) {
			if (slotMayHit(w, written, slot)) return true;
		}
	}
	return false;
}

export function resizeSlots(w: WriteEffects, array: Node, out: string[]): void {
	for (const slot of addressSlots([heldSlot(w, ELEMENT_SLOT, array.nodeType)])) out.push(slot);
}

export function pathSlots(w: WriteEffects, n: Node, out: string[]): Symbol | null {
	const t = skipConvDfa(n);
	match (t.kind) {
		NodeKind.Identifier => {
			const sym = t.resolvedSym;
			const slot = sym != null ? rootSlot(w, sym) : null;
			if (slot != null) out.push(slot!);
			return sym;
		},
		NodeKind.MemberExpr => {
			const md = t.data as MemberExprData;
			const root = pathSlots(w, md.object, out);
			out.push(heldSlot(w, fieldSlot(md.property), md.object.nodeType));
			return root;
		},
		NodeKind.ArrayAccess => {
			const cell = jsCellPlace(t);
			if (cell != null) return pathSlots(w, cell, out);
			const root = pathSlots(w, (t.data as ArrayAccessData).array, out);
			out.push(heldSlot(w, ELEMENT_SLOT, (t.data as ArrayAccessData).array.nodeType));
			return root;
		},
		NodeKind.ArrayLiteral => {
			const boxed = jsBoxedVariable(t);
			return boxed != null ? pathSlots(w, boxed, out) : null;
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => { return pathSlots(w, (t.data as HiddenDerefData).expr, out); },
		NodeKind.CallExpr => {
			const projected = loweredAccessStep(t);
			if (projected == null) return null;
			const base = (t.data as CallExprData).arguments[0];
			const root = pathSlots(w, base, out);
			if (projected == ELEMENT_SLOT) out.push(heldSlot(w, ELEMENT_SLOT, base.nodeType));
			return root;
		},
		_ => { return null; },
	};
}

// The counted arrays and strings a view argument was cut from, as paths inside it. A span local is read
// through its one definition. A view a call returns reads storage below what the call is handed, which
// keeping a struct copy or an object handle does not keep when the call is bound to a temporary first or
// is handed an object, so its sources are the paths the callee reads there.
export function viewSources(w: WriteEffects, arg: Node | null, defs: LocalDefs | null): Node[] {
	if (arg == null || arg.nodeType == null) return [];
	return storageBelowCall(w, arg, defs) ?? spanSources(arg, spanLocalDefinition(defs));
}

export function storageBelowCall(w: WriteEffects, view: Node, defs: LocalDefs | null): Node[] | null {
	let at = skipConvDfa(view);
	let named = at;
	while (named.kind == NodeKind.HiddenDeref) named = skipConvDfa((named.data as HiddenDerefData).expr);
	if (named.kind == NodeKind.CallExpr && borrowsReferenceValue(named.nodeType)) {
		at = named;
	} else if (named.kind == NodeKind.Identifier && (carriesViewInValue(named.nodeType) || borrowsReferenceValue(named.nodeType) || borrowsReferenceValue(named.resolvedSym != null ? named.resolvedSym!.symbolType : null))) {
		const def = spanLocalDefinition(defs)(named);
		if (def == null) return null;
		at = def;
	}
	if (at.kind != NodeKind.CallExpr) return null;
	if (!carriesViewInValue(at.nodeType) && !borrowsReferenceValue(at.nodeType)) {
		const found = spanSources(at, spanLocalDefinition(defs));
		if (found.length == 0 || !found.every((source: Node): boolean => isSharedObject(source.nodeType))) return null;
	}
	return viewStorageBelow(w, at);
}

function carriesViewInValue(t: Type | null): boolean {
	const at = skipModifier(t);
	return at != null && at.kind != TypeKind.Span && at.kind != TypeKind.Borrow && isViewType(at);
}

function isSharedObject(t: Type | null): boolean {
	const at = skipModifier(t);
	const held = at != null && at.kind == TypeKind.Ref ? skipModifier(at.typeReturn) : null;
	return held != null && (held.kind == TypeKind.Struct || held.kind == TypeKind.GenericInstance);
}

function keptByHandle(t: Type | null): boolean {
	const at = skipModifier(t);
	return at != null && (at.kind == TypeKind.String || at.kind == TypeKind.Ref);
}

// The storage a view call's result reads, rebuilt over the call's arguments: for each return of the callee
// and of every override the call may dispatch to, the field chain from a parameter to each counted array or
// string the returned view reads, or to the value a returned borrow points at. Null when a return reaches
// storage any other way (an element, a local, an unknown body), because no path at the call names it then.
function viewStorageBelow(w: WriteEffects, call: Node): Node[] | null {
	if (!isViewCall(call) && !isViewType(call.nodeType)) return null;
	const sym = calledRoutine(call);
	if (sym == null) return null;
	const routines: Symbol[] = [sym];
	const entry = dispatchEntryFor(w.tables.dispatchRegistry, sym);
	if (entry != null) {
		if (entry.overloaded || w.tables.unitClosures.size > 0) return null;
		for (const o of dispatchOverridesFor(w.tables.dispatchRegistry, entry.classSym, entry.methodName)) routines.push(o.sym);
	}
	const out: Node[] = [];
	for (const routine of routines) {
		if (!returnedStorageOver(w, routine, call, out)) return null;
	}
	return out;
}

function returnedStorageOver(w: WriteEffects, sym: Symbol, call: Node, out: Node[]): boolean {
	if (runsNativeOnC(w, sym)) return false;
	const paths = apartBody(w, sym) ? publishedStorage(w, sym) : storagePaths(w, sym);
	if (paths == null) return false;
	for (const path of paths) {
		const read = storageOverCall(path, call);
		if (read == null || !keptByHandle(read.nodeType)) return false;
		out.push(read);
	}
	return true;
}

function publishedStorage(w: WriteEffects, sym: Symbol): StoragePath[] | null {
	const facts = publishedFacts(w, w.unit, sym);
	if (facts == null) return null;
	const paths = facts.storage.get(sym) ?? null;
	if (lowerReadsOn()) recordLowerRead(bodyUnit(w, sym), "returnedStorage", lowerSymKey(sym), storageText(w, paths));
	return paths;
}

function mayReturnView(sym: Symbol): boolean {
	const ret = sym.symbolType != null && sym.symbolType!.kind == TypeKind.Function ? sym.symbolType!.typeReturn : null;
	return returnsView(ret) || isViewType(ret);
}

function storagePaths(w: WriteEffects, sym: Symbol): StoragePath[] | null {
	const decl = routineDecl(w, sym);
	const body = routineBody(decl);
	if (decl == null || body == null) return null;
	const definitionOf = spanLocalDefinition(localDefs(w, body));
	const returned: Node[] = [];
	if (!returnedValues(body, returned)) return null;
	const params = decl.paramSyms;
	const thisFirst = params != null && params!.length > 0 && params![0].name == "this";
	const paths: StoragePath[] = [];
	for (const value of returned) {
		const storage = spanSources(value, definitionOf);
		for (const read of storage.length > 0 ? storage : [value]) {
			const path: StoragePath = { param: -1, thisFirst, steps: [], indexes: [], types: [] };
			if (!pathFromParam(read, params, path)) return null;
			paths.push(path);
		}
	}
	return paths;
}

function pathFromParam(read: Node, params: Symbol[] | null, path: StoragePath): boolean {
	const t = skipConvDfa(read);
	if (t.kind == NodeKind.HiddenDeref || t.kind == NodeKind.HiddenAddr) return pathFromParam((t.data as HiddenDerefData).expr, params, path);
	if (t.kind == NodeKind.ArrayAccess) {
		const ad = t.data as ArrayAccessData;
		const at = skipConvDfa(ad.index);
		if (!pathFromParam(ad.array, params, path) || at.kind != NodeKind.NumberLiteral) return false;
		path.steps.push("");
		path.indexes.push(at);
		path.types.push(t.nodeType);
		return true;
	}
	if (t.kind == NodeKind.MemberExpr) {
		const md = t.data as MemberExprData;
		if (!pathFromParam(md.object, params, path)) return false;
		path.steps.push(md.property);
		path.indexes.push(null);
		path.types.push(null);
		return true;
	}
	if (t.kind != NodeKind.Identifier) return false;
	path.param = t.resolvedSym != null ? paramIndex(params, t.resolvedSym!) : -1;
	return path.param >= 0 || (t.data as IdentifierData).name == "this";
}

function storageOverCall(path: StoragePath, call: Node): Node | null {
	const args = (call.data as CallExprData).arguments;
	const receiver = receiverOf(call);
	const first = receiver == null ? 0 : (path.thisFirst ? 1 : (call.flags.has(NodeFlag.ExtCall) && !call.flags.has(NodeFlag.ExtStatic) ? 1 : 0));
	const k = path.param;
	let at: Node | null = null;
	if (k < 0) at = receiver ?? (args.length > 0 ? args[0] : null);
	else if (k < first) at = receiver;
	else if (k - first < args.length) at = args[k - first];
	let read = at != null ? cloneTargetIfPure(at) : null;
	for (let i = 0; i < path.steps.length && read != null; i += 1) {
		const index = path.indexes[i];
		if (index != null) {
			const element = makeArrayAccess(read!, cloneTargetIfPure(index)!, call.location);
			element.nodeType = path.types[i];
			read = element;
			continue;
		}
		const step = makeMember(read!, path.steps[i], call.location);
		step.nodeType = declaredFieldType(read!.nodeType, path.steps[i]);
		read = step.nodeType != null ? step : null;
	}
	return read;
}

function returnedValues(n: Node, out: Node[]): boolean {
	if (isScopeBoundary(n)) return true;
	if (n.kind == NodeKind.ReturnStmt) {
		const value = (n.data as ReturnStmtData).argument;
		if (value != null) out.push(value);
		return value != null;
	}
	let ok = true;
	forEachChild(n, (c: Node): void => { if (ok && !returnedValues(c, out)) ok = false; });
	return ok;
}

export function spanLocalDefinition(defs: LocalDefs | null): (local: Node) => Node | null {
	return (local: Node): Node | null => {
		const def = oneDefinitionOf(defs, local.resolvedSym);
		return def == null ? null : spanLiteralWithHoistedDataPointerInlined(defs, def);
	};
}

function oneDefinitionOf(defs: LocalDefs | null, sym: Symbol | null): Node | null {
	if (defs == null || sym == null) return null;
	const k = defs.index.get(sym) ?? -1;
	return k >= 0 && !defs.spoiled.has(sym) && defs.sources[k].length == 1 ? skipConvDfa(defs.sources[k][0]) : null;
}

function spanLiteralWithHoistedDataPointerInlined(defs: LocalDefs | null, def: Node): Node {
	if (def.kind != NodeKind.ObjectLiteral) return def;
	const data = (def.data as ObjectLiteralData).keys.indexOf("data");
	if (data < 0) return def;
	const held = skipConvDfa((def.data as ObjectLiteralData).properties[data]);
	const slot = held.kind == NodeKind.Identifier ? oneDefinitionOf(defs, held.resolvedSym) : null;
	if (slot == null || slot.kind != NodeKind.CallExpr) return def;
	return replaceInExpr(cloneNodeKeepSem(def), (n: Node): Node => n.kind == NodeKind.Identifier && n.resolvedSym === held.resolvedSym ? makeHiddenStdConv(cloneNodeKeepSem(slot), n.nodeType!, n.location) : n);
}

// A Borrow of a class is the reference itself (LANG.md Borrowed References; C passes the pointer, `borrowIsPointer`),
// so the callee reads the object the place held at the call, which a write to that place does not change.
export function borrowsReferenceValue(t: Type | null): boolean {
	const b = skipModifier(t);
	if (b == null || b.kind != TypeKind.Borrow) return false;
	const held = skipModifier(b.typeReturn);
	const inner = held != null && held.kind == TypeKind.Union ? unwrapRefNullUnion(held) : held;
	return inner != null && inner.kind == TypeKind.Ref && isClassOrArrayRef(inner);
}

// The expression a call reads for an argument: for a Borrow of a class, the place the borrow was taken from,
// because the callee holds the object that place holds.
export function borrowedReferenceRead(arg: Node): Node {
	return arg != null && arg.kind == NodeKind.HiddenAddr && borrowsReferenceValue(arg.nodeType) ? (arg.data as HiddenDerefData).expr : arg;
}

export function formalOfCall(call: Node, at: int32): Type | null {
	const isNew = call.kind == NodeKind.NewExpr;
	const sym = call.resolvedSym;
	const fnType = sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function ? sym.symbolType : null;
	const args = isNew ? (call.data as NewExprData).newArguments : (call.data as CallExprData).arguments;
	const params = fnType == null ? null : (isNew ? fnType.typeChildren.slice(1) : fnType.typeChildren);
	return params == null || params.length != args.length ? null : params[at];
}

// An array or string handed to a Span parameter with no conversion written (the Raiser, and a JS tree before
// spanLower) is a view of the whole of it: this is the argument as the Span the callee reads, or the argument itself.
export function viewArgOf(call: Node, at: int32, arg: Node | null): Node | null {
	if (arg == null || arg.nodeType == null) return arg;
	const formal = formalOfCall(call, at);
	if (formal == null) return arg;
	if (skipModifier(formal)?.kind != TypeKind.Span || skipModifier(arg.nodeType)?.kind == TypeKind.Span) return arg;
	const view = makeHiddenStdConv(arg, formal, arg.location);
	return spanSources(view, null).length > 0 ? view : arg;
}

export function argsByAddress(call: Node): boolean[] {
	const isNew = call.kind == NodeKind.NewExpr;
	const args = isNew ? (call.data as NewExprData).newArguments : (call.data as CallExprData).arguments;
	const receiverByAddress = call.resolvedSym != null && call.resolvedSym!.nativeName.startsWith("&");
	const fnType = call.resolvedSym != null && call.resolvedSym!.symbolType != null && call.resolvedSym!.symbolType!.kind == TypeKind.Function ? call.resolvedSym!.symbolType : null;
	const params = fnType == null ? null : (isNew ? fnType.typeChildren.slice(1) : fnType.typeChildren);
	const formals = params != null && params.length == args.length ? params : null;
	const out: boolean[] = [];
	for (let at = 0; at < args.length; at += 1) {
		const a = args[at];
		const toRefParam = formals != null && formals[at] != null && formals[at].kind == TypeKind.Var;
		out.push(a != null && (toRefParam || (a.kind == NodeKind.HiddenAddr && !borrowsReferenceValue(a.nodeType)) || (at == 0 && receiverByAddress) || (formals != null && writesValueArrayInPlace(formals[at], a))));
	}
	return out;
}

function isRefParamRead(n: Node): boolean {
	const t = n.kind == NodeKind.Identifier && n.resolvedSym != null ? n.resolvedSym!.symbolType : n.nodeType;
	return t != null && t.kind == TypeKind.Var;
}

function holderAt(site: Node): Node {
	return site.kind == NodeKind.MemberExpr ? (site.data as MemberExprData).object : (site.data as HiddenDerefData).expr;
}

export function addressedHolderSite(w: WriteEffects, arg: Node | null): Node | null {
	let at: Node | null = arg != null ? skipConvDfa(arg) : null;
	while (at != null) {
		const base: Node | null = match (at.kind) {
			NodeKind.MemberExpr => (at.data as MemberExprData).object,
			NodeKind.ArrayAccess => (at.data as ArrayAccessData).array,
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => (at.data as HiddenDerefData).expr,
			_ => null,
		};
		if (base == null) return null;
		const next = skipConvDfa(base);
		if ((at.kind == NodeKind.MemberExpr || at.kind == NodeKind.HiddenDeref) && !isRefParamRead(next)) {
			const held = w.rcOf(next.nodeType);
			if (held.needsCleanup && held.rcKind == RcKind.Ref) return at;
		}
		at = next;
	}
	return null;
}

// The object a by-address argument's slot lives in is kept for the call when the call can drop it (NIM-REF AN-36).
export function addressedHoldersToKeep(w: WriteEffects, call: Node, defs: LocalDefs | null): boolean[] {
	const args = call.kind == NodeKind.NewExpr ? (call.data as NewExprData).newArguments : (call.data as CallExprData).arguments;
	const addressed = argsByAddress(call);
	const flags: boolean[] = [];
	let writes: WriteSummary[] | null = null;
	for (let i = 0; i < args.length; i += 1) {
		const site = addressed[i] ? addressedHolderSite(w, args[i]) : null;
		const slots: string[] = [];
		if (site != null) pathSlots(w, holderAt(site), slots);
		const live = slots.filter((slot: string): boolean => !isImmutableEnvSlot(w, slot) && !neverWritten(w, slot));
		if (live.length == 0) {
			flags.push(false);
			continue;
		}
		if (writes == null) writes = callWriteParts(w, call, defs);
		let keep = partsMayWrite(w, writes, live);
		for (let j = i + 1; j < args.length && !keep; j += 1) {
			if (args[j] != null) keep = evaluationMayWrite(w, args[j], live, defs);
		}
		if (!keep && runsCallbacks(w, call)) noteHeldAcrossCallbacks(w, live);
		flags.push(keep);
	}
	return flags;
}

// The steps from a place's root: a field by name, an element as "[]"; null when a step is not a plain access.
function accessSteps(n: Node, out: string[]): boolean {
	const t = skipConvDfa(n);
	match (t.kind) {
		NodeKind.Identifier => { return true; },
		NodeKind.MemberExpr => {
			const md = t.data as MemberExprData;
			if (!accessSteps(md.object, out)) return false;
			out.push("." + md.property);
			return true;
		},
		NodeKind.ArrayAccess => {
			if (!accessSteps((t.data as ArrayAccessData).array, out)) return false;
			out.push("[]");
			return true;
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => { return accessSteps((t.data as HiddenDerefData).expr, out); },
		NodeKind.CallExpr => {
			if (loweredAccessStep(t) != ELEMENT_SLOT || !accessSteps((t.data as CallExprData).arguments[0], out)) return false;
			out.push("[]");
			return true;
		},
		_ => { return false; },
	};
}

// Two places reached from one root are apart when their paths take different fields at the same step;
// one that extends the other, or meets it at an element, may be the same place.
function pathsMayOverlap(a: Node, b: Node): boolean {
	const stepsA: string[] = [];
	const stepsB: string[] = [];
	if (!accessSteps(a, stepsA) || !accessSteps(b, stepsB)) return true;
	for (let k = 0; k < stepsA.length && k < stepsB.length; k += 1) {
		if (stepsA[k] != stepsB[k]) return stepsA[k] == "[]" || stepsB[k] == "[]";
	}
	return true;
}

// A local array the same call also passes by address is no longer the routine's alone: the callee may grow it
// under a view of it.
function passedByAddress(w: WriteEffects, storage: Node, addressedRoots: Symbol[]): boolean {
	const root = pathSlots(w, storage, []);
	return root != null && addressedRoots.includes(root);
}

// A callee that reads its view argument only in statements before the first one that may write what the view
// reads never reads the view after a write, so the copy the keep makes protects no read (NIM-REF AN-36).
function viewReadOnlyBeforeItsSourceIsWritten(w: WriteEffects, call: Node, at: int32, slots: string[]): boolean {
	if (call.kind != NodeKind.CallExpr || (call.data as CallExprData).callee.kind != NodeKind.Identifier) return false;
	const callee = calledRoutine(call);
	if (callee == null || apartBody(w, callee) || isViewType(callee.symbolType!.typeReturn) || returnsView(callee.symbolType!.typeReturn)) return false;
	const decl = routineDecl(w, callee);
	if (bodyUnit(w, callee) != w.unit) recordBodyRead(bodyUnit(w, callee));
	if (decl == null || decl.kind != NodeKind.FunctionDecl || decl.paramSyms == null || decl.paramSyms.length != (call.data as CallExprData).arguments.length) return false;
	const view = decl.paramSyms[at];
	const body = (decl.data as FunctionDeclData).fnBody;
	if (view == null || body == null || body.kind != NodeKind.BlockStmt) return false;
	const defs = localDefs(w, body);
	const stmts = (body.data as BlockStmtData).statements;
	let lastRead = -1;
	let firstWrite = stmts.length;
	for (let k = 0; k < stmts.length; k += 1) {
		const use = viewUse(stmts[k], view, null, false);
		if (use < 0) return false;
		if (use > 0) lastRead = k;
		if (firstWrite == stmts.length && statementMayWrite(w, stmts[k], slots, defs)) firstWrite = k;
	}
	return lastRead < firstWrite;
}

function viewUse(n: Node, sym: Symbol, holder: Node | null, nested: boolean): int32 {
	if (n.kind == NodeKind.Identifier && n.resolvedSym === sym) return nested || (holder != null && carriesView(holder.nodeType)) ? -1 : 1;
	const inner = nested || n.kind == NodeKind.FunctionDecl || n.kind == NodeKind.ArrowFunction || n.kind == NodeKind.FunctionExpr || n.kind == NodeKind.ClassDecl;
	const through = n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv ? holder : n;
	let found: int32 = 0;
	forEachChild(n, (c: Node): void => {
		if (found < 0) return;
		const r = viewUse(c, sym, through, inner);
		if (r != 0) found = r;
	});
	return found;
}

function carriesView(t: Type | null): boolean {
	return t != null && (isViewType(t) || returnsView(t) || skipModifier(t)!.kind == TypeKind.Ptr);
}

function opensOnlyALocal(op: Node): boolean {
	const args = (op.data as CallExprData).arguments;
	if (args.length == 0 || args[0] == null) return false;
	const dest = args[0].kind == NodeKind.HiddenAddr ? (args[0].data as HiddenDerefData).expr : args[0];
	const sym = dest.kind == NodeKind.Identifier ? dest.resolvedSym : null;
	return sym != null && sym.symbolKind == SymbolKind.Variable && !isModuleState(sym);
}

function statementMayWrite(w: WriteEffects, n: Node, slots: string[], defs: LocalDefs): boolean {
	const hooks = n.nodeType != null ? hookSummary(w, n.nodeType!, w.unit) : null;
	if (hooks != null && mayWriteAny(w, settled(w, hooks), slots)) return true;
	if (n.kind == NodeKind.CallExpr && isLifecycleOp(w, n) && !opensOnlyALocal(n)) return true;
	if ((n.kind == NodeKind.CallExpr || n.kind == NodeKind.NewExpr || (n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator))) && mayWrite(w, n, slots, defs)) return true;
	if (n.kind == NodeKind.UpdateExpr) {
		const target = (n.data as UpdateExprData).updateArg;
		return target.kind != NodeKind.Identifier || target.resolvedSym == null || isModuleState(target.resolvedSym!) || target.resolvedSym!.symbolKind != SymbolKind.Variable;
	}
	let found = false;
	forEachChild(n, (c: Node): void => { if (!found) found = statementMayWrite(w, c, slots, defs); });
	return found;
}

export function borrowedArgsToCopy(w: WriteEffects, call: Node, defs: LocalDefs | null): boolean[] {
	const isNew = call.kind == NodeKind.NewExpr;
	const args = (isNew ? (call.data as NewExprData).newArguments : (call.data as CallExprData).arguments).map(borrowedReferenceRead).map((a: Node, at: number): Node => viewArgOf(call, at as int32, a)!);
	const flags: boolean[] = [];
	const roots: (Symbol | null)[] = [];
	const slots: string[][] = [];
	const byAddress: boolean[] = [];
	const fieldReads: string[][] = [];
	const addressed = argsByAddress(call);
	let any = false;
	const addressedRoots: Symbol[] = [];
	for (let k = 0; k < args.length; k += 1) {
		const root = addressed[k] ? pathSlots(w, args[k], []) : null;
		if (root != null) addressedRoots.push(root);
	}
	for (const a of args) {
		byAddress.push(addressed[byAddress.length]);
		const s: string[] = [];
		const source = cstringSource(a);
		const held = source == null ? viewSources(w, a, defs) : [];
		roots.push(a != null ? pathSlots(w, source ?? (held.length > 0 ? held[0] : a), s) : null);
		for (let h = 1; h < held.length; h += 1) pathSlots(w, held[h], s);
		const rootSym = roots[roots.length - 1];
		if (rootSym != null && defs != null && defs.spoiled.has(rootSym) && isLocal(rootSym)) s.push(capturedSlot(rootSym));
		slots.push(s);
		const viewed: string[] = [];
		fieldReads.push(viewed);
		if (source != null) {
			flags.push(s.length > 0);
			continue;
		}
		if (held.length > 0) {
			for (const storage of held) {
				if (isArrayStorage(storage.nodeType) && (!ownsItsBuffer(storage, null) || passedByAddress(w, storage, addressedRoots))) viewed.push(appendSlot(w, storage));
			}
			const borrowed = (s.length > 0 || viewed.length > 0) && !byAddress[byAddress.length - 1] && w.rcOf(held[0].nodeType).needsCleanup;
			flags.push(borrowed);
			if (borrowed) any = true;
			continue;
		}
		const root = roots[roots.length - 1];
		const addressedBeside = root != null && addressedRoots.includes(root);
		if ((s.length > 0 || addressedBeside) && !byAddress[byAddress.length - 1]) {
			valueFieldSlotsAt(w, holderType(a.nodeType), viewed, 0);
			if (a != null && isSizedArrayValue(a.nodeType)) viewed.push(ELEMENT_SLOT);
		}
		const borrowed = a != null && !byAddress[byAddress.length - 1] && (w.rcOf(a.nodeType).needsCleanup || viewed.length > 0);
		flags.push(borrowed);
		if (borrowed) any = true;
	}
	if (!any) return flags;
	const callWrites = callWriteParts(w, call, defs);
	const lends = runsCallbacks(w, call);
	for (let i = 0; i < args.length; i += 1) {
		if (!flags[i] || cstringSource(args[i]) != null) continue;
		let keep = false;
		const held = viewSources(w, args[i], defs);
		const viewStores = held.length > 0 && isWritableSpanView(call, i as int32, args[i]);
		const writes = held.length > 0 ? callWriteParts(w, call, defs, true, viewStores ? i as int32 : -1) : callWrites;
		for (let j = 0; j < args.length && !keep; j += 1) {
			if (j != i && byAddress[j] && roots[i] != null && roots[j] === roots[i] && pathsMayOverlap(held.length > 0 ? held[0] : args[i], args[j])
				&& (held.length == 0 || rebindsByAddress(w, call, writes, j))) keep = true;
		}
		const reads = reachesCalleeByValue(w, call, held.length > 0 ? held[0] : args[i], i) ? slots[i] : addressSlots(slots[i]);
		const immutable = slots[i].length > 0 && slots[i].every((slot: string): boolean => isImmutableEnvSlot(w, slot));
		const keptByAddress = keep;
		if (!keep && slots[i].length > 0 && !immutable) keep = partsMayWrite(w, writes, fieldReads[i].length > 0 ? reads.concat(fieldReads[i]) : reads);
		if (!keep && held.length > 0 && fieldReads[i].length > 0) keep = partsMayWrite(w, writes, fieldReads[i]);
		if (keep && !keptByAddress && held.length > 0 && !viewStores && viewReadOnlyBeforeItsSourceIsWritten(w, call, i as int32, reads.concat(fieldReads[i]))) keep = false;
		for (let j = i + 1; j < args.length && !keep && slots[i].length > 0 && !immutable; j += 1) {
			if (args[j] != null) keep = evaluationMayWrite(w, args[j], reads, defs);
		}
		if (!keep && lends) noteHeldAcrossCallbacks(w, fieldReads[i].length > 0 ? reads.concat(fieldReads[i]) : reads);
		flags[i] = keep || (holdsUnownedRead(args[i]) && unownedReadMayDie(w, call, args.slice(i + 1), args[i].nodeType, defs));
	}
	return flags;
}

export enum WritableViewUse {
	NotWritable,
	WrittenInPlace,
	WrittenIntoCopy,
}

function isWritableSpanView(call: Node, at: int32, view: Node | null): boolean {
	const t = view != null && view.nodeType != null ? skipModifier(view.nodeType) : null;
	const formal = formalOfCall(call, at);
	return t != null && t.kind == TypeKind.Span && !isReadonlyView(t) && !(formal != null && isReadonlyView(skipModifier(formal)));
}

// A writable view argument the caller keeps the source of: its formal says the callee may store through it (a view
// it only reads is declared Readonly), and the store reaches the array unless the kept source is a copy of its
// buffer: always for a value array, for a shared array only when the call may resize it.
export function writableViewUse(w: WriteEffects, call: Node, at: int32, arg: Node | null, defs: LocalDefs | null): WritableViewUse {
	const view = viewArgOf(call, at, arg);
	if (!isWritableSpanView(call, at, view)) return WritableViewUse.NotWritable;
	const held = viewSources(w, view, defs);
	if (held.length == 0) return WritableViewUse.NotWritable;
	const parts = callWriteParts(w, call, defs, true);
	const intoCopy = held.some((storage: Node): boolean => isArrayStorage(storage.nodeType) && ((isValueArray(storage.nodeType) && !derefsSharedArray(storage)) || partsMayWrite(w, parts, [appendSlot(w, storage)])));
	return intoCopy ? WritableViewUse.WrittenIntoCopy : WritableViewUse.WrittenInPlace;
}

function reloadHidesCallee(w: WriteEffects, call: Node, defs: LocalDefs | null): boolean {
	return w.tables.reloadableUnits.length > 0 && callWriteParts(w, call, defs, true).some((p: WriteSummary): boolean => p.unknown);
}

// The checker refuses a writable view argument whose source the call may move (NIM-REF CK-140, applied to the
// unnamed view); a source kept here is one it passed, and the callee's stores would land in the copy.
export function assertKeptWritableViewsRefused(w: WriteEffects, call: Node, keep: boolean[], defs: LocalDefs | null): void {
	if (w.checker == null) return;
	const args = call.kind == NodeKind.NewExpr ? (call.data as NewExprData).newArguments : (call.data as CallExprData).arguments;
	const callee = call.resolvedSym != null ? `'${call.resolvedSym.name}'` : "the callee";
	for (let i = 0; i < args.length && i < keep.length; i += 1) {
		if (!keep[i] || writableViewUse(w, call, i as int32, args[i], defs) != WritableViewUse.WrittenIntoCopy || reloadHidesCallee(w, call, defs)) continue;
		const held = viewSources(w, viewArgOf(call, i as int32, args[i]), defs);
		addOnce(w.checker, `internal: the checker let '${pathText(held[0])}' be lent to ${callee} as a writable Span, but this call keeps a copy of the array it views, so the writes made through it would be lost — take the array by 'ref', or declare the parameter Readonly<Span> if ${callee} only reads it`, args[i]);
	}
}

const UNOWNED_EDGE_STORES: readonly string[] = ["msUnownedAssign", "msUnownedAssignRo", "msUnownedTake", "msUnownedTakeRo"];

// An Unowned<T> target's owner is a location the read never names (NIM-REF AN-41), so a read through
// the edge stays a view only where nothing can release a value that owns a T, not only where its slots stay unwritten.
export function readsUnownedEdge(n: Node | null): boolean {
	return n != null && n.kind == NodeKind.CallExpr && (isRuntimeProcSym(n.resolvedSym, "msUnownedPeek") || isRuntimeProcSym(n.resolvedSym, "msUnownedPeekRo"));
}

export function readsArrayData(n: Node | null): boolean {
	return n != null && n.kind == NodeKind.CallExpr && isRuntimeProcSym(n.resolvedSym, "msArrDataOr0");
}

export function storesUnownedEdge(n: Node | null): boolean {
	return n != null && n.kind == NodeKind.CallExpr && UNOWNED_EDGE_STORES.some((name: string): boolean => isRuntimeProcSym(n.resolvedSym, name));
}

export function holdsUnownedRead(n: Node | null): boolean {
	if (n == null || isScopeBoundary(n)) return false;
	if (readsUnownedEdge(n)) return true;
	let hit = false;
	forEachChild(n, (c: Node): void => { if (!hit) hit = holdsUnownedRead(c); });
	return hit;
}

function namesExistingOwner(w: WriteEffects, n: Node | null, held: Type | null): boolean {
	if (n == null) return false;
	const t = skipConvDfa(n);
	if (t.kind == NodeKind.HiddenAddr) return canOwn(w, held, (t.data as HiddenDerefData).expr.nodeType);
	if (!w.rcOf(t.nodeType).needsCleanup || readsUnownedEdge(t) || !canOwn(w, held, t.nodeType)) return false;
	return t.kind == NodeKind.Identifier || t.kind == NodeKind.MemberExpr || t.kind == NodeKind.ArrayAccess || t.kind == NodeKind.HiddenDeref
		|| t.kind == NodeKind.MoveExpr || t.kind == NodeKind.ConditionalExpr || t.kind == NodeKind.BinaryExpr;
}

function takesOwnerOrAddress(w: WriteEffects, call: Node, held: Type | null): boolean {
	const t = calledRoutineType(call);
	const formals = t != null ? t.typeChildren : [];
	const shift = call.flags.has(NodeFlag.ExtCall) ? 1 : 0;
	const handsOver = (f: Type | null): boolean => t == null || (f != null && (isSinkTypeForParam(f) || f.kind == TypeKind.Var));
	const recv = receiverOf(call);
	if (recv != null && shift == 1 && formals.length > 0 && handsOver(formals[0]) && namesExistingOwner(w, recv, held)) return true;
	const args = (call.data as CallExprData).arguments;
	const callee = (call.data as CallExprData).callee;
	const params = shift == 1 ? formals.slice(1) : formals;
	const receiverFormal = shift == 1 && formals.length > 0 && callee.kind == NodeKind.MemberExpr ? formals[0] : null;
	for (let i = 0; i < args.length; i += 1) {
		const a = args[i];
		if (a == null) continue;
		if (a.kind == NodeKind.HiddenAddr && namesExistingOwner(w, a, held)) return true;
		const intoUncounted = i < params.length && isSinkTypeForParam(params[i]) && isUncountedElement(boundElement(params, i, args, receiverFormal, callee));
		if (!intoUncounted && handsOver(i + shift < formals.length ? formals[i + shift] : null) && namesExistingOwner(w, a, held)) return true;
	}
	return false;
}

export function releasesAnything(w: WriteEffects, site: Node, held: Type | null, defs: LocalDefs | null): boolean {
	if (site.kind == NodeKind.BinaryExpr) {
		const target = (site.data as BinaryExprData).left;
		return isAssignOp((site.data as BinaryExprData).operator) && w.rcOf(target.nodeType).needsCleanup && canOwn(w, held, target.nodeType);
	}
	if (site.kind == NodeKind.MoveExpr) return namesExistingOwner(w, (site.data as MoveExprData).moveArg, held);
	if (site.kind == NodeKind.VariableDecl) return namesExistingOwner(w, (site.data as VariableDeclData).initializer, held);
	if (site.kind == NodeKind.NewExpr) {
		for (const a of (site.data as NewExprData).newArguments) {
			if (namesExistingOwner(w, a, held)) return true;
		}
		return partsMayRelease(w, callWriteParts(w, site, defs), held);
	}
	if (site.kind != NodeKind.CallExpr || readsUnownedEdge(site) || storesUnownedEdge(site)) return false;
	return takesOwnerOrAddress(w, site, held) || partsMayRelease(w, callWriteParts(w, site, defs), held);
}

function evaluationReleases(w: WriteEffects, n: Node | null, held: Type | null, defs: LocalDefs | null): boolean {
	if (n == null || isScopeBoundary(n)) return false;
	const k = n.kind;
	if ((k == NodeKind.CallExpr || k == NodeKind.NewExpr || k == NodeKind.BinaryExpr || k == NodeKind.MoveExpr) && releasesAnything(w, n, held, defs)) return true;
	let hit = false;
	forEachChild(n, (c: Node): void => { if (!hit) hit = evaluationReleases(w, c, held, defs); });
	return hit;
}

function partsMayRelease(w: WriteEffects, parts: WriteSummary[], held: Type | null): boolean {
	for (const writes of parts) {
		if (writes.unknown || writes.paramCalls.length > 0) return true;
		for (const slot of writes.slots) {
			if (isAppendSlot(slot)) continue;
			const value = slotValueType(w, slot);
			if (value == null || canOwn(w, held, value)) return true;
		}
	}
	return false;
}

function slotValueType(w: WriteEffects, slot: string): Type | null {
	if (slot.startsWith("G:")) {
		noteGlobalRead(w, slot);
		return w.tables.globalSlotTypes.get(slot) ?? null;
	}
	const holder = slotHolder(w, slot);
	if (holder == null) return null;
	const bare = bareSlot(slot);
	if (isElementSlot(bare)) return holder.kind == TypeKind.Array ? holder.typeReturn : null;
	if (!bare.startsWith("F:") || holder.kind != TypeKind.Struct) return null;
	const name = bare.slice(2);
	for (let i = 0; i < holder.typeNames.length && i < holder.typeChildren.length; i += 1) {
		if (holder.typeNames[i] == name) return holder.typeChildren[i];
	}
	return null;
}

function isArrayLengthSlot(w: WriteEffects, slot: string): boolean {
	const holder = slotHolder(w, slot);
	return holder != null && holder.kind == TypeKind.Array && bareSlot(slot) == fieldSlot("length");
}

// A parameter that reads the caller's struct object in place sees a write to a field of it or of a value it
// holds, and an assignment to a location holding it, because a value assignment overwrites that object in place.
export function routineMayWriteValue(w: WriteEffects, routine: Node, t: Type | null): boolean {
	const s = routine.kind == NodeKind.ArrowFunction || routine.kind == NodeKind.FunctionExpr ? closureSummary(w, routine)
		: isRoutineSym(routine.resolvedSym) ? routineSummary(w, routine.resolvedSym!) : null;
	if (s == null || (s.sym != null && apartBody(w, s.sym!)) || summaryDecl(w, s) !== routine || takesFunctionValue(routine)) return true;
	settled(w, s);
	if (s.unknown || s.paramCalls.length > 0 || s.refParamWrites != 0) return true;
	const parts: Type[] = [];
	valuePartsOf(t, parts, 0);
	const throughRefs = newSummary(SummaryKind.Routine, null, []);
	elementWritesOfType(w, throughRefs, s);
	for (const slot of s.slots.concat(throughRefs.slots)) {
		if (isAppendSlot(slot)) continue;
		const value = slotValueType(w, slot);
		if (value == null ? !isArrayLengthSlot(w, slot) : holdsValueOf(w, value, t, 0)) return true;
		if (!elementPlaceMayBeIn(slot, parts)) continue;
		const holder = slot.startsWith("G:") ? null : slotHolder(w, slot);
		if (holder != null && parts.some((part: Type): boolean => mayBePartOf(w, holder, part, 0))) return true;
	}
	return false;
}

// An element store naming its place reaches a struct parameter's value parts only through a field of that name: a
// module variable's array is no part of it, and a field's array is part of it only if a part has that field. An
// array parameter may be that place itself.
function elementPlaceMayBeIn(slot: string, parts: Type[]): boolean {
	const bare = bareSlot(slot);
	if (!bare.startsWith(ELEMENT_SLOT + "<V:") || (parts.length > 0 && parts[0].kind == TypeKind.Array)) return true;
	const place = bare.slice(ELEMENT_SLOT.length + 3, bare.length - 1);
	if (!place.startsWith("F:")) return false;
	const name = place.slice(2);
	return parts.some((part: Type): boolean => isValueStruct(part) && part.typeNames.includes(name));
}

// A call through the routine's own function parameter writes what each caller passes; a summary leaves it to the caller.
function takesFunctionValue(routine: Node): boolean {
	return routine.paramSyms != null && routine.paramSyms!.some((p: Symbol): boolean => mayBeFunctionValue(p.symbolType)
		|| (p.symbolType != null && p.symbolType!.kind == TypeKind.Union && p.symbolType!.typeChildren.some((m: Type): boolean => mayBeFunctionValue(m))));
}

function valuePartsOf(t: Type | null, out: Type[], depth: int32): void {
	if (t == null || depth > 8) return;
	const held = holderType(t);
	if (held != null) {
		if (out.includes(held)) return;
		out.push(held);
		if (held.kind == TypeKind.Array) valuePartsOf(held.typeReturn, out, depth + 1);
		else if (isValueStruct(held)) for (const field of held.typeChildren) valuePartsOf(field, out, depth + 1);
		return;
	}
	if (t.kind == TypeKind.Tuple || t.kind == TypeKind.Union) for (const member of t.typeChildren) valuePartsOf(member, out, depth + 1);
	else if (t.kind == TypeKind.SizedArray) valuePartsOf(t.typeReturn, out, depth + 1);
}

function holdsValueOf(w: WriteEffects, location: Type | null, t: Type | null, depth: int32): boolean {
	if (location == null || t == null || depth > 8 || location.typeFlags.has(TypeFlag.HasGenericParam)) return true;
	const held = holderType(location);
	if (held != null) {
		const target = holderType(t);
		if (target == null || mayBePartOf(w, held, target, 0)) return true;
		if (held.kind == TypeKind.Array) return holdsValueOf(w, held.typeReturn, t, depth + 1);
		return isValueStruct(held) && held.typeChildren.some((field: Type): boolean => holdsValueOf(w, field, t, depth + 1));
	}
	match (location.kind) {
		TypeKind.Tuple | TypeKind.Union => { return location.typeChildren.length == 0 || location.typeChildren.some((member: Type): boolean => holdsValueOf(w, member, t, depth + 1)); },
		TypeKind.SizedArray => { return holdsValueOf(w, location.typeReturn, t, depth + 1); },
		TypeKind.GenericParam | TypeKind.Unknown | TypeKind.Inferred | TypeKind.TypeReference | TypeKind.Error => { return true; },
		_ => { return false; },
	};
}

const UNOWNED_EDGE_READS: readonly string[] = ["msUnownedPeek", "msUnownedPeekRo", "msUnownedGive", "msUnownedGiveRo"];

function edgeReadsOf(call: Node): Type[] {
	const out: Type[] = [];
	const sym = call.resolvedSym;
	if (UNOWNED_EDGE_READS.some((name: string): boolean => isRuntimeProcSym(sym, name))) {
		if (call.nodeType != null) out.push(call.nodeType);
		return out;
	}
	if (UNOWNED_EDGE_STORES.some((name: string): boolean => isRuntimeProcSym(sym, name))) return out;
	const d = call.data as CallExprData;
	const handed: (Node | null)[] = d.callee != null && d.callee.kind == NodeKind.MemberExpr ? [(d.callee.data as MemberExprData).object] : [];
	for (const a of d.arguments) handed.push(a);
	for (const a of handed) {
		if (a == null) continue;
		const elem = unownedElementOf((a.kind == NodeKind.HiddenAddr ? (a.data as HiddenDerefData).expr : a).nodeType);
		if (elem != null) out.push(withoutUnowned(elem));
	}
	return out;
}

function unitEdgeReads(tree: Node): Type[] {
	const found = new HashSet<Type>();
	const reads: Type[] = [];
	const step = (n: Node): void => {
		if (n.kind == NodeKind.CallExpr) {
			for (const t of edgeReadsOf(n)) {
				if (found.has(t)) continue;
				found.add(t);
				reads.push(t);
			}
		}
		forEachChild(n, step);
	};
	step(tree);
	return reads;
}

// The types the program reads through an unowned edge: every unit's rows united, each key named by the type a collected tree gave it.
function settleEdgeReads(unitRows: string[][], typeOf: HashMap<string, Type>): Type[] {
	const found = new HashSet<string>();
	const reads: Type[] = [];
	for (const list of unitRows) {
		for (const key of list) {
			if (found.has(key)) continue;
			found.add(key);
			const t = typeOf.get(key);
			if (t == null) throw new Error(`internal: edge reads rows name the type '${key}', which no unit's tree gives`);
			reads.push(t);
		}
	}
	return reads;
}

// A unit whose tree this build holds unchanged, standing in the walk by the edge-read and written-field rows its stored unit holds; `types` are the types its rows can name.
export class StoodTypes {
	edgeReads: string[] = [];
	writtenFields: string[] = [];
	types: Type[] = [];
	keyed: HashMap<string, Type> | null = null;
	others: (key: string) => Type | null = (key: string): Type | null => null;
}

// A row names a type its unit holds, or one another unit holds, which the walked units of this pass or the build's other units give.
function stoodType(s: StoodTypes, unit: int32, key: string, walked: HashMap<string, Type | null>): Type | null {
	if (key == "-") return null;
	if (s.keyed == null) {
		const keyed = new HashMap<string, Type>();
		for (const t of s.types) {
			const k = lowerTypeKey(t);
			if (!keyed.has(k)) keyed.set(k, t);
		}
		s.keyed = keyed;
	}
	const t = s.keyed!.get(key) ?? walked.get(key) ?? s.others(key);
	if (t == null) throw new Error(`internal: the stored rows of unit ${unit} name the type '${key}', which its stage-T unit does not hold`);
	return t;
}

// The program's edge reads and written fields by key, for the oracle that compares a build whose units stand by their rows with the walk of every tree.
export function programFactKeys(tables: WriteSummaries): string[] {
	const lines: string[] = [];
	for (const t of tables.programEdgeReads ?? []) lines.push(`E\t${lowerTypeKey(t)}`);
	if (tables.programWrittenFields != null) tables.programWrittenFields!.forEach((holders: (Type | null)[], field: string): void => { for (const h of holders) lines.push(`W\t${field}\t${lowerTypeKey(h)}`); });
	lines.sort();
	const distinct: string[] = [];
	for (const line of lines) if (distinct.length == 0 || distinct[distinct.length - 1] != line) distinct.push(line);
	return distinct;
}

export function noteProgramEdgeReads(tables: WriteSummaries, trees: Node[], unitPaths: string[] = [], stood: (StoodTypes | null)[] = []): void {
	const fromRows = settleFromRows();
	const found = new HashSet<Type>();
	const reads: Type[] = [];
	const unitRows: string[][] = [];
	const typeOf = new HashMap<string, Type>();
	const walkedTypes = new HashMap<string, Type | null>();
	const walkedReads: (Type[] | null)[] = [];
	for (let unit = 0; unit < trees.length; unit += 1) {
		if (stood.length > 0 && stood[unit] != null) {
			walkedReads.push(null);
			continue;
		}
		const own = unitEdgeReads(trees[unit]);
		if (stood.length > 0) for (const t of own) walkedTypes.set(lowerTypeKey(t), t);
		walkedReads.push(own);
	}
	for (let unit = 0; unit < trees.length; unit += 1) {
		const standing = stood.length > 0 ? stood[unit] : null;
		const own = standing != null ? standing.edgeReads.map((key: string): Type => stoodType(standing, unit as int32, key, walkedTypes)!) : walkedReads[unit]!;
		if (fromRows || (lowerRowsOn() && unitPaths.length == trees.length)) {
			const keys = own.map((t: Type): string => lowerTypeKey(t));
			for (let i = 0; i < own.length; i += 1) if (!typeOf.has(keys[i])) typeOf.set(keys[i], own[i]);
			keys.sort();
			unitRows.push(keys);
			if (lowerRowsOn() && unitPaths.length == trees.length) recordUnitFacts("edgeReads", unitPaths[unit], keys);
		}
		if (fromRows) continue;
		for (const t of own) {
			if (found.has(t)) continue;
			found.add(t);
			reads.push(t);
		}
	}
	tables.programEdgeReads = fromRows ? settleEdgeReads(unitRows, typeOf) : reads;
	tables.deathSeenMemo.clear();
}

class FieldWrite {
	field: string;
	holder: Type | null;
}

function unitWrittenFields(tree: Node): FieldWrite[] {
	const written = new HashMap<string, (Type | null)[]>();
	const writes: FieldWrite[] = [];
	const note = (target: Node | null): void => {
		const t = target != null ? skipConvDfa(target) : null;
		if (t == null || t.kind != NodeKind.MemberExpr) return;
		const md = t.data as MemberExprData;
		const field = fieldSlot(md.property);
		const holder = holderType(md.object.nodeType);
		const holders = written.get(field);
		if (holders != null && holders.includes(holder)) return;
		if (holders == null) written.set(field, [holder]);
		else holders.push(holder);
		writes.push({ field, holder });
	};
	const step = (n: Node): void => {
		if (n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator)) note((n.data as BinaryExprData).left);
		else if (n.kind == NodeKind.UpdateExpr) note((n.data as UpdateExprData).updateArg);
		else if (n.kind == NodeKind.HiddenAddr) note((n.data as HiddenDerefData).expr);
		forEachChild(n, step);
	};
	step(tree);
	return writes;
}

// A new way a lowered tree can write a field must be noted here, or a closure called through that field
// keeps no count on its env during the call (NIM-REF AN-36).
function settleWrittenFields(unitRows: string[][], typeOf: HashMap<string, Type | null>): HashMap<string, (Type | null)[]> {
	const written = new HashMap<string, (Type | null)[]>();
	const seen = new HashSet<string>();
	for (const list of unitRows) {
		for (const row of list) {
			if (seen.has(row)) continue;
			seen.add(row);
			const f = row.split("\t");
			if (!typeOf.has(f[1])) throw new Error(`internal: written field rows name the holder '${f[1]}', which no unit's tree gives`);
			const holder = typeOf.get(f[1])!;
			const holders = written.get(f[0]);
			if (holders == null) written.set(f[0], [holder]);
			else if (!holders.includes(holder)) holders.push(holder);
		}
	}
	return written;
}

export function noteProgramWrittenFields(tables: WriteSummaries, trees: Node[], unitPaths: string[] = [], stood: (StoodTypes | null)[] = []): void {
	const fromRows = settleFromRows();
	const written = new HashMap<string, (Type | null)[]>();
	const unitRows: string[][] = [];
	const typeOf = new HashMap<string, Type | null>();
	const walkedTypes = new HashMap<string, Type | null>();
	const walkedWrites: (FieldWrite[] | null)[] = [];
	for (let unit = 0; unit < trees.length; unit += 1) {
		if (stood.length > 0 && stood[unit] != null) {
			walkedWrites.push(null);
			continue;
		}
		const own = unitWrittenFields(trees[unit]);
		if (stood.length > 0) for (const write of own) walkedTypes.set(lowerTypeKey(write.holder), write.holder);
		walkedWrites.push(own);
	}
	for (let unit = 0; unit < trees.length; unit += 1) {
		const standing = stood.length > 0 ? stood[unit] : null;
		const own = standing != null ? standing.writtenFields.map((row: string): FieldWrite => {
			const at = row.indexOf("\t");
			return { field: row.substring(0, at), holder: stoodType(standing, unit as int32, row.substring(at + 1), walkedTypes) };
		}) : walkedWrites[unit]!;
		if (fromRows || (lowerRowsOn() && unitPaths.length == trees.length)) {
			const rows = own.map((write: FieldWrite): string => `${write.field}\t${lowerTypeKey(write.holder)}`).sort();
			for (const write of own) {
				const key = lowerTypeKey(write.holder);
				if (!typeOf.has(key)) typeOf.set(key, write.holder);
			}
			unitRows.push(rows);
			if (lowerRowsOn() && unitPaths.length == trees.length) recordUnitFacts("writtenFields", unitPaths[unit], rows);
		}
		if (fromRows) continue;
		for (const write of own) {
			const holders = written.get(write.field);
			if (holders == null) written.set(write.field, [write.holder]);
			else if (!holders.includes(write.holder)) holders.push(write.holder);
		}
	}
	tables.programWrittenFields = fromRows ? settleWrittenFields(unitRows, typeOf) : written;
	if (lowerRowsOn() && unitPaths.length == trees.length && tables.reloadableUnits.length == 0) tables.writeRows = openWriteRows(unitPaths);
}

function neverWritten(w: WriteEffects, slot: string): boolean {
	const written = w.tables.programWrittenFields;
	const bare = bareSlot(slot);
	if (written == null && w.tables.needsProgramFacts) throw new Error(`internal: the unit build asks whether '${bare}' is written before the program's written fields were noted`);
	if (written == null || !bare.startsWith("F:")) return false;
	const holders = written.get(bare);
	let never = true;
	if (holders != null) {
		const read = slotHolder(w, slot);
		for (const h of holders) {
			if (mayBePartOf(w, h, read, 0)) {
				never = false;
				break;
			}
		}
	}
	if (lowerReadsOn()) recordLowerRead("", "writtenField", slotKey(w, slot), never ? "0" : "1");
	return never;
}

function deathCanBeSeen(w: WriteEffects, owner: Type): boolean {
	const reads = w.tables.programEdgeReads;
	if (reads == null && w.tables.needsProgramFacts) throw new Error(`internal: the unit build asks whether an edge read can see '${typeDisplayName(owner)}' die before the program's edge reads were noted`);
	if (reads == null) return true;
	const known = w.tables.deathSeenMemo.get(owner);
	if (known != null) {
		if (lowerReadsOn()) recordLowerRead("", "edgeReads", lowerTypeKey(owner), `${known}`);
		return known == 1;
	}
	let seen = false;
	for (const t of reads) {
		if (canOwn(w, t, owner)) {
			seen = true;
			break;
		}
	}
	w.tables.deathSeenMemo.set(owner, seen ? 1 : 0);
	if (lowerReadsOn()) recordLowerRead("", "edgeReads", lowerTypeKey(owner), seen ? "1" : "0");
	return seen;
}

function partsReadEdgeInto(w: WriteEffects, parts: WriteSummary[], owner: Type): boolean {
	for (const p of parts) {
		if (p.unknown || p.callsOpenValue || p.paramCalls.length > 0) return true;
		for (const t of p.edgeReads) {
			if (canOwn(w, t, owner)) return true;
		}
	}
	return false;
}

function hooksReadEdgeInto(w: WriteEffects, t: Type | null, owner: Type): boolean {
	const hooks = t != null ? hookSummary(w, t, w.unit) : null;
	return hooks != null && partsReadEdgeInto(w, [settled(w, hooks)], owner);
}

function readsEdgeInto(w: WriteEffects, site: Node, owner: Type, defs: LocalDefs | null): boolean {
	if (hooksReadEdgeInto(w, site.nodeType, owner)) return true;
	if (site.kind == NodeKind.NewExpr) return partsReadEdgeInto(w, callWriteParts(w, site, defs), owner);
	if (site.kind != NodeKind.CallExpr) return false;
	for (const t of edgeReadsOf(site)) {
		if (canOwn(w, t, owner)) return true;
	}
	const sym = site.resolvedSym;
	if (isLifecycleOp(w, site) || UNOWNED_EDGE_READS.some((name: string): boolean => isRuntimeProcSym(sym, name)) || UNOWNED_EDGE_STORES.some((name: string): boolean => isRuntimeProcSym(sym, name))) return false;
	return runsCallbacks(w, site) || partsReadEdgeInto(w, callWriteParts(w, site, defs), owner);
}

function evaluationReadsEdgeInto(w: WriteEffects, n: Node | null, owner: Type, defs: LocalDefs | null): boolean {
	if (n == null || isScopeBoundary(n)) return false;
	if (readsEdgeInto(w, n, owner, defs)) return true;
	let hit = false;
	forEachChild(n, (c: Node): void => { if (!hit) hit = evaluationReadsEdgeInto(w, c, owner, defs); });
	return hit;
}

function pathTo(root: Node, target: Node, path: Node[]): boolean {
	let found = false;
	const walk = (n: Node | null): void => {
		if (found || n == null) return;
		path.push(n);
		if (n === target) {
			found = true;
			return;
		}
		forEachChild(n, walk);
		if (!found) path.pop();
	};
	walk(root);
	return found;
}

function declaresLocal(n: Node, sym: Symbol): boolean {
	if (n.kind != NodeKind.BlockStmt) return false;
	for (const st of (n.data as BlockStmtData).statements) {
		if (st != null && st.kind == NodeKind.VariableDecl && st.resolvedSym === sym) return true;
	}
	return false;
}

function localDestroyedFirstReadsEdgeInto(w: WriteEffects, block: Node, before: Node, sym: Symbol, owner: Type): boolean {
	if (block.kind != NodeKind.BlockStmt) return false;
	let diesBeforeSym = !declaresLocal(block, sym);
	for (const st of (block.data as BlockStmtData).statements) {
		if (st === before) break;
		if (st == null || st.kind != NodeKind.VariableDecl) continue;
		if (st.resolvedSym === sym) diesBeforeSym = true;
		else if (diesBeforeSym && st.resolvedSym != null && hooksReadEdgeInto(w, st.resolvedSym.symbolType, owner)) return true;
	}
	return false;
}

function rebinds(n: Node, sym: Symbol): boolean {
	if (n.kind != NodeKind.BinaryExpr || (n.data as BinaryExprData).operator != "=") return false;
	const left = (n.data as BinaryExprData).left;
	return left.kind == NodeKind.Identifier && left.resolvedSym === sym;
}

function holdsObjects(t: Type): boolean {
	if (t.kind == TypeKind.Union) return t.typeChildren.some((member: Type): boolean => member.kind != TypeKind.Null && holdsObjects(member));
	if (holderType(t) != null) return true;
	let cur = t;
	while ((cur.kind == TypeKind.Alias || cur.kind == TypeKind.Distinct || cur.kind == TypeKind.Sink || cur.kind == TypeKind.Var || cur.kind == TypeKind.Lent) && cur.typeReturn != null) cur = cur.typeReturn!;
	return cur.kind == TypeKind.Tuple || cur.kind == TypeKind.Function;
}

function isLoop(n: Node): boolean {
	return n.kind == NodeKind.WhileStmt || n.kind == NodeKind.DoWhileStmt || n.kind == NodeKind.ForStmt || n.kind == NodeKind.ForOfStmt || n.kind == NodeKind.ForInStmt;
}

function isOtherArm(n: Node, child: Node): boolean {
	if (n.kind == NodeKind.IfStmt) return child !== (n.data as IfStmtData).condition;
	return n.kind == NodeKind.ConditionalExpr && child !== (n.data as ConditionalExprData).ternaryCondition;
}

// NIM-REF AN-44: a local's object dies with what took it at the local's last read, so that read
// stays a copy while a read through an Unowned edge that can reach the object may still run before
// the local's scope ends. What takes the value is no such read: it holds the value while it runs.
export function deathSeenBeforeScopeEnd(w: WriteEffects, body: Node, use: Node, sym: Symbol, defs: LocalDefs | null): boolean {
	const owner = sym.symbolType;
	if (owner == null || !holdsObjects(owner) || !deathCanBeSeen(w, owner)) return false;
	const path: Node[] = [];
	if (!pathTo(body, use, path)) return true;
	let taker = path.length - 2;
	while (taker >= 0 && skipConvDfa(path[taker]) !== path[taker]) taker -= 1;
	let inTry = false;
	for (const n of path) {
		if (n.kind == NodeKind.TryCatchStmt) inTry = true;
	}
	let returned = false;
	for (let k = taker; k >= 0; k -= 1) {
		const cur = path[k];
		const child = path[k + 1];
		if (localDestroyedFirstReadsEdgeInto(w, cur, child, sym, owner)) return true;
		if (!returned) {
			if (k != taker && readsEdgeInto(w, cur, owner, defs)) return true;
			let after = isLoop(cur);
			let hit = false;
			if (!isOtherArm(cur, child)) {
				forEachChild(cur, (c: Node): void => {
					if (hit || c == null) return;
					if (c === child && !after) after = true;
					else if (after && evaluationReadsEdgeInto(w, c, owner, defs)) hit = true;
				});
			}
			if (hit) return true;
		}
		if (rebinds(cur, sym) || declaresLocal(cur, sym)) return false;
		if (cur.kind == NodeKind.ReturnStmt && !inTry) returned = true;
	}
	return false;
}

function unownedReadMayDie(w: WriteEffects, call: Node, later: Node[], held: Type | null, defs: LocalDefs | null): boolean {
	if (releasesAnything(w, call, held, defs)) return true;
	for (const a of later) {
		if (evaluationReleases(w, a, held, defs)) return true;
	}
	return false;
}

export function unownedReceiverToCopy(w: WriteEffects, call: Node, defs: LocalDefs | null): boolean {
	const d = call.data as CallExprData;
	if (d.callee.kind != NodeKind.MemberExpr) return false;
	const receiver = (d.callee.data as MemberExprData).object;
	return w.rcOf(receiver.nodeType).needsCleanup && holdsUnownedRead(receiver) && unownedReadMayDie(w, call, d.arguments, receiver.nodeType, defs);
}

// A receiver a builtin member call keeps under its callee is read before the arguments run, so
// an argument that may write the slot it was read from would leave the call a freed receiver.
export function borrowedReceiverToCopy(w: WriteEffects, call: Node, defs: LocalDefs | null): boolean {
	const d = call.data as CallExprData;
	if (d.callee.kind != NodeKind.MemberExpr || !call.flags.has(NodeFlag.ExtCall) || call.flags.has(NodeFlag.ExtStatic)) return false;
	const receiver = (d.callee.data as MemberExprData).object;
	if (!w.rcOf(receiver.nodeType).needsCleanup) return false;
	const slots: string[] = [];
	pathSlots(w, receiver, slots);
	if (slots.length == 0) return false;
	for (const a of d.arguments) {
		if (a != null && evaluationMayWrite(w, a, slots, defs)) return true;
	}
	return false;
}

function evaluationMayWrite(w: WriteEffects, n: Node, slots: string[], defs: LocalDefs | null): boolean {
	if (isScopeBoundary(n)) return false;
	const k = n.kind;
	if ((k == NodeKind.CallExpr || k == NodeKind.NewExpr || (k == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator))) && mayWrite(w, n, slots, defs)) return true;
	let hit = false;
	forEachChild(n, (c: Node): void => {
		if (!hit && c != null) hit = evaluationMayWrite(w, c, slots, defs);
	});
	return hit;
}

function isImmutableEnvSlot(w: WriteEffects, slot: string): boolean {
	const holder = slotHolder(w, slot);
	return slot.startsWith("F:") && holder != null && holder.sym != null && hasFlag(holder.sym, SymbolFlag.ImmutableEnv);
}

export function calleeToCopy(w: WriteEffects, call: Node, defs: LocalDefs | null): boolean {
	if (call.kind != NodeKind.CallExpr || isRoutineSym(call.resolvedSym)) return false;
	const callee = (call.data as CallExprData).callee;
	if (callee == null || !w.rcOf(callee.nodeType).needsCleanup) return false;
	const slots: string[] = [];
	pathSlots(w, callee, slots);
	const live = slots.filter((slot: string): boolean => !isImmutableEnvSlot(w, slot) && !neverWritten(w, slot));
	if (live.length == 0) return false;
	if (partsMayWrite(w, callWriteParts(w, call, defs), live)) return true;
	if (runsCallbacks(w, call)) noteHeldAcrossCallbacks(w, live);
	return false;
}

function reachesCalleeByValue(w: WriteEffects, call: Node, arg: Node, i: int32): boolean {
	const kind = w.rcOf(arg.nodeType).rcKind;
	if (kind != RcKind.Ref && kind != RcKind.String) return false;
	if (call.kind == NodeKind.NewExpr) return true;
	const sym = call.resolvedSym;
	const fnType = sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function ? sym.symbolType : (call.data as CallExprData).callee.nodeType;
	return i > 0 || !returnsBorrow(fnType);
}

export class PendingClones {
	program: Node;
	at: int32[];
	fns: Symbol[];
	clones: Node[];
}

class CallbackContract {
	fn: Symbol;
	params: int32[];
	reads: WriteSummary;
	clone: Symbol | null;
}

interface Lending {
	callbacks: Symbol[];
	contract: CallbackContract | null;
	held: string[] | null;
}

export interface ContractClaim {
	fn: Symbol;
	clone: Symbol | null;
	params: int32[];
	slots: string[];
	holders: (Type | null)[];
}

export function callbackParams(w: WriteEffects, decl: Node): int32[] {
	const out: int32[] = [];
	const params = decl.paramSyms;
	const body = routineBody(decl);
	if (params == null || body == null) return out;
	const targets: Node[] = [];
	const step = (n: Node): void => {
		if (n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator)) targets.push((n.data as BinaryExprData).left);
		if (n.kind == NodeKind.CallExpr) {
			const args = (n.data as CallExprData).arguments;
			if (isLifecycleOp(w, n)) targets.push(args[0]);
			for (const a of args) { if (a != null && a.kind == NodeKind.HiddenAddr) targets.push(a); }
		}
		forEachChild(n, step);
	};
	step(body);
	const assigned = assignedParams(targets, params);
	for (let i = 0; i < params.length; i += 1) {
		const t = params[i].symbolType;
		if (t != null && t.kind == TypeKind.Function && !assigned.has(params[i])) out.push(i as int32);
	}
	return out;
}

export function lendCallbacks(w: WriteEffects, callbacks: Symbol[], held: string[] | null): Lending {
	const outer = w.tables.lending;
	w.tables.lending = { callbacks, contract: null, held };
	return outer;
}

export function enterRoutineLending(w: WriteEffects, owner: Symbol | null, params: Symbol[] | null): Lending {
	const outer = w.tables.lending;
	const contract = owner != null ? w.tables.cloneContracts.get(owner) : null;
	const callbacks: Symbol[] = [];
	if (contract != null) {
		if (params == null) throw new Error(`internal: callback reader clone '${owner!.name}' has no parameters`);
		for (const i of contract.params) callbacks.push(params[i]);
	}
	w.tables.lending = { callbacks, contract, held: contract != null ? [] : null };
	return outer;
}

export function leaveRoutineLending(w: WriteEffects, outer: Lending): void {
	const inner = w.tables.lending;
	w.tables.lending = outer;
	if (inner.contract == null) return;
	for (const slot of inner.held!) {
		if (!inner.contract.reads.slotSet.has(slot)) throw new Error(`internal: callback reader clone '${inner.contract.clone!.name}' holds ${bareSlot(slot)} across a callback outside its contract`);
	}
}

function isLentCallback(w: WriteEffects, value: Node | null): boolean {
	if (value == null) return false;
	const t = skipConvDfa(value);
	return t.kind == NodeKind.Identifier && t.resolvedSym != null && w.tables.lending.callbacks.includes(t.resolvedSym!);
}

export function runsCallbacks(w: WriteEffects, n: Node): boolean {
	if (w.tables.lending.callbacks.length == 0) return false;
	if (n.kind == NodeKind.NewExpr) {
		for (const a of (n.data as NewExprData).newArguments) { if (isLentCallback(w, a)) return true; }
		return false;
	}
	if (n.kind != NodeKind.CallExpr) return false;
	const sym = n.resolvedSym;
	if (sym != null && w.tables.lending.callbacks.includes(sym)) return true;
	for (const a of (n.data as CallExprData).arguments) { if (isLentCallback(w, a)) return true; }
	return false;
}

export function forwardedTo(w: WriteEffects, call: Node): Symbol | null {
	if (call.kind != NodeKind.CallExpr || !isRoutineSym(call.resolvedSym)) return null;
	for (const a of (call.data as CallExprData).arguments) { if (isLentCallback(w, a)) return call.resolvedSym; }
	return null;
}

export function collectsHeld(w: WriteEffects): boolean {
	return w.tables.lending.held != null && w.tables.lending.callbacks.length > 0;
}

export function noteHeldAcrossCallbacks(w: WriteEffects, slots: string[]): void {
	const held = w.tables.lending.held;
	if (held == null) return;
	for (const each of slots) {
		const slot = each == UNOWNED_TARGET_SLOT ? ANY_HEAP_SLOT : each;
		if (!held.includes(slot)) held.push(slot);
	}
}

export function openContract(w: WriteEffects, fn: Symbol, params: int32[], clone: Symbol, held: string[], forwards: Symbol[]): void {
	const reads = newSummary(SummaryKind.Contract, null, []);
	for (const slot of held) addSlot(reads, slot);
	for (const f of forwards) { if (!reads.forwards.includes(f)) reads.forwards.push(f); }
	const contract: CallbackContract = { fn, params, reads, clone };
	w.tables.contracts.set(fn, contract);
	w.tables.cloneContracts.set(clone, contract);
	const ofUnit = w.tables.unitContracts.get(w.unit);
	if (ofUnit == null) w.tables.unitContracts.set(w.unit, [contract]);
	else ofUnit.push(contract);
	const rows = w.tables.writeRows;
	if (rows != null && !rows.closed) {
		rows.contracts.push({ unit: w.unit, contract, clone, held: held.map((x: string): string => x), forwards: forwards.map((x: Symbol): Symbol => x) });
	}
}

export function settleContract(w: WriteEffects, fn: Symbol): Symbol | null {
	const contract = w.tables.contracts.get(fn);
	if (contract == null) throw new Error(`internal: '${fn.name}' has no callback contract to settle`);
	const reads = settled(w, contract.reads);
	if (reads.unknown || reads.slots.length == 0) {
		if (contract.clone != null) w.tables.cloneContracts.delete(contract.clone!);
		contract.clone = null;
	}
	return contract.clone;
}

export function bindingKeepsContract(w: WriteEffects, fn: Symbol, binding: Node | null, defs: LocalDefs | null): boolean {
	const contract = w.tables.contracts.get(fn);
	if (contract == null || contract.clone == null || binding == null) return false;
	const inner = w.tables.lending.contract;
	if (isLentCallback(w, binding)) {
		if (inner == null) return false;
		for (const slot of contract.reads.slots) { if (!inner.reads.slotSet.has(slot)) return false; }
		return true;
	}
	const callees: WriteSummary[] = [];
	if (!routinesOf(w, binding, null, null, defs, 0, callees)) return false;
	const writes = newSummary(SummaryKind.Routine, null, []);
	for (const each of callees) {
		const c = reloadsApart(w, writes, each) ? publishedSummary(w, writes, each.kind, each.sym!) : each;
		if (c == null) return false;
		absorb(w, writes, { call: null, callee: settled(w, c) });
	}
	return !mayWriteAny(w, writes, contract.reads.slots);
}

function contractText(w: WriteEffects, contract: CallbackContract | null): string {
	return contract == null ? "none" : `${contract.clone != null ? contract.clone!.name : "-"}|${contract.params.join(",")}|${slotsText(w, contract.reads.slots)}`;
}

export function cloneForCall(w: WriteEffects, call: Node, defs: LocalDefs | null): Symbol | null {
	const sym = call.resolvedSym;
	if (sym == null || call.kind != NodeKind.CallExpr) return null;
	let contract = w.tables.contracts.get(sym);
	if (w.tables.reloadableUnits.length > 0) {
		if (!w.tables.routineDecls.routineUnits.has(sym)) return null;
		if (apartBody(w, sym)) {
			const facts = publishedFacts(w, w.unit, sym);
			if (facts == null) return null;
			contract = facts.contracts.get(sym);
		}
	}
	if (lowerReadsOn()) recordLowerRead(bodyUnit(w, sym), "contract", lowerSymKey(sym), contractText(w, contract));
	if (contract == null || contract.clone == null) return null;
	const args = (call.data as CallExprData).arguments;
	for (const i of contract.params) {
		if (i >= args.length || !bindingKeepsContract(w, sym, args[i], defs)) return null;
	}
	return contract.clone;
}

function onTables(tables: WriteSummaries): WriteEffects {
	return { tables, checker: null, unit: "", rcOf: (t: Type | null): RcInfo => noRcInfo(), aliasMemo: new HashMap<Type, HashMap<Type, int32>>() };
}

export function contractClaims(tables: WriteSummaries, unit: string): ContractClaim[] {
	const w = onTables(tables);
	const out: ContractClaim[] = [];
	for (const c of tables.unitContracts.get(unit) ?? []) {
		const slots: string[] = [];
		const holders: (Type | null)[] = [];
		for (const slot of c.reads.slots) {
			slots.push(bareSlot(slot));
			holders.push(slotHolder(w, slot));
		}
		out.push({ fn: c.fn, clone: c.clone, params: c.params, slots, holders });
	}
	return out;
}

export function routineIdentity(fn: Symbol): string {
	return `${fn.modulePath}\t${fn.name}\t${fn.disamb}`;
}

// A routine lowered again keeps the clones of its earlier lowering: the same symbol while the routine is the same symbol,
// else, for a routine the lowering mints again (a lifted closure), the clone's name under the same disambiguator.
export function reuseClones(tables: WriteSummaries, claims: ContractClaim[]): void {
	for (const claim of claims) {
		if (claim.clone == null) continue;
		tables.reusedClones.set(claim.fn, claim.clone!);
		tables.reusedCloneDisambs.set(routineIdentity(claim.fn), claim.clone!.disamb);
	}
}

export function restoreContracts(tables: WriteSummaries, claims: ContractClaim[]): void {
	const w = onTables(tables);
	for (const claim of claims) {
		const reads = newSummary(SummaryKind.Contract, null, []);
		for (let i = 0; i < claim.slots.length; i += 1) addSlot(reads, heldSlot(w, claim.slots[i], claim.holders[i]));
		settled(w, reads);
		const contract: CallbackContract = { fn: claim.fn, params: claim.params, reads, clone: claim.clone };
		tables.contracts.set(claim.fn, contract);
		if (claim.clone != null) tables.cloneContracts.set(claim.clone!, contract);
	}
}

function writeProbe(): WriteEffects {
	return { tables: createWriteSummaries(createRoutineDecls(), [], createDispatchRegistry()), checker: null, unit: "", rcOf: (t: Type | null): RcInfo => noRcInfo(), aliasMemo: new HashMap<Type, HashMap<Type, int32>>() };
}

function localOf(name: string, t: Type, loc: SourceLocation): Node {
	return makeIdentResolved(makeSymbol(name, SymbolKind.Variable, t, false), loc);
}

function elementRead(loc: SourceLocation): Node {
	return makeCall(generatedRef("msArrayAccess", loc), [localOf("arr", createArray(stringType()), loc), makeNumber(0, loc)], loc);
}

test "an element read through a generated access macro writes nothing" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	assert !mayWrite(w, elementRead(loc), [ELEMENT_SLOT], null);
}

test "a store through a generated access macro writes the elements" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	assert mayWrite(w, makeAssign(elementRead(loc), makeString("s", loc), loc), [ELEMENT_SLOT], null);
}

test "a union projection through a generated macro writes nothing" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const read = makeCall(generatedRef("msVariantAccessVal", loc), [localOf("u", int32Type(), loc), makeNumber(0, loc), makeString("a", loc), makeString("a|b", loc)], loc);
	assert !mayWrite(w, read, [ELEMENT_SLOT, fieldSlot("a")], null);
}

test "a generated macro handed a function value may write anything" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const callback = localOf("cb", createFunction([], [], int32Type()), loc);
	assert mayWrite(w, makeCall(generatedRef("msSpanAccess", loc), [callback, makeNumber(0, loc)], loc), [fieldSlot("a")], null);
}

test "a store through a generated access macro writes only elements of its array's type" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const store = makeAssign(elementRead(loc), makeString("s", loc), loc);
	assert mayWrite(w, store, [heldSlot(w, ELEMENT_SLOT, createArray(stringType()))], null);
	assert !mayWrite(w, store, [heldSlot(w, ELEMENT_SLOT, createArray(createArray(int32Type())))], null);
}

test "a store into elements of a type matches a union slot only through a member that can be it" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const store = makeAssign(elementRead(loc), makeString("s", loc), loc);
	const slotOf = (element: Type): string => heldSlot(w, ELEMENT_SLOT, createArray(element));
	assert mayWrite(w, store, [slotOf(createUnion([stringType(), nullType()]))], null);
	assert !mayWrite(w, store, [slotOf(createUnion([int32Type(), nullType()]))], null);
	assert mayWrite(w, store, [slotOf(createUnion([int32Type(), createGenericParam("T")]))], null);
}

function storesIntoSizedArray(holder: Symbol, loc: SourceLocation): Node[] {
	const lowered = makeCall(generatedRef("msSizedArrayAccessUnchecked", loc), [makeIdentResolved(holder, loc), makeNumber(0, loc), makeNumber(1, loc)], loc);
	return [makeAssign(lowered, makeNumber(0, loc), loc), makeAssign(makeArrayAccess(makeIdentResolved(holder, loc), makeNumber(0, loc), loc), makeNumber(0, loc), loc)];
}

test "a store into an element of a sized array the routine holds in a local reaches no caller, lowered or not" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const cells = createSizedArray(int32Type(), 1);
	for (const store of storesIntoSizedArray(makeSymbol("cell", SymbolKind.Variable, cells, false), loc)) assert !mayWrite(w, store, [ELEMENT_SLOT], null);
	for (const store of storesIntoSizedArray(makeSymbol("cell", SymbolKind.Parameter, cells, false), loc)) assert mayWrite(w, store, [ELEMENT_SLOT], null);
}

function loweredViewCall(keep: Node[], returned: (param: Node, loc: SourceLocation) => Node, paramType: Type, loc: SourceLocation): Node {
	const param = makeSymbol("xs", SymbolKind.Parameter, paramType, false);
	const fn = makeSymbol("lowered", SymbolKind.Function, createFunction([paramType], ["xs"], paramType), false);
	const decl = makeFnDecl("lowered", [param], [""], makeBlock([makeReturn(returned(makeIdentResolved(param, loc), loc), loc)], loc), "", "", loc);
	keep.push(decl);
	fn.declNode = decl;
	return makeCall(makeIdentResolved(fn, loc), [localOf("ys", paramType, loc)], loc);
}

test "a view call's result is reached through the lowered accessor its callee returns" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const arrType = createArray(createArray(int32Type()));
	const keep: Node[] = [];
	const element = loweredViewCall(keep, (xs: Node, at: SourceLocation): Node => makeCall(generatedRef("msRefArrayAccess", at), [xs, makeNumber(0, at)], at), arrType, loc);
	const elementSlots = (viewReturnSlots(w, element) ?? ["unknown"]).join(",");
	assert elementSlots == heldSlot(w, ELEMENT_SLOT, arrType), elementSlots;
	const variant = loweredViewCall(keep, (u: Node, at: SourceLocation): Node => makeCall(generatedRef("msVariantAccess", at), [u, makeNumber(0, at), makeString("a", at), makeString("a|b", at)], at), arrType, loc);
	const variantSlots = (viewReturnSlots(w, variant) ?? ["unknown"]).join(",");
	assert variantSlots == "", variantSlots;
}

function callbackRoutine(keep: Node[], name: string, flags: string, forwardTo: Symbol | null, loc: SourceLocation): Symbol {
	const callbackType = createFunction([], [], int32Type());
	const f = makeSymbol("f", SymbolKind.Parameter, callbackType, false);
	const use = forwardTo == null ? makeCall(makeIdentResolved(f, loc), [], loc) : makeCallResolved(makeIdentResolved(forwardTo, loc), [makeIdentResolved(f, loc)], forwardTo, loc);
	const sym = makeSymbol(name, SymbolKind.Function, createFunction([callbackType], ["f"], int32Type()), false);
	const decl = makeFnDecl(name, [f], [""], makeBlock([makeExprStmt(use, loc)], loc), flags, "", loc);
	keep.push(decl);
	sym.declNode = decl;
	if (flags == "async") setFlag(sym, SymbolFlag.Async);
	return sym;
}

test "a callback only called by a plain routine is not retained" {
	const w = writeProbe();
	const keep: Node[] = [];
	assert !retainsParam(w, callbackRoutine(keep, "plain", "", null, makeLoc(0, 0)), 0);
}

test "a suspending routine retains its callback whatever its body shows" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const keep: Node[] = [];
	assert retainsParam(w, callbackRoutine(keep, "later", "async", null, loc), 0);
	assert retainsParam(w, callbackRoutine(keep, "ticks", "generator", null, loc), 0);
}

test "a callback forwarded through a sync wrapper into a suspending routine is retained" {
	const w = writeProbe();
	const loc = makeLoc(0, 0);
	const keep: Node[] = [];
	const wrap = callbackRoutine(keep, "wrap", "", callbackRoutine(keep, "later", "async", null, loc), loc);
	assert retainsParam(w, wrap, 0);
}



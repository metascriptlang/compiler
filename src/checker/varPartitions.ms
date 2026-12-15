import { membersOf } from "./unitsInCheck";
import {
	Node, NodeKind, NodeFlag, Symbol, SymbolKind, Type, TypeKind,
	IdentifierData, VariableDeclData, MemberExprData, ArrayAccessData, BlockStmtData, BinaryExprData, UpdateExprData,
	WhileStmtData, ForStmtData, ForOfStmtData, ForInStmtData, DoWhileStmtData, CallExprData,
	ObjectLiteralData, ArrayLiteralData, NewExprData, MoveExprData, OutExprData, DeferStmtData,
	TypeAssertionData, HiddenStdConvData, ConditionalExprData, FunctionDeclData, MethodDeclData, ConstructorDeclData,
	ArrowFunctionData, FunctionExprData, TestDeclData, ProgramData, ReturnStmtData, AwaitExprData, SpreadExprData,
	MatchExprData, MatchCaseData, TryExprData, ExprStmtData, IfStmtData, TryCatchStmtData, DestructuringDeclData, ObjectPatternData,
	ObjectPatternPropData, ArrayPatternData, ActorDeclData, ExportDeclData, createNodeAt, BuiltinKind } from "../ast/node";
import { forEachChild, anyChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { isRoutineNode, isScopeBoundary } from "../ast/shape";
import { moduleCycleOf } from "../module/graph";
import { receiverOf, returnsView, routineBody, viewCallSources, isViewCall, aliasTarget, boundRoutine, isImmortalModuleConst, moduleSourceOf, moduleStateCause, EffectWalk, effectWalk, mayStoreIntoReceiver, runsVisibleBody, calledRoutine, unpackDecl, installResultReach, noteSourceCut, EffectCause, cause, through, LentUse, installLentUse, foreignTakesNothing, calledRoutineType, isExternalRoutine, declaredAtModuleLevel, bodiesChecked, judgeEffectsAs } from "./effects";
import { hasGenericParams, skipModifier, valueCopyRepr, isAwaitable, isOwnedRef, ownsNoStorage, typeVisitAdd, viewStructChangesInPlace, isPrimitiveKind, isViewType, isViewStruct, findViewType, nestedViewType, nestedViewShown, ownedAlternativeOf, holdsViewSkippingClear, TypeVisitSet, isReadonlyView, isStructType, typeDisplayName, isLockedRef, isAtomicRef, typeCarriesRef, withoutReadonlyView, withoutNullMember, isSendableFunction } from "./types";
import { hasFlag, SymbolFlag, RoutineFlag, routineFlagSet } from "./symbol";
import { CheckerContext, DispatchRegistry, addError, dispatchEntryFor, dispatchOverridesFor } from "./context";
import { isAddressTaking, checkPointerEscapesIn } from "./pointerAddress";
import { isMutatingArrayMethod } from "./paramMutationAnalysis";
import { sameUpToDistinct } from "./checkExprPass";
import { isSpawnCall } from "./freestanding";
import { refuseBorrowingHandleEscapes, actorCallBorrows, isActorMessageCall, rootedInImmortalConst, isActorRef } from "./sendable";
import { recordBodyRead, recordFactRead } from "./bodyReads";

export const MAX_TIME: int32 = 999999;

export const SF_IS_MUTATED: int32 = 1;

export const CK_EMPTY_ROOT: int32 = 0;
export const CK_DEPENDS_ON: int32 = 1;
export const CK_ROOT_OF: int32 = 2;

export interface Connection {
	kind: int32;
	target: int32;
}

export interface VarEntry {
	sym: Symbol;
	con: Connection;
	flags: int32;
	reassignedTo: Symbol | null;
	aliveStart: int32;
	aliveEnd: int32;
	borrowsFrom: int32[];
	borrowPaths: string[];
	borrowHandles: string[];
	scopePath: int32[];
	external: boolean;
	fromTemp: boolean;
	moduleSource: EffectCause | null;
	moduleSourceTime: int32;
}

export interface MutationInfo {
	flags: int32;
	maxMutation: int32;
	minConnection: int32;
	mutations: int32[];
	sites: Node[];
	roots: Symbol[];
	paths: string[];
	keeps: int32[][];
}

export interface Partitions {
	abstractTime: int32;
	vars: VarEntry[];
	graphs: MutationInfo[];
	inConstructor: int32;
	inConditional: int32;
	inLoop: int32;
	inAsgnSource: int32;
	lentTemps: Symbol[];
	lentInits: Node[];
	moduleSources: int32;
	joins: RegionJoin[];
	site: Node | null;
}

export interface RegionJoin {
	a: Symbol;
	b: Symbol;
	site: Node | null;
}

export function createPartitions(): Partitions {
	return {
		abstractTime: 0, vars: [], graphs: [],
		inConstructor: 0, inConditional: 0, inLoop: 0, inAsgnSource: 0, lentTemps: [], lentInits: [], moduleSources: 0, joins: [], site: null,
	};
}

export function variableId(p: Partitions, sym: Symbol | null): int32 {
	if (sym == null) return -1;
	for (let i = 0; i < p.vars.length; i += 1) {
		if (p.vars[i].sym == sym) return i;
	}
	return -1;
}

export function registerVariable(p: Partitions, sym: Symbol | null, isParam: boolean, flagsIfParam: int32): void {
	if (sym == null) return;
	if (variableId(p, sym) >= 0) return;
	p.vars.push({
		sym,
		con: { kind: CK_EMPTY_ROOT, target: 0 },
		flags: isParam ? flagsIfParam : (0 as int32),
		reassignedTo: null,
		aliveStart: isParam ? 0 : p.abstractTime,
		aliveEnd: isParam ? MAX_TIME : p.abstractTime,
		borrowsFrom: [],
		borrowPaths: [],
		borrowHandles: [],
		scopePath: [],
		external: isParam,
		fromTemp: false,
		moduleSource: null,
		moduleSourceTime: MAX_TIME,
	});
}

export function ufRoot(p: Partitions, start: int32): int32 {
	let r = start;
	let depth = 0;
	while (p.vars[r].con.kind == CK_DEPENDS_ON) {
		r = p.vars[r].con.target;
		depth += 1;
	}
	if (depth > 0) {
		let it = start;
		while (p.vars[it].con.kind == CK_DEPENDS_ON) {
			const next = p.vars[it].con.target;
			p.vars[it].con = { kind: CK_DEPENDS_ON, target: r };
			it = next;
		}
	}
	return r;
}

function earliestModuleSource(p: Partitions, root: int32): int32 {
	let best: int32 = -1;
	for (let i = 0; i < p.vars.length; i += 1) {
		if (p.vars[i].moduleSource == null || ufRoot(p, i) != root) continue;
		if (best < 0 || p.vars[i].moduleSourceTime < p.vars[best].moduleSourceTime) best = i;
	}
	return best;
}

function reachRegion(p: Partitions, root: int32, c: EffectCause, time: int32): void {
	for (let i = 0; i < p.vars.length; i += 1) {
		if (ufRoot(p, i) != root) continue;
		if (p.vars[i].moduleSource == null || time < p.vars[i].moduleSourceTime) {
			p.vars[i].moduleSource = c;
			p.vars[i].moduleSourceTime = time;
			p.moduleSources += 1;
		}
	}
}

function joinModuleSources(p: Partitions, ra: int32, rb: int32): void {
	if (p.moduleSources == 0) return;
	const a = earliestModuleSource(p, ra);
	const b = earliestModuleSource(p, rb);
	const fromA: EffectCause | null = a >= 0 ? p.vars[a].moduleSource : null;
	const fromB: EffectCause | null = b >= 0 ? p.vars[b].moduleSource : null;
	const timeA = a >= 0 && p.vars[a].moduleSourceTime > p.abstractTime ? p.vars[a].moduleSourceTime : p.abstractTime;
	const timeB = b >= 0 && p.vars[b].moduleSourceTime > p.abstractTime ? p.vars[b].moduleSourceTime : p.abstractTime;
	if (fromA != null) reachRegion(p, rb, fromA, timeA);
	if (fromB != null) reachRegion(p, ra, fromB, timeB);
}

export function ufConnect(p: Partitions, a: Symbol, b: Symbol): void {
	const aid = variableId(p, a);
	if (aid < 0) return;
	const bid = variableId(p, b);
	if (bid < 0) return;

	const ra = ufRoot(p, aid);
	const rb = ufRoot(p, bid);
	if (ra == rb) return;
	p.joins.push({ a, b, site: p.site });
	joinModuleSources(p, ra, rb);

	let rbFlags: int32 = 0;
	let rbMut: int32 = 0;
	let rbCon: int32 = p.abstractTime;
	let rbMutations: int32[] = [];
	let rbSites: Node[] = [];
	let rbRoots: Symbol[] = [];
	let rbPaths: string[] = [];
	let rbKeeps: int32[][] = [];
	if (p.vars[rb].con.kind == CK_ROOT_OF) {
		const gb = p.graphs[p.vars[rb].con.target];
		rbFlags = gb.flags;
		rbMut = gb.maxMutation;
		if (gb.minConnection < rbCon) rbCon = gb.minConnection;
		rbMutations = gb.mutations;
		rbSites = gb.sites;
		rbRoots = gb.roots;
		rbPaths = gb.paths;
		rbKeeps = gb.keeps;
	}

	p.vars[rb].con = { kind: CK_DEPENDS_ON, target: ra };

	if (p.vars[ra].con.kind == CK_EMPTY_ROOT) {
		p.vars[ra].con = { kind: CK_ROOT_OF, target: p.graphs.length };
		const muts: int32[] = [];
		for (const m of rbMutations) { muts.push(m); }
		const sites: Node[] = [];
		for (const s of rbSites) { sites.push(s); }
		const roots: Symbol[] = [];
		for (const r of rbRoots) { roots.push(r); }
		const paths: string[] = [];
		for (const x of rbPaths) { paths.push(x); }
		const keeps: int32[][] = [];
		for (const k of rbKeeps) { keeps.push(k); }
		p.graphs.push({
			flags: rbFlags, maxMutation: rbMut,
			minConnection: rbCon, mutations: muts, sites, roots, paths, keeps,
		});
	} else if (p.vars[ra].con.kind == CK_ROOT_OF) {
		const ga = p.graphs[p.vars[ra].con.target];
		if (rbCon < ga.minConnection) ga.minConnection = rbCon;
		ga.flags = ga.flags | rbFlags;
		for (const m of rbMutations) { ga.mutations.push(m); }
		for (const s of rbSites) { ga.sites.push(s); }
		for (const r of rbRoots) { ga.roots.push(r); }
		for (const x of rbPaths) { ga.paths.push(x); }
		for (const k of rbKeeps) { ga.keeps.push(k); }
	}
}

export const NO_KEEP: int32[] = [-1];

// A write that changes a value in place without moving storage. Only a Borrow<T>
// local, which reads its source through an address, borrows such a place.
const VALUE_WRITE = "=";
const SUBTREE = "*";

export function potentialMutation(p: Partitions, sym: Symbol, site: Node | null = null, path: string = "", keep: int32[] = NO_KEEP): void {
	const id = variableId(p, sym);
	if (id < 0) return;
	if (p.abstractTime > p.vars[id].aliveEnd) p.vars[id].aliveEnd = p.abstractTime;

	const r = ufRoot(p, id);
	if (p.vars[r].con.kind == CK_EMPTY_ROOT) {
		p.vars[r].con = { kind: CK_ROOT_OF, target: p.graphs.length };
		p.graphs.push({
			flags: SF_IS_MUTATED, maxMutation: p.abstractTime,
			minConnection: MAX_TIME, mutations: [p.abstractTime], sites: [site as Node], roots: [sym], paths: [path], keeps: [keep],
		});
	} else if (p.vars[r].con.kind == CK_ROOT_OF) {
		const g = p.graphs[p.vars[r].con.target];
		if (p.abstractTime > g.maxMutation) g.maxMutation = p.abstractTime;
		g.flags = g.flags | SF_IS_MUTATED;
		g.mutations.push(p.abstractTime);
		g.sites.push(site as Node);
		g.roots.push(sym);
		g.paths.push(path);
		g.keeps.push(keep);
	}
}

export function dangerousMutation(g: MutationInfo, v: VarEntry): boolean {
	if ((g.flags & SF_IS_MUTATED) == 0) return false;
	for (const m of g.mutations) {
		if (m >= v.aliveStart && m <= v.aliveEnd) return true;
	}
	return false;
}

function prefixOf(changed: string, location: string): boolean {
	if (changed.length > location.length || !location.startsWith(changed)) return false;
	if (changed.length == location.length) return true;
	const next = location.charAt(changed.length);
	return next == "." || next == "[";
}

function handlePath(h: string): string {
	const at = h.endsWith(SUBTREE) ? h.slice(0, h.length - 1) : h;
	return at == "@" ? "" : at;
}

function reaches(changed: string, handles: string): boolean {
	for (const h of handles.split("|")) {
		if (h == "") continue;
		if (h.endsWith(SUBTREE)) {
			const base = h.slice(0, h.length - 1);
			if (!changed.startsWith(VALUE_WRITE) && (prefixOf(changed, base) || prefixOf(base, changed))) return true;
			continue;
		}
		if (prefixOf(changed, h == "@" ? "" : h)) return true;
	}
	return false;
}

function firstMutationIn(g: MutationInfo, v: VarEntry, source: Symbol, handles: string): int32 {
	if ((g.flags & SF_IS_MUTATED) == 0) return -1;
	const borrowed = borrowedKeys(source, handles);
	for (let i = 0; i < g.mutations.length; i += 1) {
		const m = g.mutations[i];
		if (m < v.aliveStart || m > v.aliveEnd || g.roots[i] == v.sym) continue;
		const keep = g.keeps[i];
		if (!(keep.length == 1 && keep[0] == -1) && encloses(keep, v.scopePath)) continue;
		if (g.roots[i] != source) {
			if (g.paths[i].startsWith(VALUE_WRITE)) continue;
			if (keysMeet(keysAtPath(g.roots[i], g.paths[i]), borrowed)) return i;
			continue;
		}
		if (reaches(g.paths[i], handles)) return i;
	}
	return -1;
}

export function containsPointer(t: Type | null, depth: int32): boolean {
	if (t == null || depth > 8) return true;
	if (isPrimitiveKind(t.kind)) return false;
	return match (t.kind) {
		TypeKind.String | TypeKind.BigInt => false,
		TypeKind.Struct | TypeKind.Tuple | TypeKind.Union => {
			for (const c of t.typeChildren) {
				if (containsPointer(c, depth + 1)) return true;
			}
			return false;
		},
		TypeKind.SizedArray => containsPointer(t.typeReturn, depth + 1),
		_ => true,
	};
}

export function holdsRefOrPtr(t: Type | null): boolean {
	return refOrPtrIn(t, new TypeVisitSet());
}

function refOrPtrIn(t: Type | null, seen: TypeVisitSet): boolean {
	if (t == null) return true;
	if (!typeVisitAdd(seen, t)) return false;
	if (isPrimitiveKind(t.kind)) return false;
	return match (t.kind) {
		TypeKind.String | TypeKind.BigInt => false,
		TypeKind.Struct => !isStructType(t) || t.typeChildren.some((c: Type): boolean => refOrPtrIn(c, seen)),
		TypeKind.Tuple | TypeKind.Union => t.typeChildren.some((c: Type): boolean => refOrPtrIn(c, seen)),
		TypeKind.Array | TypeKind.SizedArray | TypeKind.Set | TypeKind.Alias | TypeKind.Distinct => refOrPtrIn(t.typeReturn, seen),
		_ => true,
	};
}

const CELL_ANY: int32 = 0;
const CELL_SHARED: int32 = 1;
const CELL_VALUE: int32 = 2;

interface HandleKey {
	any: boolean;
	text: boolean;
	elem: Type | null;
	cell: int32;
	place: string;
	inPlace: boolean;
}

interface ParamResize {
	param: Symbol | null;
	at: int32;
	key: HandleKey;
}

interface ResizeSummary {
	unknown: boolean;
	opaque: boolean;
	keys: HandleKey[];
	outside: HandleKey[];
	viaParams: ParamResize[];
	paramCalls: Symbol[];
	lendOnly: HandleKey[];
	writes: boolean;
	leavesRunning: boolean;
	stopped: boolean;
	writesAtStop: boolean;
}

let resizeDone = new HashMap<Symbol, ResizeSummary>();
let resizeOpen = new HashMap<Symbol, ResizeSummary>();
let resizeStack: Symbol[] = [];
let resizeCyclic = false;

export function resetResizeSummaries(): void {
	resizeDone = new HashMap<Symbol, ResizeSummary>();
	resizeOpen = new HashMap<Symbol, ResizeSummary>();
	resizeStack = [];
	resizeCyclic = false;
	lendScansOpen = [];
	forgetRoutineValues();
	pendingDone = new HashMap<Node, PendingLend[]>();
	pendingOpen = new HashMap<Node, PendingLend[]>();
	pendingStack = [];
	pendingCyclic = false;
	reachDone = new HashMap<Node, ReachInput[]>();
	reachOpen = new HashMap<Node, ReachInput[]>();
	reachIndex = new HashMap<Node, int32>();
	reachLow = new HashMap<Node, int32>();
	reachStack = [];
	reachCounter = 0;
	reachCurrent = null;
	reachSelf = [];
	reachSettling = 0;
	reachLate = [];
	leaverScansOpen = [];
	madeDone = new HashMap<Node, boolean>();
	madeScansOpen = [];
	madeCuts = 0;
	idleReach = emptyReachTables();
	lentScan = false;
	lentMemo = new HashMap<Node, LentMemo[]>();
	lentOpen = [];
	lentStack = [];
	lentCounter = 0;
	forgetRoutineReach(LENDS_TO_TASK);
	forgetRoutineReach(HOLDS_IN_FRAME);
}

export class ResizeSummariesState {
	resizeDone: HashMap<Symbol, ResizeSummary>;
	resizeOpen: HashMap<Symbol, ResizeSummary>;
	resizeStack: Symbol[];
	resizeCyclic: boolean;
	pendingDone: HashMap<Node, PendingLend[]>;
	pendingOpen: HashMap<Node, PendingLend[]>;
	pendingStack: Node[];
	pendingCyclic: boolean;
	reachDone: HashMap<Node, ReachInput[]>;
	reachOpen: HashMap<Node, ReachInput[]>;
	reachIndex: HashMap<Node, int32>;
	reachLow: HashMap<Node, int32>;
	reachStack: Node[];
	reachCounter: int32;
	reachCurrent: Node | null;
	reachSelf: Node[];
	reachSettling: int32;
	reachLate: Node[];
	leaverScansOpen: Node[];
	madeDone: HashMap<Node, boolean>;
	madeScansOpen: Node[];
	madeCuts: int32;
	idleReach: ReachTables;
	lentScan: boolean;
	lentMemo: HashMap<Node, LentMemo[]>;
	lentOpen: LentMemo[];
	lentStack: LentMemo[];
	lentCounter: int32;
}

export function swapResizeSummaries(next: ResizeSummariesState | null): ResizeSummariesState {
	const prev: ResizeSummariesState = { resizeDone: resizeDone, resizeOpen: resizeOpen, resizeStack: resizeStack, resizeCyclic: resizeCyclic, pendingDone: pendingDone, pendingOpen: pendingOpen, pendingStack: pendingStack, pendingCyclic: pendingCyclic, reachDone: reachDone, reachOpen: reachOpen, reachIndex: reachIndex, reachLow: reachLow, reachStack: reachStack, reachCounter: reachCounter, reachCurrent: reachCurrent, reachSelf: reachSelf, reachSettling: reachSettling, reachLate: reachLate, leaverScansOpen: leaverScansOpen, madeDone: madeDone, madeScansOpen: madeScansOpen, madeCuts: madeCuts, idleReach: idleReach, lentScan: lentScan, lentMemo: lentMemo, lentOpen: lentOpen, lentStack: lentStack, lentCounter: lentCounter };
	resetResizeSummaries();
	if (next != null) {
		resizeDone = next.resizeDone;
		resizeOpen = next.resizeOpen;
		resizeStack = next.resizeStack;
		resizeCyclic = next.resizeCyclic;
		pendingDone = next.pendingDone;
		pendingOpen = next.pendingOpen;
		pendingStack = next.pendingStack;
		pendingCyclic = next.pendingCyclic;
		reachDone = next.reachDone;
		reachOpen = next.reachOpen;
		reachIndex = next.reachIndex;
		reachLow = next.reachLow;
		reachStack = next.reachStack;
		reachCounter = next.reachCounter;
		reachCurrent = next.reachCurrent;
		reachSelf = next.reachSelf;
		reachSettling = next.reachSettling;
		reachLate = next.reachLate;
		leaverScansOpen = next.leaverScansOpen;
		madeDone = next.madeDone;
		madeScansOpen = next.madeScansOpen;
		madeCuts = next.madeCuts;
		idleReach = next.idleReach;
		lentScan = next.lentScan;
		lentMemo = next.lentMemo;
		lentOpen = next.lentOpen;
		lentStack = next.lentStack;
		lentCounter = next.lentCounter;
	}
	return prev;
}

function noResize(): ResizeSummary {
	return { unknown: false, opaque: false, keys: [], outside: [], viaParams: [], paramCalls: [], lendOnly: [], writes: false, leavesRunning: false, stopped: false, writesAtStop: false };
}

function anyResize(): ResizeSummary {
	return { unknown: true, opaque: true, keys: [], outside: [], viaParams: [], paramCalls: [], lendOnly: [], writes: true, leavesRunning: false, stopped: false, writesAtStop: false };
}

function exchanges(): ResizeSummary {
	return { unknown: false, opaque: false, keys: [], outside: [], viaParams: [], paramCalls: [], lendOnly: [], writes: true, leavesRunning: false, stopped: false, writesAtStop: false };
}

function anyKey(): HandleKey {
	return { any: true, text: false, elem: null, cell: CELL_ANY, place: "", inPlace: true };
}

function textKey(): HandleKey {
	return { any: false, text: true, elem: null, cell: CELL_ANY, place: "", inPlace: true };
}

function arrayKey(elem: Type | null): HandleKey {
	if (elem == null || elem.kind == TypeKind.GenericParam || elem.kind == TypeKind.Unknown) return anyKey();
	return { any: false, text: false, elem, cell: CELL_ANY, place: "", inPlace: true };
}

function placedKey(k: HandleKey, cell: int32, place: string, inPlace: boolean): HandleKey {
	return { any: k.any, text: k.text, elem: k.elem, cell, place, inPlace };
}

function keyMatches(a: HandleKey, b: HandleKey): boolean {
	if (a.any || b.any) return true;
	if (a.text || b.text) return a.text == b.text;
	return sameUpToDistinct(a.elem!, b.elem!);
}

function matchesAnyKey(k: HandleKey, keys: HandleKey[]): boolean {
	for (const x of keys) {
		if (keyMatches(k, x)) return true;
	}
	return false;
}

function sameKey(x: HandleKey, k: HandleKey): boolean {
	return x.any == k.any && x.text == k.text && x.cell == k.cell && x.place == k.place && x.inPlace == k.inPlace
		&& (x.elem == k.elem || (x.elem != null && k.elem != null && sameUpToDistinct(x.elem, k.elem)));
}

function addKey(out: HandleKey[], k: HandleKey): void {
	for (const x of out) {
		if (sameKey(x, k)) return;
	}
	out.push(k);
}

function keysMeet(a: HandleKey[], b: HandleKey[]): boolean {
	for (const k of a) {
		if (matchesAnyKey(k, b)) return true;
	}
	return false;
}

function sharedKeys(t: Type | null, viaRef: boolean, depth: int32, out: HandleKey[]): void {
	if (t == null || depth > 6) {
		addKey(out, anyKey());
		return;
	}
	match (t.kind) {
		TypeKind.Ref | TypeKind.Var => sharedKeys(t.typeReturn, true, depth + 1, out),
		TypeKind.Array => {
			if (viaRef) addKey(out, arrayKey(t.typeReturn));
			sharedKeys(t.typeReturn, viaRef, depth + 1, out);
		},
		TypeKind.String => { if (viaRef) addKey(out, textKey()); },
		TypeKind.Struct | TypeKind.Tuple | TypeKind.Union | TypeKind.Result => {
			for (const c of t.typeChildren) { sharedKeys(c, viaRef, depth + 1, out); }
		},
		TypeKind.GenericInstance => {
			if (t.typeChildren.length == 0 && t.typeReturn != null) {
				sharedKeys(t.typeReturn, viaRef, depth + 1, out);
			} else {
				for (const c of t.typeChildren) { sharedKeys(c, viaRef, depth + 1, out); }
			}
		},
		TypeKind.Span => sharedKeys(t.typeReturn, true, depth + 1, out),
		TypeKind.SizedArray | TypeKind.Alias | TypeKind.Distinct | TypeKind.Sink | TypeKind.Lent => sharedKeys(t.typeReturn, viaRef, depth + 1, out),
		TypeKind.GenericParam | TypeKind.Unknown | TypeKind.TypeReference | TypeKind.Pending => addKey(out, anyKey()),
		_ => {},
	};
}

function keysOf(t: Type | null, viaRef: boolean): HandleKey[] {
	const out: HandleKey[] = [];
	sharedKeys(t, viaRef, 0, out);
	return out;
}

function handlePaths(t: Type | null, keys: HandleKey[], viaRef: boolean, depth: int32, prefix: string, out: string[]): void {
	if (t == null || depth > 6) {
		if (!out.includes(prefix)) out.push(prefix);
		return;
	}
	const whole = (inner: string[]): void => {
		if (inner.length > 0 && !out.includes(prefix)) out.push(prefix);
	};
	match (t.kind) {
		TypeKind.Ref | TypeKind.Var => handlePaths(t.typeReturn, keys, true, depth + 1, prefix, out),
		TypeKind.Array => {
			if (viaRef && matchesAnyKey(arrayKey(t.typeReturn), keys) && !out.includes(prefix)) out.push(prefix);
			handlePaths(t.typeReturn, keys, viaRef, depth + 1, prefix + "[]", out);
		},
		TypeKind.String => { if (viaRef && matchesAnyKey(textKey(), keys) && !out.includes(prefix)) out.push(prefix); },
		TypeKind.Struct => {
			for (let i = 0; i < t.typeChildren.length; i += 1) {
				const name = i < t.typeNames.length ? t.typeNames[i] : "";
				if (name != "") {
					handlePaths(t.typeChildren[i], keys, viaRef, depth + 1, prefix + "." + name, out);
				} else {
					const inner: string[] = [];
					handlePaths(t.typeChildren[i], keys, viaRef, depth + 1, prefix, inner);
					whole(inner);
				}
			}
		},
		TypeKind.Span => handlePaths(t.typeReturn, keys, true, depth + 1, prefix + "[]", out),
		TypeKind.SizedArray => handlePaths(t.typeReturn, keys, viaRef, depth + 1, prefix + "[]", out),
		TypeKind.Tuple => {
			for (const c of t.typeChildren) { handlePaths(c, keys, viaRef, depth + 1, prefix + "[]", out); }
		},
		TypeKind.Union | TypeKind.Result | TypeKind.GenericInstance => {
			const inner: string[] = [];
			if (t.kind == TypeKind.GenericInstance && t.typeChildren.length == 0 && t.typeReturn != null) {
				handlePaths(t.typeReturn, keys, viaRef, depth + 1, prefix, inner);
			} else {
				for (const c of t.typeChildren) { handlePaths(c, keys, viaRef, depth + 1, prefix, inner); }
			}
			whole(inner);
		},
		TypeKind.Alias | TypeKind.Distinct | TypeKind.Sink | TypeKind.Lent => handlePaths(t.typeReturn, keys, viaRef, depth + 1, prefix, out),
		TypeKind.GenericParam | TypeKind.Unknown | TypeKind.TypeReference | TypeKind.Pending => { if (keys.length > 0 && !out.includes(prefix)) out.push(prefix); },
		_ => {},
	};
}

function effectKeys(available: HandleKey[], s: ResizeSummary): HandleKey[] {
	if (s.unknown) return available;
	const out: HandleKey[] = [];
	for (const k of available) {
		if (matchesAnyKey(k, s.keys)) addKey(out, k);
	}
	return out;
}

function isDispatched(dispatchRegistry: DispatchRegistry, sym: Symbol): boolean {
	const entry = dispatchEntryFor(dispatchRegistry, sym);
	if (entry == null) return false;
	return !entry.overloaded && dispatchOverridesFor(dispatchRegistry, entry.classSym, entry.methodName).length > 0;
}

function reachesNonText(t: Type | null): boolean {
	for (const k of keysOf(t, false)) {
		if (!k.text) return true;
	}
	return false;
}

function externKeys(formal: Type | null, actual: Type | null, viaRef: boolean, out: HandleKey[]): void {
	if (formal == null || !hasGenericParams(formal)) {
		sharedKeys(formal != null ? formal : actual, viaRef, 0, out);
		return;
	}
	if (formal.kind == TypeKind.GenericParam) return;
	if (actual != null && formal.kind == TypeKind.Ref && actual.kind != TypeKind.Ref) {
		externKeys(formal.typeReturn, actual, true, out);
		return;
	}
	const repr = actual != null && formal.kind == TypeKind.Array && actual.kind != TypeKind.Array ? arrayRepr(actual) : null;
	if (repr != null && repr.kind == TypeKind.Array) {
		externKeys(formal, repr, viaRef, out);
		return;
	}
	if (actual == null || actual.kind != formal.kind) {
		sharedKeys(actual, viaRef, 0, out);
		return;
	}
	match (formal.kind) {
		TypeKind.Ref | TypeKind.Var => externKeys(formal.typeReturn, actual.typeReturn, true, out),
		TypeKind.Array => {
			if (viaRef) addKey(out, arrayKey(actual.typeReturn));
			externKeys(formal.typeReturn, actual.typeReturn, viaRef, out);
		},
		_ => sharedKeys(actual, viaRef, 0, out),
	};
}

function arrayRepr(t: Type): Type | null {
	if (t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array) return t.typeReturn;
	const repr = valueCopyRepr(t);
	if (repr != null && repr.kind == TypeKind.GenericInstance && repr.typeReturn != null && repr.typeReturn.kind == TypeKind.Array) return repr.typeReturn;
	return repr;
}

function externSummary(call: Node, sym: Symbol): ResizeSummary {
	const t = calledRoutineType(call) ?? sym.symbolType;
	const passed = passedTo(call);
	const s = noResize();
	for (let i = 0; i < passed.length; i += 1) {
		const formal = formalAt(t, i as int32);
		if (formal != null && (isReadonlyView(formal) || formal.kind == TypeKind.Sink)) continue;
		const actual = passed[i].nodeType;
		if (carriesPointer(formal == null || hasGenericParams(formal) ? actual : formal)) s.writes = true;
		if (formal != null && skipModifier(formal)!.kind == TypeKind.Span) continue;
		const keys: HandleKey[] = [];
		externKeys(formal, actual, false, keys);
		for (const k of keys) {
			if (!k.text) addViaArgument(s, i as int32, k);
		}
	}
	return s;
}

function valueCallSummary(call: Node): ResizeSummary {
	const callee = peelConv((call.data as CallExprData).callee);
	const sym = call.resolvedSym != null ? call.resolvedSym : (callee != null && callee.kind == NodeKind.Identifier ? callee.resolvedSym : null);
	const answeredByItsMaker = isRoutineValue(callee) || (sym != null && (sym.symbolKind == SymbolKind.Parameter || boundRoutine(sym) != null));
	return { unknown: true, opaque: true, keys: [], outside: [], viaParams: [], paramCalls: [], lendOnly: [], writes: true, leavesRunning: !answeredByItsMaker && handsOverPointer(call), stopped: false, writesAtStop: false };
}

function dispatchedSummary(dispatchRegistry: DispatchRegistry, sym: Symbol): ResizeSummary {
	const entry = dispatchEntryFor(dispatchRegistry, sym)!;
	let leavesRunning = leftRunningBy(dispatchRegistry, sym);
	for (const o of dispatchOverridesFor(dispatchRegistry, entry.classSym, entry.methodName)) {
		if (leftRunningBy(dispatchRegistry, o.sym)) leavesRunning = true;
	}
	const s: ResizeSummary = { unknown: true, opaque: false, keys: [], outside: [], viaParams: [], paramCalls: [], lendOnly: [], writes: true, leavesRunning, stopped: false, writesAtStop: false };
	const impls: Symbol[] = [sym];
	for (const o of dispatchOverridesFor(dispatchRegistry, entry.classSym, entry.methodName)) { if (!impls.includes(o.sym)) impls.push(o.sym); }
	for (const impl of impls) {
		if (routineBody(impl.declNode) == null || hasFlag(impl, SymbolFlag.ImportC)) {
			s.opaque = true;
			continue;
		}
		const c = summaryOf(dispatchRegistry, impl);
		if (c.opaque || c.paramCalls.length > 0) s.opaque = true;
		for (const k of c.keys) { addKey(s.lendOnly, k); }
		for (const k of c.lendOnly) { addKey(s.lendOnly, k); }
	}
	return s;
}

function joinsPromises(sym: Symbol): boolean {
	return match (sym.builtinKind) {
		BuiltinKind.PromiseAll | BuiltinKind.PromiseAllSettled | BuiltinKind.PromiseAny | BuiltinKind.PromiseRace => true,
		_ => false,
	};
}

function calleeSummary(dispatchRegistry: DispatchRegistry, call: Node): ResizeSummary {
	const sym = call.resolvedSym;
	if (sym == null) return valueCallSummary(call);
	if (sym.symbolKind != SymbolKind.Function && sym.symbolKind != SymbolKind.Method) return valueCallSummary(call);
	if (hasFlag(sym, SymbolFlag.GeneratedOp) || isActorMessageCall(call)) return noResize();
	if (sym.builtinKind == BuiltinKind.Swap) return exchanges();
	if (joinsPromises(sym)) return noResize();
	if (isDispatched(dispatchRegistry, sym)) return dispatchedSummary(dispatchRegistry, sym);
	if (isExternalRoutine(sym)) {
		if (receiverOf(call) != null && !hasFlag(sym, SymbolFlag.ImportC)) return noResize();
		return externSummary(call, sym);
	}
	return summaryOf(dispatchRegistry, sym);
}

export function calleeMayWrite(dispatchRegistry: DispatchRegistry, call: Node): boolean {
	const s = calleeSummary(dispatchRegistry, call);
	return s.unknown || s.writes || s.keys.length > 0;
}

export function calleeMayResize(dispatchRegistry: DispatchRegistry, call: Node, elem: Type | null): boolean {
	const s = calleeSummary(dispatchRegistry, call);
	const k = arrayKey(elem);
	if (s.unknown || matchesAnyKey(k, s.outside)) return true;
	for (const r of s.viaParams) {
		if (!keyMatches(k, r.key)) continue;
		const actual = actualFor(call, r);
		if (actual == null || !madeByTheCall(actual, [])) return true;
	}
	return false;
}

function lendMeets(k: HandleKey, elem: Type | null, shared: boolean, place: string): boolean {
	if (k.any) return k.inPlace || !shared;
	if (k.text || !keyMatches(arrayKey(elem), k)) return false;
	if (shared) return k.inPlace && k.cell != CELL_VALUE;
	if (k.cell == CELL_SHARED) return false;
	return k.place == "" || place == "" || k.place == place;
}

function runMovesLent(run: ResizeSummary, elem: Type | null, shared: boolean, place: string): boolean {
	if (run.opaque || run.paramCalls.length > 0) return true;
	return run.outside.some((k: HandleKey): boolean => lendMeets(k, elem, shared, place))
		|| run.lendOnly.some((k: HandleKey): boolean => lendMeets(k, elem, shared, place))
		|| run.viaParams.some((r: ParamResize): boolean => lendMeets(r.key, elem, shared, place));
}

// A call may move the buffer of a view's source: for a shared array, by resizing an array of its element type in
// place; for a value array, by resizing or replacing the value array at its place.
export function calleeMayMoveLent(dispatchRegistry: DispatchRegistry, call: Node, elem: Type | null, shared: boolean, place: string): boolean {
	const local = calledLocalRoutine(call);
	const s = call.kind == NodeKind.NewExpr ? constructorSummary(dispatchRegistry, call)
		: local != null ? routineValueSummary(dispatchRegistry, local, true) : calleeSummary(dispatchRegistry, call);
	if (s == null || s.opaque) return true;
	if (s.outside.some((k: HandleKey): boolean => lendMeets(k, elem, shared, place))) return true;
	if (s.lendOnly.some((k: HandleKey): boolean => lendMeets(k, elem, shared, place))) return true;
	for (const r of s.viaParams) {
		const actual = actualFor(call, r);
		if (actual != null && madeByTheCall(actual, [])) continue;
		if (lendMeets(actual != null ? keyAtActual(r.key, actual) : r.key, elem, shared, place)) return true;
	}
	for (const p of s.paramCalls) {
		const actual = actualFor(call, { param: p, at: -1, key: anyKey() });
		if (actual != null && !mayRun(actual)) continue;
		const run = routineValueSummary(dispatchRegistry, actual);
		if (run == null || runMovesLent(run, elem, shared, place)) return true;
	}
	return false;
}

function constructorSummary(dispatchRegistry: DispatchRegistry, made: Node): ResizeSummary | null {
	const init = made.resolvedSym;
	return init != null && init.declNode != null && init.declNode.kind == NodeKind.ConstructorDecl && routineBody(init.declNode) != null ? summaryOf(dispatchRegistry, init) : null;
}

export function lendPlace(root: Symbol | null, field: string): string {
	if (field != "") return "F:" + field;
	return root != null && hasFlag(root, SymbolFlag.Global) ? globalPlace(root) : "";
}

function passedTo(call: Node): Node[] {
	const recv = receiverOf(call);
	const passed: Node[] = call.flags.has(NodeFlag.ExtCall) && recv != null ? [recv] : [];
	for (const a of (call.data as CallExprData).arguments) passed.push(a);
	return passed;
}

function actualFor(call: Node, r: ParamResize): Node | null {
	if (call.kind == NodeKind.NewExpr) return constructorActual(call, r);
	if (call.kind != NodeKind.CallExpr) return null;
	if (r.param == null) {
		const passed = passedTo(call);
		return r.at < passed.length ? passed[r.at] : null;
	}
	const sym = call.resolvedSym;
	const local = calledLocalRoutine(call);
	const decl = local != null ? boundRoutine(local.resolvedSym) : sym != null ? sym.declNode : null;
	const params = decl != null ? decl.paramSyms : null;
	if (params == null) return null;
	const at = params.indexOf(r.param);
	if (at < 0) return null;
	const args = (call.data as CallExprData).arguments;
	const receiverFirst = call.flags.has(NodeFlag.ExtCall) || decl!.kind == NodeKind.MethodDecl || decl!.kind == NodeKind.ConstructorDecl;
	if (receiverFirst && at == 0) return receiverOf(call);
	const i = receiverFirst ? at - 1 : at;
	return i < args.length ? args[i] : null;
}

function constructorActual(made: Node, r: ParamResize): Node | null {
	const params = made.resolvedSym != null && made.resolvedSym.declNode != null && made.resolvedSym.declNode.kind == NodeKind.ConstructorDecl ? made.resolvedSym.declNode.paramSyms : null;
	const at = params != null && r.param != null ? params.indexOf(r.param) : -1;
	if (at == 0) return made;
	const args = (made.data as NewExprData).newArguments;
	return at > 0 && at - 1 < args.length ? args[at - 1] : null;
}

function madeByTheCall(actual: Node, fresh: Symbol[]): boolean {
	let a = peelConv(actual);
	while (a != null && (a.kind == NodeKind.HiddenDeref || a.kind == NodeKind.HiddenAddr)) a = peelConv((a.data as { expr: Node }).expr);
	if (a == null) return false;
	if (a.kind == NodeKind.ArrayLiteral || a.kind == NodeKind.NewExpr) return true;
	return a.kind == NodeKind.Identifier && a.resolvedSym != null && fresh.includes(a.resolvedSym);
}

function paramRoot(recv: Node, stable: Symbol[]): Symbol | null {
	const r = peelConv(recv);
	return r != null && r.kind == NodeKind.Identifier && r.resolvedSym != null && stable.includes(r.resolvedSym) ? r.resolvedSym : null;
}

function assigns(node: Node | null, sym: Symbol): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.BinaryExpr && isAssignOp((node.data as BinaryExprData).operator)) {
		const left = peelConv((node.data as BinaryExprData).left);
		if (left != null && left.kind == NodeKind.Identifier && left.resolvedSym == sym) return true;
	}
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found) found = assigns(child, sym); });
	return found;
}

function stableParams(routine: Node | null, body: Node | null): Symbol[] {
	const out: Symbol[] = [];
	if (routine == null || routine.paramSyms == null) return out;
	for (const p of routine.paramSyms) {
		if (!out.includes(p) && !assigns(body, p)) out.push(p);
	}
	return out;
}

function addOutside(s: ResizeSummary, k: HandleKey): void {
	addKey(s.keys, k);
	addKey(s.outside, k);
}

function addViaParam(s: ResizeSummary, param: Symbol, k: HandleKey): void {
	addKey(s.keys, k);
	for (const r of s.viaParams) {
		if (r.param == param && sameKey(r.key, k)) return;
	}
	s.viaParams.push({ param, at: -1, key: k });
}

function addViaArgument(s: ResizeSummary, at: int32, k: HandleKey): void {
	addKey(s.keys, k);
	for (const r of s.viaParams) {
		if (r.param == null && r.at == at && sameKey(r.key, k)) return;
	}
	s.viaParams.push({ param: null, at, key: k });
}

function joinCallSummary(dispatchRegistry: DispatchRegistry, s: ResizeSummary, c: ResizeSummary, call: Node, fresh: Symbol[], stable: Symbol[]): void {
	if (c.opaque) s.opaque = true;
	for (const k of c.lendOnly) { addKey(s.lendOnly, k); }
	for (const p of c.paramCalls) {
		const actual = actualFor(call, { param: p, at: -1, key: anyKey() });
		const own = actual != null ? paramRoot(actual, stable) : null;
		if (own != null) addParamCall(s, own);
		else if (actual == null || mayRun(actual)) joinRoutineValue(dispatchRegistry, s, actual);
	}
	if (c.unknown) {
		s.unknown = true;
		for (const k of c.outside) { addKey(s.lendOnly, k); }
		for (const r of c.viaParams) {
			const actual = actualFor(call, r);
			if (actual == null || !madeByTheCall(actual, fresh)) addKey(s.lendOnly, actual != null ? keyAtActual(r.key, actual) : r.key);
		}
		return;
	}
	for (const k of c.outside) { addOutside(s, k); }
	for (const r of c.viaParams) {
		const actual = actualFor(call, r);
		if (actual == null) {
			addOutside(s, r.key);
			continue;
		}
		if (madeByTheCall(actual, fresh)) continue;
		const p = paramRoot(actual, stable);
		if (p != null) addViaParam(s, p, r.key);
		else addOutside(s, keyAtActual(r.key, actual));
	}
	if (c.writes) s.writes = true;
}

function addParamCall(s: ResizeSummary, p: Symbol): void {
	if (!s.paramCalls.includes(p)) s.paramCalls.push(p);
}

function cellOf(t: Type | null): int32 {
	const held = skipModifier(t);
	if (held != null && held.kind == TypeKind.Ref) return CELL_SHARED;
	return held != null && (held.kind == TypeKind.Array || held.kind == TypeKind.GenericInstance) ? CELL_VALUE : CELL_ANY;
}

function globalPlace(sym: Symbol): string {
	return `G:${sym.modulePath}:${sym.name}`;
}

function arrayPlace(n: Node | null): string {
	let e = peelConv(n);
	while (e != null && (e.kind == NodeKind.HiddenDeref || e.kind == NodeKind.HiddenAddr)) e = peelConv((e.data as { expr: Node }).expr);
	if (e == null) return "";
	if (e.kind == NodeKind.Identifier && e.resolvedSym != null && hasFlag(e.resolvedSym, SymbolFlag.Global)) return globalPlace(e.resolvedSym);
	if (e.kind == NodeKind.MemberExpr) return "F:" + (e.data as MemberExprData).property;
	return e.kind == NodeKind.ArrayAccess ? "E" : "";
}

function cellAt(n: Node): int32 {
	const e = peelConv(n);
	if (e != null && e.kind == NodeKind.HiddenDeref) {
		const inner = skipModifier((e.data as { expr: Node }).expr.nodeType);
		if (inner != null && (inner.kind == TypeKind.Ref || inner.kind == TypeKind.Ptr)) return inner.kind == TypeKind.Ref ? CELL_SHARED : CELL_ANY;
	}
	return cellOf(n.nodeType);
}

function keyAtActual(k: HandleKey, actual: Node): HandleKey {
	if (k.any || k.text) return k;
	const cell = k.cell != CELL_ANY ? k.cell : cellAt(actual);
	return placedKey(k, cell, cell == CELL_VALUE ? arrayPlace(actual) : "", k.inPlace);
}

let lendScansOpen: Node[] = [];
let routineValuesDone = new HashMap<Node, ResizeSummary>();
let routineValuesByParamDone = new HashMap<Node, ResizeSummary>();

function routineValueSummary(dispatchRegistry: DispatchRegistry, value: Node | null, byParam: boolean = false): ResizeSummary | null {
	const v = peelConv(value);
	if (v == null) return null;
	if (v.kind == NodeKind.Identifier && v.resolvedSym != null && v.resolvedSym.symbolKind == SymbolKind.Function && routineBody(v.resolvedSym.declNode) != null
		&& !isDispatched(dispatchRegistry, v.resolvedSym)) return summaryOf(dispatchRegistry, v.resolvedSym);
	const made = madeRoutine(v);
	if (made == null || lendScansOpen.includes(made)) return null;
	const memo = byParam ? routineValuesByParamDone : routineValuesDone;
	const known = memo.get(made);
	if (known != null) return known;
	lendScansOpen.push(made);
	const s = noResize();
	const body = routineBody(made);
	const fresh: Symbol[] = [];
	freshLocals(dispatchRegistry, body, fresh);
	const declared: Symbol[] = [];
	declaredIn(made, declared);
	scanBody(dispatchRegistry, body, s, fresh, declared, byParam ? stableParams(made, body) : NO_PARAMS);
	lendScansOpen.pop();
	if (lendScansOpen.length == 0) memo.set(made, s);
	return s;
}

function forgetRoutineValues(): void {
	routineValuesDone = new HashMap<Node, ResizeSummary>();
	routineValuesByParamDone = new HashMap<Node, ResizeSummary>();
}

function joinRoutineValue(dispatchRegistry: DispatchRegistry, s: ResizeSummary, value: Node | null): void {
	const run = routineValueSummary(dispatchRegistry, value);
	if (run == null || run.opaque || run.paramCalls.length > 0) {
		s.opaque = true;
		return;
	}
	for (const k of run.keys) { addKey(s.lendOnly, k); }
	for (const k of run.lendOnly) { addKey(s.lendOnly, k); }
}

function constructorOf(newNode: Node): Node | null {
	const sym = newNode.resolvedSym;
	let decl = sym != null ? unpackDecl(sym.declNode) : null;
	if (decl != null && decl.kind == NodeKind.ExportDecl) decl = unpackDecl((decl.data as ExportDeclData).exportedDecl);
	if (decl == null || decl.kind != NodeKind.ClassDecl) return null;
	for (const m of membersOf(decl)) {
		if (m.kind == NodeKind.ConstructorDecl) return m;
	}
	return null;
}

function newSummary(dispatchRegistry: DispatchRegistry, node: Node): ResizeSummary {
	const init = node.resolvedSym != null ? node.resolvedSym.declNode : null;
	if (init != null && init.kind == NodeKind.ConstructorDecl && routineBody(init) != null) {
		const s = (node.data as NewExprData).newArguments.some((a: Node): boolean => reachesNonText(a.nodeType)) ? anyResize() : noResize();
		return withLendOf(s, constructionSummary(dispatchRegistry, node.resolvedSym!, init));
	}
	const ctor = constructorOf(node);
	if (ctor != null) {
		recordBodyRead(node.resolvedSym!.modulePath);
		const s = noResize();
		const body = routineBody(ctor);
		const fresh: Symbol[] = [];
		if (node.resolvedSym != null) fresh.push(node.resolvedSym);
		freshLocals(dispatchRegistry, body, fresh);
		const declared: Symbol[] = [];
		declaredIn(ctor, declared);
		scanBody(dispatchRegistry, body, s, fresh, declared);
		return s;
	}
	for (const a of (node.data as NewExprData).newArguments) {
		if (reachesNonText(a.nodeType)) return anyResize();
	}
	return noResize();
}

function constructionSummary(dispatchRegistry: DispatchRegistry, init: Symbol, ctor: Node): ResizeSummary {
	recordBodyRead(init.modulePath);
	const s = noResize();
	const fresh: Symbol[] = [init];
	freshLocals(dispatchRegistry, routineBody(ctor), fresh);
	const declared: Symbol[] = [];
	declaredIn(ctor, declared);
	scanBody(dispatchRegistry, routineBody(ctor), s, fresh, declared);
	return s;
}

function withLendOf(s: ResizeSummary, made: ResizeSummary): ResizeSummary {
	s.opaque = made.opaque || made.paramCalls.length > 0;
	for (const k of made.keys) { addKey(s.lendOnly, k); }
	for (const k of made.lendOnly) { addKey(s.lendOnly, k); }
	return s;
}

function superSummary(dispatchRegistry: DispatchRegistry, call: Node): ResizeSummary | null {
	const callee = peelConv((call.data as CallExprData).callee);
	if (callee == null || callee.kind != NodeKind.Identifier || (callee.data as IdentifierData).name != "super") return null;
	const parent = callee.resolvedSym ?? call.resolvedSym;
	const ctor = parent != null ? parent.declNode : null;
	const base = calleeSummary(dispatchRegistry, call);
	const s = unknownCopy(base);
	s.unknown = base.unknown;
	if (ctor != null && ctor.kind == NodeKind.ConstructorDecl && routineBody(ctor) != null) return withLendOf(s, constructionSummary(dispatchRegistry, parent!, ctor));
	s.opaque = (call.data as CallExprData).arguments.some((a: Node): boolean => reachesNonText(a.nodeType));
	return s;
}

function unknownCopy(c: ResizeSummary): ResizeSummary {
	return { unknown: true, opaque: c.opaque, keys: c.keys.slice(), outside: c.outside.slice(), viaParams: c.viaParams.slice(),
		paramCalls: c.paramCalls.slice(), lendOnly: c.lendOnly.slice(), writes: c.writes, leavesRunning: c.leavesRunning, stopped: false, writesAtStop: false };
}

function joinSummary(s: ResizeSummary, c: ResizeSummary): void {
	if (c.opaque || c.paramCalls.length > 0) s.opaque = true;
	for (const k of c.lendOnly) { addKey(s.lendOnly, k); }
	if (c.unknown) {
		s.unknown = true;
		for (const k of c.keys) { addKey(s.lendOnly, k); }
		return;
	}
	for (const k of c.keys) { addOutside(s, k); }
	if (c.writes) s.writes = true;
}

function freshLocals(dispatchRegistry: DispatchRegistry, node: Node | null, out: Symbol[]): void {
	const made: Symbol[] = [];
	madeLocals(dispatchRegistry, node, made);
	for (const sym of made) {
		if (!hasFlag(sym, SymbolFlag.Mutable) || !reboundToOther(dispatchRegistry, node, sym)) out.push(sym);
	}
}

function madeLocals(dispatchRegistry: DispatchRegistry, node: Node | null, out: Symbol[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null && isMadeBy(dispatchRegistry, (node.data as VariableDeclData).initializer)) out.push(node.resolvedSym);
	forEachChild(node, (child: Node): void => { madeLocals(dispatchRegistry, child, out); });
}

function isMadeValue(value: Node | null): boolean {
	const v = peelConv(value);
	return v != null && (v.kind == NodeKind.NewExpr || v.kind == NodeKind.ObjectLiteral || v.kind == NodeKind.ArrayLiteral);
}

function isMadeBy(dispatchRegistry: DispatchRegistry, value: Node | null): boolean {
	return isMadeValue(value) || returnsOnlyMade(dispatchRegistry, peelConv(value));
}

let madeDone = new HashMap<Node, boolean>();
let madeScansOpen: Node[] = [];
let madeCuts: int32 = 0;

function visibleCallee(dispatchRegistry: DispatchRegistry, call: Node): Node | null {
	const sym = call.resolvedSym;
	if (sym == null || (sym.symbolKind != SymbolKind.Function && sym.symbolKind != SymbolKind.Method) || hasFlag(sym, SymbolFlag.ImportC)) return null;
	const impl = calledRoutine(call) ?? sym;
	if (impl.declNode == null || hasFlag(impl, SymbolFlag.ImportC) || isDispatched(dispatchRegistry, impl) || routineBody(impl.declNode) == null) return null;
	recordBodyRead(impl.modulePath);
	return impl.declNode;
}

function returnsOnlyMade(dispatchRegistry: DispatchRegistry, call: Node | null): boolean {
	if (call == null || call.kind != NodeKind.CallExpr) return false;
	const decl = visibleCallee(dispatchRegistry, call);
	if (decl == null) return false;
	const known = madeDone.get(decl);
	if (known != null) return known;
	if (madeScansOpen.includes(decl)) {
		madeCuts += 1;
		return false;
	}
	const cutsBefore = madeCuts;
	const body = routineBody(decl)!;
	madeScansOpen.push(decl);
	const fresh: Symbol[] = [];
	freshLocals(dispatchRegistry, body, fresh);
	const returned: Node[] = [];
	if (body.kind == NodeKind.BlockStmt) returnedValues(body, returned);
	else returned.push(body);
	const made = returned.length > 0 && returned.every((r: Node): boolean => isMadeValue(r) || madeByTheCall(r, fresh) || returnsOnlyMade(dispatchRegistry, peelConv(r)));
	madeScansOpen.pop();
	if (made || madeCuts == cutsBefore) madeDone.set(decl, made);
	return made;
}

function isSym(node: Node | null, sym: Symbol): boolean {
	const n = peelConv(node);
	return n != null && n.kind == NodeKind.Identifier && n.resolvedSym == sym;
}

function reboundToOther(dispatchRegistry: DispatchRegistry, node: Node | null, sym: Symbol): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.BinaryExpr && isAssignOp((node.data as BinaryExprData).operator)) {
		const d = node.data as BinaryExprData;
		const left = peelConv(d.left);
		if (isSym(left, sym) && !isMadeBy(dispatchRegistry, d.right)) return true;
		if (left != null && (left.kind == NodeKind.ArrayLiteral || left.kind == NodeKind.ObjectLiteral) && mentions(left, sym)) return true;
	}
	if (node.kind == NodeKind.OutExpr && mentions(node, sym)) return true;
	if (node.kind == NodeKind.CallExpr) {
		const fnType = calledRoutineType(node);
		const recv = receiverOf(node);
		const ext = node.flags.has(NodeFlag.ExtCall) && recv != null;
		if (ext && isSym(recv, sym) && isRefOrOut(formalAt(fnType, 0)) && rebindsThroughParam(dispatchRegistry, node, 0)) return true;
		const args = (node.data as CallExprData).arguments;
		for (let i = 0; i < args.length; i += 1) {
			const at = (i as int32) + (ext ? 1 : 0);
			if (isSym(args[i], sym) && (fnType == null || (isRefOrOut(formalAt(fnType, at)) && rebindsThroughParam(dispatchRegistry, node, at)))) return true;
		}
	}
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found) found = reboundToOther(dispatchRegistry, child, sym); });
	return found;
}

function rebindsThroughParam(dispatchRegistry: DispatchRegistry, call: Node, at: int32): boolean {
	const decl = visibleCallee(dispatchRegistry, call);
	if (decl == null || decl.paramSyms == null) return true;
	if (madeScansOpen.includes(decl)) {
		madeCuts += 1;
		return true;
	}
	const receiverFirst = call.flags.has(NodeFlag.ExtCall) || decl.kind == NodeKind.MethodDecl || decl.kind == NodeKind.ConstructorDecl;
	const i = receiverFirst && !call.flags.has(NodeFlag.ExtCall) ? at + 1 : at;
	if (i >= decl.paramSyms.length) return true;
	madeScansOpen.push(decl);
	const rebinds = reboundToOther(dispatchRegistry, routineBody(decl), decl.paramSyms[i]);
	madeScansOpen.pop();
	return rebinds;
}

function isRefOrOut(formal: Type | null): boolean {
	return formal != null && formal.kind == TypeKind.Var;
}

function writesShared(target: Node | null, fresh: Symbol[]): boolean {
	const t = peelConv(target);
	if (t == null) return false;
	if (t.kind == NodeKind.Identifier) return t.resolvedSym != null && t.resolvedSym.symbolType != null && t.resolvedSym.symbolType.kind == TypeKind.Var;
	const base = peelConv(t.kind == NodeKind.MemberExpr ? (t.data as MemberExprData).object : t.kind == NodeKind.ArrayAccess ? (t.data as ArrayAccessData).array : null);
	return base == null || base.kind != NodeKind.Identifier || base.resolvedSym == null || !fresh.includes(base.resolvedSym);
}

function spawnsInlineThunk(call: Node): boolean {
	const args = (call.data as CallExprData).arguments;
	if (!isSpawnCall(call) || args.length == 0) return false;
	const thunk = peelConv(args[0]);
	return thunk != null && (thunk.kind == NodeKind.ArrowFunction || thunk.kind == NodeKind.FunctionExpr);
}

function isRoutineValue(node: Node | null): boolean {
	return node != null && (node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr);
}

function madeRoutine(value: Node | null): Node | null {
	if (isRoutineValue(value)) return value;
	if (value == null || value.kind != NodeKind.Identifier) return null;
	const made = boundRoutine(value.resolvedSym);
	if (made != null) recordBodyRead(value.resolvedSym!.modulePath);
	return made;
}

function leftRunningBy(dispatchRegistry: DispatchRegistry, sym: Symbol): boolean {
	return routineBody(sym.declNode) != null && summaryOf(dispatchRegistry, sym).leavesRunning;
}

function mentions(node: Node | null, sym: Symbol): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.Identifier) return node.resolvedSym == sym;
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found) found = mentions(child, sym); });
	return found;
}

function onlyCalls(node: Node | null, routine: Symbol): boolean {
	if (node == null) return true;
	if (node.kind == NodeKind.Identifier) return node.resolvedSym != routine;
	if (isScopeBoundary(node)) return !mentions(node, routine);
	const callee = node.kind == NodeKind.CallExpr ? peelConv((node.data as CallExprData).callee) : null;
	const calledHere = callee != null && callee.kind == NodeKind.Identifier && callee.resolvedSym == routine;
	let only = true;
	forEachChild(node, (child: Node): void => {
		if (only && !(calledHere && peelConv(child) == callee)) only = onlyCalls(child, routine);
	});
	return only;
}

function keepsRoutine(dispatchRegistry: DispatchRegistry, call: Node): boolean {
	if (isSpawnCall(call) || isMessageSend(call)) return false;
	const args = (call.data as CallExprData).arguments;
	if (!args.some((a: Node): boolean => a.nodeType != null && a.nodeType.kind == TypeKind.Function)) return false;
	const sym = call.resolvedSym;
	if (sym == null || sym.declNode == null || !runsVisibleBody(call) || isDispatched(dispatchRegistry, sym)) return true;
	recordBodyRead(sym.modulePath);
	const body = routineBody(sym.declNode);
	for (const p of sym.declNode.paramSyms ?? []) {
		if (p.symbolType != null && p.symbolType.kind == TypeKind.Function && !onlyCalls(body, p)) return true;
	}
	return false;
}

function staysPending(call: Node): boolean {
	return !isSpawnCall(call) && !isMessageSend(call) && isAwaitable(call.nodeType);
}

function leavesItsMaker(parent: Node, child: Node): boolean {
	const value = peelConv(child);
	if (value == null || value.nodeType == null || value.nodeType.kind != TypeKind.Function || value.kind == NodeKind.FunctionDecl) return false;
	return match (parent.kind) {
		NodeKind.ReturnStmt | NodeKind.ArrayLiteral | NodeKind.ObjectLiteral => true,
		NodeKind.BinaryExpr => isAssignOp((parent.data as BinaryExprData).operator) && (parent.data as BinaryExprData).right == child,
		NodeKind.NewExpr => parent.resolvedSym == null || parent.resolvedSym.builtinKind != BuiltinKind.Promise,
		_ => false,
	};
}

function handsOverPointer(call: Node): boolean {
	const callee = (call.data as CallExprData).callee;
	const fnType = callee != null ? callee.nodeType : null;
	const recv = receiverOf(call);
	if (recv != null && carriesPointer(recv.nodeType) && !isReadonlyView(recv.nodeType)) return true;
	const args = (call.data as CallExprData).arguments;
	for (let i = 0; i < args.length; i += 1) {
		const formal = formalAt(fnType, i);
		if (carriesPointer(args[i].nodeType) && !(formal != null && isReadonlyView(formal))) return true;
	}
	return false;
}

function writesOutside(dispatchRegistry: DispatchRegistry, node: Node | null, own: Symbol[]): boolean {
	if (node == null) return false;
	const outside = (n: Node | null): boolean => {
		const r = borrowedRoot(n);
		return r != null && r.resolvedSym != null && !own.includes(r.resolvedSym) && carriesPointer(r.resolvedSym.symbolType);
	};
	const recv = node.kind == NodeKind.CallExpr ? receiverOf(node) : null;
	let found = match (node.kind) {
		NodeKind.BinaryExpr => isAssignOp((node.data as BinaryExprData).operator) && outside((node.data as BinaryExprData).left),
		NodeKind.UpdateExpr => outside((node.data as UpdateExprData).updateArg),
		NodeKind.MoveExpr => outside((node.data as MoveExprData).moveArg),
		NodeKind.CallExpr => ((recv != null && resizesReceiver(node, recv)) || calleeMayWrite(dispatchRegistry, node))
			&& ((recv != null && outside(recv)) || (node.data as CallExprData).arguments.some((a: Node): boolean => outside(a))),
		_ => false,
	};
	forEachChild(node, (child: Node): void => { if (!found) found = writesOutside(dispatchRegistry, child, own); });
	return found;
}

function writesWhatItCaptures(dispatchRegistry: DispatchRegistry, value: Node | null): boolean {
	const made = madeRoutine(value);
	if (made == null) return false;
	const own: Symbol[] = [];
	declaredIn(made, own);
	return writesOutside(dispatchRegistry, routineBody(made), own);
}

let leaverScansOpen: Node[] = [];

function handsOverLeaver(dispatchRegistry: DispatchRegistry, call: Node): boolean {
	for (const a of (call.data as CallExprData).arguments) {
		if (a.nodeType == null || a.nodeType.kind != TypeKind.Function) continue;
		const value = peelConv(a)!;
		const made = madeRoutine(value);
		if (made != null) {
			if (leaverScansOpen.includes(made)) continue;
			leaverScansOpen.push(made);
			const s = noResize();
			scanBody(dispatchRegistry, routineBody(made), s, [], []);
			leaverScansOpen.pop();
			if (s.leavesRunning) return true;
		} else if (value.kind == NodeKind.Identifier && value.resolvedSym != null && value.resolvedSym.symbolKind == SymbolKind.Function
			&& leftRunningBy(dispatchRegistry, value.resolvedSym)) {
			return true;
		}
	}
	return false;
}

function leavesWriterRunning(dispatchRegistry: DispatchRegistry, call: Node, joined: Node[]): boolean {
	if (keepsRoutine(dispatchRegistry, call)) {
		for (const a of (call.data as CallExprData).arguments) {
			if (writesWhatItCaptures(dispatchRegistry, peelConv(a))) return true;
		}
	}
	if (!handsOverPointer(call)) return false;
	const c = calleeSummary(dispatchRegistry, call);
	return c.leavesRunning || handsOverLeaver(dispatchRegistry, call) || (staysPending(call) && !joined.includes(call) && (c.writes || c.unknown));
}

const NOT_JOINED: Node[] = [];
const NO_PARAMS: Symbol[] = [];

function scanResizes(dispatchRegistry: DispatchRegistry, node: Node | null, s: ResizeSummary, fresh: Symbol[], declared: Symbol[], joined: Node[] = NOT_JOINED, stable: Symbol[] = NO_PARAMS): void {
	if (node == null || stopsAtRunningWriter(s)) return;
	let joins = joined;
	match (node.kind) {
		NodeKind.AwaitExpr => { joins = joinedBy(node); },
		NodeKind.ReturnStmt => {
			const value = peelConv((node.data as ReturnStmtData).argument);
			if (value != null) joins = [value];
		},
		NodeKind.CallExpr => {
			if (leavesWriterRunning(dispatchRegistry, node, joined)) s.leavesRunning = true;
			const recv = receiverOf(node);
			if (recv != null && resizesReceiver(node, recv)) {
				if (!madeByTheCall(recv, fresh)) {
					s.writes = true;
					addResizedKey(s, recv, stable);
				}
			} else if (!spawnsInlineThunk(node)) {
				const viaParam = calledParam(node, stable);
				const local = viaParam == null ? calledLocalRoutine(node) : null;
				const parent = viaParam == null && local == null ? superSummary(dispatchRegistry, node) : null;
				if (parent != null) {
					joinCallSummary(dispatchRegistry, s, parent, node, fresh, stable);
				} else if (viaParam != null || local != null) {
					s.unknown = true;
					const run = local != null ? routineValueSummary(dispatchRegistry, local, true) : null;
					if (viaParam != null) addParamCall(s, viaParam);
					else if (run == null) s.opaque = true;
					else joinCallSummary(dispatchRegistry, s, unknownCopy(run), node, fresh, stable);
				} else {
					joinCallSummary(dispatchRegistry, s, calleeSummary(dispatchRegistry, node), node, fresh, stable);
				}
			}
		},
		NodeKind.NewExpr => {
			const made = newSummary(dispatchRegistry, node);
			joinSummary(s, made);
			if (made.leavesRunning) s.leavesRunning = true;
		},
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			if (isAssignOp(d.operator)) {
				replacedKeys(d.left, s, declared);
				if (resizesByLength(d.left) && !madeByTheCall((d.left.data as MemberExprData).object, fresh)) addResizedKey(s, (d.left.data as MemberExprData).object, stable);
				if (writesShared(d.left, fresh)) s.writes = true;
			}
		},
		NodeKind.UpdateExpr => { if (writesShared((node.data as UpdateExprData).updateArg, fresh)) s.writes = true; },
		NodeKind.MoveExpr => {
			replacedKeys((node.data as MoveExprData).moveArg, s, declared);
			if (writesShared((node.data as MoveExprData).moveArg, fresh)) s.writes = true;
		},
		_ => {},
	};
	if (stopsAtRunningWriter(s)) return;
	forEachChild(node, (child: Node): void => {
		if (leavesItsMaker(node, child) && writesWhatItCaptures(dispatchRegistry, peelConv(child))) s.leavesRunning = true;
		scanResizes(dispatchRegistry, child, s, fresh, declared, joins, stable);
	});
}

function calledParam(call: Node, stable: Symbol[]): Symbol | null {
	if (call.resolvedSym != null && call.resolvedSym.symbolKind != SymbolKind.Parameter) return null;
	const callee = peelConv((call.data as CallExprData).callee);
	const sym = callee != null && callee.kind == NodeKind.Identifier ? callee.resolvedSym : null;
	return sym != null && sym.symbolKind == SymbolKind.Parameter && stable.includes(sym) ? sym : null;
}

function calledLocalRoutine(call: Node): Node | null {
	if (call.kind != NodeKind.CallExpr) return null;
	const callee = peelConv((call.data as CallExprData).callee);
	const sym = callee != null && callee.kind == NodeKind.Identifier ? callee.resolvedSym : null;
	return sym != null && sym.symbolKind == SymbolKind.Variable && boundRoutine(sym) != null ? callee : null;
}

function mayRun(actual: Node): boolean {
	const a = peelConv(actual)!;
	return match (a.kind) {
		NodeKind.ObjectLiteral | NodeKind.ArrayLiteral | NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral
			| NodeKind.NullLiteral | NodeKind.NewExpr => false,
		_ => mayRunAsRoutine(a.nodeType),
	};
}

function mayRunAsRoutine(t: Type | null): boolean {
	const v = skipModifier(t);
	if (v == null) return true;
	if (v.kind == TypeKind.Union) return v.typeChildren.some((m: Type): boolean => mayRunAsRoutine(m));
	return v.kind == TypeKind.Function || v.kind == TypeKind.Unknown || v.kind == TypeKind.GenericParam;
}

function stopsAtRunningWriter(s: ResizeSummary): boolean {
	if (s.unknown && s.leavesRunning && !s.stopped) {
		s.stopped = true;
		s.writesAtStop = s.writes;
	}
	return s.opaque && s.leavesRunning;
}

function scanBody(dispatchRegistry: DispatchRegistry, body: Node | null, s: ResizeSummary, fresh: Symbol[], declared: Symbol[], stable: Symbol[] = NO_PARAMS): void {
	scanResizes(dispatchRegistry, body, s, fresh, declared, NOT_JOINED, stable);
	if (s.stopped) s.writes = s.writesAtStop;
}

function addResizedKey(s: ResizeSummary, recv: Node, stable: Symbol[]): void {
	const t = recv.nodeType;
	const held = t != null && t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	const k = held != null && held.kind == TypeKind.Array ? arrayKey(held.typeReturn) : textKey();
	const p = paramRoot(recv, stable);
	if (p != null) addViaParam(s, p, k);
	else addOutside(s, keyAtActual(k, recv));
}

function replacedKeys(target: Node | null, s: ResizeSummary, declared: Symbol[]): void {
	if (target == null) return;
	const sym = target.kind == NodeKind.Identifier ? target.resolvedSym : null;
	const byRef = sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Var;
	const own = cellAt(target) == CELL_VALUE ? valueArrayElem(target.nodeType) : null;
	const place = own != null ? arrayPlace(target) : "";
	if (target.kind == NodeKind.MemberExpr || target.kind == NodeKind.ArrayAccess || byRef) {
		for (const k of keysOf(target.nodeType, true)) { addOutside(s, replacedKey(k, own, place)); }
		return;
	}
	const t = target.nodeType;
	if (sym == null || t == null || t.kind == TypeKind.Ref || declared.includes(sym)) return;
	for (const k of keysOf(t, true)) {
		if (!k.text) addOutside(s, replacedKey(k, own, place));
	}
}

function valueArrayElem(t: Type | null): Type | null {
	let h = skipModifier(t);
	while (h != null && (h.kind == TypeKind.GenericInstance || h.kind == TypeKind.Distinct || h.kind == TypeKind.Alias) && h.typeReturn != null) h = skipModifier(h.typeReturn);
	return h != null && h.kind == TypeKind.Array ? h.typeReturn : null;
}

function replacedKey(k: HandleKey, own: Type | null, place: string): HandleKey {
	if (k.text) return k;
	if (k.any) return placedKey(k, CELL_ANY, "", false);
	return placedKey(k, CELL_ANY, own != null && k.elem != null && sameUpToDistinct(k.elem, own) ? place : "", false);
}

function sameSummary(a: ResizeSummary, b: ResizeSummary): boolean {
	if (a.unknown != b.unknown || a.opaque != b.opaque || a.writes != b.writes || a.leavesRunning != b.leavesRunning || a.keys.length != b.keys.length
		|| a.outside.length != b.outside.length || a.viaParams.length != b.viaParams.length || a.paramCalls.length != b.paramCalls.length || a.lendOnly.length != b.lendOnly.length) return false;
	for (const k of a.keys) {
		if (!matchesAnyKey(k, b.keys)) return false;
	}
	return true;
}

function scanRoutine(dispatchRegistry: DispatchRegistry, sym: Symbol): ResizeSummary {
	recordBodyRead(sym.modulePath);
	const s = noResize();
	resizeStack.push(sym);
	const body = routineBody(sym.declNode);
	const fresh: Symbol[] = [];
	freshLocals(dispatchRegistry, body, fresh);
	const declared: Symbol[] = [];
	declaredIn(sym.declNode, declared);
	scanBody(dispatchRegistry, body, s, fresh, declared, stableParams(sym.declNode, body));
	resizeStack.pop();
	return s;
}

function summaryOf(dispatchRegistry: DispatchRegistry, sym: Symbol): ResizeSummary {
	const done = resizeDone.get(sym);
	if (done != null) return done;
	if (resizeStack.includes(sym)) {
		resizeCyclic = true;
		const open = resizeOpen.get(sym);
		return open != null ? open : noResize();
	}
	const seen = resizeOpen.get(sym);
	if (seen != null) return seen;
	const s = scanRoutine(dispatchRegistry, sym);
	resizeOpen.set(sym, s);
	if (resizeStack.length > 0) return s;
	let changed = resizeCyclic;
	while (changed) {
		changed = false;
		forgetRoutineValues();
		const pending: Symbol[] = [];
		for (const k of resizeOpen.keys()) { pending.push(k); }
		for (const k of pending) {
			const next = scanRoutine(dispatchRegistry, k);
			if (!sameSummary(next, resizeOpen.get(k)!)) {
				resizeOpen.set(k, next);
				changed = true;
			}
		}
	}
	for (const k of resizeOpen.keys()) { resizeDone.set(k, resizeOpen.get(k)!); }
	resizeOpen = new HashMap<Symbol, ResizeSummary>();
	resizeCyclic = false;
	return resizeDone.get(sym)!;
}

interface PendingLend {
	input: int32;
	capture: Symbol | null;
	task: Node;
}

const THIS_INPUT: int32 = -1;
const CAPTURE_INPUT: int32 = -2;
const RESULT_INPUT: int32 = -3;

let pendingDone = new HashMap<Node, PendingLend[]>();
let pendingOpen = new HashMap<Node, PendingLend[]>();
let pendingStack: Node[] = [];
let pendingCyclic = false;

function routineFlagsOf(decl: Node): string {
	return match (decl.kind) {
		NodeKind.FunctionDecl => (decl.data as FunctionDeclData).fnFlags,
		NodeKind.MethodDecl => (decl.data as MethodDeclData).methodFlags,
		NodeKind.ArrowFunction => (decl.data as ArrowFunctionData).arrowFlags,
		NodeKind.FunctionExpr => (decl.data as FunctionExprData).funcExprFlags,
		_ => "",
	};
}

function isAsyncRoutine(decl: Node): boolean {
	const flags = routineFlagSet(routineFlagsOf(decl));
	return flags.has(RoutineFlag.Async) && !flags.has(RoutineFlag.Generator);
}

function suspendsInFrame(decl: Node): boolean {
	const flags = routineFlagSet(routineFlagsOf(decl));
	return flags.has(RoutineFlag.Async) || flags.has(RoutineFlag.Generator);
}

function pendingLends(dispatchRegistry: DispatchRegistry, decl: Node): PendingLend[] {
	const done = pendingDone.get(decl);
	if (done != null) return done;
	if (pendingStack.includes(decl)) {
		pendingCyclic = true;
		const open = pendingOpen.get(decl);
		return open != null ? open : [];
	}
	const seen = pendingOpen.get(decl);
	if (seen != null) return seen;
	const s = scanPending(dispatchRegistry, decl);
	pendingOpen.set(decl, s);
	if (pendingStack.length > 0) return s;
	let changed = pendingCyclic;
	while (changed) {
		changed = false;
		const keys: Node[] = [];
		for (const k of pendingOpen.keys()) { keys.push(k); }
		for (const k of keys) {
			const next = scanPending(dispatchRegistry, k);
			if (next.length != pendingOpen.get(k)!.length) {
				pendingOpen.set(k, next);
				changed = true;
			}
		}
	}
	for (const k of pendingOpen.keys()) { pendingDone.set(k, pendingOpen.get(k)!); }
	pendingOpen = new HashMap<Node, PendingLend[]>();
	pendingCyclic = false;
	return pendingDone.get(decl)!;
}

function declaredIn(node: Node | null, out: Symbol[]): void {
	if (node == null) return;
	if (node.paramSyms != null) {
		for (const s of node.paramSyms) { out.push(s); }
	}
	if ((node.kind == NodeKind.VariableDecl || node.kind == NodeKind.ForOfStmt || node.kind == NodeKind.TryCatchStmt) && node.resolvedSym != null) out.push(node.resolvedSym);
	if (node.kind == NodeKind.ArrayPattern || node.kind == NodeKind.ObjectPattern) {
		patternSyms(node, out);
		return;
	}
	forEachChild(node, (child: Node): void => { declaredIn(child, out); });
}

function patternSyms(node: Node, out: Symbol[]): void {
	if (node.kind == NodeKind.Identifier && node.resolvedSym != null) out.push(node.resolvedSym);
	forEachChild(node, (child: Node): void => { patternSyms(child, out); });
}

function aliasEdges(node: Node | null, from: Symbol[], to: Node[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null) {
		from.push(node.resolvedSym);
		to.push((node.data as VariableDeclData).initializer);
	} else if (node.kind == NodeKind.ForOfStmt && node.resolvedSym != null) {
		from.push(node.resolvedSym);
		to.push((node.data as ForOfStmtData).forOfIterable);
	} else if (node.kind == NodeKind.BinaryExpr && isAssignOp((node.data as BinaryExprData).operator)) {
		const d = node.data as BinaryExprData;
		const target = peelConv(d.left);
		if (target != null && target.kind == NodeKind.Identifier && target.resolvedSym != null) {
			from.push(target.resolvedSym);
			to.push(d.right);
		}
	}
	forEachChild(node, (child: Node): void => { aliasEdges(child, from, to); });
}

interface PendingScan {
	decl: Node;
	params: Symbol[];
	declared: Symbol[];
	from: Symbol[];
	to: Node[];
	out: PendingLend[];
}

function addPending(s: PendingScan, input: int32, capture: Symbol | null, task: Node): void {
	for (const l of s.out) {
		if (l.input == input && l.capture == capture) return;
	}
	s.out.push({ input, capture, task });
}

function lendInput(s: PendingScan, root: Symbol, task: Node, seen: Symbol[]): void {
	if (seen.includes(root)) return;
	seen.push(root);
	const at = s.params.indexOf(root);
	if (at >= 0) {
		addPending(s, at as int32, null, task);
	} else if (root.name == "this" && s.decl.kind == NodeKind.MethodDecl && !s.declared.includes(root)) {
		addPending(s, THIS_INPUT, null, task);
	} else if (s.declared.includes(root)) {
		for (let i = 0; i < s.from.length; i += 1) {
			if (s.from[i] != root || !carriesPointer(root.symbolType)) continue;
			const sources: Symbol[] = [];
			rootsOf(s.to[i], sources);
			for (const src of sources) { lendInput(s, src, task, seen); }
		}
	} else if (lendable(root) && !hasFlag(root, SymbolFlag.Global)) {
		addPending(s, CAPTURE_INPUT, root, task);
	}
}

function scanPendingBody(dispatchRegistry: DispatchRegistry, s: PendingScan, node: Node | null): void {
	if (node == null || isScopeBoundary(node)) return;
	if (node.kind == NodeKind.CallExpr) {
		const args = (node.data as CallExprData).arguments;
		if (isSpawnCall(node)) {
			if (!node.flags.has(NodeFlag.Isolated) && args.length > 0) {
				const roots: Symbol[] = [];
				const inner: Symbol[] = [];
				innerParams(args[0], inner);
				lentRoots(null, args[0], inner, roots, []);
				for (const r of roots) { lendInput(s, r, node, []); }
			}
		} else {
			const roots: Symbol[] = [];
			const tasks: Node[] = [];
			callLentRoots(dispatchRegistry, node, roots, tasks);
			for (let i = 0; i < roots.length; i += 1) { lendInput(s, roots[i], tasks[i], []); }
		}
	}
	forEachChild(node, (child: Node): void => { scanPendingBody(dispatchRegistry, s, child); });
}

function scanPending(dispatchRegistry: DispatchRegistry, decl: Node): PendingLend[] {
	const out: PendingLend[] = [];
	const body = routineBody(decl);
	if (body == null || !isAsyncRoutine(decl)) return out;
	pendingStack.push(decl);
	const declared: Symbol[] = [];
	declaredIn(body, declared);
	const s: PendingScan = { decl, params: decl.paramSyms ?? [], declared, from: [], to: [], out };
	aliasEdges(body, s.from, s.to);
	scanPendingBody(dispatchRegistry, s, body);
	pendingStack.pop();
	return out;
}

function isMessageSend(call: Node): boolean {
	return isActorMessageCall(call);
}

function pendingOfCall(dispatchRegistry: DispatchRegistry, call: Node): PendingLend[] {
	if (isSpawnCall(call)) return [];
	if (isMessageSend(call)) return actorCallBorrows(call).map((i: int32): PendingLend => ({ input: i, capture: null, task: call }));
	const callee = peelConv((call.data as CallExprData).callee);
	if (callee != null && (callee.kind == NodeKind.ArrowFunction || callee.kind == NodeKind.FunctionExpr)) return pendingLends(dispatchRegistry, callee);
	return call.resolvedSym != null ? pendingOfRoutine(dispatchRegistry, call.resolvedSym) : [];
}

function pendingOfRoutine(dispatchRegistry: DispatchRegistry, sym: Symbol): PendingLend[] {
	if (sym.symbolKind != SymbolKind.Function && sym.symbolKind != SymbolKind.Method) return [];
	const all: PendingLend[] = [];
	pendingOfBody(dispatchRegistry, sym, all);
	const entry = dispatchEntryFor(dispatchRegistry, sym);
	if (entry == null || entry.overloaded) return all;
	for (const o of dispatchOverridesFor(dispatchRegistry, entry.classSym, entry.methodName)) { pendingOfBody(dispatchRegistry, o.sym, all); }
	return all;
}

function pendingOfBody(dispatchRegistry: DispatchRegistry, sym: Symbol, out: PendingLend[]): void {
	if (sym.declNode == null || !isAsyncRoutine(sym.declNode)) return;
	recordBodyRead(sym.modulePath);
	for (const l of pendingLends(dispatchRegistry, sym.declNode)) { out.push(l); }
}

function lentArgument(call: Node, input: int32): Node | null {
	const args = (call.data as CallExprData).arguments;
	if (input == THIS_INPUT) return call.flags.has(NodeFlag.ExtCall) ? null : receiverOf(call);
	if (call.flags.has(NodeFlag.ExtCall)) return input == 0 ? receiverOf(call) : (input - 1 < args.length ? args[input - 1] : null);
	return input < args.length ? args[input] : null;
}

function callLentRoots(dispatchRegistry: DispatchRegistry, call: Node, roots: Symbol[], tasks: Node[]): void {
	for (const l of pendingOfCall(dispatchRegistry, call)) {
		const found: Symbol[] = [];
		if (l.input == CAPTURE_INPUT) {
			found.push(l.capture!);
		} else {
			const arg = lentArgument(call, l.input);
			if (arg != null && carriesPointer(arg.nodeType)) rootsOf(arg, found);
		}
		for (const r of found) {
			if (roots.includes(r) || !lendable(r)) continue;
			roots.push(r);
			tasks.push(l.task);
		}
	}
}

function lendsPastCall(dispatchRegistry: DispatchRegistry, call: Node, atModule: boolean): boolean {
	if (isMessageSend(call)) return false;
	const roots: Symbol[] = [];
	callLentRoots(dispatchRegistry, call, roots, []);
	for (const r of roots) {
		if (atModule || !hasFlag(r, SymbolFlag.Global)) return true;
	}
	return false;
}

function lendsGlobal(dispatchRegistry: DispatchRegistry, call: Node): boolean {
	if (isMessageSend(call)) return false;
	const roots: Symbol[] = [];
	callLentRoots(dispatchRegistry, call, roots, []);
	return roots.some((r: Symbol): boolean => hasFlag(r, SymbolFlag.Global));
}

function refuseGlobalCallLends(u: BorrowUnit, site: Node): void {
	if (isMessageSend(site)) return;
	const found: Symbol[] = [];
	const tasks: Node[] = [];
	callLentRoots(u.ctx.dispatchRegistry, site, found, tasks);
	for (let i = 0; i < found.length; i += 1) {
		if (variableId(u.p, found[i]) < 0 && hasFlag(found[i], SymbolFlag.Global)) refuseModuleCallLend(u, site, found[i], tasks[i]);
	}
}

function isActorLend(dispatchRegistry: DispatchRegistry, call: Node): boolean {
	if (call.kind != NodeKind.CallExpr || !isMessageSend(call)) return false;
	const roots: Symbol[] = [];
	callLentRoots(dispatchRegistry, call, roots, []);
	return roots.length > 0;
}

function opensCallLend(dispatchRegistry: DispatchRegistry, call: Node): boolean {
	return call.flags.has(NodeFlag.LendsPastCall) || isActorLend(dispatchRegistry, call);
}

interface BorrowUnit {
	p: Partitions;
	pass: int32;
	scope: int32[];
	defers: Node[];
	ctx: CheckerContext;
	pointers: Symbol[];
	blocks: Node[];
	captured: Symbol[];
	routines: Node[];
	suspends: int32[];
	suspendSites: Node[];
	escaped: Symbol[];
	lends: Lend[];
	closerSites: Node[];
	closerAwaits: Node[];
	raceSites: Node[];
	thunks: Node[];
	writers: Symbol[];
	callWrites: CallWrite[];
	joins: Node[];
	joinTimes: int32[];
	named: Node[];
	namedSyms: Symbol[];
	closures: Node[];
	closureWrites: Symbol[][];
	leavers: Node[];
	worker: boolean;
	actorCtor: string;
	tracksReach: boolean;
	reachFor: Node | null;
	relays: Relay[];
	runByCall: Node[];
}

interface Relay {
	root: Symbol;
	fn: Symbol;
	site: Node;
}

interface CallWrite {
	time: int32;
	until: int32;
	kept: boolean;
	roots: Symbol[];
	site: Node;
}

interface Lend {
	site: Node;
	handle: Symbol | null;
	roots: Symbol[];
	start: int32;
	end: int32;
	closer: Node | null;
	scope: int32[];
	bounds: Symbol[];
	tasks: Node[];
	callee: string;
}

function isBorrower(u: BorrowUnit, sym: Symbol): boolean {
	if (isViewType(sym.symbolType)) return true;
	for (const p of u.pointers) { if (p == sym) return true; }
	return false;
}

function takesAddress(node: Node | null): boolean {
	let n = node;
	while (n != null && (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv)) {
		n = (n.data as HiddenStdConvData).convExpr;
	}
	return n != null && isAddressTaking(n);
}


export function carriesPointer(t: Type | null, depth: int32 = 0): boolean {
	if (t == null || depth > 8) return true;
	if (isPrimitiveKind(t.kind)) return false;
	return match (t.kind) {
		TypeKind.String | TypeKind.BigInt | TypeKind.Enum | TypeKind.EnumLiteral | TypeKind.StringLiteral
			| TypeKind.BooleanLiteral | TypeKind.Function => false,
		TypeKind.Struct | TypeKind.Tuple | TypeKind.Union | TypeKind.Result => {
			for (const c of t.typeChildren) {
				if (carriesPointer(c, depth + 1)) return true;
			}
			return false;
		},
		TypeKind.GenericInstance => t.typeReturn != null ? carriesPointer(t.typeReturn, depth + 1) : anyChildCarries(t, depth),
		TypeKind.Array | TypeKind.Span | TypeKind.SizedArray | TypeKind.Sink | TypeKind.Lent | TypeKind.Alias
			| TypeKind.Distinct => carriesPointer(t.typeReturn != null ? t.typeReturn : (t.typeChildren.length > 0 ? t.typeChildren[0] : null), depth + 1),
		_ => true,
	};
}

function anyChildCarries(t: Type, depth: int32): boolean {
	for (const c of t.typeChildren) {
		if (carriesPointer(c, depth + 1)) return true;
	}
	return false;
}

function ownsStorage(t: Type | null, depth: int32 = 0): boolean {
	if (t == null || depth > 8) return false;
	return match (t.kind) {
		TypeKind.String | TypeKind.Array | TypeKind.Ref | TypeKind.BigInt => true,
		TypeKind.Struct | TypeKind.Tuple | TypeKind.Union | TypeKind.Result => {
			for (const c of t.typeChildren) {
				if (ownsStorage(c, depth + 1)) return true;
			}
			return false;
		},
		TypeKind.SizedArray | TypeKind.Alias | TypeKind.Distinct | TypeKind.Sink => ownsStorage(t.typeReturn, depth + 1),
		TypeKind.GenericInstance => t.typeReturn != null ? ownsStorage(t.typeReturn, depth + 1) : true,
		TypeKind.GenericParam | TypeKind.Unknown => true,
		_ => false,
	};
}

function rootsOf(node: Node | null, out: Symbol[]): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.Identifier => { if (node.resolvedSym != null) out.push(node.resolvedSym); },
		NodeKind.MemberExpr => rootsOf((node.data as MemberExprData).object, out),
		NodeKind.ArrayAccess => rootsOf((node.data as ArrayAccessData).array, out),
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => rootsOf((node.data as { expr: Node }).expr, out),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => rootsOf((node.data as HiddenStdConvData).convExpr, out),
		NodeKind.TypeAssertion => rootsOf((node.data as TypeAssertionData).asExpr, out),
		NodeKind.MoveExpr => rootsOf((node.data as MoveExprData).moveArg, out),
		NodeKind.OutExpr => rootsOf((node.data as OutExprData).outArg, out),
		NodeKind.ConditionalExpr => {
			const d = node.data as { ternaryCondition: Node, ternaryConsequent: Node, ternaryAlternate: Node };
			rootsOf(d.ternaryConsequent, out);
			rootsOf(d.ternaryAlternate, out);
		},
		NodeKind.ArrayLiteral => {
			for (const e of (node.data as ArrayLiteralData).elements) {
				if (e.kind == NodeKind.SpreadExpr) spreadRoots(e, out);
				else if (carriesPointer(e.nodeType)) rootsOf(e, out);
			}
		},
		NodeKind.ObjectLiteral => { for (const e of (node.data as ObjectLiteralData).properties) { if (carriesPointer(e.nodeType) || e.kind == NodeKind.SpreadExpr) rootsOf(e, out); } },
		NodeKind.NewExpr => {
			if (carriesPointer(node.nodeType)) {
				for (const a of (node.data as NewExprData).newArguments) {
					if (carriesPointer(a.nodeType)) rootsOf(a, out);
				}
			}
		},
		NodeKind.CallExpr => {
			if (carriesPointer(node.nodeType) && !(lentScan && resultRoots(node, out))) {
				const d = node.data as CallExprData;
				const recv = receiverOf(node);
				if (recv != null && carriesPointer(recv.nodeType)) rootsOf(recv, out);
				for (const a of d.arguments) {
					if (carriesPointer(a.nodeType)) rootsOf(a, out);
				}
			}
		},
		_ => { if (lentScan) valueRoots(node, out); },
	};
}

function spreadRoots(node: Node, out: Symbol[]): void {
	const arg = (node.data as SpreadExprData).spreadArg;
	let t = arg.nodeType;
	while (t != null && (t.kind == TypeKind.Ref || t.kind == TypeKind.Var) && t.typeReturn != null) t = t.typeReturn;
	if (t == null || t.kind != TypeKind.Array || carriesPointer(t.typeReturn)) itemSources(arg, out);
}

function itemSources(iterable: Node, out: Symbol[]): void {
	const n = peelConv(iterable);
	if (n == null || n.kind != NodeKind.CallExpr || (lentScan && carriesPointer(n.nodeType))) {
		rootsOf(iterable, out);
		return;
	}
	const recv = receiverOf(n);
	if (recv != null && feedsItems(recv)) itemSources(recv, out);
	for (const a of (n.data as CallExprData).arguments) {
		if (feedsItems(a)) itemSources(a, out);
	}
}

function feedsItems(arg: Node): boolean {
	return carriesPointer(arg.nodeType) || peelConv(arg)?.kind == NodeKind.CallExpr;
}

function valueRoots(node: Node, out: Symbol[]): void {
	match (node.kind) {
		NodeKind.AwaitExpr => rootsOf((node.data as AwaitExprData).awaitArg, out),
		NodeKind.TryExpr => rootsOf((node.data as TryExprData).tryArg, out),
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			if (d.operator == "??" || d.operator == "||" || d.operator == "&&") {
				rootsOf(d.left, out);
				rootsOf(d.right, out);
			}
		},
		NodeKind.SpreadExpr => spreadRoots(node, out),
		NodeKind.MatchExpr => {
			for (const c of (node.data as MatchExprData).matchCases) rootsOf((c.data as MatchCaseData).caseBody, out);
		},
		_ => {},
	};
}

function actualOfInput(call: Node, decl: Node, e: ReachInput): Node | null {
	if (e.input == CAPTURE_INPUT) return e.capture != null && e.capture.name == "this" ? receiverOf(call) : null;
	return actualAt(call, decl, e.input);
}

function actualAt(call: Node, decl: Node, param: int32): Node | null {
	const params = decl.paramSyms ?? [];
	const ownThis = params.length > 0 && params[0].name == "this" && !call.flags.has(NodeFlag.ExtCall);
	if (!ownThis) return lentArgument(call, param);
	return param == 0 ? receiverOf(call) : lentArgument(call, param - 1);
}

function resultRoots(call: Node, out: Symbol[]): boolean {
	if (reachContext == null || isSpawnCall(call) || isMessageSend(call)) return false;
	const bodies = calledBodies(call);
	if (bodies.length == 0) return false;
	for (const b of bodies) {
		for (const e of reachOf(reachContext, b.decl)) {
			if (!e.returned) continue;
			const actual = actualOfInput(call, b.decl, e);
			if (actual != null && carriesPointer(actual.nodeType)) rootsOf(actual, out);
			else if (actual == null && e.capture != null) out.push(e.capture);
			for (const rest of restArguments(call, e.input)) { if (carriesPointer(rest.nodeType)) rootsOf(rest, out); }
		}
	}
	return true;
}

function supplies(t: Type | null): boolean {
	if (t == null) return true;
	return isViewType(t) || t.kind == TypeKind.String || t.kind == TypeKind.SizedArray || ownsStorage(t);
}

function isSlice(n: Node): boolean {
	return n.kind == NodeKind.ArrayAccess && isViewType(n.nodeType);
}

const TEMP_PATH = "#";
const TEMP_OWNED = "#owned";
const TEMP_ARM = "#arm";

function isTempPath(p: string): boolean {
	return p.startsWith(TEMP_PATH);
}

function markArmTemps(out: Node[], paths: string[], from: int32, arms: Node[]): void {
	for (let k = from; k < paths.length; k += 1) {
		if (paths[k] == TEMP_PATH && !arms.includes(out[k])) paths[k] = TEMP_ARM;
	}
}

function armValue(n: Node | null): Node | null {
	let v = n;
	while (v != null && (v.kind == NodeKind.HiddenStdConv || v.kind == NodeKind.HiddenSubConv)) v = (v.data as HiddenStdConvData).convExpr;
	return v;
}

function isNamedPlace(node: Node): boolean {
	let n: Node | null = node;
	while (n != null) {
		match (n.kind) {
			NodeKind.Identifier => { return true; },
			NodeKind.MemberExpr => { n = (n.data as MemberExprData).object; },
			NodeKind.ArrayAccess => { n = (n.data as ArrayAccessData).array; },
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => { n = (n.data as { expr: Node }).expr; },
			NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { n = (n.data as HiddenStdConvData).convExpr; },
			_ => { return false; },
		};
	}
	return false;
}

function isBufferHandle(t: Type | null): boolean {
	if (t == null) return true;
	return match (t.kind) {
		TypeKind.String | TypeKind.Array | TypeKind.Ref | TypeKind.GenericParam | TypeKind.Unknown => true,
		TypeKind.Alias | TypeKind.Distinct => isBufferHandle(t.typeReturn),
		TypeKind.GenericInstance => t.typeReturn == null || isBufferHandle(t.typeReturn),
		_ => false,
	};
}

function relocate(handles: string, prefix: string): string {
	let out = "";
	for (const h of handles.split("|")) {
		if (h == "") continue;
		const at = h == "@" ? prefix : prefix + h;
		out = out + "|" + (at == "" ? "@" : at);
	}
	return out;
}

function pathSources(node: Node | null, out: Node[], paths: string[], handles: string[], suffix: string = ""): void {
	let n = node;
	let path = suffix;
	const handleAt: int32[] = [];
	while (n != null) {
		if (n.kind != NodeKind.HiddenStdConv && n.kind != NodeKind.HiddenSubConv && n.kind != NodeKind.TypeAssertion
			&& !isSlice(n) && isBufferHandle(n.nodeType) && n.kind != NodeKind.StringLiteral) {
			handleAt.push(path.length as int32);
		}
		match (n.kind) {
			NodeKind.Identifier => {
				out.push(n);
				paths.push(path);
				let found = "";
				for (const cut of handleAt) {
					const h = path.substring(0, path.length - cut);
					found = found + "|" + (h == "" ? "@" : h);
				}
				handles.push(found);
				return;
			},
			NodeKind.MemberExpr => {
				path = "." + (n.data as MemberExprData).property + path;
				n = (n.data as MemberExprData).object;
			},
			NodeKind.ArrayAccess => {
				if (!isSlice(n)) path = "[]" + path;
				n = (n.data as ArrayAccessData).array;
			},
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => { n = (n.data as { expr: Node }).expr; },
			NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { n = (n.data as HiddenStdConvData).convExpr; },
			NodeKind.TypeAssertion => {
				const inner = (n.data as TypeAssertionData).asExpr;
				if (isAddressTaking(n) && inner != null && inner.nodeType != null && inner.nodeType.kind == TypeKind.Span) {
					path = "[]" + path;
				}
				n = inner;
			},
			NodeKind.ConditionalExpr => {
				const d = n.data as ConditionalExprData;
				const from = paths.length;
				pathSources(d.ternaryConsequent, out, paths, handles, path);
				pathSources(d.ternaryAlternate, out, paths, handles, path);
				markArmTemps(out, paths, from, [armValue(d.ternaryConsequent)!, armValue(d.ternaryAlternate)!]);
				return;
			},
			NodeKind.MatchExpr => {
				const values: Node[] = [];
				for (const c of (n.data as MatchExprData).matchCases) { armValues((c.data as MatchCaseData).caseBody, values); }
				const from = paths.length;
				for (const v of values) { pathSources(v, out, paths, handles, path); }
				const armNodes: Node[] = [];
				for (const v of values) { const a = armValue(v); if (a != null) armNodes.push(a); }
				markArmTemps(out, paths, from, armNodes);
				return;
			},
			NodeKind.BinaryExpr => {
				const d = n.data as BinaryExprData;
				if (d.operator != "??" && d.operator != "||" && d.operator != "&&") {
					addTemp(n, out, paths, handles);
					return;
				}
				const from = paths.length;
				pathSources(d.left, out, paths, handles, path);
				pathSources(d.right, out, paths, handles, path);
				markArmTemps(out, paths, from, [armValue(d.left)!, armValue(d.right)!]);
				return;
			},
			NodeKind.CallExpr => {
				const recv = receiverOf(n);
				const args = (n.data as CallExprData).arguments;
				if (isViewType(n.nodeType)) {
					const first = recv != null ? recv : (args.length > 0 ? args[0] : null);
					const from = out.length;
					if (first != null) pathSources(first, out, paths, handles, "");
					if (first != null && !isNamedPlace(first) && !ownsNoStorage(first.nodeType)) {
						let marked = false;
						for (let k = from; k < out.length; k += 1) {
							if (isTempPath(paths[k])) {
								paths[k] = TEMP_OWNED;
								marked = true;
							}
						}
						if (!marked) {
							out.push(first);
							paths.push(TEMP_OWNED);
							handles.push("");
						}
					}
					if (first != null && reachesClass(first.nodeType, new TypeVisitSet())) {
						for (let k = from; k < out.length; k += 1) {
							if (!isTempPath(paths[k])) handles[k] = handles[k] + "|" + paths[k] + SUBTREE;
						}
					} else if (first != null) {
						const fields: string[] = [];
						storageFields(first.nodeType, "", fields);
						for (let k = from; k < out.length; k += 1) {
							if (isTempPath(paths[k])) continue;
							for (const f of fields) { handles[k] = handles[k] + "|" + paths[k] + f + SUBTREE; }
						}
					}
					return;
				}
				if (recv != null && supplies(recv.nodeType)) pathSources(recv, out, paths, handles, "");
				for (const a of args) {
					if (supplies(a.nodeType)) pathSources(a, out, paths, handles, "");
				}
				addTemp(n, out, paths, handles);
				return;
			},
			NodeKind.ObjectLiteral | NodeKind.ArrayLiteral => {
				const members = n.kind == NodeKind.ObjectLiteral ? (n.data as ObjectLiteralData).properties : (n.data as ArrayLiteralData).elements;
				for (let mi = 0; mi < members.length; mi += 1) {
					const m = members[mi];
					if (m.kind == NodeKind.SpreadExpr) {
						pathSources((m.data as SpreadExprData).spreadArg, out, paths, handles, "");
						continue;
					}
					const field = n.kind == NodeKind.ObjectLiteral ? literalFieldType(n, mi) : null;
					const known = field != null && field.kind != TypeKind.GenericParam && field.kind != TypeKind.Unknown;
					if (known ? isViewType(field) : supplies(m.nodeType)) pathSources(m, out, paths, handles, "");
				}
				addTemp(n, out, paths, handles);
				return;
			},
			_ => {
				addTemp(n, out, paths, handles);
				return;
			},
		};
	}
}

function armValues(body: Node | null, out: Node[]): void {
	if (body == null) return;
	match (body.kind) {
		NodeKind.BlockStmt => {
			const stmts = (body.data as BlockStmtData).statements;
			if (stmts.length > 0) armValues(stmts[stmts.length - 1], out);
		},
		NodeKind.ExprStmt => { out.push((body.data as ExprStmtData).expr); },
		NodeKind.IfStmt => {
			armValues((body.data as IfStmtData).consequent, out);
			armValues((body.data as IfStmtData).alternate, out);
		},
		NodeKind.ReturnStmt | NodeKind.ThrowStmt | NodeKind.BreakStmt | NodeKind.ContinueStmt | NodeKind.UnreachableStmt => {},
		_ => { out.push(body); },
	};
}

function reachesClass(t: Type | null, seen: TypeVisitSet): boolean {
	if (t == null || !typeVisitAdd(seen, t)) return false;
	if (isClassInstance(t)) return true;
	if (t.kind == TypeKind.Alias || t.kind == TypeKind.Distinct || t.kind == TypeKind.Var || t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray) return reachesClass(t.typeReturn, seen);
	if (t.kind == TypeKind.GenericInstance) return reachesClass(t.typeReturn != null ? t.typeReturn : t.typeExtra, seen);
	if (t.kind == TypeKind.Struct || t.kind == TypeKind.Tuple || t.kind == TypeKind.Union) {
		for (const c of t.typeChildren) { if (reachesClass(c, seen)) return true; }
	}
	return false;
}

function unwrapped(t: Type | null): Type | null {
	let u = t;
	while (u != null && (u.kind == TypeKind.Alias || u.kind == TypeKind.Distinct || u.kind == TypeKind.Var || (u.kind == TypeKind.GenericInstance && u.typeReturn != null))) u = u.typeReturn;
	return u;
}

function storageFields(t: Type | null, prefix: string, out: string[]): void {
	const s = unwrapped(t);
	if (s == null || s.kind != TypeKind.Struct) return;
	for (let i = 0; i < s.typeChildren.length; i += 1) {
		const c = unwrapped(s.typeChildren[i]);
		if (c == null || isPrimitiveKind(c.kind)) continue;
		const at = prefix + "." + s.typeNames[i];
		if (c.kind == TypeKind.Struct) storageFields(c, at, out);
		else out.push(at);
	}
}

function isClassInstance(t: Type | null): boolean {
	const held = t != null && t.kind == TypeKind.Ref ? t.typeReturn : null;
	if (held == null || held.kind != TypeKind.Struct || held.sym == null) return false;
	const k = held.sym.symbolKind;
	return k == SymbolKind.Class || k == SymbolKind.Interface || k == SymbolKind.Actor;
}

function literalFieldType(lit: Node, index: int32): Type | null {
	let t = lit.nodeType;
	while (t != null && (t.kind == TypeKind.Alias || t.kind == TypeKind.Distinct || t.kind == TypeKind.Var || (t.kind == TypeKind.GenericInstance && t.typeReturn != null))) t = t.typeReturn;
	if (t == null || t.kind != TypeKind.Struct) return null;
	const d = lit.data as ObjectLiteralData;
	if (index >= d.keys.length) return null;
	const at = t.typeNames.indexOf(d.keys[index]);
	return at >= 0 && at < t.typeChildren.length ? t.typeChildren[at] : null;
}

function addTemp(n: Node, out: Node[], paths: string[], handles: string[]): void {
	out.push(n);
	paths.push(TEMP_PATH);
	handles.push("");
}

export function pathOf(node: Node | null): string {
	let n = node;
	let path = "";
	while (n != null) {
		match (n.kind) {
			NodeKind.MemberExpr => {
				path = "." + (n.data as MemberExprData).property + path;
				n = (n.data as MemberExprData).object;
			},
			NodeKind.ArrayAccess => {
				if (!isSlice(n)) path = "[]" + path;
				n = (n.data as ArrayAccessData).array;
			},
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => { n = (n.data as { expr: Node }).expr; },
			NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { n = (n.data as HiddenStdConvData).convExpr; },
			NodeKind.TypeAssertion => { n = (n.data as TypeAssertionData).asExpr; },
			NodeKind.MoveExpr => { n = (n.data as MoveExprData).moveArg; },
			NodeKind.OutExpr => { n = (n.data as OutExprData).outArg; },
			NodeKind.Identifier => { return path; },
			_ => { return ""; },
		};
	}
	return "";
}

function mutateRoots(u: BorrowUnit, node: Node | null, site: Node, suffix: string = "", mark: string = ""): void {
	const roots: Symbol[] = [];
	rootsOf(node, roots);
	const path = mark + (roots.length == 1 ? pathOf(node) + suffix : "");
	for (const r of roots) {
		const id = variableId(u.p, r);
		if (id >= 0 && !u.p.vars[id].external && isBorrower(u, r) && u.p.vars[id].borrowsFrom.length > 0) {
			const v = u.p.vars[id];
			for (let b = 0; b < v.borrowsFrom.length; b += 1) {
				potentialMutation(u.p, u.p.vars[v.borrowsFrom[b]].sym, site, mark + v.borrowPaths[b] + path.substring(mark.length, path.length));
			}
			continue;
		}
		potentialMutation(u.p, r, site, path);
	}
}

function withoutHandle(handles: string, at: string): string {
	const exact = at == "" ? "@" : at;
	let out = "";
	for (const h of handles.split("|")) {
		if (h != "" && h != exact) out = out + "|" + h;
	}
	return out;
}

function handOff(u: BorrowUnit, src: Node | null, keep: int32[]): void {
	let n = src;
	while (n != null && (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv)) {
		n = (n.data as HiddenStdConvData).convExpr;
	}
	if (n == null) return;
	if (n.kind == NodeKind.Identifier) {
		if (n.resolvedSym == null || !ownsStorage(n.resolvedSym.symbolType)) return;
		potentialMutation(u.p, n.resolvedSym, n, "", keep);
		return;
	}
	const root = valuePathRoot(n);
	if (root == null || !ownsStorage(n.nodeType)) return;
	const own = unwrapped(n.nodeType);
	if (own != null && own.kind == TypeKind.Ref) return;
	potentialMutation(u.p, root, n, pathOf(n), keep);
}

function valuePathRoot(node: Node): Symbol | null {
	let n = node;
	while (true) {
		let object: Node;
		if (n.kind == NodeKind.MemberExpr) object = (n.data as MemberExprData).object;
		else if (n.kind == NodeKind.ArrayAccess && !isSlice(n)) object = (n.data as ArrayAccessData).array;
		else return null;
		const held = unwrapped(object.nodeType);
		if (held == null || held.kind == TypeKind.Ref) return null;
		if (object.kind == NodeKind.Identifier) return object.resolvedSym;
		n = object;
	}
}

function scopeOf(u: BorrowUnit, sym: Symbol | null): int32[] {
	const id = variableId(u.p, sym);
	if (id < 0 || u.p.vars[id].external) return [];
	return u.p.vars[id].scopePath;
}

function currentScope(u: BorrowUnit): int32[] {
	const out: int32[] = [];
	for (const s of u.scope) { out.push(s); }
	return out;
}

function borrowFrom(u: BorrowUnit, dest: Symbol, src: Node): void {
	const vid = variableId(u.p, dest);
	if (vid < 0) return;
	const sources: Node[] = [];
	const paths: string[] = [];
	const handles: string[] = [];
	pathSources(src, sources, paths, handles);
	const pointer = !isViewType(dest.symbolType);
	const byAddress = dest.symbolType != null && dest.symbolType.kind == TypeKind.Borrow;
	for (let k = 0; k < sources.length; k += 1) {
		const s = sources[k];
		if (pointer) handles[k] = withoutHandle(handles[k], paths[k]);
		if (isTempPath(paths[k])) {
			if (holdsNoStorage(s) || (paths[k] != TEMP_OWNED && s.kind == NodeKind.ObjectLiteral && holdsLiteralByValue(dest.symbolType))) continue;
			if (paths[k] == TEMP_ARM) {
				addError(u.ctx, `'${dest.name}' borrows from a temporary made in a branch, which ends with its statement and does not live long enough`, src.location.line, src.location.column);
				return;
			}
			if (hasFlag(dest, SymbolFlag.Global)) {
				const view = findViewType(dest.symbolType);
				addError(u.ctx, `'${dest.name}' lives for the whole program and borrows from a temporary that ends when its module has loaded` + (view != null ? ` — store ${ownedAlternativeOf(view)}` : ""), src.location.line, src.location.column);
				return;
			}
			if (!encloses(u.scope, u.p.vars[vid].scopePath)) {
				addError(u.ctx, `'${dest.name}' borrows from a temporary that ends with its block, which does not live long enough`, src.location.line, src.location.column);
				return;
			}
			u.p.vars[vid].fromTemp = true;
			continue;
		}
		const sym = s.resolvedSym;
		if (sym == null) continue;
		if (hasFlag(sym, SymbolFlag.Global)) {
			const fixed = !hasFlag(sym, SymbolFlag.Mutable);
			if ((pointer || (byAddress && fixed)) && staysPut(sym, withoutHandle(handles[k], paths[k]))) continue;
			if (!pointer && !byAddress && fixed && keysOf(sym.symbolType, false).length == 0) continue;
			addError(u.ctx, `cannot borrow '${dest.name}' from module-level '${sym.name}': a call can change it unseen; pass it as a parameter`, src.location.line, src.location.column);
			return;
		}
		const sid = variableId(u.p, sym);
		if (sid < 0) continue;
		const from = u.p.vars[sid];
		if (!from.external && from.sym != dest && isBorrower(u, from.sym)) {
			if (from.fromTemp) u.p.vars[vid].fromTemp = true;
			for (let b = 0; b < from.borrowsFrom.length; b += 1) {
				const base = from.borrowPaths[b];
				const at = base + paths[k];
				addBorrow(u.p.vars[vid], from.borrowsFrom[b], at, from.borrowHandles[b] + relocate(handles[k], base) + (byAddress ? placeHandles(at) : ""));
			}
			continue;
		}
		addBorrow(u.p.vars[vid], sid, paths[k], handles[k] + (byAddress ? placeHandles(paths[k]) : ""));
	}
}

function holdsNoStorage(n: Node): boolean {
	return isNullArm(n) || (n.kind == NodeKind.ArrayLiteral && (n.data as ArrayLiteralData).elements.length == 0) || n.kind == NodeKind.NumberLiteral || n.kind == NodeKind.BooleanLiteral || n.kind == NodeKind.StringLiteral;
}

function holdsLiteralByValue(t: Type | null): boolean {
	const held = t != null && t.kind == TypeKind.Var ? t.typeReturn : t;
	return isViewStruct(withoutNullMember(held!));
}

function placeHandles(path: string): string {
	return "|" + VALUE_WRITE + path + "|" + (path == "" ? "@" : path);
}

function addBorrow(v: VarEntry, sid: int32, path: string, handles: string): void {
	for (let i = 0; i < v.borrowsFrom.length; i += 1) {
		if (v.borrowsFrom[i] == sid && v.borrowPaths[i] == path) {
			v.borrowHandles[i] = v.borrowHandles[i] + handles;
			return;
		}
	}
	v.borrowsFrom.push(sid);
	v.borrowPaths.push(path);
	v.borrowHandles.push(handles);
}

function deps(u: BorrowUnit, dest: Symbol | null, src: Node | null): void {
	if (dest == null || src == null) return;
	const view = isBorrower(u, dest);
	if (view) borrowFrom(u, dest, src);
	else handOff(u, src, scopeOf(u, dest));
	joinRegionOf(u, dest, src);
}

function joinRegionOf(u: BorrowUnit, dest: Symbol, src: Node): void {
	if (!carriesPointer(dest.symbolType)) return;
	const sources: Symbol[] = [];
	rootsOf(src, sources);
	for (const s of sources) { ufConnect(u.p, dest, s); }
	markModuleSource(u, [dest], src);
}

function markModuleSource(u: BorrowUnit, dests: Symbol[], src: Node | null): void {
	if (!u.tracksReach) return;
	const c = moduleSourceOf(effectWalk(u.ctx), src);
	if (c == null) return;
	for (const d of dests) {
		const id = variableId(u.p, d);
		if (id >= 0) reachRegion(u.p, ufRoot(u.p, id), c, u.p.abstractTime);
	}
}

function moduleSourceIn(u: BorrowUnit, id: int32, upTo: int32 = MAX_TIME, site: Node | null = null): EffectCause | null {
	if (u.p.vars[id].moduleSource != null && u.p.vars[id].moduleSourceTime <= upTo) return u.p.vars[id].moduleSource;
	if (site == null) return null;
	const root = ufRoot(u.p, id);
	for (let i = 0; i < u.p.vars.length; i += 1) {
		const held = ufRoot(u.p, i) == root ? moduleStateCause(effectWalk(u.ctx), u.p.vars[i].sym, site) : null;
		if (held != null) return held;
	}
	return null;
}

function moduleSourceOfValue(u: BorrowUnit, value: Node): EffectCause | null {
	const direct = moduleSourceOf(effectWalk(u.ctx), value);
	if (direct != null || !carriesPointer(value.nodeType)) return direct;
	const roots: Symbol[] = [];
	rootsOf(value, roots);
	for (const r of roots) {
		const id = variableId(u.p, r);
		const c = id >= 0 ? moduleSourceIn(u, id) : null;
		if (c != null) return c;
	}
	return null;
}

function assign(u: BorrowUnit, node: Node, d: BinaryExprData): void {
	const left = d.left;
	refuseViewWriteThroughRefParam(u, d);
	if (left.kind == NodeKind.Identifier && left.resolvedSym != null) {
		const sym = left.resolvedSym;
		if (d.operator == "=" && isBorrower(u, sym)) {
			borrowFrom(u, sym, d.right);
			return;
		}
		potentialMutation(u.p, sym, d.left, ownsStorage(sym.symbolType) ? "" : VALUE_WRITE);
		if (d.operator == "=") {
			deps(u, sym, d.right);
			storeIntoModuleState(u, left, d.right);
			if (reachableByCalls(u, sym, "")) escape(u, d.right);
		}
		return;
	}
	if (d.operator == "=" && (left.kind == NodeKind.ArrayLiteral || left.kind == NodeKind.ObjectLiteral)) assignPattern(u, left, d.right);
	if (resizesByLength(left)) mutateRoots(u, (left.data as MemberExprData).object, d.left);
	else mutateRoots(u, left, d.left, "", ownsStorage(left.nodeType) ? "" : VALUE_WRITE);
	if (d.operator != "=") return;
	refuseModuleStore(u, left, d.right);
	const targets0: Symbol[] = [];
	rootsOf(left, targets0);
	if (targets0.length == 1 && isViewType(left.nodeType) && isBorrower(u, targets0[0])) borrowFrom(u, targets0[0], d.right);
	if (targets0.length != 1 || reachableByCalls(u, targets0[0], pathOf(left))) escape(u, d.right);
	handOff(u, d.right, targets0.length == 1 ? scopeOf(u, targets0[0]) : NO_KEEP);
	if (carriesPointer(left.nodeType)) {
		const targets: Symbol[] = [];
		rootsOf(left, targets);
		const sources: Symbol[] = [];
		rootsOf(d.right, sources);
		for (const t of targets) {
			for (const s of sources) { ufConnect(u.p, t, s); }
		}
		markModuleSource(u, targets, d.right);
		markModuleSource(u, sources, left);
	}
}

function reachableByCalls(u: BorrowUnit, root: Symbol, path: string): boolean {
	if (hasFlag(root, SymbolFlag.Global)) return true;
	const id = variableId(u.p, root);
	if (id < 0 || u.p.vars[id].external) return true;
	return path != "" && crossesRef(root.symbolType, path);
}

function escapeSym(u: BorrowUnit, sym: Symbol, captured: boolean): void {
	const list = captured ? u.captured : u.escaped;
	if (variableId(u.p, sym) >= 0 && keysOf(sym.symbolType, captured).length > 0 && !list.includes(sym)) list.push(sym);
}

function escape(u: BorrowUnit, src: Node | null): void {
	const sources: Symbol[] = [];
	rootsOf(src, sources);
	for (const s of sources) { escapeSym(u, s, false); }
}

function holdsKeys(t: Type | null): HandleKey[] {
	if (t == null) return [anyKey()];
	const viaRef = t.kind == TypeKind.Ref || t.kind == TypeKind.Var;
	const inner = viaRef ? t.typeReturn : t;
	if (inner == null) return [anyKey()];
	const out: HandleKey[] = [];
	if (inner.kind == TypeKind.Array || inner.kind == TypeKind.SizedArray) {
		sharedKeys(inner.typeReturn, true, 1, out);
	} else if (inner.kind == TypeKind.Struct || inner.kind == TypeKind.Tuple) {
		for (const c of inner.typeChildren) { sharedKeys(c, viaRef, 1, out); }
	} else {
		sharedKeys(inner, true, 1, out);
	}
	return out;
}

function externDestinations(call: Node, count: int32): boolean[] | null {
	const sym = call.resolvedSym;
	if (sym == null || !isExternalRoutine(sym)) return null;
	const t = calledRoutineType(call) ?? sym.symbolType;
	const shift = receiverOf(call) != null && !call.flags.has(NodeFlag.ExtCall) ? 1 : 0;
	const out: boolean[] = [];
	for (let i = 0; i < count; i += 1) {
		const formal = i < shift ? null : formalAt(t, (i - shift) as int32);
		out.push(formal == null || !(isReadonlyView(formal) || formal.kind == TypeKind.Sink));
	}
	return out;
}

function storedIntoOther(u: BorrowUnit, call: Node, args: Node[], summary: ResizeSummary): void {
	if (args.length < 2 || (!summary.unknown && summary.keys.length == 0)) return;
	const into = externDestinations(call, args.length);
	for (let i = 0; i < args.length; i += 1) {
		const own = keysOf(args[i].nodeType, false);
		if (own.length == 0) continue;
		for (let j = 0; j < args.length; j += 1) {
			if (j != i && (into == null || into[j]) && keysMeet(own, holdsKeys(args[j].nodeType))) {
				if (into == null) escape(u, args[i]);
				joinStored(u, args[i], args[j]);
				break;
			}
		}
	}
}

function joinStored(u: BorrowUnit, value: Node, into: Node): void {
	if (!carriesPointer(into.nodeType)) return;
	const targets: Symbol[] = [];
	rootsOf(into, targets);
	const sources: Symbol[] = [];
	rootsOf(value, sources);
	for (const t of targets) {
		for (const s of sources) { ufConnect(u.p, t, s); }
	}
	markModuleSource(u, targets, value);
	markModuleSource(u, sources, into);
}

function changeSym(u: BorrowUnit, sym: Symbol, viaRef: boolean, summary: ResizeSummary, site: Node): void {
	if (isBorrower(u, sym)) return;
	const keys = effectKeys(keysOf(sym.symbolType, viaRef), summary);
	if (keys.length == 0) return;
	const paths: string[] = [];
	handlePaths(sym.symbolType, keys, viaRef, 0, "", paths);
	for (const p of paths) { potentialMutation(u.p, sym, site, p); }
}

function changeEscaped(u: BorrowUnit, site: Node, summary: ResizeSummary, runsClosures: boolean): void {
	for (const sym of u.escaped) { changeSym(u, sym, false, summary, site); }
	if (!runsClosures) return;
	for (const sym of u.captured) { changeSym(u, sym, true, summary, site); }
}

export function formalAt(fnType: Type | null, i: int32): Type | null {
	if (fnType == null || fnType.kind != TypeKind.Function) return null;
	const n = fnType.typeChildren.length;
	if (n == 0) return null;
	if (i < n - 1) return fnType.typeChildren[i];
	const last = fnType.typeChildren[n - 1];
	if (last != null && last.kind == TypeKind.Varargs) return null;
	return i < n ? fnType.typeChildren[i] : null;
}

function reachesBorrowed(u: BorrowUnit, v: VarEntry, keys: HandleKey[]): boolean {
	for (let b = 0; b < v.borrowsFrom.length; b += 1) {
		if (keysMeet(borrowedKeys(u.p.vars[v.borrowsFrom[b]].sym, v.borrowHandles[b]), keys)) return true;
	}
	return false;
}

function changeReachable(u: BorrowUnit, arg: Node, t: Type | null, viaRef: boolean, summary: ResizeSummary): void {
	const keys = effectKeys(keysOf(t, viaRef), summary);
	if (keys.length == 0) return;
	const roots: Symbol[] = [];
	rootsOf(arg, roots);
	if (roots.length == 1) {
		const id = variableId(u.p, roots[0]);
		if (id >= 0 && !u.p.vars[id].external && isBorrower(u, roots[0]) && u.p.vars[id].borrowsFrom.length > 0) {
			const v = u.p.vars[id];
			if (!reachesBorrowed(u, v, keys)) return;
			for (let b = 0; b < v.borrowsFrom.length; b += 1) {
				potentialMutation(u.p, u.p.vars[v.borrowsFrom[b]].sym, arg, v.borrowPaths[b]);
			}
			return;
		}
	}
	const paths: string[] = [];
	handlePaths(t, keys, viaRef, 0, "", paths);
	for (const p of paths) { mutateRoots(u, arg, arg, p); }
}

function argEffect(u: BorrowUnit, arg: Node, formal: Type | null, resizes: boolean, summary: ResizeSummary): void {
	if (formal != null && formal.kind == TypeKind.Var) {
		mutateRoots(u, arg, arg, "", viewStructChangesInPlace(formal.typeReturn) ? VALUE_WRITE : "");
		return;
	}
	if (formal != null && formal.kind == TypeKind.Sink) {
		handOff(u, arg, NO_KEEP);
		if (carriesPointer(formal.typeReturn)) mutateRoots(u, arg, arg);
		return;
	}
	if (arg.kind == NodeKind.MoveExpr || arg.kind == NodeKind.OutExpr || arg.kind == NodeKind.HiddenAddr) {
		mutateRoots(u, arg, arg);
		return;
	}
	if (resizes) {
		mutateRoots(u, arg, arg);
		return;
	}
	changeReachable(u, arg, formal != null ? formal : arg.nodeType, false, summary);
}

function resizesByLength(target: Node): boolean {
	if (target.kind != NodeKind.MemberExpr) return false;
	const md = target.data as MemberExprData;
	if (md.property != "length") return false;
	const t = md.object.nodeType;
	if (t == null || isReadonlyView(t)) return false;
	const held = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	return held.kind == TypeKind.Array;
}

export function resizesReceiver(node: Node, recv: Node): boolean {
	const callee = (node.data as CallExprData).callee;
	if (callee == null || callee.kind != NodeKind.MemberExpr) return false;
	if (!isMutatingArrayMethod((callee.data as MemberExprData).property)) return false;
	const t = recv.nodeType;
	if (t == null || isReadonlyView(t)) return false;
	const held = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	return held.kind == TypeKind.Array || held.kind == TypeKind.String;
}

interface ReachInput {
	input: int32;
	capture: Symbol | null;
	cause: EffectCause | null;
	group: int32;
	relayedTo: Symbol[];
	returned: boolean;
}

interface Actual {
	roots: Symbol[];
	source: EffectCause | null;
}

let reachDone = new HashMap<Node, ReachInput[]>();
let reachOpen = new HashMap<Node, ReachInput[]>();
let reachIndex = new HashMap<Node, int32>();
let reachLow = new HashMap<Node, int32>();
let reachStack: Node[] = [];
let reachCounter: int32 = 0;
let reachCurrent: Node | null = null;
let reachSelf: Node[] = [];
let reachSettling: int32 = 0;
let reachLate: Node[] = [];

const REACH_SETTLE_ROUNDS: int32 = 64;

interface ReachTables {
	done: HashMap<Node, ReachInput[]>;
	open: HashMap<Node, ReachInput[]>;
	index: HashMap<Node, int32>;
	low: HashMap<Node, int32>;
	stack: Node[];
	counter: int32;
	current: Node | null;
	self: Node[];
	settling: int32;
	late: Node[];
}

function emptyReachTables(): ReachTables {
	return { done: new HashMap<Node, ReachInput[]>(), open: new HashMap<Node, ReachInput[]>(), index: new HashMap<Node, int32>(), low: new HashMap<Node, int32>(),
		stack: [], counter: 0, current: null, self: [], settling: 0, late: [] };
}

// Summaries made under lentScan read a call's result by what the callee returns; sharing them
// with the module-state rule would make its refusals depend on which scan ran first.
let idleReach: ReachTables = emptyReachTables();
let lentScan = false;

function swapReachTables(): void {
	const mine: ReachTables = { done: reachDone, open: reachOpen, index: reachIndex, low: reachLow, stack: reachStack, counter: reachCounter,
		current: reachCurrent, self: reachSelf, settling: reachSettling, late: reachLate };
	reachDone = idleReach.done;
	reachOpen = idleReach.open;
	reachIndex = idleReach.index;
	reachLow = idleReach.low;
	reachStack = idleReach.stack;
	reachCounter = idleReach.counter;
	reachCurrent = idleReach.current;
	reachSelf = idleReach.self;
	reachSettling = idleReach.settling;
	reachLate = idleReach.late;
	idleReach = mine;
}

function reachShape(entries: ReachInput[]): string {
	let shape = "";
	for (const e of entries) {
		shape += `${e.input}/${e.capture != null ? e.capture.name : ""}/${e.cause != null}/${e.group}/${e.relayedTo.length}/${e.returned};`;
	}
	return shape;
}

function lowerReach(decl: Node, to: int32): void {
	const low = reachLow.get(decl);
	if (low == null) throw new Error(`internal: the routine at ${decl.location.line}:${decl.location.column} reached a caller still being summarised only while its own component was settling`);
	if (to < low) reachLow.set(decl, to);
}

function reachOf(ctx: CheckerContext, decl: Node): ReachInput[] {
	const done = reachDone.get(decl);
	if (done != null) return done;
	const open = reachOpen.get(decl);
	if (open != null) {
		const at = reachIndex.get(decl);
		if (at != null && reachCurrent != null) {
			if (decl == reachCurrent && !reachSelf.includes(decl)) reachSelf.push(decl);
			lowerReach(reachCurrent, at);
		}
		return open;
	}
	visitReach(ctx, decl);
	const low = reachLow.get(decl);
	if (low != null && reachCurrent != null) lowerReach(reachCurrent, low);
	return reachDone.get(decl) ?? reachOpen.get(decl)!;
}

function visitReach(ctx: CheckerContext, decl: Node): void {
	const outer = reachCurrent;
	const at = reachCounter;
	reachCounter += 1;
	reachIndex.set(decl, at);
	reachLow.set(decl, at);
	reachStack.push(decl);
	reachOpen.set(decl, []);
	reachCurrent = decl;
	reachOpen.set(decl, scanReach(ctx, decl));
	reachCurrent = outer;
	if (reachLow.get(decl) != at) return;
	const members: Node[] = [];
	while (true) {
		const m = reachStack.pop()!;
		reachIndex.delete(m);
		reachLow.delete(m);
		members.push(m);
		if (m == decl) break;
	}
	const recursive = members.length > 1 || reachSelf.includes(decl);
	reachSelf = reachSelf.filter((n: Node): boolean => !members.includes(n));
	if (reachSettling > 0) {
		for (const m of members) { reachLate.push(m); }
		return;
	}
	if (recursive) settleReach(ctx, members);
	for (const m of members) {
		reachDone.set(m, reachOpen.get(m)!);
		reachOpen.delete(m);
	}
}

function settleReach(ctx: CheckerContext, members: Node[]): void {
	const outer = reachCurrent;
	reachSettling += 1;
	let rounds: int32 = 0;
	let changed = true;
	while (changed) {
		changed = false;
		rounds += 1;
		if (rounds > REACH_SETTLE_ROUNDS) throw new Error(`internal: the module-state reach of the routine at ${members[0].location.line}:${members[0].location.column} did not settle in ${REACH_SETTLE_ROUNDS} rounds`);
		for (let i = 0; i < members.length; i += 1) {
			reachCurrent = members[i];
			const next = scanReach(ctx, members[i]);
			if (reachShape(next) != reachShape(reachOpen.get(members[i])!)) {
				reachOpen.set(members[i], next);
				changed = true;
			}
		}
		if (reachLate.length > 0) {
			for (const m of reachLate) { members.push(m); }
			reachLate = [];
			changed = true;
		}
	}
	reachSettling -= 1;
	reachCurrent = outer;
}

function scanReach(ctx: CheckerContext, decl: Node): ReachInput[] {
	const body = routineBody(decl);
	if (body == null) return [];
	const reported = ctx.errors.length;
	const u = newUnit(ctx, [], false);
	u.tracksReach = true;
	u.reachFor = decl;
	runPass(u, body, 1);
	runPass(u, body, 2);
	if (ctx.errors.length > reported) throw new Error(`internal: the module-state reach scan of the routine at ${decl.location.line}:${decl.location.column} reported an error`);
	const params = decl.paramSyms ?? [];
	const back: int32[] = lentScan ? returnedGroups(u, body) : [];
	const all: ReachInput[] = [];
	for (let i = 0; i < u.p.vars.length; i += 1) {
		const v = u.p.vars[i];
		if (!v.external || !carriesPointer(v.sym.symbolType)) continue;
		const at = params.indexOf(v.sym);
		const input: int32 = at >= 0 ? (at as int32) : CAPTURE_INPUT;
		const group = ufRoot(u.p, i);
		const relayedTo: Symbol[] = [];
		for (const r of u.relays) {
			if (ufRoot(u.p, variableId(u.p, r.root)) == group && !relayedTo.includes(r.fn)) relayedTo.push(r.fn);
		}
		all.push({ input, capture: input == CAPTURE_INPUT ? v.sym : null, cause: moduleSourceIn(u, i), group, relayedTo, returned: back.includes(group) });
	}
	const kept = all.filter((e: ReachInput): boolean => e.cause != null || e.relayedTo.length > 0 || e.returned
		|| all.some((o: ReachInput): boolean => o != e && o.group == e.group));
	const result = returnedSource(u, body);
	if (result != null) kept.push({ input: RESULT_INPUT, capture: null, cause: result, group: -1, relayedTo: [], returned: false });
	return kept;
}

function returnedGroups(u: BorrowUnit, body: Node): int32[] {
	const values: Node[] = [];
	if (body.kind == NodeKind.BlockStmt) returnedValues(body, values);
	else values.push(body);
	const out: int32[] = [];
	for (const value of values) {
		if (!carriesPointer(value.nodeType)) continue;
		const roots: Symbol[] = [];
		rootsOf(value, roots);
		for (const r of roots) {
			const id = variableId(u.p, r);
			if (id >= 0) out.push(ufRoot(u.p, id));
		}
	}
	return out;
}

function returnedSource(u: BorrowUnit, body: Node): EffectCause | null {
	const returned: Node[] = [];
	if (body.kind == NodeKind.BlockStmt) returnedValues(body, returned);
	else returned.push(body);
	for (const value of returned) {
		const c = carriesPointer(value.nodeType) ? moduleSourceOfValue(u, value) : null;
		if (c != null) return c;
	}
	return null;
}

function returnedValues(node: Node, out: Node[]): void {
	if (node.kind == NodeKind.ReturnStmt) {
		const value = (node.data as ReturnStmtData).argument;
		if (value != null) out.push(value);
		return;
	}
	forEachChild(node, (child: Node): void => { if (!isScopeBoundary(child)) returnedValues(child, out); });
}

let reachContext: CheckerContext | null = null;

export function prepareResultReach(ctx: CheckerContext): void {
	reachContext = ctx;
	installResultReach(ctx, resultReachOf);
	installLentUse(ctx, receiverLentUse);
}

function reachedCause(ctx: CheckerContext, decl: Node, input: int32): EffectCause | null {
	const found = reachOf(ctx, decl).find((e: ReachInput): boolean => e.input == input);
	if (found == null && !reachDone.has(decl)) noteSourceCut(ctx);
	return found != null ? found.cause : null;
}

function resultReachOf(value: Node): EffectCause | null {
	const ctx = reachContext;
	const n = peelConv(value);
	if (ctx == null || n == null) return null;
	if (n.kind == NodeKind.NewExpr) {
		const ctor = constructedBy(n);
		if (ctor == null) return null;
		return through(n, "constructs '" + (n.data as NewExprData).newCallee.resolvedSym!.name + "'", reachedCause(ctx, ctor, 0));
	}
	if (n.kind != NodeKind.CallExpr) return null;
	for (const target of calledBodies(n)) {
		const r = through(n, target.what, reachedCause(ctx, target.decl, RESULT_INPUT));
		if (r != null) return r;
	}
	return null;
}

interface CalledBody {
	decl: Node;
	what: string;
	sym: Symbol | null;
}

function calledBodies(call: Node): CalledBody[] {
	const out = calledRoutines(call);
	for (const b of out) { if (b.sym != null) recordBodyRead(b.sym!.modulePath); }
	return out;
}

// The routines a call runs, found from its declarations alone: a caller that reads one's body records it.
function calledRoutines(call: Node): CalledBody[] {
	const out: CalledBody[] = [];
	const made = madeRoutine(peelConv((call.data as CallExprData).callee));
	if (made != null) {
		out.push({ decl: made, what: "calls '" + calleeName(call) + "'", sym: null });
		return out;
	}
	const sym = call.resolvedSym;
	if (sym == null || (sym.symbolKind != SymbolKind.Function && sym.symbolKind != SymbolKind.Method) || hasFlag(sym, SymbolFlag.GeneratedOp)) return out;
	const impl = calledRoutine(call) ?? sym;
	if (impl.declNode != null && !hasFlag(impl, SymbolFlag.ImportC) && routineBody(impl.declNode) != null) {
		out.push({ decl: impl.declNode, what: "calls '" + calleeName(call) + "'", sym: impl });
	}
	const entry = dispatchEntryFor(reachContext!.dispatchRegistry, impl);
	if (entry != null && !entry.overloaded) {
		for (const o of dispatchOverridesFor(reachContext!.dispatchRegistry, entry.classSym, entry.methodName)) {
			if (o.sym.declNode == null || routineBody(o.sym.declNode) == null) continue;
			out.push({ decl: o.sym.declNode, what: "calls '" + entry.methodName + "' as overridden in '" + o.classSym.name + "'", sym: o.sym });
		}
	}
	return out;
}

function actualOf(u: BorrowUnit, parts: Node[]): Actual {
	const out: Actual = { roots: [], source: null };
	for (const a of parts) {
		if (!carriesPointer(a.nodeType)) continue;
		rootsOf(a, out.roots);
		out.source = out.source ?? moduleSourceOfValue(u, a);
	}
	return out;
}

function capturedActual(u: BorrowUnit, sym: Symbol): Actual {
	registerVariable(u.p, sym, true, 0);
	return { roots: [sym], source: null };
}

function restArguments(call: Node, input: int32): Node[] {
	const t = call.resolvedSym != null ? call.resolvedSym.symbolType : null;
	if (t == null || t.kind != TypeKind.Function || t.typeChildren.length == 0) return [];
	const last = t.typeChildren.length - 1;
	if (input != last || t.typeChildren[last] == null || t.typeChildren[last].kind != TypeKind.Varargs) return [];
	return (call.data as CallExprData).arguments.slice(call.flags.has(NodeFlag.ExtCall) ? input : input + 1);
}

function passedActual(u: BorrowUnit, call: Node, e: ReachInput): Actual {
	if (e.input == CAPTURE_INPUT) return capturedActual(u, e.capture!);
	const first = lentArgument(call, e.input);
	const parts: Node[] = first != null ? [first] : [];
	for (const rest of restArguments(call, e.input)) { parts.push(rest); }
	return actualOf(u, parts);
}

function handedBy(u: BorrowUnit, call: Node): Actual {
	const recv = receiverOf(call);
	const parts: Node[] = recv != null ? [recv] : [];
	for (const a of (call.data as CallExprData).arguments) { parts.push(a); }
	return actualOf(u, parts);
}

function reach(u: BorrowUnit, roots: Symbol[], c: EffectCause | null): void {
	if (c == null) return;
	for (const r of roots) {
		const id = variableId(u.p, r);
		if (id >= 0) reachRegion(u.p, ufRoot(u.p, id), c, u.p.abstractTime);
	}
}

function unseenTie(site: Node): EffectCause {
	return cause(site, "is handed to a function value, which may tie it to module state,");
}

function tieInputs(u: BorrowUnit, site: Node, what: string, decl: Node, entries: ReachInput[], actualFor: (e: ReachInput) => Actual, passedFor: (param: int32) => Node | null): void {
	const actuals: Actual[] = [];
	for (let i = 0; i < entries.length; i += 1) {
		if (entries[i].input == RESULT_INPUT) {
			actuals.push({ roots: [], source: null });
			continue;
		}
		const mine = actualFor(entries[i]);
		actuals.push(mine);
		for (let j = 0; j < i; j += 1) {
			if (entries[j].group != entries[i].group) continue;
			for (const a of mine.roots) {
				for (const b of actuals[j].roots) { ufConnect(u.p, a, b); }
			}
			reach(u, mine.roots, actuals[j].source);
			reach(u, actuals[j].roots, mine.source);
		}
		reach(u, mine.roots, through(site, what, entries[i].cause));
		for (const fn of entries[i].relayedTo) {
			const at = (decl.paramSyms ?? []).indexOf(fn);
			const passed = at >= 0 ? passedFor(at as int32) : null;
			if (at < 0) handToParameter(u, site, fn, mine);
			else if (passed != null) handTo(u, site, peelConv(passed)!, mine);
			else reach(u, mine.roots, unseenTie(site));
		}
	}
}

function handToParameter(u: BorrowUnit, site: Node, fn: Symbol, handed: Actual): void {
	if (isSendableFunction(fn.symbolType)) return;
	reach(u, handed.roots, handed.source);
	if (u.reachFor == null) {
		reach(u, handed.roots, unseenTie(site));
		return;
	}
	for (const r of handed.roots) {
		if (variableId(u.p, r) >= 0) u.relays.push({ root: r, fn, site });
	}
}

function routineOfValue(value: Node): Node | null {
	const made = madeRoutine(value);
	if (made != null || value.kind != NodeKind.Identifier || value.resolvedSym == null) return made;
	const sym = value.resolvedSym;
	if (sym.symbolKind != SymbolKind.Function || sym.declNode == null || hasFlag(sym, SymbolFlag.ImportC) || routineBody(sym.declNode) == null) return null;
	recordBodyRead(sym.modulePath);
	return sym.declNode;
}

function handTo(u: BorrowUnit, site: Node, value: Node, handed: Actual): void {
	const routine = routineOfValue(value);
	if (routine != null) {
		tieInputs(u, site, "is handed to the function passed there,", routine, reachOf(u.ctx, routine),
			(e: ReachInput): Actual => e.input == CAPTURE_INPUT ? capturedActual(u, e.capture!) : handed,
			(param: int32): Node | null => null);
		return;
	}
	if (value.kind == NodeKind.Identifier && value.resolvedSym != null && value.resolvedSym.symbolKind == SymbolKind.Parameter) {
		handToParameter(u, site, value.resolvedSym, handed);
		return;
	}
	if (isSendableFunction(value.nodeType)) return;
	reach(u, handed.roots, handed.source);
	reach(u, handed.roots, unseenTie(site));
}

function isRoutineTyped(node: Node | null): boolean {
	return node != null && node.nodeType != null && node.nodeType.kind == TypeKind.Function;
}

function tieCallInputs(u: BorrowUnit, call: Node): void {
	const d = call.data as CallExprData;
	const callee = peelConv(d.callee);
	const passed = (param: int32): Node | null => lentArgument(call, param);
	const actual = (e: ReachInput): Actual => passedActual(u, call, e);
	const made = madeRoutine(callee);
	if (made != null) {
		tieInputs(u, call, "calls '" + calleeName(call) + "'", made, reachOf(u.ctx, made), actual, passed);
		return;
	}
	const sym = call.resolvedSym;
	let seen = false;
	if (sym != null && (sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Method)) {
		if (hasFlag(sym, SymbolFlag.GeneratedOp)) return;
		const impl = calledRoutine(call) ?? sym;
		if (impl.declNode != null && !hasFlag(impl, SymbolFlag.ImportC) && routineBody(impl.declNode) != null) {
			seen = true;
			recordBodyRead(impl.modulePath);
			tieInputs(u, call, "calls '" + calleeName(call) + "'", impl.declNode, reachOf(u.ctx, impl.declNode), actual, passed);
		}
		const entry = dispatchEntryFor(u.ctx.dispatchRegistry, impl);
		if (entry != null && !entry.overloaded) {
			for (const o of dispatchOverridesFor(u.ctx.dispatchRegistry, entry.classSym, entry.methodName)) {
				if (o.sym.declNode == null || routineBody(o.sym.declNode) == null) continue;
				seen = true;
				recordBodyRead(o.sym.modulePath);
				tieInputs(u, call, "calls '" + entry.methodName + "' as overridden in '" + o.classSym.name + "'", o.sym.declNode, reachOf(u.ctx, o.sym.declNode), actual, passed);
			}
		}
		if (seen) return;
	} else if (callee != null) {
		handTo(u, call, callee, handedBy(u, call));
	}
	for (const a of d.arguments) {
		if (isRoutineTyped(peelConv(a))) handTo(u, call, peelConv(a)!, handedBy(u, call));
	}
}

function reachCallEffects(u: BorrowUnit, node: Node, recv: Node | null): void {
	if (!runsVisibleBody(node)) {
		const summary = calleeSummary(u.ctx.dispatchRegistry, node);
		const all: Node[] = [];
		if (recv != null) all.push(recv);
		const keepsArguments = recv != null && mayStoreIntoReceiver(node);
		for (const a of (node.data as CallExprData).arguments) {
			all.push(a);
			if (keepsArguments && carriesPointer(a.nodeType)) joinStored(u, a, recv!);
		}
		storedIntoOther(u, node, all, summary);
	}
	tieCallInputs(u, node);
}

function reachAssign(u: BorrowUnit, d: BinaryExprData): void {
	if (d.operator != "=") return;
	const left = peelConv(d.left)!;
	if (left.kind == NodeKind.Identifier && left.resolvedSym != null) {
		joinRegionOf(u, left.resolvedSym, d.right);
		storeIntoModuleState(u, left, d.right);
		return;
	}
	if (!carriesPointer(left.nodeType)) return;
	const targets: Symbol[] = [];
	rootsOf(left, targets);
	const sources: Symbol[] = [];
	rootsOf(d.right, sources);
	for (const t of targets) {
		for (const s of sources) { ufConnect(u.p, t, s); }
	}
	markModuleSource(u, targets, d.right);
	markModuleSource(u, sources, left);
}

function storeIntoModuleState(u: BorrowUnit, target: Node, value: Node): void {
	if (!carriesPointer(value.nodeType)) return;
	const sources: Symbol[] = [];
	rootsOf(value, sources);
	markModuleSource(u, sources, target);
}

function constructedBy(newNode: Node): Node | null {
	const classSym = (newNode.data as NewExprData).newCallee.resolvedSym;
	const decl = classSym != null ? unpackDecl(classSym.declNode) : null;
	if (decl == null || decl.kind != NodeKind.ClassDecl) return null;
	recordBodyRead(classSym!.modulePath);
	for (const m of membersOf(decl)) {
		const member = unpackDecl(m);
		if (member != null && member.kind == NodeKind.ConstructorDecl) return member;
	}
	return null;
}

function tieNewInputs(u: BorrowUnit, node: Node): void {
	const ctor = constructedBy(node);
	if (ctor == null) return;
	const args = (node.data as NewExprData).newArguments;
	tieInputs(u, node, "constructs '" + (node.data as NewExprData).newCallee.resolvedSym!.name + "'", ctor, reachOf(u.ctx, ctor),
		(e: ReachInput): Actual => e.input == CAPTURE_INPUT ? capturedActual(u, e.capture!) : actualOf(u, e.input >= 1 && e.input <= args.length ? [args[e.input - 1]] : []),
		(param: int32): Node | null => param >= 1 && param <= args.length ? args[param - 1] : null);
}

function tieCaptures(u: BorrowUnit, site: Node, routine: Node, what: string, runByItsCall: boolean): void {
	const entries = reachOf(u.ctx, routine);
	const captures = entries.filter((e: ReachInput): boolean => e.input == CAPTURE_INPUT);
	tieInputs(u, site, what, routine, captures, (e: ReachInput): Actual => capturedActual(u, e.capture!), (param: int32): Node | null => null);
	if (runByItsCall) return;
	for (const c of captures) {
		if (entries.some((o: ReachInput): boolean => o.input != CAPTURE_INPUT && o.group == c.group)) reach(u, [c.capture!], unseenTie(site));
	}
}

function callEffects(u: BorrowUnit, node: Node): void {
	const d = node.data as CallExprData;
	const sym = node.resolvedSym;
	const fnType = sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function
		? sym.symbolType
		: (d.callee != null ? d.callee.nodeType : null);
	const recv = receiverOf(node);
	if (u.reachFor != null) {
		reachCallEffects(u, node, recv);
		return;
	}
	const summary = calleeSummary(u.ctx.dispatchRegistry, node);
	let offset: int32 = 0;
	const resizes = recv != null && resizesReceiver(node, recv);
	if (recv != null) {
		if (node.flags.has(NodeFlag.ExtCall)) {
			argEffect(u, recv, formalAt(fnType, 0), resizes, summary);
			offset = 1;
		} else {
			argEffect(u, recv, null, resizes, summary);
		}
	}
	const onlyReads = !resizes && runsVisibleBody(node) && !summary.unknown && !summary.writes;
	const keepsArguments = recv != null && !onlyReads && mayStoreIntoReceiver(node);
	let passesRoutine = false;
	const all: Node[] = [];
	if (recv != null) all.push(recv);
	for (let i = 0; i < d.arguments.length; i += 1) {
		const a = d.arguments[i];
		argEffect(u, a, formalAt(fnType, i + offset), false, summary);
		if (a.nodeType != null && a.nodeType.kind == TypeKind.Function) passesRoutine = true;
		all.push(a);
		if (keepsArguments && carriesPointer(a.nodeType)) {
			refuseModuleStore(u, recv!, a);
			joinStored(u, a, recv!);
		}
	}
	storedIntoOther(u, node, all, summary);
	const local = sym != null && sym.declNode != null && u.routines.includes(sym.declNode);
	const runsClosures = summary.unknown || passesRoutine || local;
	changeEscaped(u, node, passesRoutine ? anyResize() : summary, runsClosures);
	if (summary.writes || runsClosures) noteCallWrite(u, node, all, fnType, recv != null && !node.flags.has(NodeFlag.ExtCall) ? -1 : 0, runsClosures, summary.leavesRunning || handsOverLeaver(u.ctx.dispatchRegistry, node));
	if (u.lends.length > 0 && keepsRoutine(u.ctx.dispatchRegistry, node)) noteKeptRoutines(u, node);
	if (u.tracksReach) tieCallInputs(u, node);
}

function joinTime(u: BorrowUnit, call: Node): int32 {
	const at = u.named.indexOf(call);
	const handle = at >= 0 ? u.namedSyms[at] : null;
	for (let i = 0; i < u.joins.length; i += 1) {
		const op = u.joins[i];
		if (u.joinTimes[i] < u.p.abstractTime) continue;
		if (op == call || (handle != null && op.kind == NodeKind.Identifier && op.resolvedSym == handle)) return u.joinTimes[i];
	}
	return MAX_TIME;
}

function noteKeptRoutines(u: BorrowUnit, call: Node): void {
	const roots: Symbol[] = [];
	for (const a of (call.data as CallExprData).arguments) {
		if (a.nodeType == null || a.nodeType.kind != TypeKind.Function) continue;
		const made = madeRoutine(peelConv(a));
		const at = made != null ? u.closures.indexOf(made) : -1;
		const written = made == null ? u.writers : (at >= 0 ? u.closureWrites[at] : []);
		for (const w of written) { if (!roots.includes(w)) roots.push(w); }
	}
	if (roots.length > 0) u.callWrites.push({ time: u.p.abstractTime, until: staysPending(call) ? joinTime(u, call) : MAX_TIME, kept: true, roots, site: call });
}

function noteCallWrite(u: BorrowUnit, site: Node, parts: Node[], fnType: Type | null, offset: int32, runsClosures: boolean, leavesRunning: boolean): void {
	if (u.lends.length == 0 && !u.worker) return;
	const roots: Symbol[] = [];
	for (let i = 0; i < parts.length; i += 1) {
		const formal = i + offset >= 0 ? formalAt(fnType, i + offset) : null;
		if (!carriesPointer(parts[i].nodeType) || (formal != null && isReadonlyView(formal))) continue;
		rootsOf(parts[i], roots);
	}
	if (runsClosures) {
		for (const w of u.writers) { roots.push(w); }
	}
	if (roots.length == 0) return;
	const until = leavesRunning ? MAX_TIME : (staysPending(site) ? joinTime(u, site) : u.p.abstractTime);
	u.callWrites.push({ time: u.p.abstractTime, until, kept: false, roots, site });
}

function thunkOf(arg: Node): Node {
	const a = peelConv(arg)!;
	if (a.kind != NodeKind.CallExpr) return a;
	const callee = peelConv((a.data as CallExprData).callee);
	return callee != null && callee.kind == NodeKind.ArrowFunction ? callee : a;
}

function capturedBy(u: BorrowUnit, node: Node | null, out: Symbol[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.Identifier && node.resolvedSym != null && variableId(u.p, node.resolvedSym) >= 0
		&& !out.includes(node.resolvedSym)) out.push(node.resolvedSym);
	forEachChild(node, (child: Node): void => { capturedBy(u, child, out); });
}

function capturedWrites(u: BorrowUnit, node: Node | null, s: ResizeSummary): void {
	if (node == null) return;
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (isAssignOp(d.operator) && d.left.kind == NodeKind.Identifier && d.left.resolvedSym != null
			&& variableId(u.p, d.left.resolvedSym) >= 0) {
			for (const k of keysOf(d.left.resolvedSym.symbolType, true)) { addOutside(s, k); }
		}
	}
	forEachChild(node, (child: Node): void => { capturedWrites(u, child, s); });
}

function isBoundHere(u: BorrowUnit, routine: Node): boolean {
	const at = u.named.indexOf(routine);
	return at >= 0 && boundRoutine(u.namedSyms[at]) == routine;
}

function recordClosure(u: BorrowUnit, node: Node): void {
	if (u.routines.includes(node)) return;
	u.routines.push(node);
	if (u.thunks.includes(node)) return;
	const body = routineBody(node);
	const s = noResize();
	const fresh: Symbol[] = [];
	freshLocals(u.ctx.dispatchRegistry, body, fresh);
	const declared: Symbol[] = [];
	declaredIn(node, declared);
	scanResizes(u.ctx.dispatchRegistry, body, s, fresh, declared);
	if (!s.unknown) capturedWrites(u, body, s);
	const captured: Symbol[] = [];
	capturedBy(u, body, captured);
	if (s.writes) {
		for (const sym of captured) {
			if (!u.writers.includes(sym)) u.writers.push(sym);
		}
		u.closures.push(node);
		u.closureWrites.push(captured);
		if ((s.leavesRunning || u.leavers.includes(node)) && u.lends.length > 0 && captured.length > 0) {
			u.callWrites.push({ time: u.p.abstractTime, until: MAX_TIME, kept: true, roots: captured, site: node });
		}
	}
	if (!s.unknown && s.keys.length == 0) return;
	for (const sym of captured) { escapeSym(u, sym, true); }
}

interface PathEnd {
	t: Type | null;
	crossed: boolean;
}

function followPath(t0: Type | null, path: string): PathEnd {
	let t = t0;
	let rest = path;
	let crossed = false;
	while (t != null) {
		match (t.kind) {
			TypeKind.GenericParam | TypeKind.Unknown | TypeKind.TypeReference | TypeKind.Pending => { return { t, crossed: true }; },
			TypeKind.Ref | TypeKind.Var => {
				crossed = true;
				if (rest == "") return { t, crossed };
				t = t.typeReturn;
				continue;
			},
			TypeKind.Alias | TypeKind.Distinct | TypeKind.Sink | TypeKind.Lent => {
				if (rest == "") return { t, crossed };
				t = t.typeReturn;
				continue;
			},
			TypeKind.GenericInstance => {
				if (t.typeReturn == null) return { t, crossed: true };
				if (rest == "") return { t, crossed };
				t = t.typeReturn;
				continue;
			},
			TypeKind.Span | TypeKind.Borrow => { crossed = true; },
			_ => {},
		};
		if (rest == "") return { t, crossed };
		if (rest.startsWith("[]")) {
			rest = rest.slice(2, rest.length);
			const indexable = t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray || t.kind == TypeKind.Span;
			t = indexable ? t.typeReturn : null;
			continue;
		}
		if (!rest.startsWith(".") || t.kind != TypeKind.Struct) return { t: null, crossed: true };
		let end = 1;
		while (end < rest.length && rest.charAt(end) != "." && rest.charAt(end) != "[") end += 1;
		const at = t.typeNames.indexOf(rest.slice(1, end));
		rest = rest.slice(end, rest.length);
		t = at >= 0 && at < t.typeChildren.length ? t.typeChildren[at] : null;
	}
	return { t: null, crossed: true };
}

function crossesRef(t: Type | null, path: string): boolean {
	return followPath(t, path).crossed;
}

function keysAtPath(sym: Symbol, path: string): HandleKey[] {
	const end = followPath(sym.symbolType, path).t;
	return end == null ? [anyKey()] : keysOf(end, true);
}

function ownKeys(t0: Type | null): HandleKey[] {
	let t = t0;
	while (t != null && (t.kind == TypeKind.Ref || t.kind == TypeKind.Var || t.kind == TypeKind.Alias || t.kind == TypeKind.Distinct
		|| t.kind == TypeKind.Sink || t.kind == TypeKind.Lent)) t = t.typeReturn;
	if (t == null) return [anyKey()];
	return match (t.kind) {
		TypeKind.Array | TypeKind.Span | TypeKind.Borrow => [arrayKey(t.typeReturn)],
		TypeKind.String => [textKey()],
		_ => keysOf(t, true),
	};
}

function borrowedKeys(sym: Symbol, handles: string): HandleKey[] {
	const out: HandleKey[] = [];
	let named = false;
	for (const h of handles.split("|")) {
		if (h == "" || h.startsWith(VALUE_WRITE)) continue;
		named = true;
		for (const k of ownKeys(followPath(sym.symbolType, handlePath(h)).t)) { addKey(out, k); }
	}
	if (!named) out.push(anyKey());
	return out;
}

function staysPut(sym: Symbol, handles: string): boolean {
	for (const h of handles.split("|")) {
		if (h != "" && !h.startsWith(VALUE_WRITE)) return borrowedKeys(sym, handles).length == 0;
	}
	return true;
}

function inExternalGroup(u: BorrowUnit, id: int32): boolean {
	if (u.p.vars[id].external) return true;
	const root = ufRoot(u.p, id);
	for (let j = 0; j < u.p.vars.length; j += 1) {
		if (u.p.vars[j].external && ufRoot(u.p, j) == root) return true;
	}
	return false;
}

function aliasedChange(u: BorrowUnit, v: VarEntry, src: VarEntry, handles: string): int32[] {
	if (!src.external) return [];
	let shared = false;
	for (const h of handles.split("|")) {
		if (h != "" && crossesRef(src.sym.symbolType, handlePath(h))) shared = true;
	}
	if (!shared) return [];
	const borrowed = borrowedKeys(src.sym, handles);
	const srcRoot = ufRoot(u.p, variableId(u.p, src.sym));
	for (let gi = 0; gi < u.p.graphs.length; gi += 1) {
		const g = u.p.graphs[gi];
		for (let i = 0; i < g.mutations.length; i += 1) {
			const m = g.mutations[i];
			if (m < v.aliveStart || m > v.aliveEnd) continue;
			const r = g.roots[i];
			if (r == src.sym || r == v.sym || g.paths[i].startsWith(VALUE_WRITE)) continue;
			const rid = variableId(u.p, r);
			if (rid < 0 || ufRoot(u.p, rid) == srcRoot || !inExternalGroup(u, rid)) continue;
			if (keysMeet(keysAtPath(r, g.paths[i]), borrowed)) return [gi, i];
		}
	}
	return [];
}

function sharedSource(u: BorrowUnit, src: VarEntry, handles: string): boolean {
	if (hasFlag(src.sym, SymbolFlag.Global) || u.escaped.includes(src.sym) || u.captured.includes(src.sym)) return true;
	for (const h of handles.split("|")) {
		if (h != "" && crossesRef(src.sym.symbolType, handlePath(h))) return true;
	}
	return false;
}

function openScope(u: BorrowUnit, block: Node): void {
	let id = u.blocks.indexOf(block);
	if (id < 0) {
		id = u.blocks.length;
		u.blocks.push(block);
	}
	u.scope.push(id as int32);
}

function declare(u: BorrowUnit, sym: Symbol | null, redeclared: boolean): void {
	if (sym == null || u.pass != 1) return;
	const existing = variableId(u.p, sym);
	if (existing >= 0) {
		if (redeclared && !u.p.vars[existing].external) {
			u.p.vars[existing].aliveStart = u.p.abstractTime;
			u.p.vars[existing].aliveEnd = u.p.abstractTime;
		}
		return;
	}
	registerVariable(u.p, sym, false, 0);
	const id = variableId(u.p, sym);
	const path: int32[] = [];
	for (const s of u.scope) { path.push(s); }
	u.p.vars[id].scopePath = path;
}

function useSym(u: BorrowUnit, sym: Symbol | null): void {
	if (sym == null || u.pass != 1) return;
	if (hasFlag(sym, SymbolFlag.Global)) return;
	registerVariable(u.p, sym, true, 0);
	const id = variableId(u.p, sym);
	if (u.p.abstractTime > u.p.vars[id].aliveEnd) u.p.vars[id].aliveEnd = u.p.abstractTime;
}

function walkLoop(u: BorrowUnit, parts: (Node | null)[]): void {
	for (const n of parts) { walk(u, n); }
	u.p.inLoop += 1;
	for (const n of parts) { walk(u, n); }
	u.p.inLoop -= 1;
}

function walk(u: BorrowUnit, node: Node | null): void {
	if (node == null) return;
	u.p.abstractTime += 1;
	const full = u.reachFor == null;
	if (full && u.pass == 2 && isAddressTaking(node)) refuseViewRefParamAddress(u, node);
	match (node.kind) {
		NodeKind.Identifier => {
			u.p.abstractTime -= 1;
			useSym(u, node.resolvedSym);
			if (u.pass == 2 && u.tracksReach) {
				const made = boundRoutine(node.resolvedSym);
				if (made != null) {
					u.p.site = node;
					recordBodyRead(node.resolvedSym!.modulePath);
					tieCaptures(u, node, made, "is captured by '" + node.resolvedSym!.name + "'", u.runByCall.includes(node));
				}
			}
		},
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			walk(u, d.initializer);
			u.p.abstractTime += 1;
			u.p.site = node;
			declare(u, node.resolvedSym, u.p.inLoop > 0);
			if (full && u.pass == 1) nameLend(u, node.resolvedSym, d.initializer);
			if (u.pass == 1 && node.resolvedSym != null && peelConv(d.initializer) != null) {
				u.named.push(peelConv(d.initializer)!);
				u.namedSyms.push(node.resolvedSym);
			}
			if (u.pass == 2 && full) deps(u, node.resolvedSym, d.initializer);
			else if (u.pass == 2 && node.resolvedSym != null && d.initializer != null) joinRegionOf(u, node.resolvedSym, d.initializer);
		},
		NodeKind.DestructuringDecl => {
			const d = node.data as DestructuringDeclData;
			walk(u, d.destrInit);
			u.p.abstractTime += 1;
			u.p.site = node;
			bindPattern(u, d.destrPattern, d.destrInit, null);
		},
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			walk(u, d.left);
			walk(u, d.right);
			u.p.site = node;
			if (u.pass == 2 && isAssignOp(d.operator)) {
				if (full) assign(u, node, d);
				else reachAssign(u, d);
			}
		},
		NodeKind.UpdateExpr => {
			const d = node.data as UpdateExprData;
			walk(u, d.updateArg);
			if (full && u.pass == 2) mutateRoots(u, d.updateArg, node, "", VALUE_WRITE);
		},
		NodeKind.CallExpr => {
			const d = node.data as CallExprData;
			walk(u, d.callee);
			if (u.pass == 2 && isSpawnCall(node) && d.arguments.length > 0) u.thunks.push(thunkOf(d.arguments[0]));
			if (u.pass == 2 && u.tracksReach) {
				const called = peelConv(d.callee);
				if (called != null) u.runByCall.push(called);
				if (!keepsRoutine(u.ctx.dispatchRegistry, node)) {
					for (const a of d.arguments) { u.runByCall.push(peelConv(a)!); }
				}
			}
			for (const a of d.arguments) { walk(u, a); }
			u.p.site = node;
			if (full && u.pass == 1 && isSpawnCall(node) && d.arguments.length > 0) openLend(u, node, d.arguments[0]);
			if (full && u.pass == 1 && opensCallLend(u.ctx.dispatchRegistry, node)) openCallLend(u, node);
			else if (full && u.pass == 1 && node.kind == NodeKind.CallExpr) refuseGlobalCallLends(u, node);
			if (u.pass == 2 && !isSpawnCall(node)) callEffects(u, node);
			if (full && u.pass == 2 && isMessageSend(node)) refuseModuleArgs(u, node);
		},
		NodeKind.NewExpr => {
			const d = node.data as NewExprData;
			walk(u, d.newCallee);
			for (const a of d.newArguments) { walk(u, a); }
			u.p.site = node;
			if (u.pass == 2 && full) {
				const summary = newSummary(u.ctx.dispatchRegistry, node);
				for (const a of d.newArguments) { argEffect(u, a, null, false, summary); }
				if (summary.writes) noteCallWrite(u, node, d.newArguments, null, 0, false, summary.leavesRunning);
			}
			if (u.pass == 2 && u.tracksReach) tieNewInputs(u, node);
		},
		NodeKind.MoveExpr => {
			const d = node.data as MoveExprData;
			walk(u, d.moveArg);
			if (full && u.pass == 2) mutateRoots(u, d.moveArg, node);
		},
		NodeKind.ArrayLiteral => {
			const d = node.data as ArrayLiteralData;
			for (const e of d.elements) { walk(u, e); }
			if (full && u.pass == 2) {
				for (const e of d.elements) { handOff(u, e, currentScope(u)); }
			}
		},
		NodeKind.ObjectLiteral => {
			const d = node.data as ObjectLiteralData;
			for (const e of d.properties) { walk(u, e); }
			if (full && u.pass == 2) {
				for (const e of d.properties) { handOff(u, e, currentScope(u)); }
			}
		},
		NodeKind.BlockStmt => {
			openScope(u, node);
			walkStatements(u, (node.data as BlockStmtData).statements);
			u.scope.pop();
		},
		NodeKind.Program => {
			walkStatements(u, (node.data as ProgramData).programStmts);
		},
		NodeKind.WhileStmt => {
			const d = node.data as WhileStmtData;
			walkLoop(u, [d.whileCondition, d.whileBody]);
			walk(u, d.whileCondition);
		},
		NodeKind.DoWhileStmt => {
			const d = node.data as DoWhileStmtData;
			walkLoop(u, [d.doBody, d.doCondition]);
		},
		NodeKind.ForStmt => {
			const d = node.data as ForStmtData;
			openScope(u, node);
			walk(u, d.forInit);
			walkLoop(u, [d.forCondition, d.forBody, d.forUpdate]);
			u.scope.pop();
		},
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			walk(u, d.forOfIterable);
			u.p.site = node;
			openScope(u, node);
			for (let round = 0; round < 2; round += 1) {
				if (round == 1) u.p.inLoop += 1;
				u.p.abstractTime += 1;
				declare(u, node.resolvedSym, true);
				const binding = node.resolvedSym;
				if (u.pass == 2 && binding != null && carriesPointer(binding.symbolType)) {
					const sources: Symbol[] = [];
					itemSources(d.forOfIterable, sources);
					for (const s of sources) { ufConnect(u.p, binding, s); }
					markModuleSource(u, [binding], d.forOfIterable);
				}
				walk(u, d.forOfPattern);
				if (u.pass == 2 && d.forOfPattern != null) {
					const bound: Symbol[] = [];
					patternSyms(d.forOfPattern, bound);
					const sources: Symbol[] = [];
					itemSources(d.forOfIterable, sources);
					for (const b of bound) {
						if (!carriesPointer(b.symbolType)) continue;
						for (const s of sources) { ufConnect(u.p, b, s); }
					}
				}
				walk(u, d.forOfBody);
				if (round == 1) u.p.inLoop -= 1;
			}
			u.scope.pop();
		},
		NodeKind.ForInStmt => {
			const d = node.data as ForInStmtData;
			walk(u, d.forInObject);
			openScope(u, node);
			walkLoop(u, [d.forInBody]);
			u.scope.pop();
		},
		NodeKind.DeferStmt => {
			u.p.abstractTime -= 1;
			if (u.pass == 1) u.defers.push((node.data as DeferStmtData).deferExpr);
		},
		NodeKind.FunctionDecl | NodeKind.ArrowFunction | NodeKind.FunctionExpr => {
			u.p.abstractTime -= 1;
			u.p.site = node;
			if (full && u.pass == 1 && lendsCapturesToActors(u.ctx.dispatchRegistry, node)) openCaptureLend(u, node);
			if (full && u.pass == 2) recordClosure(u, node);
			if (u.pass == 2 && u.tracksReach && !isBoundHere(u, node)) tieCaptures(u, node, node, "is captured by the function made", u.runByCall.includes(node));
		},
		NodeKind.ClassDecl | NodeKind.MethodDecl | NodeKind.ConstructorDecl | NodeKind.TestDecl => {
			u.p.abstractTime -= 1;
		},
		NodeKind.AwaitExpr | NodeKind.YieldExpr => {
			if (u.pass == 1 && node.kind == NodeKind.AwaitExpr) markJoins(u, node);
			forEachChild(node, (child: Node): void => { walk(u, child); });
			if (u.pass == 1 && node.kind == NodeKind.AwaitExpr) {
				for (const op of joinedBy(node)) {
					u.joins.push(op);
					u.joinTimes.push(u.p.abstractTime);
				}
			}
			if (u.pass == 1) endLends(u, node);
			u.p.abstractTime += 1;
			if (u.pass == 2) {
				u.suspends.push(u.p.abstractTime);
				u.suspendSites.push(node);
			}
		},
		_ => { forEachChild(node, (child: Node): void => { walk(u, child); }); },
	};
}

function bindPattern(u: BorrowUnit, pattern: Node | null, source: Node, fallback: Node | null): void {
	if (pattern == null) return;
	walk(u, fallback);
	match (pattern.kind) {
		NodeKind.Identifier => {
			const sym = pattern.resolvedSym;
			declare(u, sym, u.p.inLoop > 0);
			if (u.pass != 2 || sym == null) return;
			joinRegionOf(u, sym, source);
			if (fallback != null) joinRegionOf(u, sym, fallback);
			if (!isBorrower(u, sym)) return;
			borrowFrom(u, sym, source);
			if (fallback != null) borrowFrom(u, sym, fallback);
		},
		NodeKind.SpreadExpr => { bindPattern(u, (pattern.data as SpreadExprData).spreadArg, source, fallback); },
		NodeKind.ObjectPattern => {
			for (const prop of (pattern.data as ObjectPatternData).patternProps) {
				if (prop.kind != NodeKind.ObjectPatternProp) {
					bindPattern(u, prop, source, null);
					continue;
				}
				const pd = prop.data as ObjectPatternPropData;
				const read = createNodeAt(NodeKind.MemberExpr, { object: source, property: pd.propKey, isOptional: false } as MemberExprData, prop.location);
				read.nodeType = pd.propAlias.nodeType;
				bindPattern(u, pd.propAlias, read, pd.propDefault);
			}
		},
		NodeKind.ArrayPattern => {
			const d = pattern.data as ArrayPatternData;
			for (let i = 0; i < d.patternElements.length; i += 1) {
				const e = d.patternElements[i];
				if (e.kind == NodeKind.SpreadExpr) {
					bindPattern(u, e, source, null);
					continue;
				}
				const read = createNodeAt(NodeKind.ArrayAccess, { array: source, index: e } as ArrayAccessData, e.location);
				read.nodeType = e.nodeType;
				bindPattern(u, e, read, i < d.patternDefaults.length ? d.patternDefaults[i] : null);
			}
		},
		_ => {},
	};
}

function peelConv(node: Node | null): Node | null {
	let n = node;
	while (n != null && (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv)) n = (n.data as HiddenStdConvData).convExpr;
	return n;
}

function walkStatements(u: BorrowUnit, statements: Node[]): void {
	for (const s of statements) {
		if (u.pass == 1) findJoin(u, s);
		walk(u, s);
	}
}

function innerParams(node: Node | null, out: Symbol[]): void {
	if (node == null) return;
	if (node.paramSyms != null) {
		for (const s of node.paramSyms) { out.push(s); }
	}
	forEachChild(node, (child: Node): void => { innerParams(child, out); });
}

function lendable(sym: Symbol): boolean {
	if (sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Parameter) return false;
	return lendableType(sym.symbolType);
}

function lendableType(t: Type | null): boolean {
	return !isLockedRef(t) && !isAtomicRef(t);
}

function countedOnEachThread(t: Type | null): boolean {
	const bare = withoutReadonlyView(t);
	return typeCarriesRef(bare) && lendableType(bare) && !isActorRef(bare);
}

function lentRoots(p: Partitions | null, node: Node | null, inner: Symbol[], out: Symbol[], via: Symbol[]): void {
	if (node == null || node.kind == NodeKind.MoveExpr) return;
	const sym = node.kind == NodeKind.Identifier ? node.resolvedSym : null;
	if (sym != null && lendable(sym) && !out.includes(sym) && !inner.includes(sym)
		&& ((p != null && variableId(p, sym) >= 0) || !hasFlag(sym, SymbolFlag.Global))) out.push(sym);
	const bound = boundRoutine(sym);
	if (bound != null && !via.includes(sym!)) {
		via.push(sym!);
		innerParams(bound, inner);
		lentRoots(p, bound, inner, out, via);
	}
	forEachChild(node, (child: Node): void => { lentRoots(p, child, inner, out, via); });
}

function joinedBy(node: Node): Node[] {
	const out: Node[] = [];
	const arg = peelConv((node.data as AwaitExprData).awaitArg);
	if (arg == null) return out;
	out.push(arg);
	const kind = arg.kind == NodeKind.CallExpr && arg.resolvedSym != null ? arg.resolvedSym.builtinKind : BuiltinKind.None;
	if (kind != BuiltinKind.PromiseAll && kind != BuiltinKind.PromiseAllSettled) return out;
	const args = (arg.data as CallExprData).arguments;
	const list = args.length > 0 ? peelConv(args[0]) : null;
	if (list == null || list.kind != NodeKind.ArrayLiteral) return out;
	for (const e of (list.data as ArrayLiteralData).elements) {
		const p = peelConv(e);
		if (p != null) out.push(p);
	}
	return out;
}

function joinOf(node: Node | null, handle: Symbol): Node | null {
	if (node == null) return null;
	match (node.kind) {
		NodeKind.AwaitExpr => {
			for (const op of joinedBy(node)) {
				if (op.kind == NodeKind.Identifier && op.resolvedSym == handle) return node;
			}
		},
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			if (d.operator == "&&" || d.operator == "||" || d.operator == "??") return joinOf(d.left, handle);
		},
		NodeKind.MemberExpr => { if ((node.data as MemberExprData).isOptional) return null; },
		NodeKind.ExprStmt | NodeKind.ReturnStmt | NodeKind.VariableDecl | NodeKind.UnaryExpr | NodeKind.CallExpr | NodeKind.NewExpr
			| NodeKind.ArrayAccess | NodeKind.ArrayLiteral | NodeKind.ObjectLiteral | NodeKind.TypeAssertion
			| NodeKind.HiddenStdConv | NodeKind.HiddenSubConv | NodeKind.HiddenDeref | NodeKind.SpreadExpr => {},
		_ => { return null; },
	};
	let found: Node | null = null;
	forEachChild(node, (child: Node): void => { if (found == null) found = joinOf(child, handle); });
	return found;
}

function findJoin(u: BorrowUnit, stmt: Node): void {
	for (const l of u.lends) {
		if (l.handle != null && l.closer == null && l.scope.length == u.scope.length && encloses(l.scope, u.scope)) l.closer = joinOf(stmt, l.handle);
	}
}

function racedBy(node: Node): Node[] {
	const out: Node[] = [];
	const arg = peelConv((node.data as AwaitExprData).awaitArg);
	if (arg == null || arg.kind != NodeKind.CallExpr || arg.resolvedSym == null || arg.resolvedSym.builtinKind != BuiltinKind.PromiseRace) return out;
	const args = (arg.data as CallExprData).arguments;
	const list = args.length > 0 ? peelConv(args[0]) : null;
	if (list == null || list.kind != NodeKind.ArrayLiteral) return out;
	for (const e of (list.data as ArrayLiteralData).elements) {
		const p = peelConv(e);
		if (p != null) out.push(p);
	}
	return out;
}

function markJoins(u: BorrowUnit, node: Node): void {
	for (const op of racedBy(node)) {
		if (opensCallLend(u.ctx.dispatchRegistry, op)) u.raceSites.push(op);
	}
	for (const op of joinedBy(node)) {
		if (isSpawnCall(op) || opensCallLend(u.ctx.dispatchRegistry, op)) {
			u.closerSites.push(op);
			u.closerAwaits.push(node);
		}
	}
}

function endLends(u: BorrowUnit, node: Node): void {
	for (const l of u.lends) {
		if (l.closer == node) l.end = u.p.abstractTime;
	}
}

function reopenLend(u: BorrowUnit, site: Node): boolean {
	for (const l of u.lends) {
		if (l.site != site) continue;
		if (l.closer != null) {
			l.start = u.p.abstractTime + 1;
			l.end = -1;
		}
		return true;
	}
	return false;
}

function pushLend(u: BorrowUnit, site: Node, roots: Symbol[], bounds: Symbol[], tasks: Node[], callee: string): void {
	for (const r of roots) { registerVariable(u.p, r, true, 0); }
	const at = u.closerSites.indexOf(site);
	const closer = at >= 0 ? u.closerAwaits[at] : null;
	u.lends.push({ site, handle: null, roots, start: u.p.abstractTime + 1, end: -1, closer, scope: closer != null ? currentScope(u) : [], bounds, tasks, callee });
}

function openLend(u: BorrowUnit, site: Node, thunk: Node): void {
	if (reopenLend(u, site)) return;
	const inner: Symbol[] = [];
	innerParams(thunk, inner);
	const roots: Symbol[] = [];
	const reached: Symbol[] = [];
	lentRoots(u.p, thunk, inner, roots, reached);
	const bounds = reached.filter((b: Symbol): boolean => !containsNode(thunk, boundRoutine(b)!));
	pushLend(u, site, roots, bounds, roots.map((r: Symbol): Node => site), "");
}

function openCallLend(u: BorrowUnit, site: Node): void {
	if (reopenLend(u, site)) return;
	const found: Symbol[] = [];
	const tasks: Node[] = [];
	callLentRoots(u.ctx.dispatchRegistry, site, found, tasks);
	const roots: Symbol[] = [];
	const kept: Node[] = [];
	for (let i = 0; i < found.length; i += 1) {
		if (variableId(u.p, found[i]) < 0 && hasFlag(found[i], SymbolFlag.Global)) {
			refuseModuleCallLend(u, site, found[i], tasks[i]);
			continue;
		}
		roots.push(found[i]);
		kept.push(tasks[i]);
	}
	pushLend(u, site, roots, [], kept, calleeName(site));
}

function refuseModuleCallLend(u: BorrowUnit, site: Node, sym: Symbol, task: Node): void {
	if (isMessageSend(task)) return;
	const held = moduleStateCause(effectWalk(u.ctx), sym, site);
	if (held == null) return;
	addError(u.ctx, `'${sym.name}' is lent to the spawn at ${task.location.line}:${task.location.column}, which the call of '${calleeName(site)}' at ${site.location.line}:${site.location.column} starts, but it ${held.text}${MODULE_LEND_RULE}`, site.location.line, site.location.column);
}

function onlyActorCaptureLends(pending: PendingLend[]): boolean {
	return pending.length > 0 && pending.every((l: PendingLend): boolean => l.input == CAPTURE_INPUT && isMessageSend(l.task));
}

function lendsCapturesToActors(dispatchRegistry: DispatchRegistry, node: Node): boolean {
	return (node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr) && onlyActorCaptureLends(pendingLends(dispatchRegistry, node));
}

function openCaptureLend(u: BorrowUnit, fn: Node): void {
	if (reopenLend(u, fn)) return;
	const pending = pendingLends(u.ctx.dispatchRegistry, fn);
	pushLend(u, fn, pending.map((l: PendingLend): Symbol => l.capture!), [], pending.map((l: PendingLend): Node => l.task), "");
}

const MODULE_LEND_RULE = "; module state crosses threads only as a const value, a Locked<T> or an Arc<T>, because any code that runs meanwhile can change it while the other thread reads it, so pass a value built here, such as a spread of value-only elements; a call on module state returns a value that may still alias it";

function refuseModuleArgs(u: BorrowUnit, call: Node): void {
	const recv = receiverOf(call);
	const args = (call.data as CallExprData).arguments;
	for (const a of args) {
		if (recv != null && a == recv) continue;
		const c = moduleSourceOfValue(u, a);
		if (c == null) continue;
		addError(u.ctx, `the actor call of '${calleeName(call)}' lends a value that ${c.text}${MODULE_LEND_RULE}`, a.location.line, a.location.column);
		return;
	}
}

function refuseModuleStore(u: BorrowUnit, left: Node, value: Node): void {
	if (u.actorCtor == "" || left.kind != NodeKind.MemberExpr) return;
	const roots: Symbol[] = [];
	rootsOf((left.data as MemberExprData).object, roots);
	if (roots.length != 1 || roots[0].name != "this") return;
	const c = moduleSourceOfValue(u, value);
	if (c == null) return;
	addError(u.ctx, `actor '${u.actorCtor}' keeps '${(left.data as MemberExprData).property}' on whichever thread takes its message, but the value stored there ${c.text}${MODULE_LEND_RULE}`, value.location.line, value.location.column);
}

function calleeName(call: Node): string {
	const callee = peelConv((call.data as CallExprData).callee);
	if (callee != null && callee.kind == NodeKind.MemberExpr) return (callee.data as MemberExprData).property;
	return call.resolvedSym != null ? call.resolvedSym.name : "function value";
}

function nameLend(u: BorrowUnit, sym: Symbol | null, init: Node | null): void {
	const site = peelConv(init);
	if (sym == null || site == null) return;
	for (const l of u.lends) {
		if (l.site == site && l.handle == null) {
			l.handle = sym;
			l.scope = currentScope(u);
		}
	}
}

function lendMutation(g: MutationInfo, l: Lend): int32 {
	if ((g.flags & SF_IS_MUTATED) == 0) return -1;
	for (let i = 0; i < g.mutations.length; i += 1) {
		const m = g.mutations[i];
		if (m < l.start || m > l.end) continue;
		const keep = g.keeps[i];
		if (!(keep.length == 1 && keep[0] == -1) && encloses(keep, l.scope)) continue;
		return i;
	}
	return -1;
}

function refuseUnjoinedActorLend(u: BorrowUnit, l: Lend): void {
	if (l.closer != null || l.roots.length == 0 || !isMessageSend(l.site) || u.raceSites.includes(l.site)) return;
	addError(u.ctx, `'${l.roots[0].name}' is lent to the actor call of '${calleeName(l.site)}' at ${l.site.location.line}:${l.site.location.column} until its reply is awaited, but this scope does not await that reply on every path before it leaves; await the call where it is written, or bind it with const and await it in this scope`, l.site.location.line, l.site.location.column);
}

function checkLends(u: BorrowUnit, unitEnd: string): void {
	for (const l of u.lends) {
		refuseUnjoinedActorLend(u, l);
		const until = l.closer != null ? `its await at ${l.closer.location.line}:${l.closer.location.column}` : unitEnd;
		for (let ri = 0; ri < l.roots.length; ri += 1) {
			const r = l.roots[ri];
			const task = l.tasks[ri];
			const actor = isMessageSend(task);
			const via = l.callee != "" && task != l.site ? `, which the call of '${l.callee}' at ${l.site.location.line}:${l.site.location.column} starts` : "";
			const spawnAt = `${actor ? "actor call of '" + calleeName(task) + "'" : "spawn"} at ${task.location.line}:${task.location.column}${via}`;
			const reader = actor ? "the actor" : "the task";
			const id = variableId(u.p, r);
			const held = actor ? null : moduleStateCause(effectWalk(u.ctx), r, l.site);
			if (held != null && l.callee != "") {
				addError(u.ctx, `'${r.name}' is lent to the ${spawnAt}, but it ${held.text}${MODULE_LEND_RULE}`, l.site.location.line, l.site.location.column);
				break;
			}
			if (id < 0) continue;
			const root = ufRoot(u.p, id);
			const reached = actor || held != null ? null : moduleSourceIn(u, id, l.end < 0 ? MAX_TIME : l.end, l.site);
			if (reached != null) {
				addError(u.ctx, `'${r.name}' is lent to the ${spawnAt}, but it holds a value that ${reached.text}${MODULE_LEND_RULE}`, l.site.location.line, l.site.location.column);
				break;
			}
			const w = callWriteIn(u, l, root);
			if (w != null) {
				const at = `${w.site.location.line}:${w.site.location.column}`;
				const why = w.kept
					? `the function ${isRoutineValue(w.site) ? "made" : "handed over"} at ${at} can still run and change it while ${reader} reads it; hand that function over after the await, or give ${reader} its own copy`
					: w.until == MAX_TIME
						? `the call at ${at} leaves code running that can change it while ${reader} reads it; give ${reader} its own copy, or declare the parameter that receives it Readonly<...> if the callee only reads it`
						: w.time < l.start
							? `the call at ${at} can still be running and change it while ${reader} reads it; await that call before the lend, or declare the parameter that receives it Readonly<...> if the callee only reads it`
							: `the call at ${at} can change it while ${reader} reads it; make the call after the await, or declare the parameter that receives it Readonly<...> if the callee only reads it`;
				addError(u.ctx, `'${r.name}' is lent to the ${spawnAt} until ${until}, and ${why}`, l.site.location.line, l.site.location.column);
				break;
			}
			if (u.p.vars[root].con.kind != CK_ROOT_OF) continue;
			const g = u.p.graphs[u.p.vars[root].con.target];
			const i = lendMutation(g, l);
			if (i < 0) continue;
			const site = g.sites[i];
			const change = site != null ? `the change at ${site.location.line}:${site.location.column}` : "a change";
			addError(u.ctx, `'${r.name}' is lent to the ${spawnAt} until ${until}, and ${change} changes it while ${reader} reads it; make the change after the await, or give ${reader} its own copy`, l.site.location.line, l.site.location.column);
			break;
		}
	}
}

function callWriteIn(u: BorrowUnit, l: Lend, root: int32): CallWrite | null {
	for (const w of u.callWrites) {
		if (w.until < l.start || w.time > l.end || w.site == l.site) continue;
		for (const s of w.roots) {
			const id = variableId(u.p, s);
			if (id >= 0 && ufRoot(u.p, id) == root) return w;
		}
	}
	return null;
}

function collectLeavers(node: Node | null, out: Node[]): void {
	if (node == null) return;
	forEachChild(node, (child: Node): void => {
		if (leavesItsMaker(node, child)) {
			const made = madeRoutine(peelConv(child));
			if (made != null) out.push(made);
		}
		if (!isScopeBoundary(child)) collectLeavers(child, out);
	});
}

interface UnitScan {
	pointers: Symbol[];
	view: boolean;
	spawn: boolean;
	clear: TypeVisitSet;
	module: boolean;
}

function scanUnitBody(dispatchRegistry: DispatchRegistry, node: Node | null, scan: UnitScan): void {
	if (node == null) return;
	if (lendsCapturesToActors(dispatchRegistry, node)) scan.spawn = true;
	if (node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr
		|| node.kind == NodeKind.ClassDecl || node.kind == NodeKind.MethodDecl || node.kind == NodeKind.ConstructorDecl) return;
	if (!scan.spawn && (isSpawnCall(node) || (node.kind == NodeKind.CallExpr && isMessageSend(node)))) scan.spawn = true;
	if (node.kind == NodeKind.CallExpr && (lendsPastCall(dispatchRegistry, node, scan.module) || isActorLend(dispatchRegistry, node))) {
		node.flags = node.flags.incl(NodeFlag.LendsPastCall);
		scan.spawn = true;
	} else if (!scan.spawn && node.kind == NodeKind.CallExpr && lendsGlobal(dispatchRegistry, node)) scan.spawn = true;
	if (!scan.view && node.resolvedSym != null && (node.kind == NodeKind.VariableDecl || node.kind == NodeKind.ForOfStmt)
		&& holdsViewSkippingClear(node.resolvedSym.symbolType, scan.clear)) scan.view = true;
	if (!scan.view && node.kind == NodeKind.DestructuringDecl && bindsView((node.data as DestructuringDeclData).destrPattern, scan.clear)) scan.view = true;
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null && takesAddress((node.data as VariableDeclData).initializer)) {
		scan.pointers.push(node.resolvedSym);
	}
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.operator == "=" && d.left.kind == NodeKind.Identifier && d.left.resolvedSym != null && takesAddress(d.right)) {
			scan.pointers.push(d.left.resolvedSym);
		}
	}
	forEachChild(node, (child: Node): void => { scanUnitBody(dispatchRegistry, child, scan); });
}

function bindsView(pattern: Node, clear: TypeVisitSet): boolean {
	if (pattern.kind == NodeKind.Identifier) return pattern.resolvedSym != null && holdsViewSkippingClear(pattern.resolvedSym.symbolType, clear);
	let found = false;
	forEachChild(pattern, (child: Node): void => { if (!found && bindsView(child, clear)) found = true; });
	return found;
}

function encloses(outer: int32[], inner: int32[]): boolean {
	if (outer.length > inner.length) return false;
	for (let i = 0; i < outer.length; i += 1) {
		if (outer[i] != inner[i]) return false;
	}
	return true;
}

function runPass(u: BorrowUnit, body: Node, pass: int32): void {
	u.pass = pass;
	u.p.abstractTime = 0;
	u.scope = [];
	walk(u, body);
	const defers: Node[] = [];
	for (const d of u.defers) { defers.push(d); }
	for (let i = defers.length - 1; i >= 0; i -= 1) { walk(u, defers[i]); }
}

function newUnit(ctx: CheckerContext, pointers: Symbol[], worker: boolean): BorrowUnit {
	return {
		p: createPartitions(), pass: 1, scope: [], defers: [], ctx, pointers, blocks: [], captured: [], routines: [], suspends: [], suspendSites: [], escaped: [],
		lends: [], closerSites: [], closerAwaits: [], raceSites: [], thunks: [], writers: [], callWrites: [], joins: [], joinTimes: [], named: [], namedSyms: [],
		closures: [], closureWrites: [], leavers: [], worker, actorCtor: "", tracksReach: false, reachFor: null, relays: [], runByCall: [],
	};
}

function routineBodies(node: Node | null, out: Node[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr) {
		const body = routineBody(node);
		if (body != null && !out.includes(body)) out.push(body);
	}
	forEachChild(node, (child: Node): void => { routineBodies(child, out); });
}

function containsNode(root: Node | null, target: Node): boolean {
	if (root == null) return false;
	if (root == target) return true;
	let found = false;
	forEachChild(root, (child: Node): void => { if (!found && containsNode(child, target)) found = true; });
	return found;
}

function writeSite(u: BorrowUnit, id: int32): Node | null {
	const root = ufRoot(u.p, id);
	if (u.p.vars[root].con.kind == CK_ROOT_OF) {
		const g = u.p.graphs[u.p.vars[root].con.target];
		for (let i = 0; i < g.mutations.length; i += 1) {
			if (g.keeps[i].length == 1 && g.keeps[i][0] == -1) return g.sites[i];
		}
	}
	for (const w of u.callWrites) {
		for (const s of w.roots) {
			const sid = variableId(u.p, s);
			if (sid >= 0 && ufRoot(u.p, sid) == root) return w.site;
		}
	}
	return null;
}

function refuseWorkerWrites(parent: BorrowUnit, l: Lend): void {
	const bodies: Node[] = [];
	const own: Symbol[] = [];
	for (const b of l.bounds) {
		const routine = boundRoutine(b);
		routineBodies(routine, bodies);
		innerParams(routine, own);
	}
	const pointers: Symbol[] = [];
	const scan: UnitScan = { pointers, view: true, spawn: true, clear: new TypeVisitSet(), module: false };
	for (const b of bodies) { scanUnitBody(parent.ctx.dispatchRegistry, b, scan); }
	const u = newUnit(parent.ctx, pointers, true);
	for (let pass = 1; pass <= 2; pass += 1) {
		for (const b of bodies) { runPass(u, b, pass); }
	}
	const named: int32[] = [];
	for (let id = 0; id < u.p.vars.length; id += 1) {
		const v = u.p.vars[id];
		if (!v.external || own.includes(v.sym) || !lendable(v.sym) || !carriesPointer(v.sym.symbolType)) continue;
		const root = ufRoot(u.p, id);
		if (named.includes(root)) continue;
		const site = writeSite(u, id);
		if (site == null) continue;
		named.push(root);
		let found: Symbol | null = null;
		for (let i = l.bounds.length - 1; i >= 0; i -= 1) { if (containsNode(boundRoutine(l.bounds[i]), site)) found = l.bounds[i]; }
		if (found == null) throw new Error(`internal: the write to '${v.sym.name}' at ${site.location.line}:${site.location.column} lies in no closure bound by the spawn at ${l.site.location.line}:${l.site.location.column}`);
		const bound = aliasTarget(found)!;
		addError(parent.ctx, `cannot write through Readonly<${typeDisplayName(v.sym.symbolType)}> — a read-only view never converts back to the mutable type (PARALOCK E24)\n'${v.sym.name}' is captured by '${bound.name}', bound at ${bound.location.line}:${bound.location.column}, which the spawn at ${l.site.location.line}:${l.site.location.column} runs on another thread; the write is here`,
			site.location.line, site.location.column);
	}
}

function lentInputName(decl: Node, l: PendingLend): string {
	if (l.input == THIS_INPUT) return "'this'";
	if (l.input == CAPTURE_INPUT) return `the captured '${l.capture!.name}'`;
	const params = decl.paramSyms ?? [];
	return l.input < params.length ? `its parameter '${params[l.input].name}'` : "a parameter";
}

function refuseLendingValue(ctx: CheckerContext, site: Node, what: string, decl: Node, pending: PendingLend[]): void {
	const l = pending[0];
	addError(ctx, `${what}: the spawn at ${l.task.location.line}:${l.task.location.column} that it starts reads ${lentInputName(decl, l)} after the call returns, and a call through a function value cannot hold what the caller lends it until its promise is awaited; call the routine by name and await it, or let the task capture only copies, moved values, Arc<T> or Locked<T>`,
		site.location.line, site.location.column);
}

function isPromiseJoin(node: Node | null): boolean {
	if (node == null || node.kind != NodeKind.CallExpr || node.resolvedSym == null) return false;
	return node.resolvedSym.builtinKind == BuiltinKind.PromiseAll || node.resolvedSym.builtinKind == BuiltinKind.PromiseAllSettled || node.resolvedSym.builtinKind == BuiltinKind.PromiseRace;
}

function heldWhere(up: Node[], call: Node): boolean {
	const n = up.length;
	const p = up[n - 1];
	if (p.kind == NodeKind.VariableDecl || p.kind == NodeKind.AwaitExpr) return true;
	if (p.kind == NodeKind.BinaryExpr) {
		const d = p.data as BinaryExprData;
		const target = peelConv(d.left);
		return d.operator == "=" && peelConv(d.right) == call && target != null && target.kind == NodeKind.Identifier && n >= 2 && up[n - 2].kind == NodeKind.ExprStmt;
	}
	if (p.kind != NodeKind.ArrayLiteral || n < 4 || !isPromiseJoin(up[n - 2]) || up[n - 3].kind != NodeKind.AwaitExpr) return false;
	const top = up[n - 4].kind;
	return top == NodeKind.VariableDecl || top == NodeKind.ExprStmt || top == NodeKind.ReturnStmt;
}

function escapeReported(up: Node[], call: Node): boolean {
	const p = up[up.length - 1];
	return match (p.kind) {
		NodeKind.ReturnStmt | NodeKind.ObjectLiteral | NodeKind.NewExpr | NodeKind.ThrowStmt | NodeKind.YieldExpr => true,
		NodeKind.BinaryExpr => {
			const d = p.data as BinaryExprData;
			const target = peelConv(d.left);
			return isAssignOp(d.operator) && (target == null || target.kind != NodeKind.Identifier);
		},
		NodeKind.CallExpr => {
			if (isPromiseJoin(p) || receiverOf(p) != null) return false;
			const args = (p.data as CallExprData).arguments;
			const callee = peelConv((p.data as CallExprData).callee);
			const at = args.indexOf(call);
			const formal = at >= 0 && callee != null ? formalAt(callee.nodeType, at as int32) : null;
			return formal == null || !isReadonlyView(formal);
		},
		_ => false,
	};
}

function refuseLeavingLends(ctx: CheckerContext, node: Node | null, up: Node[]): void {
	if (node == null || node.kind == NodeKind.ImportDecl || node.kind == NodeKind.ExportDecl) return;
	const parent = up.length > 0 ? up[up.length - 1] : null;
	const asCallee = parent != null && parent.kind == NodeKind.CallExpr && peelConv((parent.data as CallExprData).callee) == node;
	if (node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr) {
		const pending = asCallee ? [] : pendingLends(ctx.dispatchRegistry, node);
		if (pending.length > 0 && !onlyActorCaptureLends(pending)) refuseLendingValue(ctx, node, "this async function value cannot be made", node, pending);
		return;
	}
	if (isScopeBoundary(node)) return;
	if ((node.kind == NodeKind.Identifier || node.kind == NodeKind.MemberExpr) && !asCallee && node.resolvedSym != null) {
		const sym = node.resolvedSym;
		const pending = pendingOfRoutine(ctx.dispatchRegistry, sym);
		if (pending.length > 0) refuseLendingValue(ctx, node, `'${sym.name}' cannot become a function value`, sym.declNode!, pending);
	}
	if (node.kind == NodeKind.CallExpr && node.flags.has(NodeFlag.LendsPastCall) && parent != null) {
		const roots: Symbol[] = [];
		const tasks: Node[] = [];
		callLentRoots(ctx.dispatchRegistry, node, roots, tasks);
		const lent = roots.length > 0 ? `'${roots[0].name}'` : "what it is passed";
		const spawnAt = tasks.length > 0 ? `${tasks[0].location.line}:${tasks[0].location.column}` : "?";
		const toActor = isMessageSend(node);
		if (parent.kind == NodeKind.ExprStmt) {
			if (!toActor) addError(ctx, `the promise of '${calleeName(node)}' is discarded, but the spawn at ${spawnAt} that the call starts still reads ${lent} after the call returns, so the promise has to be awaited before this scope changes or leaves it; bind it and await it`, node.location.line, node.location.column);
		} else if (!heldWhere(up, node) && !escapeReported(up, node)) {
			const reader = toActor ? `the actor it calls reads ${lent} until its reply` : `the spawn at ${spawnAt} that the call starts reads ${lent}`;
			addError(ctx, `the promise of '${calleeName(node)}' is kept where this scope's exit cannot join it, while ${reader}; bind it to a local with const or let, or await it where it is written`, node.location.line, node.location.column);
		}
	}
	const transparent = node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv;
	if (!transparent) up.push(node);
	forEachChild(node, (child: Node): void => { refuseLeavingLends(ctx, child, up); });
	if (!transparent) up.pop();
}

function checkUnit(ctx: CheckerContext, body: Node | null, routine: Node | null = null, name: string = "", actorCtor: string = ""): void {
	if (body == null) return;
	const scan: UnitScan = { pointers: [], view: false, spawn: false, clear: new TypeVisitSet(), module: body.kind == NodeKind.Program };
	scanUnitBody(ctx.dispatchRegistry, body, scan);
	refuseLeavingLends(ctx, body, []);
	if (scan.spawn) refuseBorrowingHandleEscapes(ctx, body);
	const viewChannel = viewStructResult(routine) != null || hasViewRefParam(routine);
	if ((body.kind != NodeKind.BlockStmt && body.kind != NodeKind.Program) || (scan.pointers.length == 0 && !scan.view && !scan.spawn && !viewChannel && actorCtor == "")) {
		refuseViewStructReturns(ctx, null, routine, name, body);
		return;
	}
	const u = newUnit(ctx, scan.pointers, false);
	u.actorCtor = actorCtor;
	u.tracksReach = scan.spawn || actorCtor != "";
	collectLeavers(body, u.leavers);
	runPass(u, body, 1);
	for (const l of u.lends) {
		if (l.end < 0) l.end = u.p.abstractTime;
	}
	runPass(u, body, 2);
	checkLends(u, body.kind == NodeKind.Program ? "the end of the module" : "the end of the function");
	for (const l of u.lends) { refuseWorkerWrites(u, l); }
	for (const v of u.p.vars) {
		if (v.external || !isBorrower(u, v.sym)) continue;
		for (let bi = 0; bi < v.borrowsFrom.length; bi += 1) {
			const b = v.borrowsFrom[bi];
			const src = u.p.vars[b];
			const sid = ufRoot(u.p, b);
			if (u.p.vars[sid].con.kind == CK_ROOT_OF) {
				const g = u.p.graphs[u.p.vars[sid].con.target];
				const at = firstMutationIn(g, v, src.sym, v.borrowHandles[bi]);
				if (at >= 0) {
					const site = g.sites[at];
					const where = site != null ? ` at ${site.location.line}:${site.location.column}` : "";
					const message = isViewType(v.sym.symbolType)
						? `cannot borrow '${v.sym.name}': what it borrows from ('${src.sym.name}') is potentially changed${where} while '${v.sym.name}' is in use; take the view after the change, or copy what it reads`
						: `pointer '${v.sym.name}' addresses storage of '${src.sym.name}', which is potentially changed${where} while '${v.sym.name}' is in use; take the address after the change`;
					addError(ctx, message, v.sym.location.line, v.sym.location.column);
					break;
				}
			}
			if (!src.external && !encloses(src.scopePath, v.scopePath)) {
				addError(ctx, `'${v.sym.name}' borrows from '${src.sym.name}', which does not live long enough`, v.sym.location.line, v.sym.location.column);
				break;
			}
			if (isViewType(v.sym.symbolType) && sharedSource(u, src, v.borrowHandles[bi]) && suspendsWhileUsed(u, v, ctx, src)) break;
			const alias = aliasedChange(u, v, src, v.borrowHandles[bi]);
			if (alias.length == 2) {
				const g = u.p.graphs[alias[0]];
				const site = g.sites[alias[1]];
				const where = site != null ? ` at ${site.location.line}:${site.location.column}` : "";
				addError(ctx, `cannot borrow '${v.sym.name}': what it borrows from ('${src.sym.name}') may be the same array as '${g.roots[alias[1]].name}', which is changed${where} while '${v.sym.name}' is in use (a caller can pass one array for both); take the view after the change, or copy what it reads`, v.sym.location.line, v.sym.location.column);
				break;
			}
		}
	}
	refuseViewStructReturns(ctx, u, routine, name, body);
}

function assignPattern(u: BorrowUnit, target: Node | null, src: Node | null): void {
	if (target == null || src == null) return;
	match (target.kind) {
		NodeKind.ArrayLiteral => {
			const els = (target.data as ArrayLiteralData).elements;
			const given = src.kind == NodeKind.ArrayLiteral ? (src.data as ArrayLiteralData).elements : null;
			for (let i = 0; i < els.length; i += 1) {
				assignPattern(u, els[i], given != null && given.length == els.length && els[i].kind != NodeKind.SpreadExpr ? given[i] : src);
			}
		},
		NodeKind.ObjectLiteral => {
			for (const prop of (target.data as ObjectLiteralData).properties) { assignPattern(u, prop, src); }
		},
		NodeKind.SpreadExpr => { assignPattern(u, (target.data as SpreadExprData).spreadArg, src); },
		NodeKind.BinaryExpr => {
			const d = target.data as BinaryExprData;
			assignPattern(u, d.left, src);
			assignPattern(u, d.left, d.right);
		},
		_ => {
			const roots: Symbol[] = [];
			rootsOf(target, roots);
			if (roots.length == 1 && isViewType(target.nodeType) && isBorrower(u, roots[0])) borrowFrom(u, roots[0], src);
		},
	};
}

function refuseViewWriteThroughRefParam(u: BorrowUnit, d: BinaryExprData): void {
	if (d.operator == "=" && isNullArm(d.right)) return;
	refuseViewTargetThroughRefParam(u, d.left);
}

function refuseViewTargetThroughRefParam(u: BorrowUnit, target: Node | null): boolean {
	if (target == null) return false;
	if (target.kind == NodeKind.ArrayLiteral || target.kind == NodeKind.ObjectLiteral) {
		const parts = target.kind == NodeKind.ArrayLiteral ? (target.data as ArrayLiteralData).elements : (target.data as ObjectLiteralData).properties;
		for (const part of parts) {
			if (refuseViewTargetThroughRefParam(u, part)) return true;
		}
		return false;
	}
	if (target.kind == NodeKind.SpreadExpr) return refuseViewTargetThroughRefParam(u, (target.data as SpreadExprData).spreadArg);
	if (target.kind == NodeKind.BinaryExpr) return refuseViewTargetThroughRefParam(u, (target.data as BinaryExprData).left);
	const written = target.nodeType != null && target.nodeType.kind == TypeKind.Var ? target.nodeType.typeReturn : target.nodeType;
	if (!isViewType(written)) return false;
	const roots: Symbol[] = [];
	rootsOf(target, roots);
	for (const r of roots) {
		const t = r.symbolType;
		if (r.symbolKind != SymbolKind.Parameter || t == null || t.kind != TypeKind.Var) continue;
		addError(u.ctx, `'${r.name}' is a ref or out parameter, so a view cannot be written through it: its caller cannot see what the view borrows from — return the view, or write the offsets it is built from`, target.location.line, target.location.column);
		return true;
	}
	return false;
}

function refuseViewRefParamAddress(u: BorrowUnit, node: Node): void {
	const taken = (node.data as TypeAssertionData).asExpr;
	const held = taken.nodeType != null && taken.nodeType.kind == TypeKind.Var ? taken.nodeType.typeReturn : taken.nodeType;
	if (!isViewType(held)) return;
	const roots: Symbol[] = [];
	rootsOf(taken, roots);
	for (const r of roots) {
		const t = r.symbolType;
		if (r.symbolKind != SymbolKind.Parameter || t == null || t.kind != TypeKind.Var) continue;
		addError(u.ctx, `'${r.name}' is a ref or out parameter that holds a view, so its address cannot be taken: a write through the pointer would hide the view from its caller`, node.location.line, node.location.column);
		return;
	}
}

function hasViewRefParam(routine: Node | null): boolean {
	if (routine == null || routine.paramSyms == null) return false;
	for (const p of routine.paramSyms) {
		const t = p.symbolType;
		if (t != null && t.kind == TypeKind.Var && isViewType(t.typeReturn)) return true;
	}
	return false;
}

function refuseInferredViewResult(ctx: CheckerContext, routine: Node, declared: string): void {
	if (declared != "") return;
	const sig = routine.nodeType;
	if (sig == null || sig.kind != TypeKind.Function || sig.typeReturn == null) return;
	const view = nestedViewType(sig.typeReturn);
	if (view == null) return;
	addError(ctx, `a return value of type ${typeDisplayName(sig.typeReturn)} cannot hold ${nestedViewShown(sig.typeReturn, view)} inside it: a view borrows memory its source can free while the container still holds it — use ${ownedAlternativeOf(view)}`, routine.location.line, routine.location.column);
}

function viewStructResult(routine: Node | null): Type | null {
	const sig = routine != null ? routine.nodeType : null;
	if (sig == null || sig.kind != TypeKind.Function || sig.typeReturn == null) return null;
	return isViewStruct(withoutNullMember(sig.typeReturn)) ? sig.typeReturn : null;
}

function refuseViewStructReturns(ctx: CheckerContext, u: BorrowUnit | null, routine: Node | null, name: string, body: Node): void {
	const result = viewStructResult(routine);
	if (result == null || routine == null) return;
	const arms: Node[] = [];
	if (body.kind == NodeKind.BlockStmt) collectReturnArms(body, arms);
	else splitArms(body, arms);
	const first = routine.paramSyms != null && routine.paramSyms.length > 0 ? routine.paramSyms[0] : null;
	const what = `'${name}' returns ${typeDisplayName(result)}, a struct that holds a view, so what it views must come from its first parameter`;
	for (const arm of arms) {
		if (isNullArm(arm)) continue;
		const sources: Node[] = [];
		const paths: string[] = [];
		const handles: string[] = [];
		pathSources(arm, sources, paths, handles);
		let why = "";
		for (let k = 0; k < sources.length && why == ""; k += 1) {
			why = isTempPath(paths[k])
				? ((paths[k] != TEMP_OWNED && sources[k].kind == NodeKind.ObjectLiteral) || holdsNoStorage(sources[k]) ? "" : "cannot borrow from a temporary")
				: viewStructRootFault(u, routine, first, sources[k].resolvedSym, paths[k], []);
		}
		if (why == "" && u != null) why = changedAfterReturn(u, body, arm, sources, paths);
		if (why != "") addError(ctx, `${why}: ${what}`, arm.location.line, arm.location.column);
	}
}

function changedAfterReturn(u: BorrowUnit, body: Node, arm: Node, sources: Node[], paths: string[]): string {
	const late: Node[] = [];
	lateRegions(body, arm, late);
	if (late.length == 0) return "";
	const roots: Symbol[] = [];
	for (let k = 0; k < sources.length; k += 1) {
		if (!isTempPath(paths[k])) viewRoots(u, sources[k].resolvedSym, roots);
	}
	for (const r of roots) {
		const id = variableId(u.p, r);
		const root = id >= 0 ? ufRoot(u.p, id) : -1;
		if (root < 0 || u.p.vars[root].con.kind != CK_ROOT_OF) continue;
		const g = u.p.graphs[u.p.vars[root].con.target];
		for (const site of g.sites) {
			if (site == null) continue;
			for (const region of late) {
				if (containsNode(region, site)) return `'${r.name}' is changed at ${site.location.line}:${site.location.column} by a finally or defer that runs after the return`;
			}
		}
	}
	return "";
}

function lateRegions(node: Node | null, arm: Node, out: Node[]): void {
	if (node == null || !containsNode(node, arm)) return;
	if (node.kind == NodeKind.BlockStmt) {
		for (const st of (node.data as BlockStmtData).statements) {
			if (st.kind == NodeKind.DeferStmt) out.push((st.data as DeferStmtData).deferExpr);
		}
	}
	if (node.kind == NodeKind.TryCatchStmt) {
		const fin = (node.data as TryCatchStmtData).finallyBody;
		if (fin != null && !containsNode(fin, arm)) out.push(fin);
	}
	forEachChild(node, (child: Node): void => { lateRegions(child, arm, out); });
}

function viewRoots(u: BorrowUnit, sym: Symbol | null, out: Symbol[]): void {
	if (sym == null || out.includes(sym)) return;
	out.push(sym);
	const id = variableId(u.p, sym);
	if (id < 0 || u.p.vars[id].external || !isBorrower(u, sym)) return;
	for (const b of u.p.vars[id].borrowsFrom) { viewRoots(u, u.p.vars[b].sym, out); }
}

function viewStructRootFault(u: BorrowUnit | null, routine: Node, first: Symbol | null, sym: Symbol | null, path: string, seen: Symbol[]): string {
	if (sym != null && sym == first && (hasFlag(sym, SymbolFlag.Sink) || ownedByTheCall(sym.symbolType) || inlineInTheCall(sym.symbolType, path))) return `'${sym.name}' is owned by the call, so it is freed at the return`;
	if (sym == null || sym == first || seen.includes(sym)) return "";
	seen.push(sym);
	if (sym.name == "this" && routine.kind == NodeKind.MethodDecl) return "";
	if (sym.symbolKind == SymbolKind.Parameter) return `'${sym.name}' is not the first parameter`;
	if (hasFlag(sym, SymbolFlag.Global)) {
		if (!hasFlag(sym, SymbolFlag.Mutable) && keysOf(sym.symbolType, false).length == 0) return "";
		if (!hasFlag(sym, SymbolFlag.Mutable) && sym.symbolKind == SymbolKind.Variable && isReadonlyView(sym.symbolType) && path == "") return "";
		return `'${sym.name}' must borrow from the first parameter`;
	}
	const id = u != null ? variableId(u.p, sym) : -1;
	if (id < 0 || u == null) return `'${sym.name}' escapes its stack frame`;
	const v = u.p.vars[id];
	if (v.external) return `'${sym.name}' must borrow from the first parameter`;
	if (!isBorrower(u, sym)) return `'${sym.name}' escapes its stack frame`;
	if (v.fromTemp) return `'${sym.name}' borrows from a temporary`;
	for (let b = 0; b < v.borrowsFrom.length; b += 1) {
		const why = viewStructRootFault(u, routine, first, u.p.vars[v.borrowsFrom[b]].sym, v.borrowPaths[b], seen);
		if (why != "") return why;
	}
	return "";
}

function inlineInTheCall(t0: Type | null, path: string): boolean {
	const t = withoutNullMember(t0!);
	if (t0 == null || t == null || t.kind == TypeKind.Var || path == "") return false;
	const end = followPath(t, path);
	let e = end.t;
	while (e != null && (e.kind == TypeKind.Alias || e.kind == TypeKind.Distinct)) e = e.typeReturn;
	return !end.crossed && e != null && e.kind == TypeKind.SizedArray;
}

function ownedByTheCall(t0: Type | null): boolean {
	let t = t0;
	while (t != null && (t.kind == TypeKind.Alias || t.kind == TypeKind.Distinct)) t = t.typeReturn;
	return t != null && (t.kind == TypeKind.Sink || isOwnedRef(t) || t.kind == TypeKind.SizedArray);
}

function suspendsWhileUsed(u: BorrowUnit, v: VarEntry, ctx: CheckerContext, src: VarEntry): boolean {
	for (let i = 0; i < u.suspends.length; i += 1) {
		const t = u.suspends[i];
		if (t <= v.aliveStart || t >= v.aliveEnd) continue;
		const site = u.suspendSites[i];
		const what = site.kind == NodeKind.YieldExpr ? "yield" : "await";
		addError(ctx, `cannot borrow '${v.sym.name}': what it borrows from ('${src.sym.name}') is shared and is read after the ${what} at line ${site.location.line}, where another task can change it; take the view after the ${what}, or copy what it reads`, v.sym.location.line, v.sym.location.column);
		return true;
	}
	return false;
}

function borrowedRoot(node: Node | null): Node | null {
	let n = node;
	while (n != null) {
		match (n.kind) {
			NodeKind.Identifier => { return n; },
			NodeKind.MemberExpr => { n = (n.data as MemberExprData).object; },
			NodeKind.ArrayAccess => { n = (n.data as ArrayAccessData).array; },
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => { n = (n.data as { expr: Node }).expr; },
			NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { n = (n.data as HiddenStdConvData).convExpr; },
			NodeKind.TypeAssertion => { n = (n.data as TypeAssertionData).asExpr; },
			NodeKind.CallExpr => {
				if (n.nodeType == null || n.nodeType.kind != TypeKind.Borrow) return null;
				const args = (n.data as CallExprData).arguments;
				const recv = receiverOf(n);
				n = recv != null ? recv : (args.length > 0 ? args[0] : null);
			},
			_ => { return null; },
		};
	}
	return null;
}

export function passedByValue(t: Readonly<Type | null>): boolean {
	if (t == null) return false;
	if (t.kind == TypeKind.Alias || t.kind == TypeKind.Distinct) return passedByValue(t.typeReturn);
	if (isPrimitiveKind(t.kind) || isStructType(t)) return true;
	return match (t.kind) {
		TypeKind.String | TypeKind.StringLiteral | TypeKind.BigInt | TypeKind.Enum | TypeKind.EnumLiteral | TypeKind.BooleanLiteral
			| TypeKind.Tuple | TypeKind.Union | TypeKind.Result | TypeKind.SizedArray | TypeKind.Function => true,
		_ => false,
	};
}

function checkBorrowReturns(ctx: CheckerContext, routine: Node, name: string, body: Node | null): void {
	const sig = routine.nodeType;
	if (body != null && sig != null && sig.kind == TypeKind.Function && sig.typeReturn != null && sig.typeReturn.kind != TypeKind.Borrow && returnsView(sig.typeReturn)) {
		const arms: Node[] = [];
		collectReturnArms(body, arms);
		refuseViewReturns(ctx, arms, routine, name, sig.typeReturn);
		return;
	}
	if (body == null || sig == null || sig.kind != TypeKind.Function || sig.typeReturn == null || sig.typeReturn.kind != TypeKind.Borrow) return;
	const shown = typeDisplayName(sig.typeReturn);
	const first = routine.paramSyms != null && routine.paramSyms.length > 0 ? routine.paramSyms[0] : null;
	refuseBorrowedReturns(ctx, body, first, name, shown);
}

function refuseBorrowedReturns(ctx: CheckerContext, node: Node | null, first: Symbol | null, name: string, shown: string): void {
	if (node == null) return;
	if (node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr
		|| node.kind == NodeKind.ClassDecl || node.kind == NodeKind.MethodDecl || node.kind == NodeKind.ConstructorDecl) return;
	if (node.kind == NodeKind.ReturnStmt) {
		const arg = (node.data as ReturnStmtData).argument;
		if (arg == null) return;
		const root = borrowedRoot(arg);
		const sym = root != null ? root.resolvedSym : null;
		const what = `'${name}' returns ${shown}, a view into its first parameter`;
		if (root == null) {
			addError(ctx, `cannot borrow from this expression, it is not a path expression: ${what}, so a return must name a variable, field or element reached from it`, arg.location.line, arg.location.column);
		} else if (sym != null && sym != first) {
			const why = sym.symbolKind == SymbolKind.Parameter ? "is not the first parameter" : hasFlag(sym, SymbolFlag.Global) ? "must borrow from the first parameter" : "escapes its stack frame";
			addError(ctx, `'${sym.name}' ${why}: ${what}`, arg.location.line, arg.location.column);
		}
		return;
	}
	forEachChild(node, (child: Node): void => { refuseBorrowedReturns(ctx, child, first, name, shown); });
}

function collectReturnArms(node: Node | null, out: Node[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr
		|| node.kind == NodeKind.ClassDecl || node.kind == NodeKind.MethodDecl || node.kind == NodeKind.ConstructorDecl) return;
	if (node.kind == NodeKind.ReturnStmt) {
		splitArms((node.data as ReturnStmtData).argument, out);
		return;
	}
	forEachChild(node, (child: Node): void => { collectReturnArms(child, out); });
}

function splitArms(node: Node | null, out: Node[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.ConditionalExpr) {
		splitArms((node.data as ConditionalExprData).ternaryConsequent, out);
		splitArms((node.data as ConditionalExprData).ternaryAlternate, out);
	} else if (node.kind == NodeKind.BinaryExpr && (node.data as BinaryExprData).operator == "??") {
		splitArms((node.data as BinaryExprData).left, out);
		splitArms((node.data as BinaryExprData).right, out);
	} else {
		out.push(node);
	}
}

function isNullArm(node: Node): boolean {
	if (node.kind == NodeKind.TypeAssertion) return isNullArm((node.data as TypeAssertionData).asExpr);
	if (node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv) return isNullArm((node.data as HiddenStdConvData).convExpr);
	return node.kind == NodeKind.NullLiteral;
}

function checkClosureViewReturns(ctx: CheckerContext, routine: Node, body: Node | null): void {
	const sig = routine.nodeType;
	if (body == null || sig == null || sig.kind != TypeKind.Function || sig.typeReturn == null || sig.typeReturn.kind == TypeKind.Borrow || !returnsView(sig.typeReturn)) return;
	const arms: Node[] = [];
	if (body.kind == NodeKind.BlockStmt) collectReturnArms(body, arms);
	else splitArms(body, arms);
	refuseViewReturns(ctx, arms, routine, "function value", sig.typeReturn);
}

function refuseViewReturns(ctx: CheckerContext, arms: Node[], routine: Node, name: string, result: Type): void {
	let view: Node | null = null;
	for (const arm of arms) {
		if (!isNullArm(arm) && viewReturnFault(effectWalk(ctx), arm, routine, false) == "") { view = arm; break; }
	}
	const shown = typeDisplayName(result);
	const owning = owningResult(result);
	for (const arm of arms) {
		const why = viewReturnFault(effectWalk(ctx), arm, routine, false);
		if (why == "") continue;
		const at = `${arm.location.line}:${arm.location.column}`;
		if (view == null) {
			addError(ctx, `${why}: '${name}' returns ${shown}, a borrow of a view parameter or of a Readonly module constant, so this return must be a path from one; declare the owning result type '${owning}' to return it`, arm.location.line, arm.location.column);
		} else {
			addError(ctx, `${why}: '${name}' returns ${shown}, a borrow, but mixes the return at ${at}, which is not a path from a view parameter, with the view return at ${view.location.line}:${view.location.column}; split '${name}' into a view routine and an owning one, or return an explicit structural copy of the view (clone or spread) under the owning result type '${owning}'`, arm.location.line, arm.location.column);
		}
	}
}

function owningResult(t: Type): string {
	if (t.kind != TypeKind.Union || isReadonlyView(t)) return typeDisplayName(withoutReadonlyView(t));
	const parts: string[] = [];
	for (const m of t.typeChildren) { parts.push(typeDisplayName(withoutReadonlyView(m))); }
	return parts.join(" | ");
}

function viewReturnFault(fx: EffectWalk, node: Node, routine: Node, stepped: boolean): string {
	match (node.kind) {
		NodeKind.NullLiteral => { return ""; },
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			const a = viewReturnFault(fx, d.ternaryConsequent, routine, stepped);
			return a != "" ? a : viewReturnFault(fx, d.ternaryAlternate, routine, stepped);
		},
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			if (d.operator != "??") return "cannot borrow from this expression, it is not a path expression";
			const a = viewReturnFault(fx, d.left, routine, stepped);
			return a != "" ? a : viewReturnFault(fx, d.right, routine, stepped);
		},
		NodeKind.MemberExpr => { return viewReturnFault(fx, (node.data as MemberExprData).object, routine, true); },
		NodeKind.ArrayAccess => { return viewReturnFault(fx, (node.data as ArrayAccessData).array, routine, true); },
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => { return viewReturnFault(fx, (node.data as { expr: Node }).expr, routine, stepped); },
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { return viewReturnFault(fx, (node.data as HiddenStdConvData).convExpr, routine, stepped); },
		NodeKind.TypeAssertion => { return viewReturnFault(fx, (node.data as TypeAssertionData).asExpr, routine, stepped); },
		NodeKind.CallExpr => {
			if (!isViewCall(node)) return "cannot borrow from this expression, it is not a path expression";
			const sources: Node[] = [];
			viewCallSources(node, sources);
			for (const a of sources) {
				if (!carriesBorrow(a)) continue;
				const why = viewReturnFault(fx, a, routine, true);
				if (why != "") return why;
			}
			return "";
		},
		NodeKind.Identifier => { return viewRootFault(fx, node, routine, stepped); },
		_ => { return "cannot borrow from this expression, it is not a path expression"; },
	};
}

function carriesBorrow(arg: Node): boolean {
	return arg.nodeType == null || typeCarriesRef(arg.nodeType);
}

function viewRootFault(fx: EffectWalk, id: Node, routine: Node, stepped: boolean): string {
	const sym = id.resolvedSym;
	if (sym == null) return signatureParamFault(routine, (id.data as IdentifierData).name) ?? "cannot borrow from this expression, it is not a path expression";
	if (sym.symbolKind == SymbolKind.Parameter) {
		if (!isOwnParam(routine, sym)) return `'${sym.name}' is not a parameter of this routine`;
		return signatureParamFault(routine, sym.name) ?? "";
	}
	if (hasFlag(sym, SymbolFlag.Global) && !hasFlag(sym, SymbolFlag.StaticLocal)) {
		if (hasFlag(sym, SymbolFlag.Mutable) || sym.symbolKind != SymbolKind.Variable || !isReadonlyView(sym.symbolType)) return `'${sym.name}' is not a Readonly module constant`;
		if (stepped && !isImmortalModuleConst(fx, sym)) return `a path below the module constant '${sym.name}' can be released while borrowed`;
		return "";
	}
	const bound = constRefAlias(sym);
	if (bound != null && viewReturnFault(fx, bound, routine, stepped) == "") return "";
	if (hasFlag(sym, SymbolFlag.ForVar) && !hasFlag(sym, SymbolFlag.Mutable) && sym.symbolType != null && holdsReference(sym)) {
		const iterated: Node[] = [];
		collectForOfIterable(routine, sym, iterated);
		if (iterated.length == 1 && viewReturnFault(fx, iterated[0], routine, true) == "") return "";
	}
	return `'${sym.name}' escapes its stack frame`;
}

function holdsReference(sym: Symbol): boolean {
	return withoutReadonlyView(withoutNullMember(withoutReadonlyView(sym.symbolType))).kind == TypeKind.Ref;
}

function collectForOfIterable(node: Node | null, sym: Symbol, out: Node[]): void {
	if (node == null || out.length > 0) return;
	if (node.kind == NodeKind.ForOfStmt && node.resolvedSym == sym) {
		out.push((node.data as ForOfStmtData).forOfIterable);
		return;
	}
	forEachChild(node, (child: Node): void => { collectForOfIterable(child, sym, out); });
}

function constRefAlias(sym: Symbol): Node | null {
	if (sym.symbolKind != SymbolKind.Variable || hasFlag(sym, SymbolFlag.Mutable) || hasFlag(sym, SymbolFlag.Global) || sym.symbolType == null) return null;
	if (!holdsReference(sym)) return null;
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl || decl.resolvedSym != sym) return null;
	return (decl.data as VariableDeclData).initializer;
}

// The signature carries a parameter's sink mode, and still names a parameter a generic body leaves
// unbound until it is instantiated.
function signatureParamFault(routine: Node, name: string): string | null {
	const sig = routine.nodeType;
	if (sig == null || sig.kind != TypeKind.Function || sig.typeNames == null) return null;
	for (let i = 0; i < sig.typeNames.length; i += 1) {
		if (sig.typeNames[i] != name) continue;
		const t = i < sig.typeChildren.length ? sig.typeChildren[i] : null;
		return t != null && t.kind == TypeKind.Sink ? `'${name}' is a sink parameter, owned by the routine` : "";
	}
	return null;
}

function isOwnParam(routine: Node, sym: Symbol): boolean {
	if (routine.paramSyms != null) {
		for (const p of routine.paramSyms) { if (p == sym) return true; }
	}
	return sym.name == "this";
}

// Kept: an actor's lent parameter, every way a callee could keep or change it. Task: a spawn's
// BORROW captures, where writes and stores are refused by the worker checks and what is left is
// a frame that counts the lent value on the task's thread. Lends: a parameter the routine hands
// to a spawn whose task holds it in such a frame.
enum LentScan {
	Kept,
	Task,
	Lends,
}

interface LentMemo {
	decl: Node;
	input: int32;
	scan: LentScan;
	use: LentUse | null;
	index: int32;
	low: int32;
}

interface LentWalk {
	u: BorrowUnit;
	roots: int32[];
	fresh: Symbol[];
	scan: LentScan;
}

const CLOSURE_SCAN: int32 = -1;
let lentMemo = new HashMap<Node, LentMemo[]>();
let lentOpen: LentMemo[] = [];
let lentStack: LentMemo[] = [];
let lentCounter: int32 = 0;

function lentHit(site: Node, writes: boolean, action: string): LentUse {
	return { site, writes, action };
}

function inLent(w: LentWalk, sym: Symbol | null): boolean {
	const id = variableId(w.u.p, sym);
	return id >= 0 && w.roots.includes(ufRoot(w.u.p, id));
}

function rootedInLent(w: LentWalk, node: Node | null): boolean {
	const roots: Symbol[] = [];
	rootsOf(node, roots);
	return roots.some((r: Symbol): boolean => inLent(w, r));
}

function reachesLent(w: LentWalk, node: Node | null): boolean {
	return node != null && (w.scan == LentScan.Kept ? carriesPointer(node.nodeType) : countedOnEachThread(node.nodeType)) && rootedInLent(w, node);
}

function peelPlace(node: Node | null): Node | null {
	let n = peelConv(node);
	while (n != null && (n.kind == NodeKind.HiddenDeref || n.kind == NodeKind.HiddenAddr || n.kind == NodeKind.TypeAssertion)) {
		n = peelConv(n.kind == NodeKind.TypeAssertion ? (n.data as TypeAssertionData).asExpr : (n.data as { expr: Node }).expr);
	}
	return n;
}

function placeName(node: Node | null): string {
	const n = peelPlace(node);
	if (n == null) return "a value";
	return match (n.kind) {
		NodeKind.Identifier => (n.data as IdentifierData).name,
		NodeKind.MemberExpr => placeName((n.data as MemberExprData).object) + "." + (n.data as MemberExprData).property,
		NodeKind.ArrayAccess => placeName((n.data as ArrayAccessData).array) + "[]",
		_ => "a value",
	};
}

function isFreshLocal(w: LentWalk, node: Node | null): boolean {
	const n = peelPlace(node);
	return n != null && n.kind == NodeKind.Identifier && n.resolvedSym != null && w.fresh.includes(n.resolvedSym);
}

function writtenLentPlace(w: LentWalk, target: Node | null): Node | null {
	const t = peelPlace(target);
	if (t == null) return null;
	if (t.kind == NodeKind.ArrayLiteral) {
		for (const e of (t.data as ArrayLiteralData).elements) {
			const hit = writtenLentPlace(w, e);
			if (hit != null) return hit;
		}
		return null;
	}
	if (t.kind != NodeKind.MemberExpr && t.kind != NodeKind.ArrayAccess) return null;
	const base = t.kind == NodeKind.MemberExpr ? (t.data as MemberExprData).object : (t.data as ArrayAccessData).array;
	return !isFreshLocal(w, base) && rootedInLent(w, base) ? t : null;
}

function lentWrite(w: LentWalk, target: Node | null): LentUse | null {
	const place = writtenLentPlace(w, target);
	return place != null ? lentHit(place, true, "writes '" + placeName(place) + "'") : null;
}

function mentionsLent(w: LentWalk, node: Node | null): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.Identifier) return inLent(w, node.resolvedSym);
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found) found = mentionsLent(w, child); });
	return found;
}

function lentCaptures(w: LentWalk, node: Node | null, out: Symbol[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.Identifier && node.resolvedSym != null && inLent(w, node.resolvedSym) && !out.includes(node.resolvedSym)) out.push(node.resolvedSym);
	forEachChild(node, (child: Node): void => { lentCaptures(w, child, out); });
}

function tyingSite(p: Partitions, lent: Symbol[], anchor: Symbol): Node | null {
	const syms: Symbol[] = [];
	const parent: int32[] = [];
	const idOf = (sym: Symbol): int32 => {
		let at = syms.indexOf(sym) as int32;
		if (at < 0) {
			at = syms.length as int32;
			syms.push(sym);
			parent.push(at);
		}
		while (parent[at] != at) at = parent[at];
		return at;
	};
	for (const j of p.joins) {
		parent[idOf(j.a)] = idOf(j.b);
		const held = idOf(anchor);
		if (lent.some((l: Symbol): boolean => idOf(l) == held)) return j.site;
	}
	return null;
}

function keptAction(site: Node | null): string {
	if (site == null) return "joins it to the actor's own state";
	return match (site.kind) {
		NodeKind.BinaryExpr => "stores it in '" + placeName((site.data as BinaryExprData).left) + "'",
		NodeKind.CallExpr => "passes it to '" + placeName((site.data as CallExprData).callee) + "'",
		NodeKind.NewExpr => "passes it to 'new " + placeName((site.data as NewExprData).newCallee) + "'",
		NodeKind.Identifier | NodeKind.MemberExpr | NodeKind.ArrayAccess => "stores it in '" + placeName(site) + "'",
		_ => "joins it to the actor's own state",
	};
}

function keptByReceiver(w: LentWalk, lent: Symbol[], body: Node): LentUse | null {
	const p = w.u.p;
	for (const v of p.vars) {
		if (v.sym.name != "this" || !inLent(w, v.sym)) continue;
		const site = tyingSite(p, lent, v.sym);
		return lentHit(site ?? body, false, keptAction(site));
	}
	for (const l of lent) {
		const id = variableId(p, l);
		const c = id >= 0 ? moduleSourceIn(w.u, id) : null;
		if (c != null) return lentHit(c.site, false, keptAction(c.site));
	}
	for (const r of w.u.relays) {
		if (inLent(w, r.root)) return lentHit(r.site, false, "hands it to the function value '" + r.fn.name + "'");
	}
	return null;
}

function joinedCall(u: BorrowUnit, call: Node, parent: Node | null): boolean {
	if (parent != null && (parent.kind == NodeKind.AwaitExpr || parent.kind == NodeKind.ReturnStmt)) return true;
	if (u.joins.includes(call)) return true;
	const at = u.named.indexOf(call);
	if (at < 0) return false;
	const handle = u.namedSyms[at];
	return u.joins.some((op: Node): boolean => op.kind == NodeKind.Identifier && op.resolvedSym == handle);
}

function lentClosureUse(w: LentWalk, made: Node, handed: boolean): LentUse | null {
	const lent: Symbol[] = [];
	lentCaptures(w, made, lent);
	if (handed) {
		for (const p of made.paramSyms ?? []) { if (carriesPointer(p.symbolType)) lent.push(p); }
	}
	const body = routineBody(made);
	if (lent.length == 0 || body == null) return null;
	if (lentOpen.some((m: LentMemo): boolean => m.decl == made && m.input == CLOSURE_SCAN && m.scan == w.scan)) return null;
	lentOpen.push({ decl: made, input: CLOSURE_SCAN, scan: w.scan, use: null, index: -1, low: -1 });
	const use = scanLent(w.u.ctx, made, body, lent, false, w.scan);
	lentOpen.pop();
	return use;
}

function lentTaskUse(w: LentWalk, spawn: Node): LentUse | null {
	const args = (spawn.data as CallExprData).arguments;
	const thunk = args.length > 0 ? madeRoutine(peelConv(args[0])) : null;
	const body = routineBody(thunk);
	if (thunk == null || body == null) return null;
	const captured: Symbol[] = [];
	lentCaptures(w, thunk, captured);
	const lent = captured.filter((c: Symbol): boolean => countedOnEachThread(c.symbolType));
	const use = lent.length == 0 ? null : scanLent(w.u.ctx, thunk, body, lent, false, LentScan.Task);
	return use != null ? lentHit(spawn, false, "lends it to the spawn at " + spawn.location.line + ":" + spawn.location.column + ", whose task " + use.action) : null;
}

function lentCallUse(w: LentWalk, call: Node, parent: Node | null): LentUse | null {
	if (isMessageSend(call)) return null;
	if (isSpawnCall(call)) return w.scan == LentScan.Lends ? lentTaskUse(w, call) : null;
	if (w.scan == LentScan.Lends && !callReaches(call, LENDS_TO_TASK)) return null;
	if (w.scan == LentScan.Task && !callReaches(call, HOLDS_IN_FRAME)) return null;
	const ctx = w.u.ctx;
	const d = call.data as CallExprData;
	const recv = receiverOf(call);
	const name = calleeName(call);
	const everyUse = w.scan == LentScan.Kept;
	const inTask = w.scan != LentScan.Lends;
	if (everyUse && recv != null && resizesReceiver(call, recv) && !isFreshLocal(w, recv) && rootedInLent(w, recv)) {
		return lentHit(call, true, "calls '" + placeName(d.callee) + "'");
	}
	const passed: Node[] = call.flags.has(NodeFlag.ExtCall) && recv != null ? [recv] : [];
	for (const a of d.arguments) { passed.push(a); }
	const fnType = calledRoutineType(call) ?? (d.callee != null ? d.callee.nodeType : null);
	for (let i = 0; i < passed.length; i += 1) {
		const formal = formalAt(fnType, i);
		if (everyUse && formal != null && formal.kind == TypeKind.Var && rootedInLent(w, passed[i])) {
			return lentHit(call, true, "passes '" + placeName(passed[i]) + "' to '" + name + "', which may change it");
		}
	}
	const handsLent = (recv != null && reachesLent(w, recv)) || d.arguments.some((a: Node): boolean => reachesLent(w, a));
	const kept = keepsRoutine(ctx.dispatchRegistry, call);
	const fns: Node[] = [];
	const called = madeRoutine(peelConv(d.callee));
	if (called != null) fns.push(called);
	for (const a of d.arguments) {
		const made = a.nodeType != null && a.nodeType.kind == TypeKind.Function ? madeRoutine(peelConv(a)) : null;
		if (made != null) fns.push(made);
	}
	for (const made of fns) {
		if (everyUse && kept && made != called && mentionsLent(w, made)) return lentHit(call, false, "hands a function that reads it to '" + name + "'");
		const inner = lentClosureUse(w, made, handsLent);
		if (inner != null) return lentHit(call, inner.writes, "passes it to '" + name + "' with a function that " + inner.action);
	}
	const bodies = calledBodies(call);
	for (const b of bodies) {
		const params = b.decl.paramSyms ?? [];
		const framed = suspendsInFrame(b.decl) && !(staysPending(call) && !joinedCall(w.u, call, parent));
		for (let i = 0; i < params.length; i += 1) {
			const actual = actualAt(call, b.decl, i as int32);
			if (!reachesLent(w, actual)) continue;
			if (inTask && framed && hasFlag(params[i], SymbolFlag.Used)) return lentHit(call, false, "passes it to '" + name + "', whose parameter '" + params[i].name + "' is held in the frame it suspends in");
			const use = lentParamUse(ctx, b.decl, i as int32, w.scan);
			if (use != null) return lentHit(call, use.writes, "passes it to '" + name + "', which " + use.action);
		}
	}
	const sym = call.resolvedSym;
	if (everyUse && bodies.length == 0 && sym != null && (sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Method) && !hasFlag(sym, SymbolFlag.GeneratedOp)) {
		for (let i = 0; i < passed.length; i += 1) {
			if (recv != null && (passed[i] != recv || isFreshLocal(w, recv))) continue;
			if (reachesLent(w, passed[i]) && !foreignTakesNothing(sym, formalAt(fnType, i), passed[i])) {
				return lentHit(call, true, "passes it to the external '" + name + "', which may write or keep what it receives");
			}
		}
	}
	if (inTask && staysPending(call) && handsLent && !joinedCall(w.u, call, parent)) return lentHit(call, false, "starts '" + name + "' with it and does not await it");
	return null;
}

function lentNewUse(w: LentWalk, node: Node): LentUse | null {
	const ctor = constructedBy(node);
	const args = (node.data as NewExprData).newArguments;
	if (ctor == null) return null;
	if (w.scan != LentScan.Kept && !routineReaches(ctor, w.scan == LentScan.Lends ? LENDS_TO_TASK : HOLDS_IN_FRAME)) return null;
	for (let i = 0; i < args.length; i += 1) {
		if (!reachesLent(w, args[i])) continue;
		const use = lentParamUse(w.u.ctx, ctor, (i + 1) as int32, w.scan);
		if (use != null) return lentHit(node, use.writes, "passes it to 'new " + placeName((node.data as NewExprData).newCallee) + "', which " + use.action);
	}
	return null;
}

function lentUseAt(w: LentWalk, node: Node, parent: Node | null): LentUse | null {
	if (w.scan != LentScan.Kept) {
		return match (node.kind) {
			NodeKind.CallExpr => lentCallUse(w, node, parent),
			NodeKind.NewExpr => lentNewUse(w, node),
			_ => null,
		};
	}
	const here: LentUse | null = match (node.kind) {
		NodeKind.BinaryExpr => lentWrite(w, isAssignOp((node.data as BinaryExprData).operator) ? (node.data as BinaryExprData).left : null),
		NodeKind.UpdateExpr => lentWrite(w, (node.data as UpdateExprData).updateArg),
		NodeKind.MoveExpr => rootedInLent(w, (node.data as MoveExprData).moveArg)
			? lentHit(node, true, "moves '" + placeName((node.data as MoveExprData).moveArg) + "'") : null,
		NodeKind.CallExpr => lentCallUse(w, node, parent),
		NodeKind.NewExpr => lentNewUse(w, node),
		_ => null,
	};
	if (here != null) return here;
	let kept: LentUse | null = null;
	forEachChild(node, (child: Node): void => {
		if (kept != null || !leavesItsMaker(node, child)) return;
		const made = madeRoutine(peelConv(child));
		if (made == null || !mentionsLent(w, made)) return;
		kept = lentHit(node, false, node.kind == NodeKind.BinaryExpr ? "stores a function that reads it in '" + placeName((node.data as BinaryExprData).left) + "'"
			: node.kind == NodeKind.ReturnStmt ? "returns a function that reads it" : "keeps a function that reads it");
	});
	return kept;
}

function lentWalk(w: LentWalk, node: Node | null, parent: Node | null): LentUse | null {
	if (node == null || isScopeBoundary(node)) return null;
	const here = lentUseAt(w, node, parent);
	if (here != null) return here;
	const transparent = node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv;
	let found: LentUse | null = null;
	forEachChild(node, (child: Node): void => { if (found == null) found = lentWalk(w, child, transparent ? parent : node); });
	return found;
}

function scanLent(ctx: CheckerContext, decl: Node, body: Node, lent: Symbol[], receiver: boolean, scan: LentScan = LentScan.Kept): LentUse | null {
	const entered = !lentScan;
	if (entered) {
		lentScan = true;
		swapReachTables();
	}
	const reported = ctx.errors.length;
	const u = newUnit(ctx, [], false);
	u.tracksReach = true;
	u.reachFor = decl;
	for (const l of lent) { registerVariable(u.p, l, true, 0); }
	runPass(u, body, 1);
	runPass(u, body, 2);
	if (ctx.errors.length > reported) ctx.errors = ctx.errors.slice(0, reported);
	const roots: int32[] = [];
	for (const l of lent) {
		const root = ufRoot(u.p, variableId(u.p, l));
		if (!roots.includes(root)) roots.push(root);
	}
	const fresh: Symbol[] = [];
	freshLocals(ctx.dispatchRegistry, body, fresh);
	const w: LentWalk = { u, roots, fresh, scan };
	const use = (receiver ? keptByReceiver(w, lent, body) : null) ?? lentWalk(w, body, null);
	if (entered) {
		swapReachTables();
		lentScan = false;
	}
	return use;
}

function lentParamUse(ctx: CheckerContext, decl: Node, input: int32, scan: LentScan = LentScan.Kept): LentUse | null {
	for (const m of lentMemo.get(decl) ?? []) { if (m.input == input && m.scan == scan) return m.use; }
	for (const m of lentStack) {
		if (m.decl != decl || m.input != input || m.scan != scan) continue;
		lowerLentLow(m.index);
		return null;
	}
	const body = routineBody(decl);
	const params = decl.paramSyms ?? [];
	if (body == null || input < 0 || input >= params.length) return null;
	const entry: LentMemo = { decl, input, scan, use: null, index: lentCounter, low: lentCounter };
	lentCounter += 1;
	lentStack.push(entry);
	lentOpen.push(entry);
	entry.use = scanLent(ctx, decl, body, [params[input]], false, scan);
	lentOpen.pop();
	if (entry.low == entry.index) {
		while (true) {
			const top = lentStack.pop()!;
			if (top.use != null || entry.use == null) rememberLentUse(top);
			if (top == entry) break;
		}
	} else {
		lowerLentLow(entry.low);
	}
	return entry.use;
}

function lowerLentLow(to: int32): void {
	for (let i = lentOpen.length - 1; i >= 0; i -= 1) {
		const m = lentOpen[i];
		if (m.input == CLOSURE_SCAN) continue;
		if (to < m.low) m.low = to;
		return;
	}
}

function rememberLentUse(m: LentMemo): void {
	const known = lentMemo.get(m.decl);
	if (known != null) known.push(m);
	else lentMemo.set(m.decl, [m]);
}

function receiverLentUse(method: Node, param: int32): LentUse | null {
	const ctx = reachContext;
	const body = routineBody(method);
	const params = method.paramSyms ?? [];
	if (ctx == null || body == null || param < 0 || param >= params.length) return null;
	return scanLent(ctx, method, body, [params[param]], true);
}

interface RoutineReach {
	here: (n: Node) => boolean;
	fact: SymbolFlag;
	judged: boolean;
	done: HashMap<Node, boolean>;
	index: HashMap<Node, int32>;
	low: HashMap<Node, int32>;
	stack: Node[];
	counter: int32;
	current: Node | null;
}

function routineReach(here: (n: Node) => boolean, fact: SymbolFlag, judged: boolean): RoutineReach {
	return { here, fact, judged, done: new HashMap<Node, boolean>(), index: new HashMap<Node, int32>(), low: new HashMap<Node, int32>(), stack: [], counter: 0, current: null };
}

const LENDS_TO_TASK = routineReach((n: Node): boolean => n.kind == NodeKind.CallExpr && isSpawnCall(n), SymbolFlag.StartsTask, true);
const HOLDS_IN_FRAME = routineReach((n: Node): boolean => n.kind == NodeKind.CallExpr ? staysPending(n) : isRoutineNode(n) && suspendsInFrame(n), SymbolFlag.StartsTask, false);

function callReaches(call: Node, r: RoutineReach): boolean {
	if (r.here(call)) return true;
	for (const b of calledRoutines(call)) { if (calledReaches(b, r)) return true; }
	for (const a of (call.data as CallExprData).arguments) {
		const made = a.nodeType != null && a.nodeType.kind == TypeKind.Function ? madeRoutine(peelConv(a)) : null;
		if (made != null && routineReaches(made, r)) return true;
	}
	return false;
}

function forgetRoutineReach(r: RoutineReach): void {
	r.done = new HashMap<Node, boolean>();
	r.index = new HashMap<Node, int32>();
	r.low = new HashMap<Node, int32>();
	r.stack = [];
	r.counter = 0;
	r.current = null;
}

function calledReaches(b: CalledBody, r: RoutineReach): boolean {
	const sym = b.sym;
	if (sym == null) return routineReaches(b.decl, r);
	if (r.judged && hasFlag(sym, SymbolFlag.ReachJudged)) {
		recordFactRead(sym.modulePath);
		return hasFlag(sym, r.fact);
	}
	recordBodyRead(sym.modulePath);
	return routineReaches(b.decl, r);
}

interface JudgedRoutine {
	sym: Symbol;
	decl: Node | null;
}

// The routines of a module whose reach facts its interface carries: its exported functions, their overloads, the methods
// of its exported classes, and each such class itself, which stands for the constructor a `new` of it runs.
function judgedRoutinesOf(ctx: CheckerContext): JudgedRoutine[] {
	const out: JudgedRoutine[] = [];
	for (const sym of ctx.interf) {
		if (sym.modulePath != ctx.modulePath) continue;
		if (sym.symbolKind == SymbolKind.Function) {
			for (const f of [sym, ...sym.overloads]) { if (f.declNode != null && !hasFlag(f, SymbolFlag.ImportC)) out.push({ sym: f, decl: f.declNode }); }
		} else if (sym.symbolKind == SymbolKind.Class) {
			out.push({ sym, decl: classConstructorOf(sym) });
			for (const m of classMethodsOf(sym)) out.push({ sym: m, decl: m.declNode });
		}
	}
	return out;
}

function classConstructorOf(classSym: Symbol): Node | null {
	const decl = unpackDecl(classSym.declNode);
	if (decl == null || decl.kind != NodeKind.ClassDecl) return null;
	for (const m of membersOf(decl)) {
		const member = unpackDecl(m);
		if (member != null && member.kind == NodeKind.ConstructorDecl) return member;
	}
	return null;
}

export function classMethodsOf(classSym: Symbol): Symbol[] {
	const out: Symbol[] = [];
	const decl = unpackDecl(classSym.declNode);
	if (decl == null || decl.kind != NodeKind.ClassDecl) return out;
	for (const m of membersOf(decl)) {
		const sym = m.kind == NodeKind.MethodDecl ? m.resolvedSym : null;
		if (sym != null && sym.modulePath == classSym.modulePath) out.push(sym);
	}
	return out;
}

// Judged once the module's import cycle is checked, before its interface digest is taken; a module that waits on its cycle leaves them unjudged, so a caller reads the bodies.
function judgeReachFacts(ctx: CheckerContext, judge: boolean): void {
	const routines = judgedRoutinesOf(ctx);
	for (const j of routines) j.sym.symFlags = j.sym.symFlags.excl(SymbolFlag.ReachJudged).excl(SymbolFlag.StartsTask);
	if (!judge) return;
	for (const j of routines) {
		const starts = j.decl != null && routineReaches(j.decl!, LENDS_TO_TASK);
		j.sym.symFlags = j.sym.symFlags.incl(SymbolFlag.ReachJudged);
		if (starts) j.sym.symFlags = j.sym.symFlags.incl(SymbolFlag.StartsTask);
	}
}

function lowerReachLow(r: RoutineReach, to: int32): void {
	const at = r.current;
	if (at != null && to < r.low.get(at)!) r.low.set(at, to);
}

function routineReaches(decl: Node, r: RoutineReach): boolean {
	const known = r.done.get(decl);
	if (known != null) return known;
	const seen = r.index.get(decl);
	if (seen != null) {
		lowerReachLow(r, seen);
		return false;
	}
	const own = r.counter;
	r.counter += 1;
	r.index.set(decl, own);
	r.low.set(decl, own);
	r.stack.push(decl);
	const outer = r.current;
	r.current = decl;
	const found = r.here(decl) || bodyReaches(routineBody(decl), r);
	r.current = outer;
	const low = r.low.get(decl)!;
	if (found || low == own) {
		while (true) {
			const top = r.stack.pop()!;
			r.done.set(top, found);
			if (top == decl) break;
		}
	} else {
		lowerReachLow(r, low);
	}
	return found;
}

function bodyReaches(node: Node | null, r: RoutineReach): boolean {
	if (node == null) return false;
	if (r.here(node)) return true;
	if (node.kind == NodeKind.CallExpr && callReaches(node, r)) return true;
	if (node.kind == NodeKind.NewExpr && constructionReaches(node, r)) return true;
	return anyChild(node, (child: Node): boolean => bodyReaches(child, r));
}

function constructionReaches(node: Node, r: RoutineReach): boolean {
	const classSym = (node.data as NewExprData).newCallee.resolvedSym;
	if (r.judged && classSym != null && hasFlag(classSym, SymbolFlag.ReachJudged)) {
		recordFactRead(classSym.modulePath);
		return hasFlag(classSym, r.fact);
	}
	const ctor = constructedBy(node);
	return ctor != null && routineReaches(ctor, r);
}

const FRAME_COUNT_RULE = "; a frame counts what it holds without atomics, so the threads that share it race on its count";

function sharedByEveryThread(ctx: CheckerContext, sym: Symbol): boolean {
	const target = aliasTarget(sym) ?? sym;
	if (target.symbolKind == SymbolKind.Function) return declaredAtModuleLevel(target);
	return isImmortalModuleConst(effectWalk(ctx), target) || declaredAtModuleLevel(target);
}

function taskCaptures(ctx: CheckerContext, node: Node | null, inner: Symbol[], out: Symbol[]): void {
	if (node == null || node.kind == NodeKind.MoveExpr) return;
	const sym = node.kind == NodeKind.Identifier ? node.resolvedSym : null;
	if (sym != null && lendable(sym) && countedOnEachThread(sym.symbolType) && !inner.includes(sym) && !out.includes(sym) && !sharedByEveryThread(ctx, sym)) out.push(sym);
	forEachChild(node, (child: Node): void => { taskCaptures(ctx, child, inner, out); });
}

function refuseFramedSpawnLend(ctx: CheckerContext, spawn: Node, named: Node | null): void {
	const args = (spawn.data as CallExprData).arguments;
	const thunk = args.length > 0 ? madeRoutine(peelConv(args[0])) : null;
	const body = routineBody(thunk);
	if (thunk == null || body == null) return;
	const inner: Symbol[] = [];
	declaredIn(thunk, inner);
	const captured: Symbol[] = [];
	taskCaptures(ctx, thunk, inner, captured);
	const own = named != null ? named.paramSyms ?? [] : [];
	for (const c of captured) {
		if (own.includes(c)) continue;
		const use = scanLent(ctx, thunk, body, [c], false, LentScan.Task);
		if (use == null) continue;
		addError(ctx, `'${c.name}' cannot be lent to this spawn: its task ${use.action}${FRAME_COUNT_RULE}; declare '${c.name}' once as a module const (a Sendable<F> for a function) and capture that, or move it into the task`,
			spawn.location.line, spawn.location.column);
		return;
	}
}

function forwardsOwnParam(arg: Node, named: Node | null): boolean {
	if (named == null) return false;
	const roots: Symbol[] = [];
	rootsOf(arg, roots);
	const own = named.paramSyms ?? [];
	return roots.length > 0 && roots.every((r: Symbol): boolean => own.includes(r));
}

function sharedArgument(ctx: CheckerContext, arg: Node): boolean {
	const p = peelConv(arg);
	if (p != null && p.kind == NodeKind.Identifier && p.resolvedSym != null && sharedByEveryThread(ctx, p.resolvedSym!)) return true;
	return rootedInImmortalConst(effectWalk(ctx), arg);
}

function refuseFramedCallLend(ctx: CheckerContext, call: Node, named: Node | null): void {
	if (call.resolvedSym == null || call.nodeType == null || isMessageSend(call)) return;
	const recv = receiverOf(call);
	const passed = (call.data as CallExprData).arguments;
	const lendable = (a: Node): boolean => countedOnEachThread(a.nodeType) && !forwardsOwnParam(a, named) && !sharedArgument(ctx, a);
	if (!(recv != null && lendable(recv)) && !passed.some(lendable)) return;
	let starts = false;
	let asked = false;
	for (const b of calledRoutines(call)) {
		const params = b.decl.paramSyms ?? [];
		for (let i = 0; i < params.length; i += 1) {
			const arg = actualAt(call, b.decl, i as int32);
			if (arg == null || !countedOnEachThread(arg.nodeType) || forwardsOwnParam(arg, named) || sharedArgument(ctx, arg)) continue;
			if (!asked) {
				asked = true;
				starts = callReaches(call, LENDS_TO_TASK);
			}
			if (!starts) return;
			if (b.sym != null) recordBodyRead(b.sym!.modulePath);
			const use = lentParamUse(ctx, b.decl, i as int32, LentScan.Lends);
			if (use == null) continue;
			const name = placeName(arg);
			addError(ctx, `'${name}' cannot be lent to '${calleeName(call)}': its parameter '${params[i].name}' ${use.action}${FRAME_COUNT_RULE}; declare the value once as a module const (a Sendable<F> for a function) and pass that, or pass a module-level function`,
				arg.location.line, arg.location.column);
			return;
		}
	}
}

function refuseFramedTaskLends(ctx: CheckerContext, node: Node | null, named: Node | null): void {
	if (node == null) return;
	const inside = node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.MethodDecl ? node : isScopeBoundary(node) ? null : named;
	if (node.kind == NodeKind.CallExpr) {
		if (isSpawnCall(node)) refuseFramedSpawnLend(ctx, node, named);
		else refuseFramedCallLend(ctx, node, named);
	}
	forEachChild(node, (child: Node): void => { refuseFramedTaskLends(ctx, child, inside); });
}

interface LendsAwaitingCycle {
	ctx: CheckerContext;
	program: Node;
}

let lendsAwaitingCycle: LendsAwaitingCycle[] = [];

function refuseFramedTaskLendsOnceCycleChecked(ctx: CheckerContext, program: Node): void {
	const cycle = moduleCycleOf(ctx.moduleGraph, ctx.modulePath);
	if (cycle.size == 0) {
		judgeReachFacts(ctx, true);
		refuseFramedTaskLends(ctx, program, null);
		return;
	}
	lendsAwaitingCycle = lendsAwaitingCycle.filter((w: LendsAwaitingCycle): boolean => w.ctx.modulePath != ctx.modulePath);
	lendsAwaitingCycle.push({ ctx, program });
	judgeReachFacts(ctx, false);
	for (const path of cycle) { if (!bodiesChecked(ctx, path)) return; }
	judgeReachFacts(ctx, true);
	const ready = lendsAwaitingCycle.filter((w: LendsAwaitingCycle): boolean => cycle.has(w.ctx.modulePath));
	lendsAwaitingCycle = lendsAwaitingCycle.filter((w: LendsAwaitingCycle): boolean => !cycle.has(w.ctx.modulePath));
	for (const w of ready) {
		prepareResultReach(w.ctx);
		judgeEffectsAs(w.ctx, (): void => { refuseFramedTaskLends(w.ctx, w.program, null); });
	}
	prepareResultReach(ctx);
}

function scanUnits(ctx: CheckerContext, node: Node | null, actor: string = ""): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.FunctionDecl => {
			checkBorrowReturns(ctx, node, (node.data as FunctionDeclData).fnName, (node.data as FunctionDeclData).fnBody);
			refuseInferredViewResult(ctx, node, (node.data as FunctionDeclData).fnReturnType);
			checkUnit(ctx, (node.data as FunctionDeclData).fnBody, node, (node.data as FunctionDeclData).fnName);
		},
		NodeKind.MethodDecl => {
			checkBorrowReturns(ctx, node, (node.data as MethodDeclData).methodName, (node.data as MethodDeclData).methodBody);
			refuseInferredViewResult(ctx, node, (node.data as MethodDeclData).methodReturnType);
			checkUnit(ctx, (node.data as MethodDeclData).methodBody, node, (node.data as MethodDeclData).methodName);
		},
		NodeKind.ConstructorDecl => checkUnit(ctx, (node.data as ConstructorDeclData).ctorBody, null, "", actor),
		NodeKind.ArrowFunction => {
			checkClosureViewReturns(ctx, node, (node.data as ArrowFunctionData).arrowBody);
			refuseInferredViewResult(ctx, node, (node.data as ArrowFunctionData).arrowReturnType);
			checkUnit(ctx, (node.data as ArrowFunctionData).arrowBody, node, "function value");
		},
		NodeKind.FunctionExpr => {
			checkClosureViewReturns(ctx, node, (node.data as FunctionExprData).funcExprBody);
			refuseInferredViewResult(ctx, node, (node.data as FunctionExprData).funcExprReturnType);
			checkUnit(ctx, (node.data as FunctionExprData).funcExprBody, node, "function value");
		},
		NodeKind.TestDecl => checkUnit(ctx, (node.data as TestDeclData).testBody),
		_ => {},
	};
	const inActor = node.kind == NodeKind.ActorDecl ? (node.data as ActorDeclData).actorName : node.kind == NodeKind.DecoratedDecl ? actor : "";
	forEachChild(node, (child: Node): void => { scanUnits(ctx, child, inActor); });
}

export function checkRoutineBorrows(ctx: CheckerContext, routine: Node): void {
	prepareResultReach(ctx);
	scanUnits(ctx, routine);
	checkPointerEscapesIn(ctx, routine);
}

export function checkViewBorrows(ctx: CheckerContext, program: Node): void {
	if (program == null || program.kind != NodeKind.Program) return;
	prepareResultReach(ctx);
	checkUnit(ctx, program);
	for (const stmt of (program.data as ProgramData).programStmts) { scanUnits(ctx, stmt); }
	refuseFramedTaskLendsOnceCycleChecked(ctx, program);
}

// Cursor Inference — Steensgaard's union-find algorithm (reference parity)
//
// Two-pass analysis before DRC injection:
//   Pass 1 (computeLiveRanges): collect variables, track alive ranges, mark reassigned
//   Pass 2 (traverse): build variable graphs via union-find, track mutations
//
// A "cursor" is a variable that:
//   - Does not own data (initialized from borrow, not constructor/call)
//   - Is not explicitly prevented (not addr-taken, not passed to mutable param)
//   - Is not conditionally reassigned in a loop, unless it is a read-only view that borrows only
//     from parameters and from other view cursors: repointing a view releases nothing
//   - Its graph is not mutated during its lifetime (dangerousMutation check)
//
// Safety: conservative — false negatives are fine (treated as owned),
// false positives would be unsound (dangling pointer).

import {
	Node, NodeFlag, NodeKind, Symbol, SymbolKind, Type, TypeKind,
	VariableDeclData, MemberExprData, ArrayAccessData,
	BlockStmtData, ExprStmtData, ReturnStmtData, IfStmtData,
	WhileStmtData, ForStmtData, DoWhileStmtData,
	TryCatchStmtData, CallExprData, BinaryExprData,
	ObjectLiteralData, ArrayLiteralData, ConditionalExprData,
	ThrowStmtData, SwitchStmtData, SwitchCaseData,
	FunctionDeclData,
	MoveExprData, SpreadExprData, NewExprData, UpdateExprData,
	ExportDeclData, ProgramData,
	TypeAssertionData, HiddenStdConvData, AttachedOp,
} from "../ast/node";
import { InstantiationState } from "../checker/instantiationState";
import { forEachChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { getAttachedOp, unwrapRef, unwrapRefNullUnion } from "../checker/types";
import { lookupInstanceHook } from "../checker/instantiate";
import { setFlag, hasFlag, isCursorSym, SymbolFlag, routineFlagSet, RoutineFlag } from "../checker/symbol";
import { routineFlags } from "../checker/context";
import { parseSource } from "../parser/statements/validation";
import { checkProgram } from "../checker/checkPass";
import { CK_ROOT_OF, Partitions, createPartitions, variableId, registerVariable as registerPartitionVariable, ufRoot, ufConnect, potentialMutation, dangerousMutation, containsPointer, holdsRefOrPtr } from "../checker/varPartitions";
import { calledRoutineType, judgedImmutableModuleConst, isViewCall, receiverOf, routineBody, viewCallSources } from "../checker/effects";
import { ANY_HEAP_SLOT, APPEND_SLOT, UNOWNED_TARGET_SLOT, addressSlots, callerDefsOf, callsPlainRoutine, canAlias, canOwn, collectsHeld, createRoutineDecls, createWriteSummaries, holdsUnownedRead, LocalDefs, mayWrite, noteHeldAcrossCallbacks, reachesModuleState, readsArrayData, readsUnownedEdge, releasesAnything, retainsArg, runsCallbacks, runsHooks, stepSlot, storesUnownedEdge, valueFieldSlots, viewReturnSlots, WriteEffects, writesInstantiation } from "./writeEffects";
import { makeCtx } from "../transform/testUtil";
import { RcInfo, classifyType } from "./classify";
import { isAwaitable, isReadonlyView, withoutReadonlyView, ownedEdgeOf, isSinkTypeForParam, isCursorSlot, isOwningRef } from "../checker/types";
import { skipConvDfa } from "./alias";
import { checkedScalarTarget } from "../transform/native/intCheckInject";
import { createDefineTable } from "../compiler/defines";

// ===== VarFlag (per-variable analysis flags) =====

const VF_OWNS_DATA: int32 = 1;
const VF_PREVENT_CURSOR: int32 = 2;
const VF_IS_REASSIGNED: int32 = 4;
const VF_IS_COND_REASSIGNED: int32 = 8;
const VF_IS_PARAM: int32 = 16;
const VF_ASSIGNED: int32 = 32;
const VF_ALIASES_GLOBAL: int32 = 64;
const VF_NOT_A_BORROW: int32 = VF_PREVENT_CURSOR | VF_ALIASES_GLOBAL;

let borrowedSlots: string[][] = [];
let viewSources: int32[][] = [];
let writeSites: Node[] = [];
let explicitBorrows: ExplicitBorrow[] = [];
let danglingCursors: DanglingCursor[] = [];

interface ExplicitBorrow {
	dest: Symbol;
	src: Symbol;
	at: int32;
}

export interface DanglingCursor {
	message: string;
	site: Node;
}
let writeTimes: int32[] = [];
let unownedViews: boolean[] = [];
let boundByEdgeRead: boolean[] = [];
let boundOtherwise: boolean[] = [];
let restsOn: int32[][] = [];
let bindSites: Node[] = [];
let bindTimes: int32[] = [];
let analysis: WriteEffects | null = null;
let cursorLog: Symbol[] | null = null;

export function logInferredCursors(log: Symbol[] | null): Symbol[] | null {
	const outer = cursorLog;
	cursorLog = log;
	return outer;
}
let closureNames: HashMap<Node, Symbol[]> = new HashMap<Node, Symbol[]>();
let holderNames: HashMap<Symbol, Symbol[]> = new HashMap<Symbol, Symbol[]>();
let capturedLocals: Symbol[] = [];
let assignedInClosures: Symbol[] = [];
let envEscapes = false;
let callerDefs: LocalDefs | null = null;

function registerVariable(p: Partitions, sym: Symbol | null, isParam: boolean): void {
	registerPartitionVariable(p, sym, isParam, VF_IS_PARAM);
}

// ===== Helpers =====

function isViewVar(p: Partitions, id: int32): boolean {
	const sym = p.vars[id].sym;
	return sym != null && (isReadonlyView(sym.symbolType) || lentOwnedElement(sym));
}

function getIdentSym(node: Node): Symbol | null {
	if (node == null) return null;
	if (node.kind == NodeKind.Identifier) return node.resolvedSym;
	return null;
}

function graphCanHold(holder: Type | null, part: Type | null): boolean {
	return containsPointer(holder, 0) && canAlias(analysis!, part, holder);
}

function lentSources(call: Node): Node[] {
	const sources: Node[] = [];
	viewCallSources(call, sources);
	if (call.nodeType != null && call.nodeType.kind == TypeKind.Borrow) return borrowedFirstSource(call, sources);
	const formals = calledRoutineType(call)?.typeChildren ?? null;
	const args = (call.data as CallExprData).arguments;
	const shift = call.flags.has(NodeFlag.ExtCall) ? 1 : 0;
	const recv = receiverOf(call);
	const out: Node[] = [];
	for (const a of sources) {
		const fi = a === recv ? shift - 1 : args.indexOf(a) + shift;
		if (formals == null || fi < 0 || fi >= formals.length || graphCanHold(formals[fi], call.nodeType)) out.push(a);
	}
	return out;
}

function borrowedFirstSource(call: Node, sources: Node[]): Node[] {
	const recv = receiverOf(call);
	const first = recv != null ? recv : ((call.data as CallExprData).arguments.length > 0 ? (call.data as CallExprData).arguments[0] : null);
	if (first == null || !sources.includes(first)) throw new Error(`internal: a call returning Borrow<T> has no first argument to root its view in`);
	return [first];
}

function lentTempInit(p: Partitions, sym: Symbol | null): Node | null {
	for (let i = 0; i < p.lentTemps.length; i += 1) {
		if (p.lentTemps[i] == sym) return p.lentInits[i];
	}
	return null;
}

function allRoots(p: Partitions, node: Node, result: Symbol[]): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.Identifier => {
			const lent = lentTempInit(p, node.resolvedSym);
			if (lent != null) allRoots(p, lent, result);
			else if (node.resolvedSym != null) result.push(node.resolvedSym);
		},
		NodeKind.MemberExpr => allRoots(p, (node.data as MemberExprData).object, result),
		NodeKind.ArrayAccess => allRoots(p, (node.data as ArrayAccessData).array, result),
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => allRoots(p, (node.data as { expr: Node }).expr, result),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => allRoots(p, (node.data as HiddenStdConvData).convExpr, result),
		NodeKind.TypeAssertion => allRoots(p, (node.data as TypeAssertionData).asExpr, result),
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			allRoots(p, d.ternaryConsequent, result);
			allRoots(p, d.ternaryAlternate, result);
		},
		NodeKind.ArrayLiteral => { for (const e of (node.data as ArrayLiteralData).elements) { allRoots(p, e, result); } },
		NodeKind.ObjectLiteral => { for (const e of (node.data as ObjectLiteralData).properties) { allRoots(p, e, result); } },
		NodeKind.SpreadExpr => allRoots(p, (node.data as SpreadExprData).spreadArg, result),
		NodeKind.NewExpr => { for (const a of (node.data as NewExprData).newArguments) { allRoots(p, a, result); } },
		NodeKind.CallExpr => {
			if (readsUnownedEdge(node)) {
				allRoots(p, (node.data as CallExprData).arguments[0], result);
			} else if (isViewCall(node)) {
				for (const a of lentSources(node)) { allRoots(p, a, result); }
			} else if (containsPointer(node.nodeType, 0)) {
				const formals = callFormals(node);
				const receiverFormals = node.flags.has(NodeFlag.ExtCall) ? 1 : 0;
				const args = (node.data as CallExprData).arguments;
				for (let ai = 0; ai < args.length; ai += 1) {
					const fi = ai + receiverFormals;
					if (formals == null || fi >= formals.length || canAlias(analysis!, formals[fi], node.nodeType)) allRoots(p, args[ai], result);
				}
			}
		},
		_ => {},
	};
}

function sourceSlots(w: WriteEffects, p: Partitions, node: Node, out: string[]): void {
	if (node == null) return;
	const slot = stepSlot(w, node);
	if (slot != null) out.push(slot!);
	match (node.kind) {
		NodeKind.Identifier => {
			const lent = lentTempInit(p, node.resolvedSym);
			if (lent != null) sourceSlots(w, p, lent, out);
		},
		NodeKind.MemberExpr => sourceSlots(w, p, (node.data as MemberExprData).object, out),
		NodeKind.ArrayAccess => sourceSlots(w, p, (node.data as ArrayAccessData).array, out),
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => sourceSlots(w, p, (node.data as { expr: Node }).expr, out),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => sourceSlots(w, p, (node.data as HiddenStdConvData).convExpr, out),
		NodeKind.TypeAssertion => sourceSlots(w, p, (node.data as TypeAssertionData).asExpr, out),
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			sourceSlots(w, p, d.ternaryConsequent, out);
			sourceSlots(w, p, d.ternaryAlternate, out);
		},
		NodeKind.ArrayLiteral => { for (const e of (node.data as ArrayLiteralData).elements) { sourceSlots(w, p, e, out); } },
		NodeKind.ObjectLiteral => { for (const e of (node.data as ObjectLiteralData).properties) { sourceSlots(w, p, e, out); } },
		NodeKind.SpreadExpr => sourceSlots(w, p, (node.data as SpreadExprData).spreadArg, out),
		NodeKind.NewExpr => { for (const a of (node.data as NewExprData).newArguments) { sourceSlots(w, p, a, out); } },
		NodeKind.CallExpr => {
			if (readsUnownedEdge(node)) {
				out.push(UNOWNED_TARGET_SLOT);
				sourceSlots(w, p, (node.data as CallExprData).arguments[0], out);
			} else if (isViewCall(node)) {
				const inner = viewReturnSlots(w, node);
				if (inner == null) out.push(ANY_HEAP_SLOT);
				else for (const slot of inner) out.push(slot);
				for (const a of lentSources(node)) { sourceSlots(w, p, a, out); }
			} else if (containsPointer(node.nodeType, 0)) {
				for (const a of (node.data as CallExprData).arguments) { sourceSlots(w, p, a, out); }
			}
		},
		_ => {},
	};
}

function holdsAddress(sym: Symbol | null): boolean {
	const t = sym != null ? sym.symbolType : null;
	return t == null || t.kind == TypeKind.Borrow || t.kind == TypeKind.Lent || t.kind == TypeKind.Var || t.kind == TypeKind.Ptr;
}

function onlyOtherPartitions(p: Partitions, roots: Symbol[], viewRoot: int32): boolean {
	if (roots.length == 0) return false;
	for (const r of roots) {
		const id = variableId(p, r);
		if (id < 0 || (p.vars[id].flags & (VF_IS_PARAM | VF_NOT_A_BORROW)) != 0 || ufRoot(p, id) == viewRoot) return false;
	}
	return true;
}

function callArgumentRoots(w: WriteEffects, p: Partitions, call: Node, roots: Symbol[]): boolean {
	const recv = receiverOf(call);
	const operands: Node[] = recv != null ? [recv] : [];
	for (const a of (call.data as CallExprData).arguments) { operands.push(a); }
	for (const a of operands) {
		if (a == null) continue;
		if (runsHooks(w, a) || (a.nodeType != null && a.nodeType.kind == TypeKind.Function)) return false;
		if (containsPointer(a.nodeType, 0)) allRoots(p, a, roots);
	}
	return true;
}

function isHandleType(type: Type | null): boolean {
	let t = type;
	let viaRef = false;
	for (let depth = 0; t != null && depth < 8; depth += 1) {
		if (t.kind == TypeKind.Ref && t.typeReturn != null) viaRef = true;
		if ((t.kind == TypeKind.Ref || t.kind == TypeKind.Alias || t.kind == TypeKind.Distinct || t.kind == TypeKind.Lent) && t.typeReturn != null) { t = t.typeReturn; continue; }
		if (isReadonlyView(t)) { t = withoutReadonlyView(t); continue; }
		if (t.kind == TypeKind.Union) {
			let handles = 0;
			for (const m of t.typeChildren) {
				if (m != null && m.kind == TypeKind.Null) continue;
				if (!isHandleType(m)) return false;
				handles += 1;
			}
			return handles > 0;
		}
		return t.kind == TypeKind.Array || (t.kind == TypeKind.Struct && (viaRef || (t.sym != null && t.sym.symbolKind == SymbolKind.Class)));
	}
	return false;
}

function isHeapHandle(sym: Symbol | null): boolean {
	return isHandleType(sym != null ? sym.symbolType : null);
}

function isNativePush(sym: Symbol): boolean {
	return sym.nativeName.startsWith("&ms") && sym.nativeName.endsWith("ArrayPush");
}

function appendsOnlyHandles(call: Node): boolean {
	const sym = call.resolvedSym!;
	const args = (call.data as CallExprData).arguments;
	const recv = receiverOf(call) ?? (args.length > 0 ? args[0] : null);
	if (!isNativePush(sym) || recv == null) return false;
	let at = recv.nodeType;
	while (at != null && (at.kind == TypeKind.Var || at.kind == TypeKind.Ref || at.kind == TypeKind.Ptr) && at.typeReturn != null) at = at.typeReturn;
	return at != null && at.kind == TypeKind.Array && isHandleType(at.typeReturn);
}

function summaryIsExact(w: WriteEffects, call: Node): boolean {
	const sym = call.resolvedSym!;
	if (hasFlag(sym, SymbolFlag.OverloadSig) || (hasFlag(sym, SymbolFlag.ImportC) && !isNativePush(sym))) return false;
	return !mayWrite(w, call, [APPEND_SLOT], callerDefs) || appendsOnlyHandles(call);
}

function callLeavesGraphAlone(w: WriteEffects, p: Partitions, call: Node, roots: Symbol[]): boolean {
	if (!callsPlainRoutine(call) || isAwaitable(call.nodeType) || !callArgumentRoots(w, p, call, roots) || roots.length == 0) return false;
	const recv = receiverOf(call);
	if (recv != null && isAwaitable(recv.nodeType)) return false;
	for (const a of (call.data as CallExprData).arguments) {
		if (a != null && (a.kind == NodeKind.HiddenAddr || isAwaitable(a.nodeType))) return false;
	}
	const parts: int32[] = [];
	for (const r of roots) {
		const id = variableId(p, r);
		if (id < 0 || !isHeapHandle(r)) return false;
		const part = ufRoot(p, id);
		if (parts.indexOf(part) >= 0) return false;
		parts.push(part);
	}
	return !reachesModuleState(w, call, callerDefs) && summaryIsExact(w, call);
}

function keepAliveToCall(p: Partitions, roots: Symbol[]): void {
	for (const r of roots) {
		const id = variableId(p, r);
		if (id >= 0 && p.abstractTime > p.vars[id].aliveEnd) p.vars[id].aliveEnd = p.abstractTime;
	}
}

function writesOtherPartition(w: WriteEffects, p: Partitions, site: Node, viewRoot: int32, defs: LocalDefs): boolean {
	const roots: Symbol[] = [];
	if (site.kind == NodeKind.CallExpr) {
		if (!callsPlainRoutine(site) || !callArgumentRoots(w, p, site, roots)) return false;
		return onlyOtherPartitions(p, roots, viewRoot) && !reachesModuleState(w, site, defs);
	}
	if (site.kind != NodeKind.BinaryExpr) return false;
	const target = (site.data as BinaryExprData).left;
	if (runsHooks(w, target)) return false;
	allRoots(p, target, roots);
	return onlyOtherPartitions(p, roots, viewRoot);
}

function writtenWhileAlive(w: WriteEffects, p: Partitions, vid: int32, slots: string[], defs: LocalDefs): boolean {
	if (slots.length == 0) return false;
	const v = p.vars[vid];
	const viewRoot = ufRoot(p, vid);
	const viewsModuleState = slots.some((slot: string): boolean => slot.startsWith("G:"));
	for (let k = 0; k < writeSites.length; k += 1) {
		if (writeTimes[k] < v.aliveStart || writeTimes[k] > v.aliveEnd) continue;
		if (mayWrite(w, writeSites[k], slots, defs) && (viewsModuleState || !writesOtherPartition(w, p, writeSites[k], viewRoot, defs)) && !(unownedViews[vid] && assignsUnownedView(p, vid, writeSites[k]))) return true;
	}
	return false;
}

function recordWrite(p: Partitions, site: Node): void {
	writeSites.push(site);
	writeTimes.push(p.abstractTime);
}

function holdsOnlyReadonlyViews(t: Type | null): boolean {
	let bare = t != null && t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	if (bare != null && bare.kind == TypeKind.Cursor) bare = bare.typeReturn;
	if (bare != null && bare.kind == TypeKind.Union) bare = unwrapRefNullUnion(bare);
	return isReadonlyView(bare);
}

function recordBind(p: Partitions, site: Node): void {
	bindSites.push(site);
	bindTimes.push(p.abstractTime);
}

function releasedWhileAlive(w: WriteEffects, p: Partitions, vid: int32, defs: LocalDefs): boolean {
	const v = p.vars[vid];
	const held = v.sym != null ? v.sym.symbolType : null;
	const rebound = (v.flags & VF_ASSIGNED) != 0;
	for (let k = 0; k < writeSites.length; k += 1) {
		if (writeTimes[k] < v.aliveStart || writeTimes[k] > v.aliveEnd) continue;
		if (releasesAnything(w, writeSites[k], held, defs) && !restsOnLocal(p, vid, localAssignedAt(writeSites[k]))) return true;
	}
	for (let k = 0; k < bindSites.length; k += 1) {
		if (bindTimes[k] < v.aliveStart || bindTimes[k] > v.aliveEnd) continue;
		const releases = releasesAnything(w, bindSites[k], held, defs) || (rebound && reassignedAfter(p, vid, bindTimes[k]) && bindsOwnerThatCanHold(bindSites[k], v.sym, held));
		if (releases && !bindsLentValue(p, vid, bindSites[k]) && !restsOnLocal(p, vid, bindSites[k].kind == NodeKind.VariableDecl ? bindSites[k].resolvedSym : null)) return true;
	}
	return false;
}

function localAssignedAt(site: Node): Symbol | null {
	return site.kind == NodeKind.BinaryExpr ? getIdentSym((site.data as BinaryExprData).left) : null;
}

function restsOnLocal(p: Partitions, vid: int32, local: Symbol | null): boolean {
	const id = variableId(p, local);
	if (id < 0) return false;
	if (id != vid) restsOn[vid].push(id);
	return true;
}

// A view rebound after its declaration may point at a target owned only by a local bound later,
// which its block's end releases while the view still reads it.
function bindsOwnerThatCanHold(site: Node, view: Symbol | null, held: Type | null): boolean {
	if (site.kind != NodeKind.VariableDecl || site.resolvedSym == null || site.resolvedSym === view) return false;
	const init = (site.data as VariableDeclData).initializer;
	if (init != null && readsUnownedEdge(skipConvDfa(init))) return false;
	return analysis!.rcOf(site.resolvedSym.symbolType).needsCleanup && canOwn(analysis!, held, site.resolvedSym.symbolType);
}

function reassignedAfter(p: Partitions, vid: int32, time: int32): boolean {
	for (let k = 0; k < writeSites.length; k += 1) {
		const site = writeSites[k];
		if (writeTimes[k] > time && site.kind == NodeKind.BinaryExpr && isAssignOp((site.data as BinaryExprData).operator) && variableId(p, getIdentSym((site.data as BinaryExprData).left)) == vid) return true;
	}
	return false;
}

function assignsUnownedView(p: Partitions, vid: int32, site: Node): boolean {
	if (site.kind != NodeKind.BinaryExpr) return false;
	const id = variableId(p, getIdentSym((site.data as BinaryExprData).left));
	if (id < 0 || !unownedViews[id]) return false;
	if (id != vid) restsOn[vid].push(id);
	return true;
}

// A binding read through another Unowned view moves nothing only while that view is a cursor too,
// so the decision rests on it and is dropped with it (dropViewsResting).
function bindsLentValue(p: Partitions, vid: int32, site: Node): boolean {
	if (site.kind != NodeKind.VariableDecl) return false;
	const roots: Symbol[] = [];
	allRoots(p, (site.data as VariableDeclData).initializer, roots);
	if (roots.length == 0) return false;
	const rests: int32[] = [];
	for (const r of roots) {
		const id = variableId(p, r);
		if (id < 0) return false;
		const lentParam = (p.vars[id].flags & VF_IS_PARAM) != 0 && r.symbolKind == SymbolKind.Parameter && borrowedParam(r);
		if (!lentParam && !unownedViews[id]) return false;
		if (!lentParam && id != vid) rests.push(id);
	}
	for (const id of rests) restsOn[vid].push(id);
	return true;
}

function dropViewsResting(p: Partitions, chosen: Symbol[]): Symbol[] {
	let kept = chosen;
	let changed = true;
	while (changed) {
		changed = false;
		const next: Symbol[] = [];
		for (const sym of kept) {
			const id = variableId(p, sym);
			if (restsOn[id].some((r: int32): boolean => kept.indexOf(p.vars[r].sym) < 0)) changed = true;
			else next.push(sym);
		}
		kept = next;
	}
	return kept;
}

function connectStore(p: Partitions, targets: Symbol[], destType: Type | null, src: Node): void {
	if (!containsPointer(destType, 0)) return;
	const sources: Symbol[] = [];
	allRoots(p, src, sources);
	for (const t of targets) {
		for (const s of sources) { ufConnect(p, t, s); }
	}
}

function callFormals(call: Node): readonly Unowned<Type>[] | null {
	const sym = call.resolvedSym;
	if (sym == null || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return null;
	return calledRoutineType(call)!.typeChildren;
}

function callsFieldValue(callee: Node): boolean {
	const sym = callee.resolvedSym;
	if (sym != null) return sym.symbolKind != SymbolKind.Function && sym.symbolKind != SymbolKind.Method;
	return callee.nodeType != null && callee.nodeType.kind == TypeKind.Function;
}

function readOnlyFormal(formals: readonly Unowned<Type>[] | null, i: int32): boolean {
	return formals != null && i < formals.length && isReadonlyView(formals[i]);
}

function sinkFormal(formals: readonly Unowned<Type>[] | null, i: int32): boolean {
	return formals != null && i < formals.length && isSinkTypeForParam(formals[i]);
}

function isViewArg(arg: Node): boolean {
	if (isReadonlyView(arg.nodeType)) return true;
	return arg.kind == NodeKind.Identifier && arg.resolvedSym != null && isReadonlyView(arg.resolvedSym.symbolType);
}

function potentialMutationViaArg(p: Partitions, arg: Node, formal: Type | null): void {
	if (arg == null || arg.kind == NodeKind.HiddenAddr) return;
	const shared = formal != null && formal.kind == TypeKind.Ref;
	if (shared ? !containsPointer(arg.nodeType, 0) : !holdsRefOrPtr(arg.nodeType)) return;
	const roots: Symbol[] = [];
	allRoots(p, arg, roots);
	for (const r of roots) { potentialMutation(p, r); }
}

function potentialMutationViaReceiver(p: Partitions, recv: Node): void {
	if (!containsPointer(recv.nodeType, 0)) return;
	const roots: Symbol[] = [];
	allRoots(p, recv, roots);
	for (const r of roots) { potentialMutation(p, r); }
}

// ===== destMightOwn — determines if dest OWNS data from src =====
// If dest owns → marked ownsData → cannot be cursor.
// If dest borrows → connected via union-find → cursor candidate.

function destMightOwn(w: WriteEffects, p: Partitions, destIdx: int32, src: Node): void {
	if (src == null) return;

	match (src.kind) {
		// Literals: harmless, no ownership
		NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral
		| NodeKind.NullLiteral | NodeKind.BigIntLiteral | NodeKind.RegexLiteral => {},

		// Conversions
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => convMightOwn(w, p, destIdx, src, (src.data as HiddenStdConvData).convExpr),
		NodeKind.TypeAssertion => convMightOwn(w, p, destIdx, src, (src.data as TypeAssertionData).asExpr),

		// Identifier: just a dependency (connect), unless in constructor context
		NodeKind.Identifier => {
			const lent = lentTempInit(p, src.resolvedSym);
			if (lent != null) {
				destMightOwn(w, p, destIdx, lent);
				return;
			}
			const srcId = variableId(p, src.resolvedSym);
			if (srcId < 0) {
				// Unknown variable (module-level, imported) — unsafe to alias
				if ((src.resolvedSym == null || !judgedImmutableModuleConst(src.resolvedSym)) && !lentModuleElement(p.vars[destIdx].sym!)) p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
			} else {
				ufConnect(p, p.vars[destIdx].sym, p.vars[srcId].sym);
				// [x] or {field: x} context — container owns a copy
				if (p.inConstructor > 0) {
					p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
				}
			}
		},

		// Field/array/deref access: recurse into base (borrowing)
		NodeKind.MemberExpr => destMightOwn(w, p, destIdx, (src.data as MemberExprData).object),
		NodeKind.ArrayAccess => destMightOwn(w, p, destIdx, (src.data as ArrayAccessData).array),
		NodeKind.HiddenDeref => destMightOwn(w, p, destIdx, (src.data as { expr: Node }).expr),
		NodeKind.HiddenAddr => destMightOwn(w, p, destIdx, (src.data as { expr: Node }).expr),

		// Conditional branches: recurse with inConditional flag
		NodeKind.ConditionalExpr => {
			const d = src.data as ConditionalExprData;
			p.inConditional += 1;
			destMightOwn(w, p, destIdx, d.ternaryConsequent);
			destMightOwn(w, p, destIdx, d.ternaryAlternate);
			p.inConditional -= 1;
		},

		// Object/array constructors: dest owns data
		NodeKind.ObjectLiteral => {
			const d = src.data as ObjectLiteralData;
			p.inConstructor += 1;
			for (const prop of d.properties) { destMightOwn(w, p, destIdx, prop); }
			p.inConstructor -= 1;
			p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
		},
		NodeKind.ArrayLiteral => {
			const d = src.data as ArrayLiteralData;
			p.inConstructor += 1;
			for (const elem of d.elements) { destMightOwn(w, p, destIdx, elem); }
			p.inConstructor -= 1;
			p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
		},

		// Closures: dest owns data
		NodeKind.ArrowFunction | NodeKind.FunctionExpr => {
			p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
		},

		// Calls: return value is constructed → dest owns data
		NodeKind.CallExpr | NodeKind.NewExpr => {
			if (readsUnownedEdge(src)) {
				destMightOwn(w, p, destIdx, (src.data as CallExprData).arguments[0]);
			} else if (isViewCall(src)) {
				for (const a of lentSources(src)) { destMightOwn(w, p, destIdx, a); }
			} else {
				p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
			}
		},

		// Move: explicit ownership transfer
		NodeKind.MoveExpr => {
			p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
		},

		// Spread: dest owns
		NodeKind.SpreadExpr => {
			p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
		},

		// Anything else: conservative — prevent cursor
		_ => {
			p.vars[destIdx].flags = p.vars[destIdx].flags | VF_PREVENT_CURSOR;
		},
	};
}

// ===== Pass 1: computeLiveRanges =====
// Walk AST to register variables and compute alive ranges.
// Must traverse in the same order as pass 2 for consistent abstractTime.

function destroyHookOf(st: InstantiationState, t: Type | null): Symbol | null {
	if (t == null) return null;
	const instance = lookupInstanceHook(st, t, AttachedOp.AttachedDestructor);
	if (instance != null) return instance;
	const declared = unwrapRef(t);
	return declared.sym != null ? getAttachedOp(unwrapRef(declared.sym.symbolType), AttachedOp.AttachedDestructor) : null;
}

function isClassRef(t: Type | null): boolean {
	if (t == null) return false;
	return t.kind == TypeKind.Ref || unwrapRefNullUnion(t) != null;
}

function convMightOwn(w: WriteEffects, p: Partitions, destIdx: int32, conv: Node, operand: Node): void {
	const made = destroyHookOf(writesInstantiation(w), conv.nodeType);
	if (made != null && !isClassRef(conv.nodeType) && made != destroyHookOf(writesInstantiation(w), operand != null ? operand.nodeType : null)) {
		p.vars[destIdx].flags = p.vars[destIdx].flags | VF_OWNS_DATA;
		return;
	}
	destMightOwn(w, p, destIdx, operand);
}

function markReassigned(p: Partitions, vid: int32): void {
	p.vars[vid].flags = p.vars[vid].flags | VF_IS_REASSIGNED;
	if (p.inConditional > 0 && p.inLoop > 0) {
		p.vars[vid].flags = p.vars[vid].flags | VF_IS_COND_REASSIGNED;
	}
}

function liveRanges(p: Partitions, node: Node | null): void {
	if (node == null) return;
	p.abstractTime += 1;

	match (node.kind) {
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			liveRanges(p, d.initializer);
			if (d.initializer != null && node.resolvedSym != null && isViewCall(d.initializer) && hasFlag(node.resolvedSym, SymbolFlag.HoistedCall)) {
				p.lentTemps.push(node.resolvedSym);
				p.lentInits.push(d.initializer);
			}
			// A global is never a cursor candidate: the module owns it for the whole program.
			if (node.resolvedSym != null && !hasFlag(node.resolvedSym, SymbolFlag.Global)) registerVariable(p, node.resolvedSym, false);
			// Declared in loop body → effectively reassigned each iteration
			if (p.inLoop > 0 && d.initializer != null) {
				const vid = variableId(p, node.resolvedSym);
				if (vid >= 0) markReassigned(p, vid);
			}
		},

		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			liveRanges(p, d.left);
			liveRanges(p, d.right);
			if (d.operator == "=") {
				const lhs = getIdentSym(d.left);
				if (lhs != null) {
					const vid = variableId(p, lhs);
					if (vid >= 0) {
						p.vars[vid].flags = p.vars[vid].flags | VF_ASSIGNED;
						// Track single reassignment source (for it = it.next pattern)
						const rhs = getIdentSym(d.right);
						if (rhs != null && (p.vars[vid].reassignedTo == null || p.vars[vid].reassignedTo == rhs)) {
							p.vars[vid].reassignedTo = rhs;
							if (p.inConditional > 0 && p.inLoop > 0) {
								p.vars[vid].flags = p.vars[vid].flags | VF_IS_COND_REASSIGNED;
							}
						} else {
							markReassigned(p, vid);
						}
					}
				}
			}
		},

		NodeKind.Identifier => {
			p.abstractTime -= 1; // Symbols don't advance time
			// Auto-register referenced variables not yet seen (params, outer scope).
			// Treat as "external" — alive for the full function, never a cursor candidate.
			if (node.resolvedSym != null && !hasFlag(node.resolvedSym, SymbolFlag.Global)) {
				registerVariable(p, node.resolvedSym, true);
			}
			const id = variableId(p, node.resolvedSym);
			if (id >= 0) {
				if (p.abstractTime > p.vars[id].aliveEnd) p.vars[id].aliveEnd = p.abstractTime;
				if (p.abstractTime < p.vars[id].aliveStart) p.vars[id].aliveStart = p.abstractTime;
			}
			if (node.resolvedSym != null) keepAlive(p, holderNames.get(node.resolvedSym!));
		},

		NodeKind.CallExpr => {
			const d = node.data as CallExprData;
			liveRanges(p, d.callee);
			for (const arg of d.arguments) { liveRanges(p, arg); }
		},

		// Loops: traverse twice for soundness (mutation after borrow in same loop iteration)
		NodeKind.WhileStmt => {
			const d = node.data as WhileStmtData;
			liveRanges(p, d.whileCondition);
			liveRanges(p, d.whileBody);
			p.inLoop += 1;
			liveRanges(p, d.whileCondition);
			liveRanges(p, d.whileBody);
			p.inLoop -= 1;
			liveRanges(p, d.whileCondition); // condition alive longer than body
		},
		NodeKind.ForStmt => {
			const d = node.data as ForStmtData;
			liveRanges(p, d.forInit);
			liveRanges(p, d.forCondition);
			liveRanges(p, d.forUpdate);
			liveRanges(p, d.forBody);
			p.inLoop += 1;
			liveRanges(p, d.forInit);
			liveRanges(p, d.forCondition);
			liveRanges(p, d.forUpdate);
			liveRanges(p, d.forBody);
			p.inLoop -= 1;
		},
		NodeKind.DoWhileStmt => {
			const d = node.data as DoWhileStmtData;
			liveRanges(p, d.doBody);
			liveRanges(p, d.doCondition);
			p.inLoop += 1;
			liveRanges(p, d.doBody);
			liveRanges(p, d.doCondition);
			p.inLoop -= 1;
		},

		// Conditionals
		NodeKind.IfStmt => {
			const d = node.data as IfStmtData;
			liveRanges(p, d.condition);
			p.inConditional += 1;
			liveRanges(p, d.consequent);
			liveRanges(p, d.alternate);
			p.inConditional -= 1;
		},
		NodeKind.SwitchStmt => {
			const d = node.data as SwitchStmtData;
			liveRanges(p, d.switchDisc);
			p.inConditional += 1;
			for (const c of d.switchCases) { liveRanges(p, c); }
			p.inConditional -= 1;
		},
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			liveRanges(p, d.ternaryCondition);
			p.inConditional += 1;
			liveRanges(p, d.ternaryConsequent);
			liveRanges(p, d.ternaryAlternate);
			p.inConditional -= 1;
		},

		// Inner functions: skip (different scope)
		NodeKind.FunctionDecl | NodeKind.ArrowFunction | NodeKind.FunctionExpr | NodeKind.MethodDecl | NodeKind.ConstructorDecl
			| NodeKind.ClassDecl | NodeKind.ActorDecl | NodeKind.TestDecl => {
			p.abstractTime -= 1;
			keepAlive(p, closureNames.get(node));
		},

		// Compound traversal
		NodeKind.BlockStmt => {
			for (const s of (node.data as BlockStmtData).statements) { liveRanges(p, s); }
		},
		NodeKind.Program => {
			for (const s of (node.data as ProgramData).programStmts) { liveRanges(p, s); }
		},
		NodeKind.ExprStmt => liveRanges(p, (node.data as ExprStmtData).expr),
		NodeKind.ReturnStmt => liveRanges(p, (node.data as ReturnStmtData).argument),
		NodeKind.ThrowStmt => liveRanges(p, (node.data as ThrowStmtData).throwArg),
		NodeKind.TryCatchStmt => {
			const d = node.data as TryCatchStmtData;
			liveRanges(p, d.tryBody);
			if (d.catchBody != null) registerVariable(p, node.resolvedSym, false);
			liveRanges(p, d.catchBody);
			liveRanges(p, d.finallyBody);
		},
		NodeKind.SwitchCase => {
			const d = node.data as SwitchCaseData;
			for (const t of d.caseTests) { liveRanges(p, t); }
			for (const s of d.caseStmts) { liveRanges(p, s); }
		},
		NodeKind.MemberExpr => liveRanges(p, (node.data as MemberExprData).object),
		NodeKind.ArrayAccess => {
			const d = node.data as ArrayAccessData;
			liveRanges(p, d.array);
			liveRanges(p, d.index);
		},
		NodeKind.ObjectLiteral => {
			for (const prop of (node.data as ObjectLiteralData).properties) { liveRanges(p, prop); }
		},
		NodeKind.ArrayLiteral => {
			for (const elem of (node.data as ArrayLiteralData).elements) { liveRanges(p, elem); }
		},
		NodeKind.UnaryExpr => liveRanges(p, (node.data as { unaryOp: string, operand: Node }).operand),
		NodeKind.SpreadExpr => liveRanges(p, (node.data as SpreadExprData).spreadArg),
		NodeKind.MoveExpr => liveRanges(p, (node.data as MoveExprData).moveArg),
		NodeKind.NewExpr => {
			const d = node.data as NewExprData;
			liveRanges(p, d.newCallee);
			for (const a of d.newArguments) { liveRanges(p, a); }
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			liveRanges(p, (node.data as HiddenStdConvData).convExpr);
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => {
			liveRanges(p, (node.data as { expr: Node }).expr);
		},
		NodeKind.TypeAssertion => {
			liveRanges(p, (node.data as TypeAssertionData).asExpr);
		},
		NodeKind.ExportDecl => {
			liveRanges(p, (node.data as ExportDeclData).exportedDecl);
		},
		// Default: descend via canonical walker so live ranges of variables
		// referenced inside unknown kinds (future expr/stmt forms) are still
		// tracked. Inner function bodies are explicitly handled above and
		// terminate recursion — forEachChild will still hand them to us, but
		// the match routes them to the skip branch on re-entry.
		_ => { forEachChild(node, (child: Node): void => { liveRanges(p, child); }); },
	};
}

function keepAlive(p: Partitions, names: Symbol[] | null): void {
	if (names == null) return;
	const reached = new HashSet<Symbol>();
	const pending: Symbol[] = names!.slice(0);
	while (pending.length > 0) {
		const sym = pending.pop()!;
		if (reached.has(sym)) continue;
		reached.add(sym);
		const id = variableId(p, sym);
		if (id >= 0 && p.abstractTime > p.vars[id].aliveEnd) p.vars[id].aliveEnd = p.abstractTime;
		const held = holderNames.get(sym);
		if (held != null) for (const h of held!) pending.push(h);
	}
}

// ===== Captures: closures a routine creates =====

function isNestedRoutine(n: Node): boolean {
	return n.kind == NodeKind.FunctionDecl || n.kind == NodeKind.ArrowFunction || n.kind == NodeKind.FunctionExpr || n.kind == NodeKind.MethodDecl
		|| n.kind == NodeKind.ConstructorDecl || n.kind == NodeKind.ClassDecl || n.kind == NodeKind.ActorDecl;
}

function closureLiteral(n: Node | null): Node | null {
	if (n == null) return null;
	const t = skipConvDfa(n);
	return t.kind == NodeKind.ArrowFunction || t.kind == NodeKind.FunctionExpr ? t : null;
}

function assignedLocal(target: Node | null): void {
	if (target == null) return;
	let t = skipConvDfa(target);
	while (t.kind == NodeKind.HiddenDeref || t.kind == NodeKind.HiddenAddr) t = skipConvDfa((t.data as { expr: Node }).expr);
	if (t.kind == NodeKind.Identifier && t.resolvedSym != null) assignedInClosures.push(t.resolvedSym!);
}

function namesOf(routine: Node): Symbol[] {
	const names: Symbol[] = [];
	const seen = new HashSet<Symbol>();
	const step = (n: Node): void => {
		match (n.kind) {
			NodeKind.Identifier => {
				const sym = n.resolvedSym;
				if (sym != null && !hasFlag(sym!, SymbolFlag.Global) && !seen.has(sym!)) {
					seen.add(sym!);
					names.push(sym!);
				}
			},
			NodeKind.BinaryExpr => {
				const bd = n.data as BinaryExprData;
				if (isAssignOp(bd.operator)) assignedLocal(bd.left);
			},
			NodeKind.UpdateExpr => assignedLocal((n.data as { updateOp: string, updateArg: Node, isPrefix: boolean }).updateArg),
			NodeKind.HiddenAddr => assignedLocal(n),
			NodeKind.OutExpr => assignedLocal((n.data as { outArg: Node }).outArg),
			_ => {},
		};
		forEachChild(n, step);
	};
	forEachChild(routine, step);
	return names;
}

function levelHolders(body: Node, out: Symbol[]): void {
	const step = (n: Node): void => {
		if (n.kind == NodeKind.FunctionDecl) {
			if (n.resolvedSym != null) out.push(n.resolvedSym!);
			return;
		}
		if (isNestedRoutine(n)) return;
		if (n.kind == NodeKind.VariableDecl && n.resolvedSym != null && closureLiteral((n.data as VariableDeclData).initializer) != null) out.push(n.resolvedSym!);
		forEachChild(n, step);
	};
	step(body);
}

function moduleRoutines(body: Node): HashSet<Node> {
	const own = new HashSet<Node>();
	if (body.kind != NodeKind.Program) return own;
	for (const stmt of (body.data as ProgramData).programStmts) {
		const decl = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
		if (decl.kind == NodeKind.FunctionDecl || decl.kind == NodeKind.ClassDecl || decl.kind == NodeKind.ActorDecl) own.add(decl);
		else if (decl.kind == NodeKind.VariableDecl) {
			const lit = closureLiteral((decl.data as VariableDeclData).initializer);
			if (lit != null) own.add(lit!);
		}
	}
	return own;
}

function literalSuspends(lit: Node): boolean {
	const flags = routineFlagSet(routineFlags(lit));
	return flags.has(RoutineFlag.Async) || flags.has(RoutineFlag.Generator) || lit.flags.has(NodeFlag.WasAsync);
}

function scanClosures(w: WriteEffects, body: Node | null, top: boolean, outer: HashSet<Symbol>[]): void {
	if (body == null || (!top && envEscapes)) return;
	const moduleScope = top ? moduleRoutines(body) : new HashSet<Node>();
	const level: Symbol[] = [];
	levelHolders(body, level);
	const holders = new HashSet<Symbol>();
	for (const h of level) holders.add(h);
	const visible: HashSet<Symbol>[] = [];
	for (const h of outer) visible.push(h);
	visible.push(holders);
	const isVisible = (sym: Symbol): boolean => {
		for (const s of visible) {
			if (s.has(sym)) return true;
		}
		return false;
	};
	const isHolder = (n: Node): boolean => n.kind == NodeKind.Identifier && n.resolvedSym != null && isVisible(n.resolvedSym!);
	const routine = (lit: Node, holder: Symbol | null): void => {
		if (literalSuspends(lit)) envEscapes = true;
		if (top && !moduleScope.has(lit)) {
			const names = namesOf(lit);
			closureNames.set(lit, names);
			if (holder != null) holderNames.set(holder!, names);
			for (const sym of names) capturedLocals.push(sym);
		}
		scanClosures(w, routineBody(lit), false, visible);
	};
	const step = (n: Node): void => {
		match (n.kind) {
			NodeKind.ArrowFunction | NodeKind.FunctionExpr => {
				envEscapes = true;
				routine(n, null);
			},
			NodeKind.FunctionDecl => routine(n, n.resolvedSym),
			NodeKind.MethodDecl | NodeKind.ConstructorDecl | NodeKind.ClassDecl | NodeKind.ActorDecl => {
				envEscapes = true;
				routine(n, null);
			},
			NodeKind.Identifier => {
				if (n.resolvedSym != null && isVisible(n.resolvedSym!)) envEscapes = true;
			},
			NodeKind.VariableDecl => {
				const lit = closureLiteral((n.data as VariableDeclData).initializer);
				if (lit != null && n.resolvedSym != null) routine(lit!, n.resolvedSym);
				else forEachChild(n, step);
			},
			NodeKind.CallExpr => {
				const cd = n.data as CallExprData;
				if (cd.callee != null) {
					const callee = skipConvDfa(cd.callee);
					const lit = closureLiteral(callee);
					if (lit != null) routine(lit!, null);
					else if (!isHolder(callee)) step(cd.callee);
				}
				for (let ai = 0; ai < cd.arguments.length; ai += 1) {
					const a = cd.arguments[ai];
					if (a == null) continue;
					const lit = closureLiteral(a);
					if (lit == null && !isHolder(skipConvDfa(a))) {
						step(a);
						continue;
					}
					if (retainsArg(w, n, ai as int32)) envEscapes = true;
					if (lit != null) routine(lit!, null);
				}
			},
			_ => forEachChild(n, step),
		};
	};
	step(body);
}

function preventCaptures(p: Partitions): void {
	for (const sym of assignedInClosures) {
		const id = variableId(p, sym);
		if (id >= 0) p.vars[id].flags = p.vars[id].flags | VF_PREVENT_CURSOR | VF_IS_REASSIGNED | VF_ASSIGNED;
	}
	if (!envEscapes) return;
	for (const sym of capturedLocals) {
		const id = variableId(p, sym);
		if (id >= 0) p.vars[id].flags = p.vars[id].flags | VF_PREVENT_CURSOR | VF_ASSIGNED;
	}
}

// ===== Pass 2: traverse (build graphs) =====

// A for-of binding over an owned element is a lent view at any scope, so a global source
// does not prevent the cursor; writtenWhileAlive still refuses it when the body can write the source.
function lentOwnedElement(sym: Symbol): boolean {
	return hasFlag(sym, SymbolFlag.ForVar) && ownedEdgeOf(sym.symbolType) != null;
}

function lentModuleElement(sym: Symbol): boolean {
	return lentOwnedElement(sym) || (hasFlag(sym, SymbolFlag.ForVar) && isHandleType(sym.symbolType));
}

function unassignedTemp(p: Partitions, id: int32): boolean {
	const v = p.vars[id];
	return v.sym != null && v.sym.symbolKind == SymbolKind.Temp && (v.flags & VF_ASSIGNED) == 0 && v.reassignedTo == null;
}

// NIM-REF AN-41: an Unowned target is owned by no location the read names, so what writes or ends
// its holder leaves it alive and only a release in the live range decides the view.
function bindEdgeRead(destId: int32): void {
	boundByEdgeRead[destId] = true;
	unownedViews[destId] = true;
	if (!borrowedSlots[destId].includes(UNOWNED_TARGET_SLOT)) borrowedSlots[destId].push(UNOWNED_TARGET_SLOT);
}

function readsOnlyEdges(id: int32): boolean {
	return boundByEdgeRead[id] && !boundOtherwise[id];
}

function deps(w: WriteEffects, p: Partitions, dest: Symbol | null, src: Node): void {
	const destId = variableId(p, dest);
	if (destId < 0) return;
	if (src == null) return;

	if (containsPointer(dest!.symbolType, 0) && readsUnownedEdge(skipConvDfa(src))) {
		bindEdgeRead(destId);
		return;
	}
	boundOtherwise[destId] = true;
	// Classify: does dest own data or borrow?
	destMightOwn(w, p, destId, src);
	sourceSlots(w, p, src, borrowedSlots[destId]);
	const viewsThroughEdges = containsPointer(dest!.symbolType, 0);
	if (viewsThroughEdges && (holdsUnownedRead(src) || borrowedSlots[destId].includes(UNOWNED_TARGET_SLOT))) unownedViews[destId] = true;

	// Source checks: prevent cursor when borrowing from unsafe sources
	const srcRoots: Symbol[] = [];
	allRoots(p, src, srcRoots);
	const named = getIdentSym(skipConvDfa(src));
	for (const srcSym of srcRoots) {
		if (srcSym == dest) continue; // self-assign ok (it = it.next)
		const borrowedId = variableId(p, srcSym);
		if (srcSym == named && borrowedId >= 0 && (p.vars[borrowedId].flags & VF_IS_PARAM) == 0 && isCursorSlot(dest!.symbolType) && isOwningRef(srcSym.symbolType)) {
			explicitBorrows.push({ dest: dest!, src: srcSym, at: p.abstractTime });
		}
		const viewedId = variableId(p, srcSym);
		if (viewsThroughEdges && viewedId >= 0 && unownedViews[viewedId]) unownedViews[destId] = true;
		if (hasFlag(srcSym, SymbolFlag.Global)) {
			if (!judgedImmutableModuleConst(srcSym) && !lentModuleElement(dest!)) p.vars[destId].flags = p.vars[destId].flags | VF_ALIASES_GLOBAL;
			continue;
		}
		const srcId = variableId(p, srcSym);
		if (srcId >= 0 && isViewVar(p, destId) && isViewVar(p, srcId)) {
			if ((p.vars[srcId].flags & VF_IS_PARAM) == 0) viewSources[destId].push(srcId);
			continue;
		}
		if (srcId >= 0) {
			// Source lives shorter than dest → can't borrow
			if ((p.vars[srcId].flags & VF_IS_PARAM) == 0 &&
				p.vars[srcId].aliveEnd < p.vars[destId].aliveEnd) {
				p.vars[destId].flags = p.vars[destId].flags | VF_PREVENT_CURSOR;
			}
			if ((p.vars[srcId].flags & VF_ALIASES_GLOBAL) != 0 && lentModuleElement(dest!)) {
				for (const slot of borrowedSlots[srcId]) {
					if (slot.startsWith("G:") && !borrowedSlots[destId].includes(slot)) borrowedSlots[destId].push(slot);
				}
			}
			// Source is reassigned or prevented → can't borrow
			const srcStops = VF_IS_REASSIGNED | VF_PREVENT_CURSOR | (lentModuleElement(dest!) ? 0 : VF_ALIASES_GLOBAL);
			if ((p.vars[srcId].flags & srcStops) != 0 && !(hasFlag(dest!, SymbolFlag.ForVar) && unassignedTemp(p, srcId))) {
				p.vars[destId].flags = p.vars[destId].flags | VF_PREVENT_CURSOR;
			}
			// Source reassigned to different target → can't borrow
			if (p.vars[srcId].reassignedTo != null && p.vars[srcId].reassignedTo != dest) {
				p.vars[destId].flags = p.vars[destId].flags | VF_PREVENT_CURSOR;
			}
		}
	}
}

function writeThroughPath(p: Partitions, target: Node): Symbol[] {
	const roots: Symbol[] = [];
	allRoots(p, target, roots);
	if (target.kind != NodeKind.Identifier) {
		for (const r of roots) potentialMutation(p, r);
	}
	return roots;
}

function trav(w: WriteEffects, p: Partitions, node: Node | null): void {
	if (node == null) return;
	p.abstractTime += 1;

	match (node.kind) {
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			// Initializer is an assignment source (for pretendOwnsData on [x], {x})
			p.inAsgnSource += 1;
			trav(w, p, d.initializer);
			p.inAsgnSource -= 1;
			if (node.resolvedSym != null && d.initializer != null) {
				connectStore(p, [node.resolvedSym], node.resolvedSym.symbolType, d.initializer);
			}
			deps(w, p, node.resolvedSym, d.initializer);
			recordBind(p, node);
		},

		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			trav(w, p, d.left);
			if (d.operator == "=") {
				p.inAsgnSource += 1;
				trav(w, p, d.right);
				p.inAsgnSource -= 1;

				const lhsRoots = writeThroughPath(p, d.left);
				if (d.left.kind == NodeKind.Identifier || !holdsOnlyReadonlyViews(d.left.nodeType)) connectStore(p, lhsRoots, d.left.nodeType, d.right);
				recordWrite(p, node);

				// Cursor deps for assignment
				const lhs = getIdentSym(d.left);
				if (lhs != null) deps(w, p, lhs, d.right);
			} else {
				trav(w, p, d.right);
				if (isAssignOp(d.operator)) writeThroughPath(p, d.left);
				recordWrite(p, node);
			}
		},
		NodeKind.UpdateExpr => {
			const target = (node.data as UpdateExprData).updateArg;
			trav(w, p, target);
			writeThroughPath(p, target);
		},

		NodeKind.Identifier => {
			p.abstractTime -= 1;
		},

		NodeKind.CallExpr => {
			const d = node.data as CallExprData;
			trav(w, p, d.callee);
			for (const arg of d.arguments) { trav(w, p, arg); }
			const checkedTarget = checkedScalarTarget(node);
			if (checkedTarget != null) writeThroughPath(p, checkedTarget);
			if (readsUnownedEdge(node)) return;

			const keptRoots: Symbol[] = [];
			const leavesGraph = callLeavesGraphAlone(w, p, node, keptRoots);
			if (leavesGraph) keepAliveToCall(p, keptRoots);

			const formals = callFormals(node);
			// Method call (obj.method(...)) → obj is potentially mutated
			if (!leavesGraph && d.callee != null && d.callee.kind == NodeKind.MemberExpr && !callsFieldValue(d.callee)) {
				const obj = (d.callee.data as MemberExprData).object;
				const receiverIsFirstArgument = node.flags.has(NodeFlag.ExtCall) && !node.flags.has(NodeFlag.ExtStatic);
				if (receiverIsFirstArgument) {
					if (formals != null && formals.length > 0 && formals[0].kind == TypeKind.Var) {
						throw new Error(`internal: '.${(d.callee.data as MemberExprData).property}' takes its receiver by var but reached cursor inference as a member call, where no address marks the receiver written`);
					}
					if (!readOnlyFormal(formals, 0) && !sinkFormal(formals, 0) && !isViewArg(obj)) potentialMutationViaReceiver(p, obj);
				} else {
					const objRoots: Symbol[] = [];
					allRoots(p, obj, objRoots);
					for (const r of objRoots) { potentialMutation(p, r); }
				}
			}

			// HiddenAddr arguments → callee receives mutable pointer (var param)
			for (const arg of d.arguments) {
				if (arg != null && arg.kind == NodeKind.HiddenAddr) {
					const addrRoots: Symbol[] = [];
					allRoots(p, (arg.data as { expr: Node }).expr, addrRoots);
					for (const r of addrRoots) {
						potentialMutation(p, r);
						// Also prevent cursor on the variable itself
						const vid = variableId(p, r);
						if (vid >= 0) {
							p.vars[vid].flags = p.vars[vid].flags | VF_PREVENT_CURSOR | VF_ASSIGNED;
						}
					}
				}
			}
			const receiverFormals = node.flags.has(NodeFlag.ExtCall) ? 1 : 0;
			const readsArguments = leavesGraph || storesUnownedEdge(node) || readsArrayData(node);
			for (let ai = 0; ai < d.arguments.length; ai += 1) {
				const fi = ai + receiverFormals;
				if (!readsArguments && !readOnlyFormal(formals, fi) && !sinkFormal(formals, fi) && !isViewArg(d.arguments[ai])) potentialMutationViaArg(p, d.arguments[ai], formals != null && fi < formals.length ? formals[fi] : null);
			}
			recordWrite(p, node);
		},

		// Loops: double traverse for soundness
		NodeKind.WhileStmt => {
			const d = node.data as WhileStmtData;
			trav(w, p, d.whileCondition);
			trav(w, p, d.whileBody);
			trav(w, p, d.whileCondition);
			trav(w, p, d.whileBody);
			trav(w, p, d.whileCondition);
		},
		NodeKind.ForStmt => {
			const d = node.data as ForStmtData;
			trav(w, p, d.forInit);
			trav(w, p, d.forCondition);
			trav(w, p, d.forUpdate);
			trav(w, p, d.forBody);
			trav(w, p, d.forInit);
			trav(w, p, d.forCondition);
			trav(w, p, d.forUpdate);
			trav(w, p, d.forBody);
		},
		NodeKind.DoWhileStmt => {
			const d = node.data as DoWhileStmtData;
			trav(w, p, d.doBody);
			trav(w, p, d.doCondition);
			trav(w, p, d.doBody);
			trav(w, p, d.doCondition);
		},

		// Object/array in assignment source → elements pretend to own data
		NodeKind.ArrayLiteral => {
			const d = node.data as ArrayLiteralData;
			for (const elem of d.elements) { trav(w, p, elem); }
			if (p.inAsgnSource > 0) {
				for (const elem of d.elements) {
					const eid = variableId(p, getIdentSym(elem));
					if (eid >= 0) p.vars[eid].flags = p.vars[eid].flags | VF_OWNS_DATA;
				}
			}
		},
		NodeKind.ObjectLiteral => {
			const d = node.data as ObjectLiteralData;
			for (const prop of d.properties) { trav(w, p, prop); }
			if (p.inAsgnSource > 0) {
				for (const prop of d.properties) {
					const pid = variableId(p, getIdentSym(prop));
					if (pid >= 0) p.vars[pid].flags = p.vars[pid].flags | VF_OWNS_DATA;
				}
			}
		},

		// Move prevents cursoring of source
		NodeKind.MoveExpr => {
			trav(w, p, (node.data as MoveExprData).moveArg);
			recordBind(p, node);
			const mid = variableId(p, getIdentSym((node.data as MoveExprData).moveArg));
			if (mid >= 0) p.vars[mid].flags = p.vars[mid].flags | VF_PREVENT_CURSOR | VF_ASSIGNED;
		},

		// Inner functions: skip
		NodeKind.FunctionDecl | NodeKind.ArrowFunction | NodeKind.FunctionExpr | NodeKind.MethodDecl | NodeKind.ConstructorDecl
			| NodeKind.ClassDecl | NodeKind.ActorDecl | NodeKind.TestDecl => {
			p.abstractTime -= 1;
		},

		// Compound traversal (must match liveRanges order exactly)
		NodeKind.BlockStmt => {
			for (const s of (node.data as BlockStmtData).statements) { trav(w, p, s); }
		},
		NodeKind.Program => {
			for (const s of (node.data as ProgramData).programStmts) { trav(w, p, s); }
		},
		NodeKind.ExprStmt => trav(w, p, (node.data as ExprStmtData).expr),
		NodeKind.ReturnStmt => trav(w, p, (node.data as ReturnStmtData).argument),
		NodeKind.ThrowStmt => trav(w, p, (node.data as ThrowStmtData).throwArg),
		NodeKind.TryCatchStmt => {
			const d = node.data as TryCatchStmtData;
			trav(w, p, d.tryBody);
			trav(w, p, d.catchBody);
			trav(w, p, d.finallyBody);
		},
		NodeKind.IfStmt => {
			const d = node.data as IfStmtData;
			trav(w, p, d.condition);
			trav(w, p, d.consequent);
			trav(w, p, d.alternate);
		},
		NodeKind.SwitchStmt => {
			const d = node.data as SwitchStmtData;
			trav(w, p, d.switchDisc);
			for (const c of d.switchCases) { trav(w, p, c); }
		},
		NodeKind.SwitchCase => {
			const d = node.data as SwitchCaseData;
			for (const t of d.caseTests) { trav(w, p, t); }
			for (const s of d.caseStmts) { trav(w, p, s); }
		},
		NodeKind.MemberExpr => trav(w, p, (node.data as MemberExprData).object),
		NodeKind.ArrayAccess => {
			const d = node.data as ArrayAccessData;
			trav(w, p, d.array);
			trav(w, p, d.index);
		},
		NodeKind.UnaryExpr => trav(w, p, (node.data as { unaryOp: string, operand: Node }).operand),
		NodeKind.SpreadExpr => trav(w, p, (node.data as SpreadExprData).spreadArg),
		NodeKind.NewExpr => {
			const d = node.data as NewExprData;
			trav(w, p, d.newCallee);
			for (const a of d.newArguments) { trav(w, p, a); }
			for (const a of d.newArguments) { potentialMutationViaArg(p, a, null); }
			recordWrite(p, node);
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			trav(w, p, (node.data as HiddenStdConvData).convExpr);
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => {
			trav(w, p, (node.data as { expr: Node }).expr);
		},
		NodeKind.TypeAssertion => {
			trav(w, p, (node.data as TypeAssertionData).asExpr);
		},
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			trav(w, p, d.ternaryCondition);
			trav(w, p, d.ternaryConsequent);
			trav(w, p, d.ternaryAlternate);
		},
		NodeKind.ExportDecl => {
			trav(w, p, (node.data as ExportDeclData).exportedDecl);
		},
		// Default: descend via canonical walker so graph edges are built for
		// variables referenced inside unknown kinds. Keeps cursor inference
		// conservative: any use we miss defaults to "not a cursor" (owned),
		// which is always safe. Inner functions re-enter the match above and
		// hit the explicit skip branch.
		_ => { forEachChild(node, (child: Node): void => { trav(w, p, child); }); },
	};
}

// ===== Cursor Decision =====

function computeCursorDecisions(w: WriteEffects, p: Partitions, defs: LocalDefs): Symbol[] {
	const result: Symbol[] = [];
	let i = 0;
	while (i < p.vars.length) {
		const v = p.vars[i];
		// Skip params (handled separately in inject.ms)
		if ((v.flags & VF_IS_PARAM) != 0) { i += 1; continue; }
		// Must not own data, be prevented, or be conditionally reassigned
		const condReassigned = isViewVar(p, i) ? 0 : VF_IS_COND_REASSIGNED;
		if ((v.flags & (VF_OWNS_DATA | VF_NOT_A_BORROW | condReassigned)) != 0) {
			i += 1; continue;
		}

		// Check graph for dangerous mutation during cursor's lifetime
		const r = ufRoot(p, i);
		if (p.vars[r].con.kind == CK_ROOT_OF) {
			const g = p.graphs[p.vars[r].con.target];
			if (!readsOnlyEdges(i) && dangerousMutation(g, v)) { i += 1; continue; }
		}
		const slots = holdsAddress(v.sym) ? addressSlots(borrowedSlots[i]) : borrowedSlots[i].slice(0);
		if (borrowedSlots[i].length > 0) valueFieldSlots(w, v.sym != null ? v.sym.symbolType : null, slots);
		if (!readsOnlyEdges(i) && writtenWhileAlive(w, p, i, slots, defs)) { i += 1; continue; }
		if (unownedViews[i] && releasedWhileAlive(w, p, i, defs)) { i += 1; continue; }

		result.push(v.sym);
		i += 1;
	}
	let kept = result;
	let before = -1;
	while (kept.length != before) {
		before = kept.length;
		kept = dropViewsResting(p, dropViewsOfOwners(p, kept));
	}
	return kept;
}

function dropViewsOfOwners(p: Partitions, chosen: Symbol[]): Symbol[] {
	let kept = chosen;
	let changed = true;
	while (changed) {
		changed = false;
		const next: Symbol[] = [];
		for (const sym of kept) {
			const id = variableId(p, sym);
			let borrowsOwner = false;
			for (const src of viewSources[id]) {
				if (kept.indexOf(p.vars[src].sym) < 0) borrowsOwner = true;
			}
			if (borrowsOwner) changed = true;
			else next.push(sym);
		}
		kept = next;
	}
	return kept;
}

// ===== Public API =====

// Main entry point — called once per function body, before DRC injection.
export function inferCursors(w: WriteEffects, body: Node): LocalDefs | null {
	if (body == null) return null;
	if (body.kind != NodeKind.BlockStmt && body.kind != NodeKind.Program) return null;

	analysis = w;
	danglingCursors = [];
	try {
		const defs = callerDefsOf(w, body);
		for (const sym of inferCursorsIn(w, body, defs)) {
			if (cursorLog != null && !hasFlag(sym, SymbolFlag.Cursor)) cursorLog!.push(sym);
			setFlag(sym, SymbolFlag.Cursor);
		}
		return defs;
	} finally {
		analysis = null;
	}
}

export class CaptureCursors {
	lent: HashSet<Symbol>;
	envEscapes: boolean;
}

export function inferCaptureCursors(w: WriteEffects, body: Node, params: Symbol[] | null): CaptureCursors {
	const lent = new HashSet<Symbol>();
	if (body.kind != NodeKind.BlockStmt) return { lent, envEscapes: true };
	analysis = w;
	try {
		const chosen = inferCursorsIn(w, body, callerDefsOf(w, body));
		const captured = new HashSet<Symbol>();
		for (const sym of capturedLocals) captured.add(sym);
		for (const sym of chosen) {
			if (captured.has(sym)) lent.add(sym);
		}
		if (!envEscapes && params != null) {
			for (const p of params!) {
				if (captured.has(p) && !assignedInClosures.includes(p) && borrowedParam(p)) lent.add(p);
			}
		}
		return { lent, envEscapes };
	} finally {
		analysis = null;
	}
}

function borrowedParam(p: Symbol): boolean {
	const t = p.symbolType;
	return t != null && !isSinkTypeForParam(t) && t.kind != TypeKind.Var;
}

function inferCursorsIn(w: WriteEffects, body: Node, defs: LocalDefs): Symbol[] {
	const p = createPartitions();
	closureNames = new HashMap<Node, Symbol[]>();
	holderNames = new HashMap<Symbol, Symbol[]>();
	capturedLocals = [];
	assignedInClosures = [];
	envEscapes = false;
	scanClosures(w, body, true, []);

	// Pass 1: compute live ranges and register variables
	liveRanges(p, body);
	preventCaptures(p);

	// Reset time for pass 2 (consistent abstractTime required)
	p.abstractTime = 0;
	borrowedSlots = [];
	viewSources = [];
	unownedViews = [];
	boundByEdgeRead = [];
	boundOtherwise = [];
	restsOn = [];
	for (let i = 0; i < p.vars.length; i += 1) {
		borrowedSlots.push([]);
		viewSources.push([]);
		unownedViews.push(false);
		boundByEdgeRead.push(false);
		boundOtherwise.push(false);
		restsOn.push([]);
	}
	writeSites = [];
	writeTimes = [];
	bindSites = [];
	bindTimes = [];
	explicitBorrows = [];
	callerDefs = defs;

	// Pass 2: build union-find graphs and track mutations
	trav(w, p, body);
	noteReassignedSources(p);

	// Decision: which variables can safely be cursors?
	const chosen = computeCursorDecisions(w, p, defs);
	noteCursorsAcrossCallbacks(w, p, chosen);
	return chosen;
}

// NIM-REF CK-191: an explicit Cursor local whose source is reassigned while it is still read would read the destroyed object.
function noteReassignedSources(p: Partitions): void {
	for (const b of explicitBorrows) {
		const end = p.vars[variableId(p, b.dest)].aliveEnd;
		for (let k = 0; k < writeSites.length; k += 1) {
			const site = writeSites[k];
			if (writeTimes[k] <= b.at || writeTimes[k] > end || site.kind != NodeKind.BinaryExpr) continue;
			const d = site.data as BinaryExprData;
			if (d.operator != "=" || getIdentSym(d.left) != b.src) continue;
			danglingCursors.push({
				site,
				message: `'${b.src.name}' is reassigned while '${b.dest.name}' (a Cursor to it) is still read, so '${b.dest.name}' would read a destroyed object; read '${b.dest.name}' before reassigning '${b.src.name}', or declare '${b.dest.name}' without 'Cursor' so it keeps its own reference`,
			});
			break;
		}
	}
}

export function takeDanglingCursors(): DanglingCursor[] {
	const out = danglingCursors;
	danglingCursors = [];
	return out;
}

function noteCursorsAcrossCallbacks(w: WriteEffects, p: Partitions, chosen: Symbol[]): void {
	if (!collectsHeld(w)) return;
	for (const sym of chosen) {
		const i = variableId(p, sym);
		const v = p.vars[i];
		for (let k = 0; k < writeSites.length; k += 1) {
			if (writeTimes[k] >= v.aliveStart && writeTimes[k] <= v.aliveEnd && runsCallbacks(w, writeSites[k])) {
				noteHeldAcrossCallbacks(w, holdsAddress(sym) ? addressSlots(borrowedSlots[i]) : borrowedSlots[i]);
			}
		}
	}
}

// ===== Tests =====

function inferredIn(input: string, pick: (stmts: Node[]) => Node): Node {
	const result = parseSource(input, createDefineTable());
	if (!result.ok) return null as unknown as Node;
	const prog = result.value;
	const checker = checkProgram(prog);
	const ctx = makeCtx();
	const writes: WriteEffects = { tables: createWriteSummaries(createRoutineDecls(), [], checker.dispatchRegistry), checker, unit: "", rcOf: (t: Type | null): RcInfo => classifyType(t, ctx, false), aliasMemo: new HashMap<Type, HashMap<Type, int32>>() };
	const body = pick((prog.data as ProgramData).programStmts);
	inferCursors(writes, body);
	return body;
}

function inferredBody(input: string): Node {
	return inferredIn(input, (stmts: Node[]): Node => {
		if (stmts.length == 0 || stmts[0].kind != NodeKind.FunctionDecl) return null as unknown as Node;
		return (stmts[0].data as FunctionDeclData).fnBody;
	});
}

function inferredNamed(input: string, name: string): Node {
	return inferredIn(input, (stmts: Node[]): Node => {
		for (const stmt of stmts) {
			let decl = stmt;
			if (decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
			if (decl.kind == NodeKind.FunctionDecl && (decl.data as FunctionDeclData).fnName == name) return (decl.data as FunctionDeclData).fnBody;
		}
		return null as unknown as Node;
	});
}

const BOXES = "class Box { v: string; constructor(v: string) { this.v = v; } }\n"
	+ "class Holder { child: Box; constructor(s: string) { this.child = new Box(s); } }\n"
	+ "class Top { mid: Holder; mids: Holder[]; constructor() { this.mid = new Holder(\"i\"); this.mids = []; } }\n"
	+ "function replaceChild(h: Holder): void { h.child = new Box(\"n\"); }\n"
	+ "function replaceFirst(arr: Box[]): void { arr[0] = new Box(\"n\"); }\n"
	+ "function show(s: string): void { console.log(s); }\n";

function isCursorNamed(node: Node | null, name: string): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.VariableDecl && (node.data as VariableDeclData).declName == name) {
		return isCursorSym(node.resolvedSym);
	}
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found && isCursorNamed(child, name)) found = true; });
	return found;
}

// --- Retained tests (adapted for union-find) ---

test "local read-only borrow is cursor" {
	const body = inferredBody("function f(arr: string[]) { const x = arr.length; }");
	assert isCursorNamed(body, "x");
}

test "returned variable is cursor (return copies, safe)" {
	// With union-find: x borrows from arr, no ownership, no mutation.
	// DRC handles return via copy (isLastReadSafe returns false for cursors).
	const body = inferredBody("function f(arr: string[]) { const x = arr[0]; return x; }");
	assert isCursorNamed(body, "x");
}

test "call argument is cursor (call copies, safe)" {
	// x borrows from arr[0]. Passing to call: inject.ms copies (incref).
	// No mutation on arr's graph → cursor is safe.
	const body = inferredBody("function f(arr: string[]) { const x = arr[0]; take(x); }\nfunction take(s: string): void {}");
	assert isCursorNamed(body, "x");
}

test "assigned to another var: source is cursor, dest connects" {
	// x borrows from arr[0]. y = x → y connects to x's graph.
	// Both can be cursors if neither owns data.
	const body = inferredBody("function f(arr: string[]) { const x = arr[0]; const y = x; }");
	assert isCursorNamed(body, "x");
	assert isCursorNamed(body, "y");
}

test "let variable without reassignment is cursor" {
	// let is fine if never reassigned — union-find tracks reassignment, not declKind.
	const body = inferredBody("function f(arr: string[]) { let x = arr[0]; }");
	assert isCursorNamed(body, "x");
}

test "index-write through alias is not cursor even when alias is never read" {
	const body = inferredBody("function f() { const vn: Vec<number> = [1, 2]; const cn = vn; cn[0] = 7; console.log(vn[0]); }");
	assert !isCursorNamed(body, "cn");
}

test "call result is NOT cursor (owns data)" {
	const body = inferredBody("function f() { const x = getValue(); }");
	assert !isCursorNamed(body, "x");
}

test "member access with only read use is cursor" {
	const body = inferredBody("function f(obj: { name: string }) { const name = obj.name; if (name) {} }");
	assert isCursorNamed(body, "name");
}

test "thrown variable is cursor (throw copies, safe)" {
	const body = inferredBody("function f(arr: string[]) { const x = arr[0]; throw x; }");
	assert isCursorNamed(body, "x");
}

test "stored in object is NOT cursor (constructor context)" {
	const body = inferredBody("function f(arr: string[]) { const x = arr[0]; const obj = { val: x }; }");
	// x appears in ObjectLiteral — pretendOwnsData in inAsgnSource context
	// obj owns data (ObjectLiteral constructor), x gets ownsData via constructor context
	assert !isCursorNamed(body, "x");
}

test "DRC temp is inferred like any local" {
	const body = inferredBody("function f(arr: string[]) { const $tmp = arr[0]; }");
	assert isCursorNamed(body, "$tmp");
}

test "nested block cursor" {
	const body = inferredBody("function f(obj: { name: string }) { if (true) { const x = obj.name; } }");
	assert isCursorNamed(body, "x");
}

// --- New tests for union-find-specific features ---

test "source mutated during cursor lifetime: NOT cursor" {
	// x borrows from arr[0]. arr.push() mutates arr while x is alive → dangerousMutation.
	const body = inferredBody("function f(arr: string[]) { const x = arr[0]; arr.push(\"new\"); process(x); }");
	assert !isCursorNamed(body, "x");
}

test "source mutated BEFORE cursor: IS cursor" {
	// arr.push() happens before x borrows → mutation not in cursor lifetime.
	const body = inferredBody("function f(arr: string[]) { arr.push(\"new\"); const x = arr[0]; take(x); }\nfunction take(s: string): void {}");
	assert isCursorNamed(body, "x");
}

test "a variable reassigned unconditionally from a parameter is cursor" {
	const body = inferredBody("function f(arr: string[]) { let x = arr[0]; x = arr[1]; }");
	assert isCursorNamed(body, "x");
}

test "a variable that outlives the catch binding it reads is NOT cursor" {
	const body = inferredBody("function f(): string { let m = \"\"; try { throw new Error(\"x\"); } catch (e) { m = e.message; } return m; }");
	assert !isCursorNamed(body, "m");
}

test "new expression result is NOT cursor" {
	const body = inferredBody("function f() { const x = new Foo(); }");
	assert !isCursorNamed(body, "x");
}

test "object literal result is NOT cursor" {
	const body = inferredBody("function f() { const x = { a: 1, b: 2 }; }");
	assert !isCursorNamed(body, "x");
}

test "array literal result is NOT cursor" {
	const body = inferredBody("function f() { const x = [1, 2, 3]; }");
	assert !isCursorNamed(body, "x");
}

test "move expression prevents cursor" {
	const body = inferredBody("function f(arr: string[]) { const x = arr[0]; const y = move x; }");
	assert !isCursorNamed(body, "x");
}

test "connected variables share mutation graph" {
	// a borrows from arr. b borrows from a (connected).
	// arr.push mutates arr's graph → both a and b see it while they're alive.
	const body = inferredBody("function f(arr: string[]) { const a = arr[0]; const b = a; arr.push(\"x\"); process(a); process(b); }");
	assert !isCursorNamed(body, "a");
	assert !isCursorNamed(body, "b");
}

test "same-named declarations in sibling scopes are separate variables" {
	const body = inferredBody("function f(arr: string[]) { if (true) { const x = arr[0]; take(x); } else { const x = getValue(); } }\nfunction take(s: string): void {}\nfunction getValue(): string { return \"v\"; }");
	assert isCursorNamed(body, "x");
}

test "borrow from a module global is NOT cursor" {
	const body = inferredNamed(BOXES + "let g = new Holder(\"a\");\nfunction f(): void { const c = g.child; show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "borrow from an exported module global is NOT cursor" {
	const body = inferredNamed(BOXES + "export let g = new Holder(\"a\");\nfunction f(): void { const c = g.child; show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "passing the borrowed-from object to a function mutates its graph" {
	const body = inferredNamed(BOXES + "function f(h: Holder): void { const c = h.child; replaceChild(h); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "passing the array an element was borrowed from mutates its graph" {
	const body = inferredNamed(BOXES + "function f(boxes: Box[]): void { const b = boxes[0]; replaceFirst(boxes); show(b.v); }", "f");
	assert !isCursorNamed(body, "b");
}

test "passing a value without references keeps the borrow a cursor" {
	const body = inferredNamed(BOXES + "function f(h: Holder): void { const c = h.child; show(\"x\"); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

const SYS = "struct Curve { keys: Vec<float32>; }\nstruct Sys { curve: Curve; count: int32; }\nfunction alive(s: Sys): boolean { return s.count > 0; }\n";

test "passing a value struct that holds a Vec by value keeps the borrow a cursor" {
	const body = inferredNamed(SYS + "function f(all: Vec<Sys>): boolean { const s = all[0]; return alive(s); }", "f");
	assert isCursorNamed(body, "s");
}

test "passing a struct that holds a class by value ends the borrow" {
	const body = inferredNamed(BOXES + "struct Pack { box: Box; tags: Vec<int32>; }\nfunction look(p: Pack): void { show(p.box.v); }\nfunction f(all: Vec<Pack>): void { const p = all[0]; look(p); show(p.box.v); }", "f");
	assert !isCursorNamed(body, "p");
}

test "passing a struct that holds a Vec of class refs by value ends the borrow" {
	const body = inferredNamed(BOXES + "struct Bag { boxes: Vec<Box>; }\nfunction look(b: Bag): void { show(b.boxes[0].v); }\nfunction f(all: Vec<Bag>): void { const b = all[0]; look(b); show(b.boxes[0].v); }", "f");
	assert !isCursorNamed(body, "b");
}

const DEEP = "struct D1 { k: Vec<float32>; }\nstruct D2 { a: D1; }\nstruct D3 { a: D2; }\nstruct D4 { a: D3; }\nstruct D5 { a: D4; }\n"
	+ "struct D6 { a: D5; }\nstruct D7 { a: D6; }\nstruct D8 { a: D7; }\nstruct D9 { a: D8; }\nstruct D10 { a: D9; }\nfunction take(x: D10): boolean { return true; }\n";

test "passing a value struct nested ten levels deep by value keeps the borrow a cursor" {
	const body = inferredNamed(DEEP + "function f(all: Vec<D10>): boolean { const x = all[0]; return take(x); }", "f");
	assert isCursorNamed(body, "x");
}

test "passing a struct whose tenth level holds a class by value ends the borrow" {
	const body = inferredNamed(BOXES + "struct E1 { box: Box; }\nstruct E2 { a: E1; }\nstruct E3 { a: E2; }\nstruct E4 { a: E3; }\nstruct E5 { a: E4; }\n"
		+ "struct E6 { a: E5; }\nstruct E7 { a: E6; }\nstruct E8 { a: E7; }\nstruct E9 { a: E8; }\nstruct E10 { a: E9; }\n"
		+ "function look(x: E10): void { show(x.a.a.a.a.a.a.a.a.a.box.v); }\nfunction f(all: Vec<E10>): void { const x = all[0]; look(x); show(x.a.a.a.a.a.a.a.a.a.box.v); }", "f");
	assert !isCursorNamed(body, "x");
}

test "passing a struct that holds a Vec of itself by value keeps the borrow a cursor" {
	const body = inferredNamed("struct Tree { v: int32; kids: Vec<Tree>; }\nfunction size(t: Tree): int32 { return t.kids.length; }\nfunction f(all: Vec<Tree>): int32 { const t = all[0]; return size(t); }", "f");
	assert isCursorNamed(body, "t");
}

test "passing a struct that holds a Vec of itself and a class by value ends the borrow" {
	const body = inferredNamed(BOXES + "struct Tree { kids: Vec<Tree>; box: Box; }\nfunction look(t: Tree): void { show(t.box.v); }\nfunction f(all: Vec<Tree>): void { const t = all[0]; look(t); show(t.box.v); }", "f");
	assert !isCursorNamed(body, "t");
}

test "passing a struct that holds two classes referring to each other by value ends the borrow" {
	const body = inferredNamed("class A { b: B | null; constructor() { this.b = null; } }\nclass B { a: A | null; constructor() { this.a = null; } }\n"
		+ "struct Pair { a: A; tags: Vec<int32>; }\nfunction look(p: Pair): int32 { return p.tags.length; }\nfunction f(all: Vec<Pair>): int32 { const p = all[0]; return look(p); }", "f");
	assert !isCursorNamed(body, "p");
}

test "pushing the borrow into another array keeps it a cursor" {
	const body = inferredNamed(BOXES + "function f(src: Box[], dst: Box[]): void { const b = src[0]; dst.push(b); show(b.v); }", "f");
	assert isCursorNamed(body, "b");
}

test "passing the borrow to a sink parameter keeps it a cursor" {
	const body = inferredNamed(BOXES + "function keep(sink b: Box): void { show(b.v); }\nfunction f(h: Holder): void { const c = h.child; keep(c); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "passing the borrow through an overload whose implementation takes Readonly keeps it a cursor" {
	const body = inferredNamed(BOXES + "function look(b: Box): void;\nfunction look(b: Readonly<Box>): void;\nfunction look(b: Readonly<Box>): void { show(b.v); }\nfunction f(h: Holder): void { const c = h.child; look(c); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "passing the owner through an overload whose implementation mutates it ends the cursor" {
	const body = inferredNamed(BOXES + "function grab(h: Holder): void;\nfunction grab(h: Holder): void { replaceChild(h); }\nfunction f(h: Holder): void { const c = h.child; grab(h); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a string method called on the borrow keeps it a cursor" {
	const body = inferredNamed("function f(names: string[], text: string): int32 { let i = 0; let n = 0; while (i < names.length) { const s = names[i]; i = i + 1; if (s.charCodeAt(0) == text.charCodeAt(0)) n = n + 1; } return n; }", "f");
	assert isCursorNamed(body, "s");
}

test "a value array local grown through a method is not a cursor of the parameter it was copied from" {
	const body = inferredNamed("function grown(xs: Vec<float64>): Vec<float64> { let ys = xs; ys.push(1); return ys; }", "grown");
	assert !isCursorNamed(body, "ys");
}

test "pushing the borrow into the array it came from ends the cursor" {
	const body = inferredNamed(BOXES + "function f(src: Box[]): void { const b = src[0]; src.push(b); show(b.v); }", "f");
	assert !isCursorNamed(body, "b");
}

test "a callee that writes the borrowed field through another path ends the cursor" {
	const body = inferredNamed(BOXES + "function f(h: Holder, g: Holder): void { const c = h.child; replaceChild(g); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a store to the borrowed field through another path ends the cursor" {
	const body = inferredNamed(BOXES + "function f(h: Holder, g: Holder): void { const c = h.child; g.child = new Box(\"n\"); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a store to another field keeps the cursor" {
	const body = inferredNamed(BOXES + "function f(h: Holder, t: Top): void { const c = h.child; t.mid = new Holder(\"m\"); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "a callee that writes only an object it allocated keeps the cursor" {
	const body = inferredNamed(BOXES + "function fill(): Holder { const m = new Holder(\"o\"); m.child = new Box(\"n\"); return m; }\n"
		+ "function f(h: Holder): void { const c = h.child; fill(); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "a callee that writes an object a fresh routine returned keeps the cursor" {
	const body = inferredNamed(BOXES + "function mk(): Holder { return new Holder(\"o\"); }\n"
		+ "function fill(): void { const m = mk(); m.child = new Box(\"n\"); }\n"
		+ "function f(h: Holder): void { const c = h.child; fill(); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "a callee that writes an object a routine returned from module state ends the cursor" {
	const body = inferredNamed(BOXES + "let held = new Holder(\"g\");\n"
		+ "function shared(): Holder { return held; }\n"
		+ "function fill(): void { const m = shared(); m.child = new Box(\"n\"); }\n"
		+ "function f(h: Holder): void { const c = h.child; fill(); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a callee that writes through a field of an object it allocated ends the cursor" {
	const body = inferredNamed(BOXES + "function fill(h: Holder): void { const m = new Top(); m.mid = h; m.mid.child = new Box(\"n\"); }\n"
		+ "function f(h: Holder): void { const c = h.child; fill(h); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a field store joins the stored object to the target's graph" {
	const body = inferredNamed(BOXES + "function f(t: Top): void { const m = new Holder(\"o\"); t.mid = m; const z = m.child; t.mid.child = new Box(\"n\"); show(z.v); show(m.child.v); }", "f");
	assert !isCursorNamed(body, "z");
}

test "an element store joins the stored object to the array's graph" {
	const body = inferredNamed(BOXES + "function f(arr: Holder[]): void { const m = new Holder(\"o\"); arr[0] = m; const z = m.child; arr[0].child = new Box(\"n\"); show(z.v); show(m.child.v); }", "f");
	assert !isCursorNamed(body, "z");
}

const ENTRIES = BOXES + "struct Narrow<T> { h: int64; k: T; }\n"
	+ "struct Wide<K, V> { h: int64; k: K; v: V; }\n"
	+ "function putNarrow<T>(arr: Narrow<T>[], n: Narrow<T>): void { arr[0] = n; }\n"
	+ "function putWide<K, V>(arr: Wide<K, V>[], n: Wide<K, V>): void { arr[0] = n; }\n";

const HOOKED = "struct R { id: int32; }\nfunction onDestroy(this ref r: R): void {}\nfunction take(n: int32): void {}\n";

test "a value local whose field a compound assignment writes is not a cursor" {
	const body = inferredNamed(HOOKED + "function f(a: R): void { let c = a; c.id += 10; take(c.id); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a value local whose field a step writes is not a cursor" {
	const body = inferredNamed(HOOKED + "function f(a: R): void { let c = a; c.id++; take(c.id); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a value local that is only read stays a cursor" {
	const body = inferredNamed(HOOKED + "function f(a: R): void { let c = a; take(c.id); }", "f");
	assert isCursorNamed(body, "c");
}

test "a class handle whose field a write changes owns its object, whichever operator writes it" {
	const body = inferredNamed("class C { n: int32 = 0; }\nfunction take(n: int32): void {}\nfunction f(o: C): void { const q = o; q.n += 5; take(q.n); }", "f");
	assert !isCursorNamed(body, "q");
	const plain = inferredNamed("class C { n: int32 = 0; }\nfunction take(n: int32): void {}\nfunction f(o: C): void { const q = o; q.n = 5; take(q.n); }", "f");
	assert !isCursorNamed(plain, "q");
}

test "a callee that stores a whole element of another value struct type keeps the cursor" {
	const body = inferredNamed(ENTRIES + "function f(src: Wide<string, Box>[], dst: Narrow<string>[], n: Narrow<string>): void { const c = src[0].v; putNarrow(dst, n); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "a whole-element store of another value struct type keeps the cursor" {
	const body = inferredNamed(ENTRIES + "function f(src: Wide<string, Box>[], dst: Narrow<string>[], n: Narrow<string>): void { const c = src[0].v; dst[0] = n; show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "a callee that stores a whole element of the same value struct type ends the cursor" {
	const body = inferredNamed(ENTRIES + "function f(src: Wide<string, Box>[], dst: Wide<string, Box>[], n: Wide<string, Box>): void { const c = src[0].v; putWide(dst, n); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a declaration holding a local joins the local to its graph" {
	const body = inferredNamed(BOXES + "class Wrap { h: Holder; constructor(h: Holder) { this.h = h; } }\nfunction f(): void { const m = new Holder(\"o\"); const w = new Wrap(m); const z = m.child; w.h.child = new Box(\"n\"); show(z.v); show(m.child.v); }", "f");
	assert !isCursorNamed(body, "z");
}

test "storing an array literal joins its elements to the target's graph" {
	const body = inferredNamed(BOXES + "function f(t: Top): void { const m = new Holder(\"o\"); t.mids = [m]; const z = m.child; t.mids[0].child = new Box(\"n\"); show(z.v); show(m.child.v); }", "f");
	assert !isCursorNamed(body, "z");
}

const APPLY = "function noop(h: Holder): void { show(\"x\"); }\n"
	+ "function apply(h: Holder, fn: (h: Holder) => void): void { fn(h); }\n"
	+ "function forward(h: Holder, fn: (h: Holder) => void): void { apply(h, fn); }\n"
	+ "function rebind(h: Holder, fn: (h: Holder) => void): void { fn = replaceChild; fn(h); }\n";

test "a routine calling its function parameter writes what the passed routine writes" {
	const body = inferredNamed(BOXES + APPLY + "function f(h: Holder, g: Holder): void { const c = h.child; apply(g, replaceChild); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "a routine calling its function parameter with a pure routine keeps the cursor" {
	const body = inferredNamed(BOXES + APPLY + "function f(h: Holder, g: Holder): void { const c = h.child; apply(g, noop); show(c.v); }", "f");
	assert isCursorNamed(body, "c");
}

test "a function parameter forwarded one call deeper still carries the passed routine's writes" {
	const pure = inferredNamed(BOXES + APPLY + "function f(h: Holder, g: Holder): void { const c = h.child; forward(g, noop); show(c.v); }", "f");
	assert isCursorNamed(pure, "c");
	const writes = inferredNamed(BOXES + APPLY + "function f(h: Holder, g: Holder): void { const c = h.child; forward(g, replaceChild); show(c.v); }", "f");
	assert !isCursorNamed(writes, "c");
}

test "a function parameter reassigned before the call ends the cursor whatever the caller passes" {
	const body = inferredNamed(BOXES + APPLY + "function f(h: Holder, g: Holder): void { const c = h.child; rebind(g, noop); show(c.v); }", "f");
	assert !isCursorNamed(body, "c");
}

test "loop binding over an array written in the loop is NOT cursor" {
	const body = inferredNamed(BOXES + "function f(boxes: Box[]): void { let i = 0; while (i < 2) { const b = boxes[i]; i = i + 1; boxes[0] = new Box(\"n\"); show(b.v); } }", "f");
	assert !isCursorNamed(body, "b");
}

test "loop binding over an array nobody writes is cursor" {
	const body = inferredNamed(BOXES + "function f(boxes: Box[]): void { let i = 0; while (i < 2) { const b = boxes[i]; i = i + 1; show(b.v); } }", "f");
	assert isCursorNamed(body, "b");
}

const LINKS = "class Link { v: int32 = 0; next: Link | null = null; }\n"
	+ "function use(n: int32): void { console.log(n); }\n";

test "a walker reassigned from its own field is cursor" {
	const body = inferredNamed(LINKS + "function f(n: Link): void { let it: Link | null = n; while (it != null) { use(it.v); it = it.next; } }", "f");
	assert isCursorNamed(body, "it");
}

test "a read-only view repointed under a loop condition is cursor" {
	const body = inferredNamed(LINKS + "function f(n: Readonly<Link>): int32 { let cur: Readonly<Link> = n; while (cur.next != null) { const nx = cur.next; if (nx == null) break; cur = nx; } return cur.v; }", "f");
	assert isCursorNamed(body, "cur");
	assert isCursorNamed(body, "nx");
}

test "a read-only view repointed at a local that owns its value is NOT cursor" {
	const body = inferredNamed(LINKS + "function f(k: int32): int32 { let keep: Readonly<Link> | null = null; for (let i = 0; i < k; i += 1) { const o: Readonly<Link> = new Link(); if (i == 1) keep = o; } return keep != null ? keep.v : -1; }", "f");
	assert !isCursorNamed(body, "o");
	assert !isCursorNamed(body, "keep");
}

test "a store to the same field of a local in another partition keeps a view cursor" {
	const body = inferredNamed(LINKS + "function f(n: Link): int32 { const v = n.next; const own = new Link(); own.next = new Link(); return v != null ? v.v : 0; }", "f");
	assert isCursorNamed(body, "v");
}

test "a store into a generic holder of another partition keeps a view cursor" {
	const body = inferredNamed(LINKS + "class Cell<T> { v: int32 = 0; next: T | null = null; }\nfunction f(n: Cell<Link>): int32 { const v = n.next; const own = new Cell<Link>(); own.next = new Link(); return v != null ? v.v : 0; }", "f");
	assert isCursorNamed(body, "v");
}

test "a store through a local aliasing the view's source ends the view" {
	const body = inferredNamed(LINKS + "function f(n: Link): int32 { const v = n.next; const alias = n; alias.next = new Link(); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a store that links a local to the view's source joins their partitions and ends the view" {
	const body = inferredNamed(LINKS + "function f(n: Link): int32 { const v = n.next; const own = new Link(); own.next = n.next; own.next = new Link(); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

const VIEW_HOLDERS = LINKS + "class Hold { mark: Cursor<Readonly<Link>> | null = null; kept: Readonly<Link> | null = null; seen: Readonly<Link>[] = []; slot: int32 = 0; }\n";

test "a view stored into a Readonly cursor field of a local keeps the view cursor" {
	const body = inferredNamed(VIEW_HOLDERS + "function f(n: Readonly<Link>): int32 { const v = n.next; const own = new Hold(); own.mark = v; own.slot = 1; return v != null ? v.v : 0; }", "f");
	assert isCursorNamed(body, "v");
}

test "a view stored into an owning Readonly field of a local keeps the view cursor" {
	const body = inferredNamed(VIEW_HOLDERS + "function f(n: Readonly<Link>): int32 { const v = n.next; const own = new Hold(); own.kept = v; own.slot = 1; return v != null ? v.v : 0; }", "f");
	assert isCursorNamed(body, "v");
}

test "a view stored into a Readonly element of a local keeps the view cursor" {
	const body = inferredNamed(VIEW_HOLDERS + "function f(n: Readonly<Link>): int32 { const v = n.next; const own = new Hold(); own.seen.push(n); own.seen[0] = n; own.slot = 1; return v != null ? v.v : 0; }", "f");
	assert isCursorNamed(body, "v");
}

test "a holder of a Readonly view that also stores the source through a writable field ends the view" {
	const body = inferredNamed(VIEW_HOLDERS + "class Both { mark: Cursor<Readonly<Link>> | null = null; link: Link | null = null; }\nfunction f(n: Link): int32 { const v = n.next; const own = new Both(); own.mark = v; own.link = n; own.link!.next = new Link(); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a store through a local read from module state ends the view" {
	const body = inferredNamed(LINKS + "let head = new Link();\nfunction f(n: Link): int32 { const v = n.next; const x = head; x.next = new Link(); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a store through a parameter of the same class ends the view" {
	const body = inferredNamed(LINKS + "function f(n: Link, m: Link): int32 { const v = n.next; m.next = new Link(); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

const FN_VALUES = LINKS + "function nextOf(x: Readonly<Link>): Readonly<Link> | null { return x.next; }\n"
	+ "function clearNext(x: Readonly<Link>): Readonly<Link> | null { head.next = null; return x.next; }\n"
	+ "let head = new Link();\n";

test "a view through a function value bound to a reading routine keeps the cursor" {
	const body = inferredNamed(FN_VALUES + "function f(n: Link): int32 { const pick = nextOf; const a = pick(n); const b = pick(n); return a != null && b != null ? a.v + b.v : 0; }", "f");
	assert isCursorNamed(body, "a");
	assert isCursorNamed(body, "b");
}

test "a view through a function value bound to a writing routine ends the cursor" {
	const body = inferredNamed(FN_VALUES + "function f(n: Link): int32 { const pick = clearNext; const a = pick(n); const b = pick(n); return a != null && b != null ? a.v + b.v : 0; }", "f");
	assert !isCursorNamed(body, "a");
}

test "a view through a function parameter ends the cursor, as its routine is unknown" {
	const body = inferredNamed(FN_VALUES + "function f(n: Link, pick: (x: Readonly<Link>) => Readonly<Link> | null): int32 { const a = pick(n); const b = pick(n); return a != null && b != null ? a.v + b.v : 0; }", "f");
	assert !isCursorNamed(body, "a");
}

test "a view through a function value reassigned between calls ends the cursor" {
	const body = inferredNamed(FN_VALUES + "function f(n: Link): int32 { let pick = nextOf; const a = pick(n); pick = clearNext; const b = pick(n); return a != null && b != null ? a.v + b.v : 0; }", "f");
	assert !isCursorNamed(body, "a");
}

const SETTERS = "class LinkM { v: int32 = 0; next: LinkM | null = null; setNext(x: LinkM): void { this.next = x; } }\n"
	+ "let shared = new LinkM();\n"
	+ "class Spill { v: int32 = 0; next: LinkM | null = null; setNext(x: LinkM): void { shared.next = x; } }\n";

test "a call on a local of another partition keeps a view cursor" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM): int32 { const v = n.next; const own = new LinkM(); own.setNext(new LinkM()); return v != null ? v.v : 0; }", "f");
	assert isCursorNamed(body, "v");
}

test "a call with an argument rooted in the view's partition ends the view" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM): int32 { const v = n.next; const own = new LinkM(); own.setNext(n); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a call on a parameter ends the view" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM, m: LinkM): int32 { const v = n.next; m.setNext(new LinkM()); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a call on a local aliasing the view's source ends the view" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM): int32 { const v = n.next; const alias = n; alias.setNext(new LinkM()); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a call whose routine writes module state ends the view whatever it is called on" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM): int32 { const v = shared.next; const own = new Spill(); own.setNext(new LinkM()); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a call through a local closure that writes the view's source through a capture ends the view" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM): int32 { const v = n.next; const own = new LinkM(); const clear = (o: LinkM): void => { o.next = null; n.next = null; }; clear(own); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a call through a function parameter ends the view" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM, clear: (o: LinkM) => void): int32 { const v = n.next; const own = new LinkM(); clear(own); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a call passing a closure that writes through a capture ends the view" {
	const body = inferredNamed(SETTERS + "function run(o: LinkM, cb: (o: LinkM) => void): void { cb(o); }\nfunction f(n: LinkM): int32 { const v = n.next; const own = new LinkM(); run(own, (o: LinkM): void => { n.next = null; }); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

test "a call to a nested function that writes the view's source through a capture ends the view" {
	const body = inferredNamed(SETTERS + "function f(n: LinkM): int32 { const v = n.next; const own = new LinkM(); function clear(o: LinkM): void { o.next = null; n.next = null; } clear(own); return v != null ? v.v : 0; }", "f");
	assert !isCursorNamed(body, "v");
}

const CAPTURES = LINKS + "const kept: (() => int32)[] = [];\n"
	+ "function keep(f: () => int32): void { kept.push(f); }\n"
	+ "function count(a: Readonly<Link[]>, f: (x: Readonly<Link>) => boolean): int32 { let n: int32 = 0; for (const x of a) if (f(x)) n += 1; return n; }\n";

test "a local a called closure reads stays a cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Readonly<Link[]>): int32 { const best = a[0]; const ok = (x: Readonly<Link>): boolean => x.v >= best.v; let n: int32 = 0; for (const x of a) if (ok(x)) n += 1; return n; }", "f");
	assert isCursorNamed(body, "best");
}

test "a call to a local closure inside the borrow's life runs only the closure's writes" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; use(best.v); const get = (): int32 => best.v; use(get()); use(best.v); return 0; }", "f");
	assert isCursorNamed(body, "best");
}

test "a local a returned closure reads is NOT cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): () => int32 { const best = a[0]; const get = (): int32 => best.v; return get; }", "f");
	assert !isCursorNamed(body, "best");
}

test "a local a closure reads lives until the closure's last call" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const get = (): int32 => best.v; a[0] = new Link(); return get(); }", "f");
	assert !isCursorNamed(body, "best");
}

test "a local a pushed closure reads is NOT cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const fs: (() => int32)[] = []; fs.push((): int32 => best.v); return fs.length; }", "f");
	assert !isCursorNamed(body, "best");
}

test "a closure handed to a parameter its callee retains ends the cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; keep((): int32 => best.v); return 0; }", "f");
	assert !isCursorNamed(body, "best");
}

test "a closure handed to a parameter its callee only calls keeps the cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Readonly<Link[]>): int32 { const best = a[0]; return count(a, (x: Readonly<Link>): boolean => x.v >= best.v); }", "f");
	assert isCursorNamed(body, "best");
}

test "a closure handed to a std reader keeps the cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[], b: Link[]): int32 { const best = a[0]; return b.filter((x: Link): boolean => x.v >= best.v).length; }", "f");
	assert isCursorNamed(body, "best");
}

test "a local a closure assigns is NOT cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { let best = a[0]; const pick = (): void => { best = a[1]; }; return best.v; }", "f");
	assert !isCursorNamed(body, "best");
}

test "a closure a nested closure returns ends the cursor of the env it reads" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const mk = (): (() => int32) => { const g = (): int32 => best.v; return g; }; const h = mk(); return h(); }", "f");
	assert !isCursorNamed(body, "best");
}

test "a closure another closure only calls keeps the cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const get = (): int32 => best.v; const twice = (): int32 => get() + get(); return twice(); }", "f");
	assert isCursorNamed(body, "best");
}

test "a local a closure reads lives until the last call of a closure that calls it" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const get = (): int32 => best.v; const twice = (): int32 => get() + get(); a[0] = new Link(); return twice(); }", "f");
	assert !isCursorNamed(body, "best");
}

test "a closure another closure hands out ends the cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const get = (): int32 => best.v; const out = (): (() => int32) => get; return out()(); }", "f");
	assert !isCursorNamed(body, "best");
}

test "a closure handed to a callee that only calls it keeps the cursor" {
	const body = inferredNamed(CAPTURES + "function apply(g: () => int32): int32 { return g(); }\nfunction f(a: Readonly<Link[]>): int32 { const best = a[0]; const get = (): int32 => best.v; return apply(get) + apply((): int32 => get() + 1); }", "f");
	assert isCursorNamed(body, "best");
}

test "a closure that writes the source and calls a closure over the local ends the cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const get = (): int32 => best.v; const bump = (): int32 => { a[0] = new Link(); return get(); }; return bump(); }", "f");
	assert !isCursorNamed(body, "best");
}

test "a closure another closure passes to a retaining callee ends the cursor" {
	const body = inferredNamed(CAPTURES + "function f(a: Link[]): int32 { const best = a[0]; const get = (): int32 => best.v; const stash = (): void => { keep(get); }; stash(); return 0; }", "f");
	assert !isCursorNamed(body, "best");
}

const DOCS = "class Doc { value: string = \"\"; line: string = \"\"; kids: Doc[] = []; }\n"
	+ "struct Wrap { d: Doc }\n"
	+ "function bump(o: Doc): void { o.line = \"x\"; }\n"
	+ "function rewrite(o: Doc): void { o.value = \"x\"; }\n"
	+ "function mk(i: int32): Doc { return new Doc(); }\n"
	+ "function touch(w: Wrap): void {}\n"
	+ "function use(s: string): void { console.log(s); }\n";

test "a callee that writes another field keeps the cursor" {
	const body = inferredNamed(DOCS + "function f(o: Doc): void { const t = o.value; bump(o); use(t); }", "f");
	assert isCursorNamed(body, "t");
}

test "a callee that writes the cursor's own field ends the cursor" {
	const body = inferredNamed(DOCS + "function f(o: Doc): void { const t = o.value; rewrite(o); use(t); }", "f");
	assert !isCursorNamed(body, "t");
}

test "a callee that writes the field through an alias of the source ends the cursor" {
	const body = inferredNamed(DOCS + "function f(o: Doc): void { const t = o.value; const a = o; rewrite(a); use(t); }", "f");
	assert !isCursorNamed(body, "t");
}

test "receiver push keeps no __ord count" {
	const body = inferredNamed(DOCS + "function f(a: Doc, i: int32): void { const ord = a.kids; const k = mk(i); ord.push(k); }", "f");
	assert isCursorNamed(body, "ord");
}

test "receiver push keeps a cursor on another field" {
	const body = inferredNamed(DOCS + "function f(a: Doc, i: int32): void { const t = a.value; a.kids.push(mk(i)); use(t); }", "f");
	assert isCursorNamed(body, "t");
}

test "receiver push of an element read from the same array keeps the call's graph mutation" {
	const body = inferredNamed(DOCS + "function f(a: Doc): void { const ord = a.kids; const k = ord[0]; ord.push(k); use(k.value); }", "f");
	assert !isCursorNamed(body, "k");
}

test "receiver push keeps a cursor on a class element it appends beside" {
	const body = inferredNamed(DOCS + "function f(a: Doc, i: int32): void { const k = a.kids[0]; a.kids.push(mk(i)); use(k.value); }", "f");
	assert isCursorNamed(body, "k");
}

test "receiver push of a borrow from the same array keeps the call's graph mutation" {
	const body = inferredNamed(DOCS + "function f(a: Doc): void { const k = a.kids[0]; a.kids.push(k); use(k.value); }", "f");
	assert !isCursorNamed(body, "k");
}

test "a value-typed local root keeps the call's graph mutation" {
	const body = inferredNamed(DOCS + "function f(o: Doc): void { const w: Wrap = { d: o }; const t = w.d; touch(w); use(t.value); }", "f");
	assert !isCursorNamed(body, "t");
}

test "a cast into a type whose destroy hook its operand lacks owns the value it makes" {
	const body = inferredNamed("type Fd = distinct int32;\nfunction onDestroy(this x: Fd): void { }\n"
		+ "function f(n: int32, g: Fd): void { const lit = 7 as Fd; let fromParam = n as Fd; const same = g as Fd; }", "f");
	assert !isCursorNamed(body, "lit");
	assert !isCursorNamed(body, "fromParam");
	assert isCursorNamed(body, "same");
}

test "a downcast of a class reference into a hooked class borrows" {
	const body = inferredNamed("class Base { n: int32 = 1; }\nclass Derived extends Base { m: int32 = 2; }\n"
		+ "function onDestroy(this x: Derived): void { }\n"
		+ "function f(b: Base): int32 { const d = b as Derived; return d.m; }", "f");
	assert isCursorNamed(body, "d");
}

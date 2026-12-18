// DRC Scope Management — tracks variables and cleanup obligations per scope
//
// Each scope (function, block, loop) tracks:
//   - varsToCleanup: variables needing =destroy at scope exit
//   - wasMoved: expr-level wasMoved calls (finally, before destroys) + var-level move
//     bookkeeping — destroys are UNCONDITIONAL; moved vars are zeroed inline at the move site
//   - needsTry: whether scope needs try/finally wrapping for cleanup
//
// Arrays passed by pointer — bare T[] types (wrappers removed).

import { Node, NodeKind, makeLoc, ExprStmtData, CallExprData, Symbol, SymbolKind, AttachedOp, Type } from "../ast/node";
import { RcInfo, RcKind, noRcInfo, classifyType, HookSymbols } from "./classify";
import { hasFlag, makeSymbol, SymbolFlag } from "../checker/symbol";
import { CfgCache, createCfgCache } from "./cfg";
import { LocalDefs, WriteEffects, WriteSummaries, createRoutineDecls, createWriteSummaries } from "./writeEffects";
import { TransformContext } from "../transform/context";
import { makeCtx } from "../transform/testUtil";
import { makeExprStmt, makeNull, attachedOpProc } from "../transform/util";
import { createArray, stringType } from "../checker/types";

// ===== Variable Info =====

export interface VarInfo {
	sym: Symbol;                 // identity — the only key, and what codegen names the variable by
	rcInfo: RcInfo;
	isCursor: boolean;    // borrowed ref — never destroyed
	isInitialized: boolean; // first-write optimization: skip destroy on first assignment
}

export class BorrowRead {
	readSym: Symbol;
	readNode: Node;
	preStmtIdx: int32;
}

// ===== DRC Scope =====

export interface DrcScope {
	varsToCleanup: VarInfo[];     // variables needing cleanup at scope exit, in registration order
	varIndex: HashMap<Symbol, VarInfo>;  // first VarInfo registered per symbol — lookup index of varsToCleanup
	wasMoved: HashSet<Symbol>;    // var-level move bookkeeping
	preStmts: Node[];             // stmts to flush before current statement (per-scope isolation, reference parity)
	pendingStmts: Node[];         // stmts to flush after current statement (per-scope isolation, reference parity)
	needsTry: boolean;            // does this scope need try/finally wrapping?
	isLoop: boolean;              // is this a loop body scope?
	isFunction: boolean;          // is this a function scope?
}

// ===== DRC Context =====

export interface DrcContext {
	ctx: TransformContext;
	scopes: DrcScope[];          // scope stack
	currentStmtIdx: number;      // Index of the statement currently being processed
	currentStmtList: Node[];     // The list containing the current statement
	finallyProtectedVars: Symbol[];   // vars in enclosing finally blocks — never last-read (Phase A); identity by Symbol
	sinkFormalParams: HashSet<Symbol>; // parameters whose formal is Sink: the callee holds them by plain pointer and may move out of them
	cfgCache: CfgCache;             // CFG cache per variable — Phase C
	callerDefs: LocalDefs | null;   // function-value definitions of the body being processed
	writes: WriteEffects;
	currentFuncBody: Node | null;   // current function body for CFG building — Phase C
	stmtBorrowReads: BorrowRead[];  // Normal-mode inline reads of RC vars in the current statement
	                                // — retro-hoisted to borrow temps if the var moves later in it
	inEnsureMove: number;           // depth of explicit `move` arguments being walked — a copy
	                                // decision under it is errFailedMove (reference parity)
	capturedNodes: Node[];
	capturedSyms: Symbol[];
	fieldBuildReads: HashMap<Node, Symbol[]>;
	rcMemo: HashMap<Type, RcInfo>;
	skipAwaitableCapture: boolean;  // set ONLY while walking a non-RC binding/cond initializer:
	                                // ensureDestruction must not capture a future there (the
	                                // await/spawn lowering's stepper owns it — PARALOCK). The
	                                // existing discarded-call path leaves this false so a genuine
	                                // fire-and-forget future IS still captured + destroyed.
	parkedInitDepth: number;        // depth inside an AwaitHandle decl's initializer walk — the
	                                // initializer call is parked on (msWaitForReady), so actor proxy
	                                // args there stay borrows instead of SEND-class consumption
	globalsToDestroy: VarInfo[];
	resultIsCursor: boolean;
	loopTestScope: DrcScope | null;
	loopTestDecls: Node[];
	handOverInto: Type | null;
	ctorReceiver: Symbol | null;
	bodySendsToAnotherThread: boolean;
	viewSourcesBody: Node | null;
	viewSourcesDefs: LocalDefs | null;
	viewSourcesMemo: HashMap<Node, Node[]>;
	viewsOfCall: Node[];
}

// ===== Constructors =====

export function createDrcContext(ctx: TransformContext, tables: WriteSummaries): DrcContext {
	const rcMemo = new HashMap<Type, RcInfo>();
	const checker = ctx.checkerCtx;
	return {
		ctx,
		scopes: [],
		currentStmtIdx: 0,
		currentStmtList: [],
		finallyProtectedVars: [],
		sinkFormalParams: new HashSet<Symbol>(),
		cfgCache: createCfgCache(),
		callerDefs: null,
		writes: { tables, checker, unit: checker.modulePath, rcOf: (t: Type | null): RcInfo => classifyBeforeLift(t, ctx, rcMemo), aliasMemo: new HashMap<Type, HashMap<Type, int32>>() },
		currentFuncBody: null,
		stmtBorrowReads: [],
		inEnsureMove: 0,
		skipAwaitableCapture: false,
		parkedInitDepth: 0,
		capturedNodes: [],
		capturedSyms: [],
		fieldBuildReads: new HashMap<Node, Symbol[]>(),
		rcMemo,
		globalsToDestroy: [],
		resultIsCursor: false,
		loopTestScope: null,
		loopTestDecls: [],
		handOverInto: null,
		ctorReceiver: null,
		bodySendsToAnotherThread: false,
		viewSourcesBody: null,
		viewSourcesDefs: null,
		viewSourcesMemo: new HashMap<Node, Node[]>(),
		viewsOfCall: [],
	};
}

export function classifyRc(t: Type | null, dctx: DrcContext): RcInfo {
	if (t == null) return noRcInfo();
	const hit = dctx.rcMemo.get(t);
	if (hit != null) return hit;
	const info = classifyType(t, dctx.ctx);
	dctx.rcMemo.set(t, info);
	return info;
}

function classifyBeforeLift(t: Type | null, ctx: TransformContext, memo: HashMap<Type, RcInfo>): RcInfo {
	if (t == null) return noRcInfo();
	const hit = memo.get(t);
	if (hit != null) return hit;
	const info = classifyType(t, ctx, HookSymbols.IfLifted);
	if (!info.needsCleanup || info.destroyFn != null) memo.set(t, info);
	return info;
}

function createScope(isLoop: boolean, isFunction: boolean): DrcScope {
	return {
		varsToCleanup: [],
		varIndex: new HashMap<Symbol, VarInfo>(),
		wasMoved: new HashSet<Symbol>(),
		preStmts: [],
		pendingStmts: [],
		needsTry: false,
		isLoop,
		isFunction,
	};
}

// ===== Scope Operations =====

export function pushScope(dctx: DrcContext, isLoop: boolean, isFunction: boolean): void {
	const scope = createScope(isLoop, isFunction);
	dctx.scopes.push(scope);
}

export function popScope(dctx: DrcContext): DrcScope {
	return dctx.scopes.pop();
}

export function currentScope(dctx: DrcContext): DrcScope {
	return dctx.scopes[dctx.scopes.length - 1];
}

export function scopeDepth(dctx: DrcContext): number {
	return dctx.scopes.length;
}

// ===== Variable Registration =====

function trackVar(scope: DrcScope, info: VarInfo): void {
	scope.varsToCleanup.push(info);
	if (!scope.varIndex.has(info.sym)) scope.varIndex.set(info.sym, info);
}

export function registerVar(dctx: DrcContext, rcInfo: RcInfo, isCursor: boolean, sym: Symbol | null): void {
	// A variable the checker or a transform left without a Symbol has no identity
	// to track it by — report it rather than tracking it under a name that another
	// binding in a sibling scope may share.
	if (sym == null) {
		throw new Error("internal: DRC: a variable reached the analyzer without a resolved symbol");
	}
	if (isCursor) {
		// Cursors are borrowed — never cleaned up, but MUST be registered so
		// field accesses (d.field) are recognized as borrows by isLastReadFieldSafe.
		trackVar(currentScope(dctx), { sym, rcInfo, isCursor: true, isInitialized: true });
		return;
	}
	if (!rcInfo.needsCleanup) return;
	// Module-scope storage outlives every frame that touches it, so it must not
	// join this scope's cleanup list — destroying it at scope exit frees the value
	// for all later callers. Reference parity: the decision is made at the
	// declaration, which routes a global's destroy to a program-exit list instead
	// of the scope's final section.
	if (hasFlag(sym, SymbolFlag.Global)) {
		dctx.globalsToDestroy.push({ sym, rcInfo, isCursor: false, isInitialized: true });
		return;
	}
	trackVar(currentScope(dctx), { sym, rcInfo, isCursor: false, isInitialized: true });
}

// Mark a variable as uninitialized (for `let x;` without initializer — Phase D first-write optimization)
export function markUninitialized(dctx: DrcContext, sym: Symbol | null): void {
	const vi = findVarInfoInContext(dctx, sym);
	if (vi != null) {
		vi.isInitialized = false;
	}
}

// ===== Move Tracking =====

export function recordMove(dctx: DrcContext, sym: Symbol | null): void {
	if (sym == null) return;
	currentScope(dctx).wasMoved.add(sym);
}

export function wasMovedInScope(scope: DrcScope, sym: Symbol | null): boolean {
	return sym != null && scope.wasMoved.has(sym);
}

// Record move bookkeeping in the scope that tracks the variable — read only by
// varMovedInContext (the self-consume assignment gates); cleanup destroys unconditionally.
export function recordMoveInContext(dctx: DrcContext, sym: Symbol | null): void {
	if (sym == null) return;
	for (let i = dctx.scopes.length - 1; i >= 0; i -= 1) {
		if (findVarInfo(dctx.scopes[i], sym) != null) {
			dctx.scopes[i].wasMoved.add(sym);
			return;
		}
	}
	// Fallback: record on current scope
	recordMove(dctx, sym);
}

// True if the variable was recorded moved in the scope that actually tracks it.
export function varMovedInContext(dctx: DrcContext, sym: Symbol | null): boolean {
	if (sym == null) return false;
	for (let i = dctx.scopes.length - 1; i >= 0; i -= 1) {
		if (findVarInfo(dctx.scopes[i], sym) != null) {
			return wasMovedInScope(dctx.scopes[i], sym);
		}
	}
	return false;
}

// Clear the moved record for the variable in its owning scope — used when a reassignment gives
// the var a fresh value, so scope-exit destroys the new value instead of skipping it.
export function clearMoveInContext(dctx: DrcContext, sym: Symbol | null): void {
	if (sym == null) return;
	for (let i = dctx.scopes.length - 1; i >= 0; i -= 1) {
		if (findVarInfo(dctx.scopes[i], sym) != null) {
			dctx.scopes[i].wasMoved.delete(sym);
			return;
		}
	}
}

// ===== needsTry Propagation =====

export function setNeedsTryAll(dctx: DrcContext): void {
	for (let i = 0; i < dctx.scopes.length; i += 1) {
		dctx.scopes[i].needsTry = true;
	}
}

// ===== Lookup =====

export function findVarInfo(scope: DrcScope, sym: Symbol | null): VarInfo {
	if (sym == null) return null as unknown as VarInfo;
	const vi = scope.varIndex.get(sym);
	if (vi == null) return null as unknown as VarInfo;
	return vi;
}

// Search all scopes from innermost outward
export function findVarInfoInContext(dctx: DrcContext, sym: Symbol | null): VarInfo {
	for (let i = dctx.scopes.length - 1; i >= 0; i -= 1) {
		const vi = findVarInfo(dctx.scopes[i], sym);
		if (vi != null) return vi;
	}
	return null as unknown as VarInfo;
}

// Search scopes only within the current function boundary.
// Stops at function scope boundaries — won't find module-level variables.
// Use this when determining if a variable is "local owned" vs "borrowed from outer scope".
export function findVarInfoInFunction(dctx: DrcContext, sym: Symbol | null): VarInfo {
	for (let i = dctx.scopes.length - 1; i >= 0; i -= 1) {
		const scope = dctx.scopes[i];
		const vi = findVarInfo(scope, sym);
		if (vi != null) return vi;
		// Once we pass through a function scope, everything below is outer/module scope
		if (scope.isFunction) return null as unknown as VarInfo;
	}
	return null as unknown as VarInfo;
}

// ===== Pending Statement Buffers =====

export function addPending(dctx: DrcContext, stmt: Node): void {
	currentScope(dctx).pendingStmts.push(stmt);
}

export function addPre(dctx: DrcContext, stmt: Node): void {
	currentScope(dctx).preStmts.push(stmt);
}

export function flushPending(dctx: DrcContext, target: Node[]): void {
	const scope = currentScope(dctx);
	for (const s of scope.pendingStmts) { target.push(s); }
	scope.pendingStmts = [];
}

export function hasPending(dctx: DrcContext): boolean {
	return currentScope(dctx).pendingStmts.length > 0;
}

// Remove pending wasMoved stmts for a variable that was prematurely marked as last-read.
// Used when `x = f(x)` — the RHS arg `x` gets wasMoved but the assignment overwrites `x`.
export function clearPendingForVar(dctx: DrcContext, sym: Symbol | null): void {
	if (sym == null) return;
	const scope = currentScope(dctx);
	const filtered: Node[] = [];
	for (const s of scope.pendingStmts) {
		if (!isPendingWasMovedFor(s, sym)) {
			filtered.push(s);
		}
	}
	scope.pendingStmts = filtered;
}

function isPendingWasMovedFor(s: Node, sym: Symbol): boolean {
	if (s.kind != NodeKind.ExprStmt) return false;
	const ed = s.data as ExprStmtData;
	if (ed.expr.kind != NodeKind.CallExpr) return false;
	const cd = ed.expr.data as CallExprData;
	if (cd.arguments.length == 0) return false;
	const arg = cd.arguments[0];
	// Ref types: msPtrWasMoved(varName) — direct Identifier arg
	if (arg.kind == NodeKind.Identifier) {
		return arg.resolvedSym == sym;
	}
	// Named types: T_wasMoved(&varName) — HiddenAddr wrapping Identifier
	if (arg.kind == NodeKind.HiddenAddr) {
		const hd = arg.data as { expr: Node };
		if (hd.expr.kind == NodeKind.Identifier) {
			return hd.expr.resolvedSym == sym;
		}
	}
	return false;
}

export function symListHas(list: Symbol[], sym: Symbol): boolean {
	for (const s of list) {
		if (s == sym) return true;
	}
	return false;
}

export function symListAdd(list: Symbol[], sym: Symbol): void {
	if (!symListHas(list, sym)) list.push(sym);
}

// ===== Test Helpers =====

function testDrcCtx(): DrcContext {
	const ctx = makeCtx();
	return createDrcContext(ctx, createWriteSummaries(createRoutineDecls(), [], ctx.checkerCtx.dispatchRegistry));
}

export function testStringRc(): RcInfo {
	const cc = makeCtx().checkerCtx;
	return {
		rcKind: RcKind.String, typeName: "", needsCleanup: true,
		destroyFn: attachedOpProc(cc, "msStringDecref", AttachedOp.AttachedDestructor),
		copyFn: attachedOpProc(cc, "msStringCopy", AttachedOp.AttachedAsgn),
		wasMovedFn: attachedOpProc(cc, "msStringWasMoved", AttachedOp.AttachedWasMoved),
		sinkFn: attachedOpProc(cc, "msStringSink", AttachedOp.AttachedSink),
	};
}

export function testVarSym(name: string): Symbol {
	return makeSymbol(name, SymbolKind.Variable, null, true);
}

function testMinimalRc(): RcInfo {
	return {
		rcKind: RcKind.String, typeName: "", needsCleanup: true,
		destroyFn: attachedOpProc(makeCtx().checkerCtx, "msStringDecref", AttachedOp.AttachedDestructor),
		copyFn: null,
		wasMovedFn: null,
		sinkFn: null,
	};
}

// ===== Tests =====
test "create context" {
	const dctx = testDrcCtx();
	assert scopeDepth(dctx) == 0;
}

test "push and pop scope" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	assert scopeDepth(dctx) == 1;
	assert currentScope(dctx).isFunction;
	assert !currentScope(dctx).isLoop;
	popScope(dctx);
	assert scopeDepth(dctx) == 0;
}

test "nested scopes" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	pushScope(dctx, true, false);
	assert scopeDepth(dctx) == 2;
	assert currentScope(dctx).isLoop;
	popScope(dctx);
	assert scopeDepth(dctx) == 1;
	assert currentScope(dctx).isFunction;
	popScope(dctx);
}

test "register RC var" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	const rcInfo = testStringRc();
	const s = testVarSym("s");
	registerVar(dctx, rcInfo, false, s);
	assert currentScope(dctx).varsToCleanup.length == 1;
	assert currentScope(dctx).varsToCleanup[0].sym == s;
	popScope(dctx);
}

test "register without a symbol is an internal error" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	let message = "";
	try {
		registerVar(dctx, testStringRc(), false, null);
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("without a resolved symbol"), message;
	assert currentScope(dctx).varsToCleanup.length == 0;
	popScope(dctx);
}

test "skip non-cleanup type" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	const info = noRcInfo();
	registerVar(dctx, info, false, testVarSym("x"));
	assert currentScope(dctx).varsToCleanup.length == 0;
	popScope(dctx);
}

test "skip cursor" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	const rcInfo = testStringRc();
	const s = testVarSym("s");
	registerVar(dctx, rcInfo, true, s);
	// Cursor IS registered (for findVarInfoInContext visibility) but marked isCursor=true.
	// generateCleanup skips cursor vars, so no destroy/wasMoved is emitted.
	assert currentScope(dctx).varsToCleanup.length == 1;
	const vi = currentScope(dctx).varsToCleanup[0];
	assert vi.isCursor;
	assert vi.sym == s;
	popScope(dctx);
}

test "recordMove + wasMovedInScope" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	const x = testVarSym("x");
	recordMove(dctx, x);
	assert wasMovedInScope(currentScope(dctx), x);
	assert !wasMovedInScope(currentScope(dctx), testVarSym("y"));
	popScope(dctx);
}

test "setNeedsTryAll" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	pushScope(dctx, true, false);
	pushScope(dctx, false, false);
	setNeedsTryAll(dctx);
	assert dctx.scopes[0].needsTry;
	assert dctx.scopes[1].needsTry;
	assert dctx.scopes[2].needsTry;
	popScope(dctx);
	popScope(dctx);
	popScope(dctx);
}

test "findVarInfo found" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	const rcInfo = testMinimalRc();
	const s = testVarSym("s");
	registerVar(dctx, rcInfo, false, s);
	const vi = findVarInfo(currentScope(dctx), s);
	assert vi != null;
	assert vi.sym == s;
	popScope(dctx);
}

test "findVarInfo not found" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	const vi = findVarInfo(currentScope(dctx), testVarSym("nope"));
	assert vi == null;
	popScope(dctx);
}

test "findVarInfoInContext searches outer scopes" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, true);
	const rcInfo = testMinimalRc();
	const outer = testVarSym("outer");
	registerVar(dctx, rcInfo, false, outer);
	pushScope(dctx, false, false);
	const vi = findVarInfoInContext(dctx, outer);
	assert vi != null;
	assert vi.sym == outer;
	const none = findVarInfoInContext(dctx, testVarSym("nope"));
	assert none == null;
	popScope(dctx);
	popScope(dctx);
}

test "initially empty" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, false);
	assert !hasPending(dctx);
	assert currentScope(dctx).pendingStmts.length == 0;
}

test "add and flush cycle" {
	const dctx = testDrcCtx();
	pushScope(dctx, false, false);
	const loc = makeLoc(0, 0);
	addPending(dctx, makeExprStmt(makeNull(loc), loc));
	assert hasPending(dctx);
	const target: Node[] = [];
	flushPending(dctx, target);
	assert !hasPending(dctx);
	assert target.length == 1;
}

test "classifyRc answers each type once with classifyType's info" {
	const dctx = testDrcCtx();
	const t = createArray(stringType());
	const first = classifyRc(t, dctx);
	assert first.destroyFn == classifyType(t, dctx.ctx).destroyFn;
	assert dctx.rcMemo.size == 1;
	const again = classifyRc(t, dctx);
	assert again.destroyFn == first.destroyFn;
	assert again.rcKind == first.rcKind;
	assert dctx.rcMemo.size == 1;
	assert classifyRc(null, dctx).rcKind == RcKind.None;
	assert dctx.rcMemo.size == 1;
}

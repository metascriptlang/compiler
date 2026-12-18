// Await Lowering — sync-context AwaitExpr → typed future read or AwaitGroup
//
// Runs AFTER asyncDesugar (which converts await → yield inside async functions)
// and AFTER spawnLower (which boxes spawn closure return values). Any AwaitExpr
// node that survives past asyncDesugar is by definition in sync context — no
// ExecContext flags needed.
//
// Two paths based on expression shape:
//
// 1. Deferred (await handle): typed future reader for primitives, void* for rest.
//      const x = await handle;
//      →  (primitive: double, int32, bool)
//      msWaitForReady(handle);
//      const x = msFutureReadDouble(handle);
//      →  (struct/string/ref — void* fallback)
//      const x = msUnboxT(msWaitFor(handle));
//
// 2. Fused (await spawn(fn)): AwaitGroup lifecycle (PARALOCK §6.3).
//      const x = await spawn(fn);
//      →
//      const $ag = msAwaitGroupInit(1);
//      msSpawnTaskSubmit($ag, 0, fn);
//      msAwaitGroupBlocking($ag);
//      msAwaitGroupCheckFailed($ag);
//      const x = msUnboxT(msAwaitGroupResult($ag, 0));
//      msAwaitGroupFree($ag);
//
// REPROMISE T3 Stage A. See docs/PARALOCK.md §6.3 for the AwaitGroup lifecycle.

import {
	BlockStmtData, FunctionDeclData, MethodDeclData, ConstructorDeclData, TestDeclData, BuiltinKind } from "../../ast/node";
import {
	Node, NodeKind, NodeFlag, DeclKind, SourceLocation,
	VariableDeclData, ExprStmtData, ReturnStmtData, AssertStmtData,
	AwaitExprData, YieldExprData, CallExprData, ObjectLiteralData, ExportDeclData, ProgramData,
	Type, NodeData, createNodeAt, ArrayLiteralData, BinaryExprData,
} from "../../ast/node";
import { mintingCtx } from "../../checker/context";
import { DispatchRegistry } from "../../checker/dispatchRegistry";
import { TransformContext, ModuleFact, freshTempSym, freshOwnedSym, SymSet, createSymSet, symSetAdd, symSetContains, noteFact, reportTransformError } from "../context";
import { skipsModule } from "../moduleFacts";
import { forEachChild, anyDescendant, Visit, mapChildren } from "../../ast/visitor";
import { isRoutineOrTestNode } from "../../ast/shape";
import { walkExpandBlocksHooked, containsExprKind, walkNode } from "../walker";
import { cloneIdent, makeCall, makeVarDecl, makeExprStmt, makeNumber, makeIdentResolved, makeBlock, makeReturn, makeString, makeIf, makeBinary, makeAssign, makeDefaultValue, unboxVoidPtrToTyped, compilerProcRef, makeNull, attachedOpProc, makeTypedIdentResolved, isRuntimeProcSym, ownedInFuture, isSoleFutureRead, makeFutureCopyRead, makeOwnsValueCheck, makeFutureTakeRead, typedFutureReadFn, makeBool, makeUnary, makeTryFinally } from "../util";
import { lowerDefer } from "./deferLower";
import { createPtr, createPrimitive, awaitedType, isAwaitable, booleanType, closureStorageType } from "../../checker/types";
import { isActorMessageCall } from "../../checker/sendable";
import { TypeKind, AttachedOp, FunctionExprData, ArrowFunctionData, MemberExprData, TryCatchStmtData } from "../../ast/node";
import { injectCancelSafePoints } from "./cancelSafePoints";
import { spawnThunk } from "./spawnLower";
import { RoutineFlag, routineFlagSet, setFlag, SymbolFlag } from "../../checker/symbol";
import { Symbol } from "../../ast/node";

// ===== Scoped Deferred → msAwaitSlot (Change 1) =====
// Tracks `const h = spawn(fn);` declarations. When `await h` is later found
// in the same scope, rewrites to zero-alloc msAwaitSlot path instead of
// heap-allocated msFuture. Cleared at function boundaries.
struct SpawnSlotEntry { slotIdent: Node; task: Symbol | null; innerType: Type | null; joined: Symbol | null; }
let _spawnSlotMap: HashMap<Symbol, SpawnSlotEntry> = new HashMap<Symbol, SpawnSlotEntry>();
let _awaitOnlyHandles: SymSet = createSymSet();
let _moduleLevelHandles: SymSet = createSymSet();
let _settleDeferred = false;
interface SpawnSlotFrame { slots: HashMap<Symbol, SpawnSlotEntry>; handles: SymSet; }
let _spawnSlotFrames: SpawnSlotFrame[] = [];

function isBuiltinSpawnCall(init: Node): boolean {
	const si = getSpawnInfo(init);
	const initSym = init.resolvedSym != null ? init.resolvedSym
		: (init.kind == NodeKind.CallExpr ? (init.data as CallExprData).callee.resolvedSym : null);
	return si.closure != null && si.timeout == null && initSym != null && initSym.builtinKind == BuiltinKind.PromiseSpawn;
}

function scanHandleUses(n: Node | null, nested: boolean, decls: SymSet, others: SymSet): void {
	if (n == null) return;
	if (n.kind == NodeKind.Identifier) {
		if (n.resolvedSym != null) symSetAdd(others, n.resolvedSym);
		return;
	}
	if (!nested && n.kind == NodeKind.AwaitExpr) {
		const arg = (n.data as AwaitExprData).awaitArg;
		if (arg != null && arg.kind == NodeKind.Identifier) return;
	}
	if (!nested && n.kind == NodeKind.VariableDecl) {
		const d = n.data as VariableDeclData;
		if (d.declKind == DeclKind.Const && d.initializer != null && isBuiltinSpawnCall(d.initializer) && n.resolvedSym != null) symSetAdd(decls, n.resolvedSym);
	}
	const inner = nested || n.kind == NodeKind.FunctionDecl || n.kind == NodeKind.FunctionExpr || n.kind == NodeKind.ArrowFunction;
	forEachChild(n, (c: Node): void => { scanHandleUses(c, inner, decls, others); });
}

function awaitOnlyHandles(fn: Node): SymSet {
	const decls = createSymSet();
	const others = createSymSet();
	forEachChild(fn, (c: Node): void => { scanHandleUses(c, false, decls, others); });
	const out = createSymSet();
	for (const sym of decls.items) {
		if (!symSetContains(others, sym)) symSetAdd(out, sym);
	}
	return out;
}

function enterSpawnSlotFrame(fn: Node): void {
	_spawnSlotFrames.push({ slots: _spawnSlotMap, handles: _awaitOnlyHandles });
	_spawnSlotMap = new HashMap<Symbol, SpawnSlotEntry>();
	_awaitOnlyHandles = awaitOnlyHandles(fn);
}

function exitSpawnSlotFrame(_fn: Node): void {
	const frame = _spawnSlotFrames.pop();
	_spawnSlotMap = frame.slots;
	_awaitOnlyHandles = frame.handles;
}

function bindTask(ctx: TransformContext, closure: Node, loc: SourceLocation): { decl: Node, ident: Node, sym: Symbol } | null {
	if (closure.kind != NodeKind.CallExpr || closure.nodeType == null || closure.nodeType!.kind != TypeKind.Function) return null;
	const t = closureStorageType(closure.nodeType!);
	const sym = freshOwnedSym(ctx, "task", t);
	const decl = makeVarDecl(sym.name, closure, DeclKind.Const, loc);
	decl.nodeType = t;
	decl.resolvedSym = sym;
	return { decl, ident: makeIdentResolved(sym, loc), sym };
}

function dropTask(task: Symbol | null, loc: SourceLocation, ctx: TransformContext): Node[] {
	if (task == null) return [];
	return [ makeExprStmt(makeCall(makeTypedIdentResolved(attachedOpProc(ctx.checkerCtx, "msClosureDestroy", AttachedOp.AttachedDestructor), null, loc), [makeIdentResolved(task!, loc)], loc), loc)];
}

function settleOnExit(slot: Symbol, joined: Symbol, task: Symbol | null, loc: SourceLocation, ctx: TransformContext): Node {
	const notJoined = makeUnary("!", makeIdentResolved(joined, loc), loc);
	notJoined.nodeType = booleanType();
	const settle = makeExprStmt(makeCall(compilerProcRef(ctx, "msAwaitSlotSettle", loc), [makeIdentResolved(slot, loc)], loc), loc);
	const deferData: NodeData = { deferExpr: makeBlock([makeIf(notJoined, makeBlock([settle], loc), null, loc)].concat(dropTask(task, loc, ctx)), loc) };
	_settleDeferred = true;
	return createNodeAt(NodeKind.DeferStmt, deferData, loc);
}

function moduleLevelHandles(program: Node): SymSet {
	const out = createSymSet();
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (stmt.kind == NodeKind.VariableDecl && stmt.resolvedSym != null) symSetAdd(out, stmt.resolvedSym!);
	}
	return out;
}

// Opaque pointer type → void* in C codegen. Used for AwaitGroup and result temps.
export function voidPtrType(): Type {
	return createPtr(createPrimitive(TypeKind.Void));
}

// P9 DRY: extract the 5-line "temp sym → call → typed VarDecl" pattern that
// repeats across fused, deferred, and timeout paths.
export function makeTempDecl(ctx: TransformContext, prefix: string, initExpr: Node, t: Type | null, loc: SourceLocation): { decl: Node, ident: Node, sym: Symbol } {
	const sym = freshTempSym(ctx, prefix, t);
	initExpr.nodeType = t;
	const decl = makeVarDecl(sym.name, initExpr, DeclKind.Const, loc);
	decl.nodeType = t;
	decl.resolvedSym = sym;
	return { decl, ident: makeIdentResolved(sym, loc), sym };
}

// ===== Unboxing =====
// Thin wrapper around the shared util helper. Kept named for callers below.
// Dispatch lives in util.ts to stay in sync with promiseLower's waitFor.
export function makeUnboxCall(voidPtrExpr: Node, innerType: Type | null, raiser: boolean, loc: SourceLocation, ctx: TransformContext): Node {
	return unboxVoidPtrToTyped(voidPtrExpr, innerType, raiser, loc, ctx);
}

// Get the inner type that an await expression should produce.
// Uses the T1/T2 semantic layer: if the expression type is `Promise<T>` (plain or affine),
// extract T. Otherwise returns null (let C handle it as void*).
function getAwaitInnerType(awaitArgExpr: Node): Type | null {
	if (awaitArgExpr == null || awaitArgExpr.nodeType == null) return null;
	return awaitedType(awaitArgExpr.nodeType);
}

// ===== Spawn Detection =====

// Check if a node is a spawn() call. Returns the closure argument and optional
// timeout from the options object: spawn(fn, { timeout: N }).
export function getSpawnInfo(node: Node): { closure: Node | null, timeout: Node | null } {
	if (node == null || node.kind != NodeKind.CallExpr) return { closure: null, timeout: null };
	const cd = node.data as CallExprData;
	const sym = node.resolvedSym != null ? node.resolvedSym : cd.callee.resolvedSym;
	if (sym == null || (sym.builtinKind != BuiltinKind.PromiseSpawn && !isRuntimeProcSym(sym, "msSpawn"))) return { closure: null, timeout: null };
	if (cd.arguments.length < 1) return { closure: null, timeout: null };
	const closure = cd.arguments[0];
	let timeout: Node | null = null;
	// Extract timeout from options object: spawn(fn, { timeout: N })
	if (cd.arguments.length >= 2 && cd.arguments[1].kind == NodeKind.ObjectLiteral) {
		const opts = cd.arguments[1].data as ObjectLiteralData;
		let i = 0;
		while (i < opts.keys.length) {
			if (opts.keys[i] == "timeout") {
				timeout = opts.properties[i];
				break;
			}
			i = i + 1;
		}
	}
	return { closure, timeout };
}

// ===== Timeout Helper =====

// A joined slot's result, read into an owned local of its type before the group can
// raise, so a sibling's failure or a timeout destroys it with the scope. A failed or
// skipped slot holds null, which reads as the type's default.
export function readGroupSlot(ctx: TransformContext, agIdent: Node, slot: int32, innerType: Type | null, loc: SourceLocation): { stmts: Node[], value: Node } {
	const raw = (): Node => {
		const c = makeCall(compilerProcRef(ctx, "msAwaitGroupResult", loc), [cloneIdent(agIdent, loc), makeNumber(slot, loc)], loc);
		c.nodeType = voidPtrType();
		return c;
	};
	if (innerType == null || innerType.kind == TypeKind.Void) {
		const t = makeTempDecl(ctx, "agr", raw(), voidPtrType(), loc);
		return { stmts: [t.decl], value: t.ident };
	}
	const sym = freshOwnedSym(ctx, "agr", innerType);
	const decl = makeVarDecl(sym.name, makeDefaultValue(innerType, loc), DeclKind.Let, loc);
	decl.nodeType = innerType;
	decl.resolvedSym = sym;
	const value = makeUnboxCall(raw(), innerType, ctx.raiserBackend, loc, ctx);
	value.nodeType = innerType;
	const take = makeExprStmt(makeAssign(makeIdentResolved(sym, loc), value, loc), loc);
	const present = makeBinary(raw(), "!=", makeDefaultValue(voidPtrType(), loc), loc);
	return { stmts: [decl, makeIf(present, makeBlock([take], loc), null, loc)], value: makeIdentResolved(sym, loc) };
}

// Waits for the group, then runs `reads` while every slot is still held: a timed
// wait that expires joins the children first and throws only after the reads.
export function emitAwaitGroupWait(agIdent: Node, timeoutExpr: Node | null, loc: SourceLocation, ctx: TransformContext, reads: Node[]): Node[] {
	const stmts: Node[] = [];
	if (timeoutExpr == null) {
		stmts.push(makeExprStmt(
			makeCall(compilerProcRef(ctx, "msAwaitGroupBlocking", loc), [cloneIdent(agIdent, loc)], loc), loc));
		for (const r of reads) stmts.push(r);
		return stmts;
	}
	const dl = deadlineDecl(cloneIdent(agIdent, loc), timeoutExpr, loc, ctx);
	stmts.push(dl.decl);

	// msAwaitGroupBlockingWithDeadline($ag, $deadline);
	stmts.push(makeExprStmt(
		makeCall(compilerProcRef(ctx, "msAwaitGroupBlockingWithDeadline", loc), [
			cloneIdent(agIdent, loc), dl.ident,
		], loc), loc));

	// if (msAwaitGroupTimedOut($ag)) msAwaitGroupBlocking($ag);  reads;
	// if (msAwaitGroupTimedOut($ag)) { msAwaitGroupFree($ag); throw "await timeout"; }
	// The timed wait has already set the cancel flag (safe-points injected into
	// the children see it and unwind); JOIN the children before freeing: msAwaitGroupFree's
	// contract (awaitGroup.h) forbids freeing during an outstanding submission
	// - it spins on finishDone, which only the last finishSlot sets, so a
	// free-while-in-flight hangs forever when a child is still blocked. The
	// join is safe on the loop thread: the blocking wait pumps the event loop
	// while waiting, which is exactly what unblocks a timer-parked child.
	// msAwaitGroupFree reports a child failure only that join observed.
	const joinCall = makeExprStmt(
		makeCall(compilerProcRef(ctx, "msAwaitGroupBlocking", loc), [cloneIdent(agIdent, loc)], loc), loc);
	stmts.push(makeIf(timedOutCall(agIdent, loc, ctx), makeBlock([joinCall], loc), null, loc));
	for (const r of reads) stmts.push(r);
	stmts.push(throwIfTimedOut(agIdent, loc, ctx));

	return stmts;
}

export function armGroupDeadline(agIdent: Node, timeoutExpr: Node, loc: SourceLocation, ctx: TransformContext): { arm: Node, disarmBeforeGroupFree: Node } {
	const arm = makeExprStmt(makeCall(compilerProcRef(ctx, "msAwaitGroupArmDeadline", loc), [cloneIdent(agIdent, loc), timeoutExpr], loc), loc);
	const disarm = makeExprStmt(makeCall(compilerProcRef(ctx, "msAwaitGroupDisarmDeadline", loc), [cloneIdent(agIdent, loc)], loc), loc);
	return { arm, disarmBeforeGroupFree: disarm };
}

// The group keeps the deadline too, for the clock its children read at their safe points.
function deadlineDecl(agIdent: Node, timeoutExpr: Node, loc: SourceLocation, ctx: TransformContext): { decl: Node, ident: Node, sym: Symbol } {
	const int64Type = createPrimitive(TypeKind.Int64);
	const setCall = makeCall(compilerProcRef(ctx, "msAwaitGroupSetDeadline", loc), [agIdent, timeoutExpr], loc);
	setCall.nodeType = int64Type;
	return makeTempDecl(ctx, "deadline", setCall, int64Type, loc);
}

function timedOutCall(agIdent: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const c = makeCall(compilerProcRef(ctx, "msAwaitGroupTimedOut", loc), [cloneIdent(agIdent, loc)], loc);
	c.nodeType = booleanType();
	return c;
}

export function throwIfTimedOut(agIdent: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const freeCall = makeExprStmt(
		makeCall(compilerProcRef(ctx, "msAwaitGroupFree", loc), [cloneIdent(agIdent, loc)], loc), loc);
	const throwData: NodeData = { throwArg: makeString("await timeout", loc) };
	const throwNode = createNodeAt(NodeKind.ThrowStmt, throwData, loc);
	return makeIf(timedOutCall(agIdent, loc, ctx), makeBlock([freeCall, throwNode], loc), null, loc);
}

// ===== Fused Path: await spawn(fn) → zero-alloc or AwaitGroup lifecycle =====

// Fast path (no timeout): stack-allocated msAwaitSlot — zero heap alloc, zero condvar.
// Emits: $as = msAwaitSlotCreate(1); msSpawnSlotSubmit($as, 0, closure);
//        msAwaitSlotWait($as); result = msAwaitSlotResult($as); msAwaitSlotRelease();
// Slow path (timeout): heap-allocated msAwaitGroup with mutex/condvar for timed wait.
function expandFusedAwait(closureArg: Node, loc: SourceLocation, ctx: TransformContext): { stmts: Node[], resultIdent: Node } {
	// Fast path: stack-allocated msAwaitSlot (Malebolgia parity)
	const stmts: Node[] = [];

	// 1. const $as = msAwaitSlotCreate(1);
	const as = makeTempDecl(ctx, "as", makeCall(compilerProcRef(ctx, "msAwaitSlotCreate", loc), [makeNumber(1, loc)], loc), voidPtrType(), loc);
	stmts.push(as.decl);

	// 2. msSpawnSlotSubmit($as, 0, closure);
	const task = bindTask(ctx, closureArg, loc);
	if (task != null) stmts.push(task!.decl);
	stmts.push(makeExprStmt(
		makeCall(compilerProcRef(ctx, "msSpawnSlotSubmit", loc), [cloneIdent(as.ident, loc), makeNumber(0, loc), task != null ? task!.ident : closureArg], loc), loc));

	// 3. msAwaitSlotWait($as); the joined task's closure and its moved captures drop here.
	stmts.push(makeExprStmt(
		makeCall(compilerProcRef(ctx, "msAwaitSlotWait", loc), [cloneIdent(as.ident, loc)], loc), loc));
	for (const d of dropTask(task != null ? task!.sym : null, loc, ctx)) stmts.push(d);

	// 4. const $agr = msAwaitSlotResult($as);
	const agr = makeTempDecl(ctx, "agr", makeCall(compilerProcRef(ctx, "msAwaitSlotResult", loc), [cloneIdent(as.ident, loc)], loc), voidPtrType(), loc);
	stmts.push(agr.decl);

	// 5. msAwaitSlotRelease($as);
	stmts.push(makeExprStmt(
		makeCall(compilerProcRef(ctx, "msAwaitSlotRelease", loc), [cloneIdent(as.ident, loc)], loc), loc));

	return { stmts, resultIdent: agr.ident };
}

// Heap-allocated AwaitGroup path — used when timeout is needed (mutex+condvar for timed wait).
// The result comes back typed.
function expandFusedAwaitHeap(closureArg: Node, loc: SourceLocation, ctx: TransformContext, timeoutExpr: Node, innerType: Type | null): { stmts: Node[], resultIdent: Node } {
	const stmts: Node[] = [];

	// 1. const $ag = msAwaitGroupInit(1);
	const ag = makeTempDecl(ctx, "ag", makeCall(compilerProcRef(ctx, "msAwaitGroupInit", loc), [makeNumber(1, loc)], loc), voidPtrType(), loc);
	stmts.push(ag.decl);

	// 2. Inject cancel safe-points into the closure body
	injectCancelSafePoints(spawnThunk(closureArg), cloneIdent(ag.ident, loc), loc, ctx);

	// 3. msSpawnTaskSubmit($ag, 0, closure);
	stmts.push(makeExprStmt(
		makeCall(compilerProcRef(ctx, "msSpawnTaskSubmit", loc), [cloneIdent(ag.ident, loc), makeNumber(0, loc), closureArg], loc), loc));

	// 4. Blocking wait with deadline, the result read before any raise
	const read = readGroupSlot(ctx, cloneIdent(ag.ident, loc), 0, innerType, loc);
	const waitStmts = emitAwaitGroupWait(cloneIdent(ag.ident, loc), timeoutExpr, loc, ctx, read.stmts);
	for (const ws of waitStmts) stmts.push(ws);
	stmts.push(makeExprStmt(
		makeCall(compilerProcRef(ctx, "msAwaitGroupCheckFailed", loc), [cloneIdent(ag.ident, loc)], loc), loc));

	// 5. msAwaitGroupFree($ag);
	stmts.push(makeExprStmt(
		makeCall(compilerProcRef(ctx, "msAwaitGroupFree", loc), [cloneIdent(ag.ident, loc)], loc), loc));

	return { stmts, resultIdent: read.value };
}

// ===== Deferred Path: await handle → typed future read or msWaitFor(handle) =====

// Used when the spawn result was stored in a variable first. For primitive
// types (double, int32, bool), emits a typed future reader (msFutureReadDouble
// etc.) that handles both boxed and typed future layouts internally via the
// isBoxed flag — no separate unbox step needed. For structs/refs/strings,
// falls back to msWaitFor + unbox.
function expandDeferredAwait(handleExpr: Node, loc: SourceLocation, ctx: TransformContext, innerType: Type | null): { stmts: Node[], resultIdent: Node, typed: boolean } {
	const stmts: Node[] = [];

	// If handleExpr is a complex expression (call, member, etc.), hoist it into
	// a temp so it's only evaluated once. Without this, actor CALL futures get
	// created twice — once for msWaitForReady and once for the typed read — and
	// the second future is never awaited, causing an assertion failure.
	const soleRead = isSoleFutureRead(handleExpr);
	let futIdent = handleExpr;
	if (handleExpr.kind != NodeKind.Identifier) {
		const tmp = makeTempDecl(ctx, "fut", handleExpr, handleExpr.nodeType, loc);
		// Parked-handle marker, on the SYMBOL (survives every later node rewrite —
		// extension-method and call-hoist passes rebuild the CallExpr node): the
		// analyzer reads it while walking this decl's initializer and keeps moved
		// args as borrows — the caller suspends on msWaitForReady below, so its
		// scope provably outlives the message flight. Unmarked actor proxy calls
		// are SEND-class handoffs (no park) and consume their plain-ref args.
		setFlag(tmp.sym, SymbolFlag.AwaitHandle);
		stmts.push(tmp.decl);
		futIdent = tmp.ident;
	}

	if (!soleRead && innerType != null && ownedInFuture(innerType, ctx.raiserBackend)) {
		return expandSharedAwait(futIdent, stmts, loc, ctx, innerType);
	}

	// Typed path: msWaitForReady(handle) + typed future read → typed value
	// msWaitForReady blocks until the future finishes (without consuming the value),
	// then the typed read extracts the typed value from the future struct.
	if (typedFutureReadFn(innerType) != "") {
		stmts.push(makeExprStmt(
			makeCall(compilerProcRef(ctx, "msWaitForReady", loc), [cloneIdent(futIdent, loc)], loc), loc));
		const res = makeTempDecl(ctx, "aw", makeFutureTakeRead((): Node => cloneIdent(futIdent, loc), innerType!, true, ctx.raiserBackend, loc, ctx), innerType, loc);
		stmts.push(res.decl);
		return { stmts, resultIdent: res.ident, typed: true };
	}

	// Fallback: void* path (structs, refs, strings) — caller must apply unboxing
	const res = makeTempDecl(ctx, "aw", makeCall(compilerProcRef(ctx, "msWaitFor", loc), [cloneIdent(futIdent, loc)], loc), voidPtrType(), loc);
	stmts.push(res.decl);
	return { stmts, resultIdent: res.ident, typed: false };
}

// An await of a future that other code may also read: an owning future keeps its
// value and this reader copies it; a future completed across threads has one
// reader, which takes the value as before.
function expandSharedAwait(futIdent: Node, stmts: Node[], loc: SourceLocation, ctx: TransformContext, innerType: Type): { stmts: Node[], resultIdent: Node, typed: boolean } {
	const fut = (): Node => futIdent.resolvedSym != null ? makeIdentResolved(futIdent.resolvedSym!, loc) : cloneIdent(futIdent, loc);
	stmts.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msWaitForReady", loc), [fut()], loc), loc));
	const res = makeTempDecl(ctx, "aw", makeDefaultValue(innerType, loc), innerType, loc);
	(res.decl.data as VariableDeclData).declKind = DeclKind.Let;
	stmts.push(res.decl);
	const take = makeFutureTakeRead(fut, innerType, true, ctx.raiserBackend, loc, ctx);
	const copy = makeFutureCopyRead(fut(), innerType, ctx.raiserBackend, loc, ctx);
	stmts.push(makeIf(makeOwnsValueCheck(fut(), loc, ctx),
		makeBlock([makeExprStmt(makeAssign(makeIdentResolved(res.sym, loc), copy, loc), loc)], loc),
		makeBlock([makeExprStmt(makeAssign(makeIdentResolved(res.sym, loc), take, loc), loc)], loc), loc));
	return { stmts, resultIdent: makeIdentResolved(res.sym, loc), typed: true };
}

// ===== Unified Expansion =====

// Dispatches to fused (AwaitGroup) or deferred (typed read / msWaitFor)
// based on whether the awaited expression is a direct spawn() call.
// Fused path: AwaitGroup stores void* — still needs unboxing.
// Deferred path: typed reader handles both boxed/typed futures internally.
function expandSingleAwait(awaitArg: Node, loc: SourceLocation, ctx: TransformContext): { stmts: Node[], resultIdent: Node } {
	const spawnInfo = getSpawnInfo(awaitArg);
	const innerType = getAwaitInnerType(awaitArg);
	if (spawnInfo.closure != null) {
		if (spawnInfo.timeout != null) return expandFusedAwaitHeap(spawnInfo.closure, loc, ctx, spawnInfo.timeout!, innerType);
		// Fused path: AwaitGroup → void* results, needs unboxing
		let expansion = expandFusedAwait(spawnInfo.closure, loc, ctx);
		if (innerType != null) {
			expansion.resultIdent = makeUnboxCall(expansion.resultIdent, innerType, ctx.raiserBackend, loc, ctx);
		}
		return expansion;
	}
	// Scoped deferred: `const h = spawn(fn); ... await h;` → msAwaitSlot
	// Check if the awaited identifier was registered as a spawn handle in this scope.
	if (awaitArg.kind == NodeKind.Identifier) {
		const handleSym = awaitArg.resolvedSym;
		const slotEntry = handleSym != null ? _spawnSlotMap.get(handleSym) : null;
		if (slotEntry != null && handleSym != null) {
			_spawnSlotMap.delete(handleSym);
			const stmts: Node[] = [];
			// msAwaitSlotWait($slot);
			stmts.push(makeExprStmt(
				makeCall(compilerProcRef(ctx, "msAwaitSlotWait", loc), [cloneIdent(slotEntry.slotIdent, loc)], loc), loc));
			for (const d of dropTask(slotEntry.task, loc, ctx)) stmts.push(d);
			if (slotEntry.joined != null) {
				stmts.push(makeExprStmt(makeAssign(makeIdentResolved(slotEntry.joined!, loc), makeBool(true, loc), loc), loc));
			}
			// const $agr = msAwaitSlotResult($slot);
			const agr = makeTempDecl(ctx, "agr", makeCall(compilerProcRef(ctx, "msAwaitSlotResult", loc), [cloneIdent(slotEntry.slotIdent, loc)], loc), voidPtrType(), loc);
			stmts.push(agr.decl);
			// msAwaitSlotRelease($slot);
			stmts.push(makeExprStmt(
				makeCall(compilerProcRef(ctx, "msAwaitSlotRelease", loc), [cloneIdent(slotEntry.slotIdent, loc)], loc), loc));
			let resultIdent = agr.ident;
			if (slotEntry.innerType != null) {
				resultIdent = makeUnboxCall(resultIdent, slotEntry.innerType, ctx.raiserBackend, loc, ctx);
			}
			return { stmts, resultIdent };
		}
	}

	// Deferred path: typed future reader for primitives, msWaitFor for rest.
	// expandDeferredAwait signals via `typed` whether it used the typed read
	// (no unboxing needed) or fell back to void* msWaitFor (needs unboxing).
	let expansion = expandDeferredAwait(awaitArg, loc, ctx, innerType);
	if (!expansion.typed && innerType != null) {
		expansion.resultIdent = makeUnboxCall(expansion.resultIdent, innerType, ctx.raiserBackend, loc, ctx);
	}
	return { stmts: expansion.stmts, resultIdent: expansion.resultIdent };
}

// ===== Statement Expander (1:N) =====

// Shared expansion logic for any statement whose "expression slot" is an
// AwaitExpr. Returns expanded stmts + replacement node, or null if the slot
// holds no await. Caller sets the replacement back on the stmt's
// data field and appends the stmt. (P9 DRY — 3 match arms share this pattern.)
export function awaitWrittenWhole(e: Node | null): BinaryExprData | null {
	if (e == null || e.kind != NodeKind.BinaryExpr) return null;
	const d = e.data as BinaryExprData;
	return d.operator == "=" && d.right.kind == NodeKind.AwaitExpr ? d : null;
}

function tryExpandAwaitExpr(expr: Node | null, stmt: Node, ctx: TransformContext): { stmts: Node[], replacement: Node | null } {
	const noResult: { stmts: Node[], replacement: Node | null } = { stmts: [], replacement: null };
	if (expr == null) return noResult;
	// Direct: expr IS the AwaitExpr
	if (expr.kind == NodeKind.AwaitExpr) {
		const ad = expr.data as AwaitExprData;
		const expansion = expandSingleAwait(ad.awaitArg, stmt.location, ctx);
		return { stmts: expansion.stmts, replacement: expansion.resultIdent };
	}
	if (containsExprKind(expr, NodeKind.AwaitExpr)) {
		reportTransformError(ctx, `internal: an await nested in a ${expr.kind.toString()} expression reached awaitLower; awaitSpill leaves every await as a whole initializer, statement or assigned value`, expr.location);
	}
	return noResult;
}

// Called by walkExpandBlocks for each statement in a block. Returns the
// original statement unchanged (as [stmt]) or the expanded sequence.
function expandStmt(stmt: Node, ctx: TransformContext): Node[] {
	match (stmt.kind) {
		NodeKind.VariableDecl => {
			const d = stmt.data as VariableDeclData;
			// Scoped deferred detection: `const h = spawn(fn);` with no timeout
			// → rewrite to msAwaitSlotCreate + msSpawnSlotSubmit, register for later await.
			// Only matches builtin spawn() (builtinKind=PromiseSpawn), not raw msSpawn FFI.
			if (d.declKind == DeclKind.Const && d.initializer != null) {
				const si = getSpawnInfo(d.initializer);
				if (si.closure != null && isBuiltinSpawnCall(d.initializer)
					&& stmt.resolvedSym != null
					&& symSetContains(_awaitOnlyHandles, stmt.resolvedSym)
					&& !symSetContains(_moduleLevelHandles, stmt.resolvedSym)
					&& !_spawnSlotMap.has(stmt.resolvedSym)) {
					const innerType = getAwaitInnerType(d.initializer);
					const stmts: Node[] = [];
					const loc = stmt.location;
					// const $slot = msAwaitSlotCreate(1);
					const slot = makeTempDecl(ctx, "sl", makeCall(compilerProcRef(ctx, "msAwaitSlotCreate", loc), [makeNumber(1, loc)], loc), voidPtrType(), loc);
					stmts.push(slot.decl);
					const flag = makeTempDecl(ctx, "joined", makeBool(false, loc), booleanType(), loc);
					(flag.decl.data as VariableDeclData).declKind = DeclKind.Let;
					stmts.push(flag.decl);
					// msSpawnSlotSubmit($slot, 0, closure);
					const task = bindTask(ctx, si.closure!, loc);
					const taskSym = task != null ? task!.sym : null;
					if (task != null) stmts.push(task!.decl);
					stmts.push(makeExprStmt(
						makeCall(compilerProcRef(ctx, "msSpawnSlotSubmit", loc), [cloneIdent(slot.ident, loc), makeNumber(0, loc), task != null ? task!.ident : si.closure!], loc), loc));
					stmts.push(settleOnExit(slot.sym, flag.sym, taskSym, loc, ctx));
					// Register for later `await h` lookup
					_spawnSlotMap.set(stmt.resolvedSym, { slotIdent: slot.ident, task: taskSym, innerType, joined: flag.sym });
					return stmts;  // Original VarDecl is eliminated (h is never emitted)
				}
			}
			const expanded = tryExpandAwaitExpr(d.initializer, stmt, ctx);
			if (expanded.replacement != null) {
				d.initializer = expanded.replacement;
				expanded.stmts.push(stmt);
				return expanded.stmts;
			}
		},
		NodeKind.ExprStmt => {
			const d = stmt.data as ExprStmtData;
			if (d.expr != null && d.expr.kind == NodeKind.AwaitExpr) {
				// Bare `await expr;` — the awaited value still belongs to this scope: the
				// await result carries the caller's reference exactly as in `const r = await h`.
				// Dropping the result ident here left that value with no owner and no
				// scope-exit destroy (measured: linear RSS growth, ~80 B/iteration, on Arc,
				// plain refs and strings alike). Bind it to a synthetic local so the ordinary
				// DRC vardecl path moves + destroys it — the emitted C then matches the bound
				// form byte-for-byte. freshOwnedSym, NOT freshTempSym: a `$`-prefixed name with
				// an identifier initializer is read as a cursor by the injector (inject.ms
				// processVarDecl) and would get no cleanup at all.
				const ad = d.expr.data as AwaitExprData;
				const expansion = expandSingleAwait(ad.awaitArg, stmt.location, ctx);
				const discardedType = getAwaitInnerType(ad.awaitArg);
				if (discardedType != null && discardedType.kind != TypeKind.Void) {
					const dloc = stmt.location;
					const dsym = freshOwnedSym(ctx, "disc", discardedType);
					const ddecl = makeVarDecl(dsym.name, expansion.resultIdent, DeclKind.Const, dloc);
					ddecl.resolvedSym = dsym;
					ddecl.nodeType = discardedType;
					expansion.stmts.push(ddecl);
				}
				return expansion.stmts;
			}
			const assigned = awaitWrittenWhole(d.expr);
			const expanded = tryExpandAwaitExpr(assigned != null ? assigned.right : d.expr, stmt, ctx);
			if (expanded.replacement != null) {
				if (assigned != null) assigned.right = expanded.replacement;
				else d.expr = expanded.replacement;
				expanded.stmts.push(stmt);
				return expanded.stmts;
			}
		},
		NodeKind.ReturnStmt => {
			const d = stmt.data as ReturnStmtData;
			const expanded = tryExpandAwaitExpr(d.argument, stmt, ctx);
			if (expanded.replacement != null) {
				d.argument = expanded.replacement;
				expanded.stmts.push(stmt);
				return expanded.stmts;
			}
		},
		NodeKind.ExportDecl => {
			const ed = stmt.data as ExportDeclData;
			if (ed.exportedDecl != null && ed.exportedDecl.kind == NodeKind.VariableDecl) {
				const d = ed.exportedDecl.data as VariableDeclData;
				const expanded = tryExpandAwaitExpr(d.initializer, stmt, ctx);
				if (expanded.replacement != null) {
					d.initializer = expanded.replacement;
					expanded.stmts.push(stmt);
					return expanded.stmts;
				}
			}
		},
		NodeKind.AssertStmt => {
			const d = stmt.data as AssertStmtData;
			const expanded = tryExpandAwaitExpr(d.assertExpr, stmt, ctx);
			if (expanded.replacement != null) {
				d.assertExpr = expanded.replacement;
				expanded.stmts.push(stmt);
				return expanded.stmts;
			}
		},
		_ => {},
	};
	return [stmt];
}

// ===== Entry Point =====

export function blockifyAwaitingArrows(program: Node): void {
	walkNode(program, (n: Node): Node => {
		if (n.kind == NodeKind.ArrowFunction) {
			const d = n.data as ArrowFunctionData;
			const body = d.arrowBody;
			if (body != null && body.kind != NodeKind.BlockStmt
					&& containsExprKind(body, NodeKind.AwaitExpr)) {
				d.arrowBody = makeBlock([makeReturn(body, body.location)], body.location);
			}
		}
		return n;
	});
}

export function lowerAwait(program: Node, ctx: TransformContext): Node {
	blockifyAwaitingArrows(program);
	_spawnSlotMap = new HashMap<Symbol, SpawnSlotEntry>();
	_awaitOnlyHandles = awaitOnlyHandles(program);
	_moduleLevelHandles = moduleLevelHandles(program);
	_settleDeferred = false;
	_spawnSlotFrames = [];
	walkExpandBlocksHooked(program, expandStmt, ctx, enterSpawnSlotFrame, exitSpawnSlotFrame);
	if (_settleDeferred) {
		noteFact(ctx, ModuleFact.Defer);
		lowerDefer(program, ctx);
	}
	return program;
}

// ===== Held spawns: joined when their routine exits =====
// A spawn whose handle the routine keeps in a value (an array, a combinator
// argument, a binding that is not only awaited) is not joined by the slot path.
// Each such spawn receives the routine's held list as a second argument, so the
// runtime submits it under the list's cancel flag and keeps one reference; a
// scope-exit defer cancels what no worker has admitted and waits for the rest,
// on every exit. Runs before asyncDesugar, so the defer of an async routine runs
// when the routine ends, not at each suspension.
// On JS only the lending CALLs of a routine that already suspends are kept, and
// the defer awaits them, because a JS routine waits only by suspending.

interface HeldFrame { held: Symbol | null; awaitOnly: SymSet | null; }

let _heldFrame: HeldFrame = { held: null, awaitOnly: null };
let _heldUsed = false;
let _heldJs = false;

function isSpawnNode(n: Node): boolean {
	if (n.kind != NodeKind.CallExpr) return false;
	const sym = n.resolvedSym != null ? n.resolvedSym : (n.data as CallExprData).callee.resolvedSym;
	return sym != null && sym.builtinKind == BuiltinKind.PromiseSpawn;
}

function routineFlags(n: Node): string {
	return match (n.kind) {
		NodeKind.FunctionDecl => (n.data as FunctionDeclData).fnFlags,
		NodeKind.MethodDecl => (n.data as MethodDeclData).methodFlags,
		NodeKind.ArrowFunction => (n.data as ArrowFunctionData).arrowFlags,
		NodeKind.FunctionExpr => (n.data as FunctionExprData).funcExprFlags,
		_ => "",
	};
}

function isSlotJoined(n: Node): boolean {
	const awaitOnly = _heldFrame.awaitOnly;
	if (n.kind == NodeKind.VariableDecl) {
		const init = (n.data as VariableDeclData).initializer;
		return init != null && isSpawnNode(init) && n.resolvedSym != null && awaitOnly != null && symSetContains(awaitOnly, n.resolvedSym);
	}
	if (n.kind == NodeKind.AwaitExpr) {
		const arg = (n.data as AwaitExprData).awaitArg;
		return arg != null && isSpawnNode(arg);
	}
	return false;
}

function holdSpawns(n: Node | null, ctx: TransformContext): void {
	if (n == null) return;
	if (isRoutineOrTestNode(n)) {
		joinHeldInRoutine(n, ctx);
		return;
	}
	if (!_heldJs && _heldFrame.held != null && isSlotJoined(n)) {
		const sp = n.kind == NodeKind.VariableDecl ? (n.data as VariableDeclData).initializer! : (n.data as AwaitExprData).awaitArg!;
		forEachChild(sp, (c: Node): void => { holdSpawns(c, ctx); });
		return;
	}
	if (_heldFrame.held != null && n.kind == NodeKind.BlockStmt) {
		joinHeldInBlock(n, ctx);
		return;
	}
	forEachChild(n, (c: Node): void => { holdSpawns(c, ctx); });
	if (!_heldJs && _heldFrame.held != null && isSpawnNode(n) && !n.flags.has(NodeFlag.Isolated)) {
		(n.data as CallExprData).arguments.push(heldList(_heldFrame.held!, n.location));
		_heldUsed = true;
	}
}

function heldList(list: Symbol, loc: SourceLocation): Node {
	const held = makeIdentResolved(list, loc);
	held.nodeType = voidPtrType();
	return held;
}

function isLendingCall(n: Node | null): boolean {
	const p = peelConvNode(n);
	return p != null && p.kind == NodeKind.CallExpr && p.flags.has(NodeFlag.LendsPastCall);
}

function peelConvNode(n: Node | null): Node | null {
	let p = n;
	while (p != null && (p.kind == NodeKind.HiddenStdConv || p.kind == NodeKind.HiddenSubConv)) p = (p.data as { convExpr: Node }).convExpr;
	return p;
}

function boundLendingCall(s: Node): Symbol | null {
	if (s.kind == NodeKind.VariableDecl) return isLendingCall((s.data as VariableDeclData).initializer) ? s.resolvedSym : null;
	if (s.kind != NodeKind.ExprStmt) return null;
	const e = peelConvNode((s.data as ExprStmtData).expr);
	if (e == null || e.kind != NodeKind.BinaryExpr) return null;
	const d = e.data as { operator: string, left: Node, right: Node };
	const target = peelConvNode(d.left);
	return d.operator == "=" && target != null && target.kind == NodeKind.Identifier && isLendingCall(d.right) ? target.resolvedSym : null;
}

function awaitedGroup(awaited: Node | null): Node | null {
	const join = peelConvNode(awaited);
	if (join == null || join.kind != NodeKind.CallExpr) return null;
	const sym = join.resolvedSym != null ? join.resolvedSym : (join.data as CallExprData).callee.resolvedSym;
	if (sym == null || (sym.builtinKind != BuiltinKind.PromiseAll && sym.builtinKind != BuiltinKind.PromiseAllSettled)) return null;
	const args = (join.data as CallExprData).arguments;
	const list = args.length > 0 ? peelConvNode(args[0]) : null;
	return list != null && list.kind == NodeKind.ArrayLiteral ? list : null;
}

function awaitedRaceList(awaited: Node | null): Node | null {
	const join = peelConvNode(awaited);
	if (join == null || join.kind != NodeKind.CallExpr) return null;
	const sym = join.resolvedSym != null ? join.resolvedSym : (join.data as CallExprData).callee.resolvedSym;
	if (sym == null || sym.builtinKind != BuiltinKind.PromiseRace) return null;
	const args = (join.data as CallExprData).arguments;
	const list = args.length > 0 ? peelConvNode(args[0]) : null;
	return list != null && list.kind == NodeKind.ArrayLiteral ? list : null;
}

function joinedLendingList(s: Node): Node | null {
	const top = match (s.kind) {
		NodeKind.VariableDecl => (s.data as VariableDeclData).initializer,
		NodeKind.ExprStmt => (s.data as ExprStmtData).expr,
		NodeKind.ReturnStmt => (s.data as ReturnStmtData).argument,
		_ => null,
	};
	const a = peelConvNode(top);
	if (a == null || a.kind != NodeKind.AwaitExpr) return null;
	const arg = (a.data as AwaitExprData).awaitArg;
	const list = awaitedGroup(arg) ?? awaitedRaceList(arg);
	if (list == null) return null;
	return (list.data as ArrayLiteralData).elements.some((e: Node): boolean => isLendingCall(e)) ? list : null;
}

function boundSpawn(s: Node): Node | null {
	if (s.kind != NodeKind.VariableDecl || s.resolvedSym == null || (s.data as VariableDeclData).declKind != DeclKind.Const) return null;
	const sp = peelConvNode((s.data as VariableDeclData).initializer);
	return sp != null && isSpawnNode(sp) && !sp.flags.has(NodeFlag.Isolated) ? sp : null;
}

function scanJoins(n: Node | null, nested: boolean, awaited: SymSet, others: SymSet): void {
	if (n == null) return;
	if (n.kind == NodeKind.Identifier) {
		if (n.resolvedSym != null) symSetAdd(others, n.resolvedSym);
		return;
	}
	if (!nested && n.kind == NodeKind.AwaitExpr) {
		const arg = (n.data as AwaitExprData).awaitArg;
		const group = awaitedGroup(arg);
		const joined = group != null ? (group.data as ArrayLiteralData).elements : [arg];
		for (const e of joined) {
			const p = peelConvNode(e);
			if (p != null && p.kind == NodeKind.Identifier && p.resolvedSym != null) symSetAdd(awaited, p.resolvedSym);
			else scanJoins(p, false, awaited, others);
		}
		return;
	}
	const inner = nested || isRoutineOrTestNode(n);
	forEachChild(n, (c: Node): void => { scanJoins(c, inner, awaited, others); });
}

function keepStmt(lends: Symbol, promise: Symbol, loc: SourceLocation, ctx: TransformContext): Node {
	return makeExprStmt(makeCall(compilerProcRef(ctx, "msSpawnHeldKeep", loc), [heldList(lends, loc), makeIdentResolved(promise, loc)], loc), loc);
}

function joinHeldInBlock(block: Node, ctx: TransformContext): void {
	const d = block.data as BlockStmtData;
	const loc = block.location;
	const lends = freshTempSym(ctx, "lends", voidPtrType());
	const awaited = createSymSet();
	const others = createSymSet();
	if (d.statements.some((s: Node): boolean => boundSpawn(s) != null || boundLendingCall(s) != null)) scanJoins(block, false, awaited, others);
	const out: Node[] = [];
	let kept = false;
	for (const s of d.statements) {
		const sp = _heldJs || isSlotJoined(s) ? null : boundSpawn(s);
		if (sp != null && symSetContains(awaited, s.resolvedSym!) && !symSetContains(others, s.resolvedSym!)) {
			forEachChild(sp, (c: Node): void => { holdSpawns(c, ctx); });
			(sp.data as CallExprData).arguments.push(heldList(lends, sp.location));
			out.push(s);
			kept = true;
			continue;
		}
		holdSpawns(s, ctx);
		const list = joinedLendingList(s);
		if (list != null) {
			const elems = (list.data as ArrayLiteralData).elements;
			for (let i = 0; i < elems.length; i += 1) {
				const e = elems[i];
				const t = makeTempDecl(ctx, "lent", e, e.nodeType, e.location);
				out.push(t.decl);
				if (isLendingCall(e)) out.push(keepStmt(lends, t.sym, e.location, ctx));
				elems[i] = t.ident;
			}
			kept = true;
		}
		out.push(s);
		const bound = boundLendingCall(s);
		if (bound == null) continue;
		const here = symSetContains(awaited, bound);
		out.push(keepStmt(here ? lends : _heldFrame.held!, bound, s.location, ctx));
		if (here) kept = true;
		else _heldUsed = true;
	}
	d.statements = out;
	if (!kept) return;
	d.statements = heldListOpens(lends, ctx, loc).concat(out);
}

function heldListOpens(list: Symbol, ctx: TransformContext, loc: SourceLocation): Node[] {
	const decl = makeVarDecl(list.name, makeCall(compilerProcRef(ctx, "msSpawnHeldCreate", loc), [], loc), DeclKind.Const, loc);
	decl.resolvedSym = list;
	decl.nodeType = voidPtrType();
	const join = makeCall(compilerProcRef(ctx, "msSpawnHeldSettle", loc), [makeIdentResolved(list, loc)], loc);
	const settle = makeExprStmt(_heldJs ? createNodeAt(NodeKind.AwaitExpr, { awaitArg: join }, loc) : join, loc);
	const deferData: NodeData = { deferExpr: makeBlock([settle], loc) };
	noteFact(ctx, ModuleFact.Defer);
	return [decl, createNodeAt(NodeKind.DeferStmt, deferData, loc)];
}

function suspendsOnJs(fn: Node, body: Node): boolean {
	const kind = routineFlagSet(routineFlags(fn));
	if (kind.has(RoutineFlag.Async)) return true;
	if (kind.has(RoutineFlag.Generator)) return false;
	return anyDescendant(body, (c: Node): Visit => {
		if (c.kind == NodeKind.AwaitExpr) return Visit.Hit;
		return c !== body && (isRoutineOrTestNode(c) || c.kind == NodeKind.ClassDecl) ? Visit.Skip : Visit.Descend;
	});
}

function hasOwnSpawn(n: Node | null): boolean {
	return anyDescendant(n, (c: Node): Visit => {
		if (isRoutineOrTestNode(c)) return Visit.Skip;
		return isSpawnNode(c) ? Visit.Hit : Visit.Descend;
	});
}

function routineBodyBlock(n: Node): Node | null {
	if (n.kind == NodeKind.ArrowFunction) {
		const d = n.data as ArrowFunctionData;
		if (d.arrowBody != null && d.arrowBody.kind != NodeKind.BlockStmt && hasOwnSpawn(d.arrowBody)) {
			d.arrowBody = makeBlock([makeReturn(d.arrowBody, d.arrowBody.location)], d.arrowBody.location);
		}
		return d.arrowBody;
	}
	return match (n.kind) {
		NodeKind.FunctionDecl => (n.data as FunctionDeclData).fnBody,
		NodeKind.MethodDecl => (n.data as MethodDeclData).methodBody,
		NodeKind.ConstructorDecl => (n.data as ConstructorDeclData).ctorBody,
		NodeKind.TestDecl => (n.data as TestDeclData).testBody,
		NodeKind.FunctionExpr => (n.data as FunctionExprData).funcExprBody,
		_ => null,
	};
}

function joinHeldInRoutine(fn: Node, ctx: TransformContext): void {
	const body = routineBodyBlock(fn);
	if (body == null || body.kind != NodeKind.BlockStmt) {
		forEachChild(fn, (c: Node): void => { holdSpawns(c, ctx); });
		return;
	}
	const saved = _heldFrame;
	const savedUsed = _heldUsed;
	const loc = body.location;
	const isAsync = routineFlagSet(routineFlags(fn)).has(RoutineFlag.Async);
	const held = _heldJs && !suspendsOnJs(fn, body) ? null : freshTempSym(ctx, "held", voidPtrType());
	_heldFrame = { held, awaitOnly: isAsync ? null : awaitOnlyHandles(fn) };
	_heldUsed = false;
	holdSpawns(body, ctx);
	if (_heldUsed) {
		const bd = body.data as BlockStmtData;
		bd.statements = heldListOpens(held!, ctx, loc).concat(bd.statements);
	}
	_heldFrame = saved;
	_heldUsed = savedUsed;
}

export function lowerHeldSpawns(program: Node, ctx: TransformContext): Node {
	_heldFrame = { held: null, awaitOnly: null };
	_heldUsed = false;
	_heldJs = ctx.jsBackend;
	holdSpawns(program, ctx);
	if (!skipsModule(program, ctx, (0 as BitSet<ModuleFact>).incl(ModuleFact.Defer), "pass.lowerHeldSpawns.lowerDefer")) lowerDefer(program, ctx);
	return _heldJs ? noteLendsJs(program, ctx, false) : program;
}

// JS runs no analyzer, so the lends the C analyzer and spawn lowering note on the
// running actor (`msActorLendFuture`) are noted here from the checker's facts: an
// actor CALL that lends past the call, and a spawn whose closure is not isolated.
// Any other call that lends past the call is only watched, so its join observes it.
// Decided once per JS build from every module, before any is lowered: a routine's scope can only
// exist where some actor does, so a build with none emits no scope calls. Every JS build declares
// it beside its `scanJsCells` pre-pass and resets it when it ends.
function hasActorDecl(program: Node): boolean {
	return anyDescendant(program, (c: Node): Visit => c.kind == NodeKind.ActorDecl ? Visit.Hit : Visit.Descend);
}

export function declareProgramActorsJs(g: DispatchRegistry, programs: Node[]): void {
	g.jsProgramActors = programs.some(hasActorDecl);
}

export function resetProgramActorsJs(g: DispatchRegistry): void {
	g.jsProgramActors = null;
}

function programHasActorsJs(ctx: TransformContext): boolean {
	const declared = mintingCtx(ctx.checkerCtx).dispatchRegistry.jsProgramActors;
	if (declared == null) throw new Error("internal: JS await lowering ran without declareProgramActorsJs for this build");
	return declared;
}

// The Raiser has no analyzer-noted lends either: it takes this walk for its actor lends only,
// wrapping each in its own runtime routine; the scope, stamp and watch steps are JS's.
export function noteLendsJs(n: Node, ctx: TransformContext, raiser: boolean): Node {
	mapChildren(n, (c: Node): Node => c == null ? c : noteLendsJs(c, ctx, raiser));
	if (n.kind != NodeKind.CallExpr) {
		if (!raiser && isRoutineOrTestNode(n)) scopeAwaitsJs(n, ctx);
		return n;
	}
	if (raiser) return isActorLend(n) ? wrapActorLend(n, "msRaiserActorLend", ctx) : n;
	stampPromiseHandlersJs(n, ctx);
	return noteActorLendJs(n, ctx);
}

function isActorLend(n: Node): boolean {
	return isSpawnNode(n) ? !n.flags.has(NodeFlag.Isolated) : n.flags.has(NodeFlag.LendsPastCall) && isActorMessageCall(n);
}

function wrapActorLend(n: Node, lendRoutine: string, ctx: TransformContext): Node {
	const noted = makeCall(compilerProcRef(ctx, lendRoutine, n.location), [n], n.location);
	noted.nodeType = n.nodeType;
	return noted;
}

function noteActorLendJs(n: Node, ctx: TransformContext): Node {
	if (isActorLend(n)) return wrapActorLend(n, "msActorLendFuture", ctx);
	if (!n.flags.has(NodeFlag.LendsPastCall)) return n;
	const noted = makeCall(compilerProcRef(ctx, "msLendWatch", n.location), [n, makeNull(n.location)], n.location);
	noted.nodeType = n.nodeType;
	return noted;
}

// A `.then`, `.catch` or `.finally` handler runs under the scope it was registered in, as C's
// `msActorStamp` stamps a callback (a no-op where no actor was running).
function stampPromiseHandlersJs(call: Node, ctx: TransformContext): void {
	const cd = call.data as CallExprData;
	if (cd.callee.kind != NodeKind.MemberExpr) return;
	const member = cd.callee.data as MemberExprData;
	if ((member.property != "then" && member.property != "catch" && member.property != "finally") || !isAwaitable(member.object.nodeType) || !programHasActorsJs(ctx)) return;
	for (let i = 0; i < cd.arguments.length; i += 1) {
		const handler = cd.arguments[i];
		const stamped = makeCall(compilerProcRef(ctx, "msScopeStamp", call.location), [handler], call.location);
		stamped.nodeType = handler.nodeType;
		cd.arguments[i] = stamped;
	}
}

// A JS await resumes its routine as a plain microtask, outside the actor's processing right
// that its jobs run under (ULTRALOCK A4). C stamps a continuation with the scope it started in
// and swaps that scope in around each step (`msActorScopeSwap`, actor.h `msActorJobCall`); here
// every routine with an await captures the scope it starts in, leaves it as the await suspends
// (the awaited value is untouched, so the await takes the ticks it always took), re-enters it
// when the await resumes and at the entry of each catch and finally block, and leaves it in a
// finally at its end.
function scopeAwaitsJs(fn: Node, ctx: TransformContext): void {
	const loc = fn.location;
	const body = routineBodyBlock(fn);
	if (body == null || !hasOwnAwait(body) || !programHasActorsJs(ctx)) return;
	let block = body;
	if (body.kind != NodeKind.BlockStmt) {
		block = makeBlock([makeReturn(body, body.location)], body.location);
		(fn.data as ArrowFunctionData).arrowBody = block;
	}
	const scope = freshTempSym(ctx, "scope", voidPtrType());
	const scopeRef = (): Node => makeIdentResolved(scope, loc);
	const back = (): Node => makeExprStmt(makeCall(compilerProcRef(ctx, "msScopeBack", loc), [scopeRef()], loc), loc);
	const reenter = (b: Node): void => {
		if (b != null && b.kind == NodeKind.BlockStmt) (b.data as BlockStmtData).statements = [back()].concat((b.data as BlockStmtData).statements);
	};
	const wrap = (c: Node): Node => {
		if (c == null) return c;
		if (isRoutineOrTestNode(c) || c.kind == NodeKind.ClassDecl) return c;
		mapChildren(c, wrap);
		if (c.kind == NodeKind.TryCatchStmt) {
			const t = c.data as TryCatchStmtData;
			if (t.hasCatchClause) reenter(t.catchBody);
			reenter(t.finallyBody);
			return c;
		}
		if (c.kind == NodeKind.YieldExpr) {
			const y = c.data as YieldExprData;
			const left = y.yieldArg != null ? makeCall(compilerProcRef(ctx, "msScopeOut", loc), [scopeRef(), y.yieldArg], loc) : makeCall(compilerProcRef(ctx, "msScopeLeave", loc), [scopeRef()], loc);
			left.nodeType = y.yieldArg != null ? y.yieldArg.nodeType : null;
			y.yieldArg = left;
			const resumedYield = makeCall(compilerProcRef(ctx, "msScopeIn", loc), [scopeRef(), c], loc);
			resumedYield.nodeType = c.nodeType;
			return resumedYield;
		}
		if (c.kind != NodeKind.AwaitExpr) return c;
		const d = c.data as AwaitExprData;
		const resumed = d.awaitArg;
		const out = makeCall(compilerProcRef(ctx, "msScopeOut", loc), [scopeRef(), resumed], loc);
		out.nodeType = resumed.nodeType;
		d.awaitArg = out;
		const entered = makeCall(compilerProcRef(ctx, "msScopeIn", loc), [scopeRef(), c], loc);
		entered.nodeType = c.nodeType;
		return entered;
	};
	mapChildren(block, wrap);
	const decl = makeVarDecl(scope.name, makeCall(compilerProcRef(ctx, "msScopeCapture", loc), [], loc), DeclKind.Const, loc);
	decl.resolvedSym = scope;
	decl.nodeType = voidPtrType();
	const end = makeBlock([makeExprStmt(makeCall(compilerProcRef(ctx, "msScopeEnd", loc), [scopeRef()], loc), loc)], loc);
	const inner = makeTryFinally(makeBlock((block.data as BlockStmtData).statements, loc), end, loc);
	(block.data as BlockStmtData).statements = [decl, inner];
}

function hasOwnAwait(body: Node): boolean {
	return anyDescendant(body, (c: Node): Visit => {
		if (c.kind == NodeKind.AwaitExpr) return Visit.Hit;
		return c !== body && (isRoutineOrTestNode(c) || c.kind == NodeKind.ClassDecl) ? Visit.Skip : Visit.Descend;
	});
}

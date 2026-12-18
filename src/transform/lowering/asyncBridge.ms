// Async Bridge — rewrites async functions to return msFuture*
//
// Runs AFTER asyncDesugar, BEFORE generatorLower.
// Detects functions with NodeFlag.WasAsync (set by asyncDesugar).
//
// Two cases:
//
// Simple (no await): wraps body in msFutureCreate + msFutureComplete.
//   async function f() { console.log("hi"); }
//   → const $retFut = msFutureCreate(); console.log("hi"); msFutureComplete($retFut, NULL); return $retFut;
//
// Await (has yield): inline stepper with state machine. Reuses generatorLower's
//   state splitting but emits msFutureAddCallback at yield points instead of iterator results.
//   async function f() { const x = await p; return x; }
//   → const $retFut = msFutureCreate(); let $state=0; let x; let $stepper = function() {
//       while(true) { if ($state===0) { $yf0=p; $state=1; if(finished) continue; addCallback($yf0,$stepper); return; }
//       else if ($state===1) { x=read($yf0); complete($retFut,x); return; } } };
//     $stepper(); return $retFut;
//
// Both cases clear fnFlags so generatorLower skips these functions.

import { Node, NodeKind, NodeFlag, DeclKind, createNode, SourceLocation, ExprStmtData, BlockStmtData, FunctionDeclData, FunctionExprData, ArrowFunctionData, MethodDeclData, ReturnStmtData, VariableDeclData, Symbol, SymbolKind, IfStmtData, TryCatchStmtData, CallExprData, BinaryExprData, Type, TypeKind, isEmptyBlock } from "../../ast/node";
import { mapChildren, isFuncBoundary } from "../walker";
import { forEachChild } from "../../ast/visitor";
import { setFlag, hasFlag, SymbolFlag } from "../../checker/symbol";
import { canFormAcycle } from "../cycles";
import { TransformContext, mintSym, keepOutOfTree, freshOwnedSym } from "../context";
import {
	makeTypedIdentResolved, makeVarDecl, makeExprStmt, makeReturn,
	makeCall, makeBlock, makeNull, makeDefaultValue, makeIf, makeUnary, makeWhile, makeBool, makeNumber,
	makeAssign, makeBinary, makeMoveExpr, makeTryCatch, makeCatchSym, syntheticToken, extractBodyStmts, compilerProcRef, compilerProc,
	isSoleFutureRead, makeFutureCopyRead, makeOwnsValueCheck, makeIdentResolved, makeBreak,
} from "../util";
import { SymSet, createSymSet, symSetAdd, symSetContains } from "../context";
import { asyncIteratorYield, createPromise, createClosureType, createPtr, createPrimitive, voidType, booleanType, numberType, isAwaitable, awaitedType, isStructType } from "../../checker/types";
import { StateCollector, allocState, splitStmts, convertDeclsToAssigns, localsSpanningStates, localsOutlivingSuspension, collectStateLocals, makeStateAssign, hasExcLanding, wrapExcRouting, makeCurExcDecl, containsYield, stdErrorType, spillAssignedYields, isAssignedYieldTemp, holdClosureEnv, refuseUnliftedClosure, outlivesSuspension } from "./generatorLower";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { asyncGeneratorIter } from "./asyncDesugar";
import { statementCanRaise } from "../../checker/raises";
import { stmtCountAfter } from "../testUtil";
import { disownProcs, disownStmt } from "./spawnLower";
import { exitBlock } from "./returnThroughFinallyLower";

// ===== Variable Type Collection =====
// Walk body to collect binding → Type BEFORE rewriting. Used to set nodeType
// on hoisted locals so lambda lifting creates correctly typed env struct fields.

interface VarTypeInfo { varType: Type; varSym: Symbol; }

function collectVarTypes(node: Node, result: VarTypeInfo[]): void {
	if (node == null || isFuncBoundary(node)) return;
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null) {
		const d = node.data as VariableDeclData;
		let varType = node.nodeType;
		if (varType == null && d.initializer != null && d.initializer.nodeType != null) {
			varType = d.initializer.nodeType;
		}
		if (varType == null && node.resolvedSym != null && node.resolvedSym.symbolType != null) {
			varType = node.resolvedSym.symbolType;
		}
		if (varType != null) {
			result.push({ varType, varSym: node.resolvedSym });
		}
	}
	forEachChild(node, (child: Node): void => { collectVarTypes(child, result); });
}

function findVarType(entries: VarTypeInfo[], sym: Symbol): Type {
	for (const e of entries) {
		if (e.varSym == sym) return e.varType;
	}
	return null as unknown as Type;
}

// Promise<T> from inner type, or Promise<void> if null
function promiseTypeFor(inner: Type | null): Type {
	return inner != null ? createPromise(inner) : createPromise(voidType());
}

import { isStructLikeType, inlineInFuture, boxedInFuture, ownedInFuture, makeValueDropStmts, makeFutureDropClosure, makeValueTraceStmt, typedFutureReadFn, takeOverDecl } from "../util";

// $retFut allocation: String needs the 16-byte inline slot; everything else uses
// the 8-byte generic future (boxed types store a void*). nodeType carries
// Promise<T> so DRC's cross-pass contract holds; codegen extracts T via awaitedType.
export function makeRetFutAlloc(innerType: Type | null, raiser: boolean, loc: SourceLocation, ctx: TransformContext): Node {
	if (inlineInFuture(innerType, raiser)) {
		const inlineCall = makeCall(compilerProcRef(ctx, "msFutureCreateInline", loc), [], loc);
		inlineCall.nodeType = promiseTypeFor(innerType);
		return inlineCall;
	}
	const call = makeCall(compilerProcRef(ctx, "msFutureCreate", loc), [], loc);
	call.nodeType = promiseTypeFor(innerType);
	return call;
}

// The routine a future runs on its value when the future is destroyed: the body
// is shared with the drop closures of the builtin pass (makeValueDropStmts in ../util).
function makeValueDropFn(t: Type, ctx: TransformContext, loc: SourceLocation): Node {
	const voidPtrType = createPtr(createPrimitive(TypeKind.Void));
	const futSym = mintSym(ctx, SymbolKind.Parameter, "fut", voidPtrType);
	const fnExpr = createNode(NodeKind.FunctionExpr, {
		funcExprParams: ["fut"],
		funcExprParamTypes: ["Ptr<void>"],
		funcExprBody: makeBlock(makeValueDropStmts(t, futSym, ctx, loc), loc),
		funcExprFlags: "",
		funcExprReturnType: "void",
		funcExprDefaults: [] as Node[],
	}, syntheticToken(loc));
	fnExpr.nodeType = createClosureType([voidPtrType], ["fut"], voidType());
	fnExpr.paramSyms = [futSym];
	return fnExpr;
}

// msFutureSetValueDrop($retFut, drop): the async function's future owns its value.
function makeOwnValueStmt(retFutSym: Symbol, retFutType: Type, fnReturnInner: Type | null, ctx: TransformContext, loc: SourceLocation): Node | null {
	if (!ownedInFuture(fnReturnInner, ctx.raiserBackend)) return null;
	const call = makeCall(compilerProcRef(ctx, "msFutureSetValueDrop", loc),
		[makeTypedIdentResolved(retFutSym, retFutType, loc), makeValueDropFn(fnReturnInner!, ctx, loc)], loc);
	const trace = makeValueTraceStmt(makeTypedIdentResolved(retFutSym, retFutType, loc), fnReturnInner, ctx, loc);
	return trace != null ? makeBlock([makeExprStmt(call, loc), trace], loc) : makeExprStmt(call, loc);
}

// ===== Core: Rewrite a was-async function body =====

function takeAssignedYieldTarget(stmts: Node[], varSym: Symbol, lifted: SymSet, ctx: TransformContext): Node | null {
	if (!isAssignedYieldTemp(varSym, ctx) || symSetContains(lifted, varSym) || stmts.length == 0 || stmts[0].kind != NodeKind.ExprStmt) return null;
	const e = (stmts[0].data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr) return null;
	const d = e.data as BinaryExprData;
	if (d.operator != "=" || d.right.kind != NodeKind.Identifier || d.right.resolvedSym != varSym) return null;
	stmts.splice(0, 1);
	return d.left;
}

// ===== Await case: inline stepper with state machine =====
// Reuses generatorLower's state-splitting algorithm but emits a stepper function
// instead of an iterator object. The stepper IS the state machine.

// Rewrite return stmts in the body for the state machine:
// return val → msFutureComplete($retFut, val); return;
// Build the msFutureCompleteT or msFutureCompleteVoid statement(s) for a return value.
// Returns an array of statements (usually 1, but 2 for arrays due to msSinkBoxStruct expansion).
function makeFutureCompleteStmts(valueExprIn: Node | null, isVoid: boolean, promiseType: Type, fnReturnInner: Type | null, loc: SourceLocation, retFutSym: Symbol, ctx: TransformContext): Node[] {
	const settledAfter: Node[] = [];
	let valueExpr = valueExprIn;
	if (isVoid || valueExpr == null) {
		if (valueExpr != null) settledAfter.push(makeExprStmt(valueExpr, loc));
		settledAfter.push(makeExprStmt(makeCall(
			compilerProcRef(ctx, "msFutureCompleteVoid", loc),
			[makeTypedIdentResolved(retFutSym, promiseType, loc)],
			loc,
		), loc));
		return settledAfter;
	}
	if (statementCanRaise(valueExpr)) {
		const valueSym = mintSym(ctx, SymbolKind.Variable, retFutSym.name + "_v", fnReturnInner!);
		if (valueExpr.kind == NodeKind.CallExpr) setFlag(valueSym, SymbolFlag.HoistedCall);
		const valueDecl = makeVarDecl(valueSym.name, valueExpr, DeclKind.Const, loc);
		valueDecl.nodeType = fnReturnInner;
		valueDecl.resolvedSym = valueSym;
		settledAfter.push(valueDecl);
		valueExpr = makeTypedIdentResolved(valueSym, fnReturnInner, loc);
	}
	return [...settledAfter, ...completeWithValue(valueExpr, promiseType, fnReturnInner, loc, retFutSym, ctx)];
}

function completeWithValue(valueExpr: Node, promiseType: Type, fnReturnInner: Type | null, loc: SourceLocation, retFutSym: Symbol, ctx: TransformContext): Node[] {
	// Boxed types: msSinkBoxStruct is a multi-statement codegen expansion (can't
	// nest in another call), so box via a separate VarDecl then complete with the
	// void* pointer. Codegen reads sizeof(T) from the box arg's nodeType.
	if (boxedInFuture(fnReturnInner, ctx.raiserBackend)) {
		const voidPtrType = createPtr(createPrimitive(TypeKind.Void));
		const boxCall = makeCall(compilerProcRef(ctx, "msSinkBoxStruct", loc), [valueExpr], loc);
		boxCall.nodeType = voidPtrType;
		const boxSym = mintSym(ctx, SymbolKind.Variable, retFutSym.name + "_b", voidPtrType);
		const boxDecl = makeVarDecl(boxSym.name, boxCall, DeclKind.Const, loc);
		boxDecl.nodeType = voidPtrType;  // variable holds void* (the boxed pointer)
		boxDecl.resolvedSym = boxSym;
		const completeStmt = makeExprStmt(makeCall(
			compilerProcRef(ctx, "msFutureComplete", loc),
			[makeTypedIdentResolved(retFutSym, promiseType, loc), makeTypedIdentResolved(boxSym, voidPtrType, loc)],
			loc,
		), loc);
		return [boxDecl, completeStmt];
	}
	return [makeExprStmt(makeCall(
		compilerProcRef(ctx, "msFutureCompleteT", loc),
		[makeTypedIdentResolved(retFutSym, promiseType, loc), valueExpr],
		loc,
	), loc)];
}

export function promisePendingAlloc(node: Node, raiser: boolean, ctx: TransformContext): Node {
	return makeRetFutAlloc(awaitedType(node.nodeType), raiser, node.location, ctx);
}

function futurePending(futSym: Symbol, promiseType: Type, loc: SourceLocation, ctx: TransformContext): Node {
	const pending = makeUnary("!", makeCall(compilerProcRef(ctx, "msFutureFinished", loc), [makeTypedIdentResolved(futSym, promiseType, loc)], loc), loc);
	pending.nodeType = booleanType();
	return pending;
}

export function promiseSettleStmts(call: Node, ctx: TransformContext): Node {
	const cd = call.data as CallExprData;
	const loc = call.location;
	const promise = cd.arguments[0];
	const promiseType = promise.nodeType!;
	const inner = awaitedType(promiseType);
	const isVoid = inner == null || inner.kind == TypeKind.Void || cd.arguments.length < 2;
	const futSym = mintSym(ctx, SymbolKind.Variable, "$settled", promiseType);
	const futDecl = makeVarDecl(futSym.name, promise, DeclKind.Const, loc);
	futDecl.nodeType = promiseType;
	futDecl.resolvedSym = futSym;
	const value = isVoid ? null : cd.arguments[1];
	const complete = makeBlock(ownedCompletion(futSym, inner, value, promiseType, loc, ctx), loc);
	return makeBlock([futDecl, makeIf(futurePending(futSym, promiseType, loc, ctx), complete, null, loc)], loc);
}

// The statements that complete `fut` with `written` by the writer contract an async
// function's return uses: the future owns the value it is completed with, so each
// reader that is not the last copies it.
export function ownedCompletion(futSym: Symbol, held: Type | null, written: Node | null, promiseType: Type, loc: SourceLocation, ctx: TransformContext): Node[] {
	const isVoid = held == null || held.kind == TypeKind.Void || written == null;
	const out: Node[] = [];
	if (!isVoid && ownedInFuture(held, ctx.raiserBackend)) {
		out.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msFutureOwnResult", loc), [makeTypedIdentResolved(futSym, promiseType, loc), makeFutureDropClosure(held, ctx, loc)], loc), loc));
		const trace = makeValueTraceStmt(makeTypedIdentResolved(futSym, promiseType, loc), held, ctx, loc);
		if (trace != null) out.push(trace);
	}
	for (const s of makeFutureCompleteStmts(written, isVoid, promiseType, held, loc, futSym, ctx)) out.push(s);
	return out;
}

export function promiseFailStmts(call: Node, ctx: TransformContext): Node {
	const cd = call.data as CallExprData;
	const loc = call.location;
	const promiseType = cd.arguments[0].nodeType!;
	const futSym = mintSym(ctx, SymbolKind.Variable, "$failed", promiseType);
	const futDecl = makeVarDecl(futSym.name, cd.arguments[0], DeclKind.Const, loc);
	futDecl.nodeType = promiseType;
	futDecl.resolvedSym = futSym;
	const reason = cd.arguments[1];
	const pending = futurePending(futSym, promiseType, loc, ctx);
	const owned = makeExprStmt(makeCall(compilerProcRef(ctx, "msIncref", loc), [reason], loc), loc);
	const fail = makeExprStmt(makeCall(compilerProcRef(ctx, "msFutureFail", loc), [makeTypedIdentResolved(futSym, promiseType, loc), reason], loc), loc);
	return makeBlock([futDecl, makeIf(pending, makeBlock([owned, fail], loc), null, loc)], loc);
}

// pendingFinallies: outer→inner finally bodies of every SPLIT try the return
// sits inside (finallyPath port — see splitTryFinally in generatorLower). The
// try's C-level finally disappears when it is split into states, so the return
// block must run them itself, innermost-first, BEFORE the completion. A
// yield-free try keeps its C-level finally (it is never split) and contributes
// nothing here. Returns an empty list when no split try encloses the return.
function finalliesBeforeReturn(pending: Node[][]): Node[] {
	const out: Node[] = [];
	let i = pending.length - 1;
	while (i >= 0) {
		for (const s of pending[i]) out.push(s);
		i = i - 1;
	}
	return out;
}

// ULTRALOCK V3/V6: a routine releases its own locals before its result becomes visible to the
// receiver. A suspending routine's locals live in its frame, so each completion point carries a
// marker that `fillReleaseMarkers` turns into the scope exit the split moved there.
function releaseMarker(releaseSym: Symbol, loc: SourceLocation): Node {
	return makeExprStmt(makeTypedIdentResolved(releaseSym, null, loc), loc);
}

function isReleaseMarker(n: Node, releaseSym: Symbol): boolean {
	if (n.kind != NodeKind.ExprStmt) return false;
	const e = (n.data as ExprStmtData).expr;
	return e.kind == NodeKind.Identifier && e.resolvedSym == releaseSym;
}

// A moved argument an actor method keeps is released with the frame's locals, before the reply is
// disowned: a count dropped after the disown roots a cell of the reply on the actor again.
function releaseKeptParam(sym: Symbol, loc: SourceLocation, ctx: TransformContext): Node {
	const releaseFn = canFormAcycle(sym.symbolType, ctx.cycles) ? "msDecrefCyclic" : "msDecref";
	return makeExprStmt(makeCall(compilerProcRef(ctx, releaseFn, loc), [makeTypedIdentResolved(sym, sym.symbolType, loc)], loc), loc);
}

function releaseStructInPlace(sym: Symbol, loc: SourceLocation): Node {
	const zero = makeDefaultValue(sym.symbolType, loc);
	zero.nodeType = sym.symbolType;
	return makeExprStmt(makeAssign(makeTypedIdentResolved(sym, sym.symbolType, loc), zero, loc), loc);
}

function releaseFrameLocals(owned: Symbol[], kept: Symbol[], loc: SourceLocation, ctx: TransformContext): Node {
	const stmts: Node[] = [];
	for (const sym of kept) stmts.push(releaseKeptParam(sym, loc, ctx));
	for (const sym of owned) {
		if (isStructType(sym.symbolType)) {
			stmts.push(releaseStructInPlace(sym, loc));
			continue;
		}
		const heldSym = mintSym(ctx, SymbolKind.Variable, "$release", null);
		setFlag(heldSym, SymbolFlag.SinkTemp);
		const taken = makeVarDecl(heldSym.name, makeMoveExpr(makeTypedIdentResolved(sym, sym.symbolType, loc), loc), DeclKind.Const, loc);
		taken.resolvedSym = heldSym;
		stmts.push(taken);
	}
	const release = makeBlock(stmts, loc);
	release.flags = release.flags.incl(NodeFlag.CannotRaise);
	return release;
}

function fillReleaseMarkers(node: Node, releaseSym: Symbol, owned: Symbol[], kept: Symbol[], ctx: TransformContext): Node {
	if (node == null || isFuncBoundary(node)) return node;
	if (isReleaseMarker(node, releaseSym)) return releaseFrameLocals(owned, kept, node.location, ctx);
	mapChildren(node, (child: Node): Node => fillReleaseMarkers(child, releaseSym, owned, kept, ctx));
	return node;
}

// ULTRALOCK V3: an actor reply is disowned (its cells leave the sender's cycle roots) before the
// future is completed, and after every count the routine drops, its scopes' temporaries included.
// As a routine's result is handed out after its scopes' destroys, the reply leaves the state through
// the stepper's exit, `{ const tmp = value; disown(tmp); return tmp }` becoming `reply = tmp; break`,
// and the stepper releases its frame, disowns and completes after that exit.
interface ReplyHandOut {
	reply: Symbol | null;
	exit: Symbol | null;
}

function handOutAfterScopes(block: Node, releaseSym: Symbol | null, handOut: ReplyHandOut, finallies: Node[], fnReturnInner: Type | null, ctx: TransformContext): boolean {
	if (releaseSym == null) return false;
	const stmts = (block.data as BlockStmtData).statements;
	const n = stmts.length;
	if (n < 3 || stmts[n - 1].kind != NodeKind.ReturnStmt || stmts[n - 2].kind != NodeKind.ExprStmt) return false;
	const call = (stmts[n - 2].data as ExprStmtData).expr;
	if (call.kind != NodeKind.CallExpr) return false;
	const callee = (call.data as CallExprData).callee.resolvedSym;
	if (callee == null || !disownProcs().some((name: string): boolean => callee == compilerProc(ctx.checkerCtx, name))) return false;
	const loc = block.location;
	if (handOut.reply == null) {
		handOut.reply = freshOwnedSym(ctx, "reply", fnReturnInner);
		handOut.exit = freshOwnedSym(ctx, "replied", null);
	}
	const held = makeExprStmt(makeAssign(makeIdentResolved(handOut.reply!, loc), (stmts[n - 1].data as ReturnStmtData).argument!, loc), loc);
	const leave = makeBreak(loc);
	(leave.data as { breakLabel: string }).breakLabel = handOut.exit!.name;
	stmts.splice(n - 2, 2);
	stmts.push(held);
	for (const fs of finallies) stmts.push(cloneNodeKeepSem(fs));
	stmts.push(leave);
	return true;
}

// An atomic release after the disown roots nothing on this executor: a shared cell has no root
// entry, so only another finally can put a count back under the reply's cells.
function finalliesRootNothing(finallies: Node[], ctx: TransformContext): boolean {
	for (const fs of finallies) {
		if (fs.kind != NodeKind.ExprStmt) return false;
		const call = (fs.data as ExprStmtData).expr;
		if (call.kind != NodeKind.CallExpr || (call.data as CallExprData).callee.resolvedSym != compilerProc(ctx.checkerCtx, "msAtomicDecref")) return false;
	}
	return true;
}

function rewriteAsyncReturns(stmts: Node[], promiseType: Type, fnReturnInner: Type | null, loc: SourceLocation, retFutSym: Symbol, pendingFinallies: Node[][], stateSym: Symbol, releaseSym: Symbol, completing: Symbol[], handOut: ReplyHandOut, ctx: TransformContext): void {
	for (let i = 0; i < stmts.length; i += 1) {
		stmts[i] = rewriteAsyncReturn(stmts[i], promiseType, fnReturnInner, loc, retFutSym, pendingFinallies, stateSym, releaseSym, completing, handOut, ctx);
	}
}

function buildsFreshValue(e: Node): boolean {
	return e.kind == NodeKind.CallExpr || e.kind == NodeKind.NewExpr || e.kind == NodeKind.ObjectLiteral || e.kind == NodeKind.ArrayLiteral;
}

function rewriteAsyncReturn(node: Node, promiseType: Type, fnReturnInner: Type | null, loc: SourceLocation, retFutSym: Symbol, pendingFinallies: Node[][], stateSym: Symbol, releaseSym: Symbol | null, completing: Symbol[], handOut: ReplyHandOut, ctx: TransformContext): Node {
	if (node == null || isFuncBoundary(node)) return node;
	if (node.kind == NodeKind.BlockStmt && finalliesRootNothing(finalliesBeforeReturn(pendingFinallies), ctx) && handOutAfterScopes(node, releaseSym, handOut, finalliesBeforeReturn(pendingFinallies), fnReturnInner, ctx)) return node;
	if (node.kind == NodeKind.ReturnStmt) {
		const rd = node.data as ReturnStmtData;
		const isVoidReturn = fnReturnInner == null || fnReturnInner.kind == TypeKind.Void;
		const finallies = finalliesBeforeReturn(pendingFinallies);
		const blockStmts: Node[] = [];
		let argument = rd.argument;
		const boxesBeforeRelease = argument != null && !isVoidReturn && finallies.length == 0 && boxedInFuture(fnReturnInner, ctx.raiserBackend);
		if (argument != null && !boxesBeforeRelease && (releaseSym != null || finallies.length > 0)) {
			if (isVoidReturn) {
				blockStmts.push(makeExprStmt(argument, loc));
				argument = null;
			} else {
				const valueSym = mintSym(ctx, SymbolKind.Variable, retFutSym.name + "_r", fnReturnInner!);
				const valueDecl = makeVarDecl(valueSym.name, argument, DeclKind.Const, loc);
				valueDecl.nodeType = fnReturnInner;
				valueDecl.resolvedSym = valueSym;
				if (buildsFreshValue(argument)) setFlag(valueSym, SymbolFlag.HoistedCall);
				blockStmts.push(valueDecl);
				completing.push(valueSym);
				argument = makeTypedIdentResolved(valueSym, fnReturnInner, loc);
			}
		}
		const completeStmts = makeFutureCompleteStmts(argument, isVoidReturn, promiseType, fnReturnInner, loc, retFutSym, ctx);
		const settleFrom = boxesBeforeRelease ? completeStmts.length - 1 : 0;
		for (let i = 0; i < settleFrom; i += 1) blockStmts.push(completeStmts[i]);
		for (const fs of finallies) blockStmts.push(cloneNodeKeepSem(fs));
		const finished = makeStateAssign(-1, loc, stateSym);
		finished.flags = finished.flags.incl(NodeFlag.CannotRaise);
		blockStmts.push(finished);
		if (releaseSym != null) blockStmts.push(releaseMarker(releaseSym, loc));
		for (let i = settleFrom; i < completeStmts.length; i += 1) blockStmts.push(completeStmts[i]);
		blockStmts.push(makeReturn(makeNull(loc), loc));
		return makeBlock(blockStmts, loc);
	}
	if (node.kind == NodeKind.TryCatchStmt) {
		const td = node.data as TryCatchStmtData;
		td.finallyBody = rewriteAsyncReturn(td.finallyBody, promiseType, fnReturnInner, loc, retFutSym, pendingFinallies, stateSym, releaseSym, completing, handOut, ctx);
		let childPending: Node[][] = pendingFinallies;
		const hasFin = td.finallyBody != null && !isEmptyBlock(td.finallyBody);
		if (hasFin && containsYield(node)) {
			childPending = [];
			for (const p of pendingFinallies) childPending.push(p);
			childPending.push(extractBodyStmts(td.finallyBody));
		}
		td.tryBody = rewriteAsyncReturn(td.tryBody, promiseType, fnReturnInner, loc, retFutSym, childPending, stateSym, releaseSym, completing, handOut, ctx);
		td.catchBody = rewriteAsyncReturn(td.catchBody, promiseType, fnReturnInner, loc, retFutSym, childPending, stateSym, releaseSym, completing, handOut, ctx);
		return node;
	}
	mapChildren(node, (child: Node): Node => rewriteAsyncReturn(child, promiseType, fnReturnInner, loc, retFutSym, pendingFinallies, stateSym, releaseSym, completing, handOut, ctx));
	return node;
}

// Extract yield argument from nested stmts. Generator lower may place the yield return
// (return { value: future, done: false }) inside if/while blocks, not at the top level.
// This walks recursively to find and extract it, returning the yield arg (future node).
// Also replaces the found return+stateAssign with empty stmts to prevent duplicate emission.
function extractYieldArgDeep(stmts: Node[]): Node {
	return locateYieldArg(stmts, true);
}

// The yield argument a state hands to the dispatcher; `remove` also deletes its
// return and the state assign before it.
function locateYieldArg(stmts: Node[], remove: boolean): Node {
	for (let i = stmts.length - 1; i >= 0; i -= 1) {
		const s = stmts[i];
		if (s.kind == NodeKind.ReturnStmt) {
			const rd = s.data as ReturnStmtData;
			if (rd.argument != null && rd.argument.kind == NodeKind.ObjectLiteral) {
				const od = rd.argument.data as { properties: Node[], keys: string[] };
				if (od.properties.length > 0) {
					const yieldArg = od.properties[0];
					// Remove return + preceding state assign
					if (remove && i > 0) { stmts.splice(i - 1, 2); }
					else if (remove) { stmts.splice(i, 1); }
					return yieldArg;
				}
			}
		}
		// Recurse into blocks
		if (s.kind == NodeKind.BlockStmt) {
			const bd = s.data as BlockStmtData;
			const found = locateYieldArg(bd.statements, remove);
			if (found != null) return found;
		}
		if (s.kind == NodeKind.IfStmt) {
			const id = s.data as IfStmtData;
			if (id.consequent != null && id.consequent.kind == NodeKind.BlockStmt) {
				const found = locateYieldArg((id.consequent.data as BlockStmtData).statements, remove);
				if (found != null) return found;
			}
			if (id.alternate != null && id.alternate.kind == NodeKind.BlockStmt) {
				const found = locateYieldArg((id.alternate.data as BlockStmtData).statements, remove);
				if (found != null) return found;
			}
		}
	}
	return null as unknown as Node;
}

// Build the async stepper dispatch: instead of generatorLower's iterator result pattern,
// emit msFutureAddCallback at yield points and msFutureComplete at return points.
interface YieldFuture { state: number; sym: Symbol; park: Symbol; }

function yieldFuture(yfs: YieldFuture[], state: number): YieldFuture {
	for (const yf of yfs) {
		if (yf.state == state) return yf;
	}
	throw new Error(`internal: async state ${state} resumes from a yield that holds no future`);
}

function yieldFutureSym(yfs: YieldFuture[], state: number): Symbol {
	return yieldFuture(yfs, state).sym;
}

// The yielded operand is bound to a parked handle first: the frame suspends on it, so
// the analyzer keeps an actor CALL's plain-ref arguments as borrows, as for a sync await.
function storeYieldedFuture(yfs: YieldFuture[], state: number, yfType: Type, yieldArg: Node, loc: SourceLocation): Node[] {
	const yf = yieldFuture(yfs, state);
	const decl = makeVarDecl(yf.park.name, yieldArg, DeclKind.Const, loc);
	decl.resolvedSym = yf.park;
	decl.nodeType = yfType;
	const assign = makeAssign(makeTypedIdentResolved(yf.sym, yfType, loc), makeTypedIdentResolved(yf.park, yfType, loc), loc);
	return [decl, makeExprStmt(assign, loc)];
}

function buildAsyncStateDispatch(sc: StateCollector, yfs: YieldFuture[], lifted: SymSet, promiseType: Type, closureType: Type, loc: SourceLocation, ctx: TransformContext): Node {
	// Default (terminal) state: return null (stepper done)
	let current: Node = makeBlock([makeReturn(makeNull(loc), loc)], loc);

	// Which yields are their future's only reader (states are built last to
	// first, so a resume state is built before the yield it resumes from).
	const soleRead: boolean[] = [];
	for (const item of sc.items) {
		soleRead.push(item.isYield && isSoleFutureRead(locateYieldArg(item.stmts, false)));
	}

	// Build if-else chain from last state to first
	for (let i = sc.items.length - 1; i >= 0; i -= 1) {
		const state = sc.items[i];
		const stateStmts: Node[] = [];

		// If previous state was a yield with a variable, emit unbox+assign at state entry.
		// This runs for BOTH yield and non-yield states (a state can resume from a previous
		// yield AND itself yield — e.g., `const num = await f(); const msg = await g();`).
		// Find the ACTUAL yield predecessor: the state whose nextState === i.
		// Can't use i-1 because splitIf creates parallel branches.
		let prevIdx = -1;
		let voidPrevIdx = -1;
		let pi = 0;
		while (pi < sc.items.length) {
			if (sc.items[pi].isYield && sc.items[pi].nextState == i) {
				if (sc.items[pi].yieldVarSym != null) prevIdx = pi;
				else voidPrevIdx = pi;
			}
			pi = pi + 1;
		}
		if (prevIdx < 0 && voidPrevIdx >= 0) {
			// Void await resume: no value to read, but the awaited future may have
			// failed — re-raise its error (reference: read() of Future[void] still
			// raises). The per-call check appends the goto to the catch.
			const yfSym = yieldFutureSym(yfs, voidPrevIdx);
			const yfType = promiseTypeFor(sc.items[voidPrevIdx].yieldVarType);
			const checkCall = makeCall(compilerProcRef(ctx, "msFutureCheckErr", loc), [makeTypedIdentResolved(yfSym, yfType, loc)], loc);
			stateStmts.push(makeExprStmt(checkCall, loc));
		}
		if (prevIdx >= 0) {
			const prevYfSym = yieldFutureSym(yfs, prevIdx);
			const varSym = sc.items[prevIdx].yieldVarSym!;
			let varType = sc.items[prevIdx].yieldVarType;
			// Defensive: if yieldVarType is still a Promise wrapper, extract inner type
			if (varType != null && isAwaitable(varType)) varType = awaitedType(varType);
			const prevYfType = promiseTypeFor(varType);
			const readFn = typedFutureReadFn(varType);
			let readExpr: Node | null = null;
			if (readFn != "") {
				readExpr = makeCall(compilerProcRef(ctx, readFn, loc), [makeTypedIdentResolved(prevYfSym, prevYfType, loc)], loc);
				readExpr.nodeType = varType;
			} else {
				// Boxed types (struct/tuple/GI/array) — read the void* then copy out via
				// msUnboxStruct. String never reaches here (typedFutureReadFn handles it).
				const takes = soleRead[prevIdx];
				if (takes) stateStmts.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msFutureCheckErr", loc), [makeTypedIdentResolved(prevYfSym, prevYfType, loc)], loc), loc));
				const rawRead = makeCall(compilerProcRef(ctx, takes ? "msFutureTakeRaw" : "msFutureRead", loc), [makeTypedIdentResolved(prevYfSym, prevYfType, loc)], loc);
				if (boxedInFuture(varType, ctx.raiserBackend)) {
					readExpr = makeCall(compilerProcRef(ctx, "msUnboxStruct", loc), [rawRead], loc);
					readExpr.nodeType = varType;
				} else {
					readExpr = rawRead;
					if (ctx.raiserBackend) rawRead.nodeType = varType;
				}
			}
			const assignedTarget = takeAssignedYieldTarget(state.stmts, varSym, lifted, ctx);
			const written = assignedTarget ?? makeTypedIdentResolved(varSym, varType, loc);
			if (assignedTarget == null && !symSetContains(lifted, varSym)) {
				const resumeDecl = makeVarDecl(varSym.name, makeDefaultValue(varType!, loc), DeclKind.Let, loc);
				resumeDecl.nodeType = varType;
				resumeDecl.resolvedSym = varSym;
				takeOverDecl(ctx, resumeDecl, varSym);
				stateStmts.push(resumeDecl);
			}
			const takeStmt = makeExprStmt(makeAssign(written, readExpr, loc), loc);
			if (soleRead[prevIdx] || !ownedInFuture(varType, ctx.raiserBackend)) {
				stateStmts.push(takeStmt);
			} else {
				const copyRead = makeFutureCopyRead(makeTypedIdentResolved(prevYfSym, prevYfType, loc), varType!, ctx.raiserBackend, loc, ctx);
				const copyStmt = makeExprStmt(makeAssign(cloneNodeKeepSem(written), copyRead, loc), loc);
				const owns = makeOwnsValueCheck(makeTypedIdentResolved(prevYfSym, prevYfType, loc), loc, ctx);
				stateStmts.push(makeIf(owns, makeBlock([copyStmt], loc), makeBlock([takeStmt], loc), loc));
			}
		}

		if (state.isYield) {
			// This state yields a future. The generator lower produces:
			//   [...stmts, $state=next, return {value: yieldArg, done: false}]
			// We replace with the stepper pattern:
			//   [...stmts, $yf_N = yieldArg, $state=next, return $yf_N]
			//
			// The yield return may be at the top level OR nested inside if/while blocks
			// (from splitIf/splitWhile). We handle both cases.
			let copyEnd = state.stmts.length;
			let yieldArg: Node = makeNull(loc);
			let foundTopLevel = false;

			// Try top-level pattern first (most common: last 2 stmts)
			if (copyEnd >= 2) {
				const returnStmt = state.stmts[copyEnd - 1];
				if (returnStmt.kind == NodeKind.ReturnStmt) {
					const rd = returnStmt.data as ReturnStmtData;
					if (rd.argument != null && rd.argument.kind == NodeKind.ObjectLiteral) {
						const od = rd.argument.data as { properties: Node[], keys: string[] };
						if (od.properties.length > 0) {
							yieldArg = od.properties[0];
							foundTopLevel = true;
						}
					}
				}
			}

			if (foundTopLevel) {
				// Top-level: copy all except last 2
				for (let j = 0; j < copyEnd - 2; j += 1) {
					stateStmts.push(state.stmts[j]);
				}

				// Save yielded future to a hoisted local (typed: Promise<T> from yield variable)
				const yfSym = yieldFutureSym(yfs, i);
				const yfType = promiseTypeFor(state.yieldVarType);
				for (const st of storeYieldedFuture(yfs, i, yfType, yieldArg, loc)) stateStmts.push(st);

				// Set next state (reuse the state assign from splitStmts)
				stateStmts.push(state.stmts[copyEnd - 2]); // $state = nextState

				// Return the yielded future to msAsyncCb, finished or not: it registers a
				// callback, and a finished future's callback runs at the next turn of the
				// owner's callback queue (PARALOCK Amendment P).
				stateStmts.push(makeReturn(makeTypedIdentResolved(yfSym, yfType, loc), loc));
			} else {
				// Nested yield: yield return is inside an if/while block (from splitIf/splitWhile).
				// Extract it recursively and replace with stepper pattern.
				const deepArg = extractYieldArgDeep(state.stmts);
				if (deepArg != null) {
					yieldArg = deepArg;
					// Copy remaining stmts (extractYieldArgDeep removed the yield return)
					for (const s of state.stmts) { stateStmts.push(s); }
					// Append stepper pattern
					const yfSym = yieldFutureSym(yfs, i);
					const yfType = promiseTypeFor(state.yieldVarType);
					for (const st of storeYieldedFuture(yfs, i, yfType, yieldArg, loc)) stateStmts.push(st);
					stateStmts.push(makeExprStmt(makeAssign(makeTypedIdentResolved(sc.stateSym, null, loc), makeNumber(state.nextState, loc), loc), loc));
					stateStmts.push(makeReturn(makeTypedIdentResolved(yfSym, yfType, loc), loc));
				} else {
					// Truly unexpected — copy all stmts unchanged
					for (const s of state.stmts) { stateStmts.push(s); }
				}
			}
		} else {
			// Non-yield state: copy stmts directly (unbox+assign already emitted above)
			for (const s of state.stmts) { stateStmts.push(s); }
		}

		const cond = makeBinary(
			makeTypedIdentResolved(sc.stateSym, numberType(), loc), "===",
			makeNumber(state.index, loc), loc,
		);
		const body = makeBlock(stateStmts, loc);
		current = makeIf(cond, body, current, loc);
	}
	return current;
}

function rewriteAwaitAsyncBody(body: Node, fnReturnInner: Type | null, keptParams: Symbol[], ctx: TransformContext, handedBack: Node | null = null): Node {
	if (body == null) return body;
	if (body.kind != NodeKind.BlockStmt) return body;

	const loc = body.location;
	ctx.asyncBridgeNames += 1;
	const retFutName = "$retFut" + ctx.asyncBridgeNames;
	// retFutType: actual typed Promise for $retFut (Promise<number> → msFuture_double*)
	const retFutType = promiseTypeFor(fnReturnInner);
	const retFutSym = mintSym(ctx, SymbolKind.Variable, retFutName, retFutType);
	const promiseVoidType = createPromise(voidType());
	const stepperRetType = createClosureType([], [], ctx.raiserBackend ? createPromise(voidType()) : createPtr(voidType()));  // returns void* (msFutureBase* or NULL)
	const closureType = stepperRetType;

	refuseUnliftedClosure(body, ctx);
	spillAssignedYields(body, ctx);
	holdClosureEnv(body, ctx);
	// 1. Extract body statements
	const bodyStmts = extractBodyStmts(body);

	// 1b. Collect variable types BEFORE rewriting (types are lost after transforms)
	const varTypes: VarTypeInfo[] = [];
	collectVarTypes(body, varTypes);

	// 2. Collect the locals for hoisting
	const locals = createSymSet();
	collectStateLocals(body, ctx, locals);
	const lifetimeLifted = localsOutlivingSuspension(body, locals, ctx);

	const releaseSym = mintSym(ctx, SymbolKind.Variable, "$frameRelease", voidType());
	const stateSym = mintSym(ctx, SymbolKind.Variable, "$state", numberType());
	setFlag(stateSym, SymbolFlag.Mutable);
	setFlag(stateSym, SymbolFlag.StateMachine);

	// 3. Rewrite returns: return val → msFutureComplete($retFut, val); return null;
	const completing: Symbol[] = [];
	const handOut: ReplyHandOut = { reply: null, exit: null };
	rewriteAsyncReturns(bodyStmts, retFutType, fnReturnInner, loc, retFutSym, [], stateSym, releaseSym, completing, handOut, ctx);
	for (const stmt of bodyStmts) {
		collectStateLocals(stmt, ctx, locals);
		collectVarTypes(stmt, varTypes);
	}

	// 3b. Implicit void completion at body end
	bodyStmts.push(releaseMarker(releaseSym, loc));
	bodyStmts.push(makeExprStmt(makeCall(
		compilerProcRef(ctx, "msFutureCompleteVoid", loc),
		[makeTypedIdentResolved(retFutSym, retFutType, loc)],
		loc,
	), loc));
	bodyStmts.push(makeReturn(makeNull(loc), loc));

	// 4. Split at yield points (reuse generatorLower's algorithm)
	const curExcSym = mintSym(ctx, SymbolKind.Variable, "$curExc", null);
	setFlag(curExcSym, SymbolFlag.Mutable);
	const sc: StateCollector = { items: [], loopStack: [], excType: stdErrorType(ctx), finallyStack: [], landings: [], stateSym, curExcSym, ctx };
	const initState = allocState(sc);
	const doneState = -1;
	splitStmts(bodyStmts, sc, initState, doneState, loc, null as unknown as Type);

	// 5. Patch yieldVarType from collected varTypes (nodeType may be cleared by transforms)
	for (let si = 0; si < sc.items.length; si += 1) {
		if (sc.items[si].isYield && sc.items[si].yieldVarSym != null) {
			const collected = findVarType(varTypes, sc.items[si].yieldVarSym!);
			if (collected != null) {
				// Collected type may be Promise<T> from async call return type — extract T
				sc.items[si].yieldVarType = isAwaitable(collected) ? awaitedType(collected) : collected;
			}
		}
	}

	// 6. Convert the declarations of the locals that outlive a state to assignments
	const spanning = localsSpanningStates(sc, locals, true);
	for (const sym of lifetimeLifted.items) symSetAdd(spanning, sym);
	const lifted = spanning;
	// Also add yielded-future locals ($yf0, $yf1, ...) to the hoisted set
	// with typed future types (Promise<T> from the yield variable type)
	const yfs: YieldFuture[] = [];
	for (let si = 0; si < sc.items.length; si += 1) {
		convertDeclsToAssigns(sc.items[si].stmts, lifted, loc);
		if (sc.items[si].isYield) {
			const yfName = "$yf" + si;
			// Set $yf type to Promise<T> where T = yield variable type
			const yfVarType = sc.items[si].yieldVarType;
			const yfFutType = promiseTypeFor(yfVarType);
			const yfSym = mintSym(ctx, SymbolKind.Variable, yfName, yfFutType);
			symSetAdd(lifted, yfSym);
			const park = mintSym(ctx, SymbolKind.Variable, "$fut" + si, yfFutType);
			setFlag(park, SymbolFlag.AwaitHandle);
			yfs.push({ state: si, sym: yfSym, park });
			varTypes.push({ varType: yfFutType, varSym: yfSym });
		}
	}

	const owned: Symbol[] = [];
	for (const sym of lifted.items) {
		if (outlivesSuspension(sym.symbolType) && !yfs.some((y: YieldFuture): boolean => y.sym == sym) && !completing.includes(sym)) owned.push(sym);
	}
	for (const st of sc.items) {
		for (let i = 0; i < st.stmts.length; i += 1) st.stmts[i] = fillReleaseMarkers(st.stmts[i], releaseSym, owned, keptParams, ctx);
	}

	// 6. Build async state dispatch (stepper pattern instead of iterator pattern)
	const dispatch = buildAsyncStateDispatch(sc, yfs, lifted, promiseVoidType, closureType, loc, ctx);

	// 6b. Inner exceptionTable routing (closureiters tầng 1): route a raised state
	// to its landing; the terminal re-raises `$curExc` out to the outer
	// fail-catch below (asyncmacro tầng 2). Mirrors transformGeneratorFn.
	const hasExc = hasExcLanding(sc);
	const dispatchBody = wrapExcRouting(dispatch, sc, ctx, loc);

	// 7. Wrap in while(true) + try/catch
	const loop = makeWhile(makeBool(true, loc), dispatchBody, loc);
	const tryBody = makeBlock([loop], loc);
	const excSym = makeCatchSym(ctx, "$e");
	const failCall = makeExprStmt(
		makeCall(
			compilerProcRef(ctx, "msFutureFail", loc),
			[makeTypedIdentResolved(retFutSym, retFutType, loc), makeTypedIdentResolved(excSym, null, loc)],
			loc,
		),
		loc,
	);
	const catchBody = makeBlock([releaseMarker(releaseSym, loc), failCall, makeReturn(makeNull(loc), loc)], loc);
	fillReleaseMarkers(catchBody, releaseSym, owned, keptParams, ctx);
	const tryCatch = makeTryCatch(tryBody, excSym, catchBody, makeBlock([], loc), loc);

	// 8. Build stepper as FunctionExpr
	const stepperBody = makeBlock(handOut.reply != null ? replyAfterExit(tryCatch, handOut, retFutType, fnReturnInner, retFutSym, stateSym, releaseSym, owned, keptParams, completing, ctx, loc) : [tryCatch, makeReturn(makeNull(loc), loc)], loc);
	const stepperFnExpr = createNode(NodeKind.FunctionExpr, {
		funcExprParams: [],
		funcExprParamTypes: [],
		funcExprBody: stepperBody,
		funcExprFlags: "",
		funcExprReturnType: "void*",  // returns msFuture* (next future) or NULL (done)
		funcExprDefaults: [] as Node[],
	}, syntheticToken(loc));
	stepperFnExpr.nodeType = closureType;
	stepperFnExpr.paramSyms = [];

	// 9. Build outer function body
	const outerStmts: Node[] = [];

	// const $retFut = msFutureCreate[Inline]();
	// Primitives use the generic 16-byte slot. Struct/tuple/generic-instance types
	// larger than 16 bytes need typed-sized allocation via msFutureCreateInline.
	const retFutInit = makeRetFutAlloc(fnReturnInner, ctx.raiserBackend, loc, ctx);
	if (!isStructLikeType(fnReturnInner)) retFutInit.nodeType = retFutType;
	const retFutDecl = makeVarDecl(retFutName, retFutInit, DeclKind.Const, loc);
	retFutDecl.nodeType = retFutType;
	retFutDecl.resolvedSym = retFutSym;
	outerStmts.push(retFutDecl);
	const ownValue = makeOwnValueStmt(retFutSym, retFutType, fnReturnInner, ctx, loc);
	if (ownValue != null) outerStmts.push(ownValue);

	// let $state = 0;
	const stateDecl = makeVarDecl("$state", makeNumber(0, loc), DeclKind.Let, loc);
	stateDecl.nodeType = numberType();
	stateDecl.resolvedSym = stateSym;
	outerStmts.push(stateDecl);

	// Env-carried current exception (reference :curExc) — buildExcRouting stores
	// the caught exception here so a catch state can bind its variable across the
	// await→raise→catch boundary.
	if (hasExc) outerStmts.push(makeCurExcDecl(sc, loc));

	// Hoisted locals: let a; let b; let $yf0; let $yf1; ...
	// Set nodeType from original declarations so lambda lifting creates typed env fields.
	for (const sym of lifted.items) {
		const origType = findVarType(varTypes, sym);
		const defaultInit = (origType != null) ? makeDefaultValue(origType, loc) : makeNull(loc);
		const localDecl = makeVarDecl(sym.name, defaultInit, DeclKind.Let, loc);
		if (origType != null) {
			localDecl.nodeType = origType;
		}
		localDecl.resolvedSym = sym;
		takeOverDecl(ctx, localDecl, sym);
		outerStmts.push(localDecl);
	}

	// const $stepper = function() { ... };
	// No self-reference needed — msAsyncCb handles re-registration externally.
	const stepperSym = mintSym(ctx, SymbolKind.Variable, "$stepper", closureType);
	const stepperDecl = makeVarDecl("$stepper", stepperFnExpr, DeclKind.Const, loc);
	stepperDecl.nodeType = closureType;
	stepperDecl.resolvedSym = stepperSym;
	outerStmts.push(stepperDecl);


	// msAsyncStart($retFut, $stepper) — createCb pattern: C callback drives the stepper
	const kickoffCall = makeCall(
		compilerProcRef(ctx, "msAsyncStart", loc),
		[makeTypedIdentResolved(retFutSym, retFutType, loc), makeTypedIdentResolved(stepperSym, closureType, loc)],
		loc,
	);
	outerStmts.push(makeExprStmt(kickoffCall, loc));

	// return $retFut; an async generator hands back its driver's iterator instead
	const returnFut = makeReturn(handedBack != null ? handedBack : makeTypedIdentResolved(retFutSym, retFutType, loc), loc);
	outerStmts.push(returnFut);

	return makeBlock(outerStmts, loc);
}


function replyAfterExit(tryCatch: Node, handOut: ReplyHandOut, retFutType: Type, fnReturnInner: Type | null, retFutSym: Symbol, stateSym: Symbol, releaseSym: Symbol, owned: Symbol[], keptParams: Symbol[], completing: Symbol[], ctx: TransformContext, loc: SourceLocation): Node[] {
	const reply = handOut.reply!;
	const decl = makeVarDecl(reply.name, null as unknown as Node, DeclKind.Let, loc);
	decl.nodeType = fnReturnInner;
	decl.resolvedSym = reply;
	const settle = rewriteAsyncReturn(makeReturn(makeIdentResolved(reply, loc), loc), retFutType, fnReturnInner, loc, retFutSym, [], stateSym, null, completing, handOut, ctx);
	const afterExit = makeBlock([releaseMarker(releaseSym, loc), disownStmt(makeIdentResolved(reply, loc), fnReturnInner, loc, ctx), settle], loc);
	fillReleaseMarkers(afterExit, releaseSym, owned, keptParams, ctx);
	return [decl, exitBlock(makeBlock([tryCatch], loc), handOut.exit!), afterExit];
}

// Recursively rewrite all ReturnStmt nodes to msFutureComplete + return $retFut.
// Stops at nested function boundaries (each function has its own return semantics).
function rewriteReturns(node: Node, promiseType: Type | null, fnReturnInner: Type | null, retFutSym: Symbol, ctx: TransformContext): void {
	if (node == null || isFuncBoundary(node)) return;
	if (node.kind == NodeKind.BlockStmt) {
		const d = node.data as BlockStmtData;
		const newStmts: Node[] = [];
		for (const stmt of d.statements) {
			if (stmt.kind == NodeKind.ReturnStmt) {
				for (const s of completeAndReturn(stmt, promiseType, fnReturnInner, retFutSym, ctx)) newStmts.push(s);
			} else {
				rewriteReturns(stmt, promiseType, fnReturnInner, retFutSym, ctx);
				newStmts.push(stmt);
			}
		}
		d.statements = newStmts;
		return;
	}
	mapChildren(node, (child: Node): Node => {
		if (child == null) return child;
		if (child.kind == NodeKind.ReturnStmt) return makeBlock(completeAndReturn(child, promiseType, fnReturnInner, retFutSym, ctx), child.location);
		rewriteReturns(child, promiseType, fnReturnInner, retFutSym, ctx);
		return child;
	});
}

function completeAndReturn(stmt: Node, promiseType: Type | null, fnReturnInner: Type | null, retFutSym: Symbol, ctx: TransformContext): Node[] {
	const rd = stmt.data as ReturnStmtData;
	const loc = stmt.location;
	const isVoid = fnReturnInner == null || fnReturnInner.kind == TypeKind.Void;
	const futType = promiseType != null ? promiseType : promiseTypeFor(fnReturnInner);
	return [...makeFutureCompleteStmts(rd.argument, isVoid, futType, fnReturnInner, loc, retFutSym, ctx), makeReturn(makeTypedIdentResolved(retFutSym, promiseType, loc), loc)];
}

// Simple wrapper: async function with no await → wrap return value in msFutureComplete
function rewriteSimpleAsyncBody(body: Node, fnReturnInner: Type | null, ctx: TransformContext): Node {
	if (body == null) return body;
	if (body.kind != NodeKind.BlockStmt) return body;

	const bd = body.data as BlockStmtData;
	const loc = body.location;
	ctx.asyncBridgeNames += 1;
	const retFutName = "$retFut" + ctx.asyncBridgeNames;

	const retFutType = promiseTypeFor(fnReturnInner);
	const retFutSym = mintSym(ctx, SymbolKind.Variable, retFutName, retFutType);
	const promiseVoidType = createPromise(voidType());

	// const $retFut = msFutureCreate[Inline]();  (see makeRetFutAlloc)
	const retFutInit = makeRetFutAlloc(fnReturnInner, ctx.raiserBackend, loc, ctx);
	if (!isStructLikeType(fnReturnInner)) retFutInit.nodeType = retFutType;
	const retFutDecl = makeVarDecl(retFutName, retFutInit, DeclKind.Const, loc);
	retFutDecl.nodeType = retFutType;
	retFutDecl.resolvedSym = retFutSym;

	// Rewrite all return statements recursively (handles if/else, while, try/catch)
	rewriteReturns(body, retFutType, fnReturnInner, retFutSym, ctx);

	// Read bd.statements AFTER rewriteReturns (it mutates the array).
	const rewrittenStmts = bd.statements;
	const tryStmts: Node[] = [];
	for (const stmt of rewrittenStmts) {
		tryStmts.push(stmt);
	}

	// If no explicit return at end, add implicit void completion. No incref on
	// $retFut — DRC's caller-side `ensureDestructionIfNeeded` (inject.ms) emits
	// msFutureDrcDestroy, balancing the rc=0 sole-owner allocation.
	if (rewrittenStmts.length == 0 || rewrittenStmts[rewrittenStmts.length - 1].kind != NodeKind.ReturnStmt) {
		const completeCall = makeCall(
			compilerProcRef(ctx, "msFutureCompleteVoid", loc),
			[makeTypedIdentResolved(retFutSym, retFutType, loc)],
			loc,
		);
		tryStmts.push(makeExprStmt(completeCall, loc));
		tryStmts.push(makeReturn(makeTypedIdentResolved(retFutSym, retFutType, loc), loc));
	}

	// A throw in the body must FAIL $retFut and return it — otherwise the throw
	// escapes past the `return $retFut`, leaving the caller with an uncompleted /
	// NULL future (→ msWaitForReady crash). Mirrors the with-await stepper catch.
	const excSym = makeCatchSym(ctx, "$e");
	const failCall = makeExprStmt(
		makeCall(
			compilerProcRef(ctx, "msFutureFail", loc),
			[makeTypedIdentResolved(retFutSym, retFutType, loc), makeTypedIdentResolved(excSym, null, loc)],
			loc,
		),
		loc,
	);
	const catchBody = makeBlock([failCall, makeReturn(makeTypedIdentResolved(retFutSym, retFutType, loc), loc)], loc);
	const tryCatch = makeTryCatch(makeBlock(tryStmts, loc), excSym, catchBody, makeBlock([], loc), loc);

	const ownValue = makeOwnValueStmt(retFutSym, retFutType, fnReturnInner, ctx, loc);
	return makeBlock(ownValue != null ? [retFutDecl, ownValue, tryCatch] : [retFutDecl, tryCatch], loc);
}

// ===== Walk: Find was-async functions and rewrite =====

function isWasAsync(node: Node): boolean {
	return node.flags.has(NodeFlag.WasAsync);
}

// Extract Promise<T>'s inner type from a function's declared return type.
function getFnReturnInner(fnNode: Node): Type | null {
	if (fnNode == null || fnNode.nodeType == null) return null;
	const fnType = fnNode.nodeType;
	if (fnType.kind != TypeKind.Function || fnType.typeReturn == null) return null;
	if (isAwaitable(fnType.typeReturn)) return awaitedType(fnType.typeReturn);
	return null;
}

function keptParamsOf(fn: Node): Symbol[] {
	const kept: Symbol[] = [];
	if (fn.paramSyms == null) return kept;
	for (const sym of fn.paramSyms!) {
		if (hasFlag(sym, SymbolFlag.ActorKeptParam)) kept.push(sym);
	}
	return kept;
}

function rewriteAsyncGeneratorBody(body: Node, iter: Node, keptParams: Symbol[], ctx: TransformContext): Node {
	const statements = (body.data as BlockStmtData).statements;
	const rest = makeBlock(statements.slice(1, statements.length), body.location);
	keepOutOfTree(ctx, rest);
	if (!containsYield(rest)) throw new Error("internal: an async generator body reached asyncBridge with no suspension, though its first wait is one");
	const stepped = rewriteAwaitAsyncBody(rest, voidType(), keptParams, ctx, iter);
	return makeBlock([statements[0], ...(stepped.data as BlockStmtData).statements], body.location);
}

function rewriteAsyncFnBody(fn: Node, body: Node, fnReturnInner: Type | null, keptParams: Symbol[], ctx: TransformContext): Node {
	if (body != null && body.kind != NodeKind.BlockStmt) {
		throw "internal: async fn body reached asyncBridge un-normalized (expected BlockStmt)";
	}
	if (fn.nodeType != null && fn.nodeType.kind == TypeKind.Function && asyncIteratorYield(fn.nodeType.typeReturn) != null) {
		return rewriteAsyncGeneratorBody(body, asyncGeneratorIter(body), keptParams, ctx);
	}
	if (body != null) keepOutOfTree(ctx, body);
	if (!containsYield(body)) {
		return rewriteSimpleAsyncBody(body, fnReturnInner, ctx);
	}
	return rewriteAwaitAsyncBody(body, fnReturnInner, keptParams, ctx);
}

function walkBridge(node: Node | null, ctx: TransformContext): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			walkBridge(d.fnBody, ctx);
			if (isWasAsync(node)) { d.fnBody = rewriteAsyncFnBody(node, d.fnBody, getFnReturnInner(node), keptParamsOf(node), ctx); d.fnFlags = ""; }
		},
		NodeKind.MethodDecl => {
			const d = node.data as MethodDeclData;
			walkBridge(d.methodBody, ctx);
			if (isWasAsync(node)) { d.methodBody = rewriteAsyncFnBody(node, d.methodBody, getFnReturnInner(node), [], ctx); d.methodFlags = ""; }
		},
		NodeKind.FunctionExpr => {
			const d = node.data as FunctionExprData;
			walkBridge(d.funcExprBody, ctx);
			if (isWasAsync(node)) { d.funcExprBody = rewriteAsyncFnBody(node, d.funcExprBody, getFnReturnInner(node), [], ctx); d.funcExprFlags = ""; }
		},
		NodeKind.ArrowFunction => {
			const d = node.data as ArrowFunctionData;
			walkBridge(d.arrowBody, ctx);
			if (isWasAsync(node)) { d.arrowBody = rewriteAsyncFnBody(node, d.arrowBody, getFnReturnInner(node), [], ctx); d.arrowFlags = ""; }
		},
		_ => { forEachChild(node, (child: Node): void => { walkBridge(child, ctx); }); },
	};
}

// ===== Entry Point =====

export function lowerAsyncBridge(program: Node, ctx: TransformContext): Node {
	ctx.asyncBridgeNames = 0;
	walkBridge(program, ctx);
	return program;
}

// ===== Tests =====

test "non-async passthrough" {
	assert stmtCountAfter("function f() { return 1; }", lowerAsyncBridge) == 1;
}

test "non-generator passthrough" {
	assert stmtCountAfter("const x = 1;", lowerAsyncBridge) == 1;
}

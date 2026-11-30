// Closure Call Marker — selects the calling convention for every CallExpr.
//
// In C, closure calls use a different calling convention (ms_closure.fn + env
// pointer) vs direct function calls. This pass sets isDirectCall = false on
// closure CallExprs.
//
// Reference parity (genAsgnCall): the callee's callConv decides, and nothing
// else does. Gating on node kind instead leaves the callees that lowering
// introduces — `f(x)(y)` becomes a `$tmp`, `(c ? f : g)(y)` a `$tern` — emitting
// a raw `expr(args)` on an msClosure struct, which C rejects.
//
// The reference skips {tyGenericInst, tyAlias, tySink, tyOwned} before reading
// callConv. Here that set is empty by construction: aliases and generic
// instances are resolved before this pass (and substitution copies callConv),
// and Sink/Lent are never built for a callee — probed, not assumed.

import { Node, NodeKind, SymbolKind, Symbol, CallExprData, ObjectLiteralData, BinaryExprData, makeLoc, NodeFlag, Type, TypeKind, CallingConvention } from "../../ast/node";
import { createFunction, voidType, peelTransparentInstance, closureStorageType, peelToStructOrUnion, isPlainFunctionPointer, peelSink, withoutNullMember } from "../../checker/types";
import { TransformContext } from "../context";
import { walkNode } from "../walker";
import { makeObjectLiteral, makeNull, makeHiddenStdConv } from "../util";

// ===== Main Entry Point =====

export function markClosureCalls(program: Node, ctx: TransformContext): Node {
	walkNode(program, markCall);
	return program;
}

function markCall(node: Node): Node {
	if (node.kind == NodeKind.ObjectLiteral) {
		eraseFieldRoutines(node);
		return node;
	}
	if (node.kind == NodeKind.BinaryExpr) {
		const bd = node.data as BinaryExprData;
		if (bd.operator == "=") bd.right = asPointerSlot(bd.right, bd.left.nodeType);
		return node;
	}
	if (node.kind != NodeKind.CallExpr) return node;
	const cd = node.data as CallExprData;

	// Reference parity (genAsgnCall): dispatch on the callee's callConv, never on
	// its node kind. Gating on kind leaves callees that later lowering introduced
	// (`f(x)(y)`, `(c ? f : g)(y)` both become a temp) emitting a raw `expr(args)`
	// on an msClosure struct, which C rejects with "called object type 'msClosure'
	// is not a function or function pointer".
	if (isClosureTypedCallee(cd.callee)) {
		cd.isDirectCall = false;
	}

	// Reference parity: thunk generation — wrap named functions passed as
	// closure-typed args into {fn, env:null} thunks. Runs in transform, not checker.
	wrapFuncArgsAsThunks(node);

	return node;
}

function wrapFuncArgsAsThunks(node: Node): void {
	const cd = node.data as CallExprData;
	const calleeType = getCalleeType(cd);
	if (calleeType == null) return;
	if (calleeType.kind != TypeKind.Function) return;
	if (calleeType.typeChildren == null) return;

	for (let i = 0; i < cd.arguments.length; i += 1) {
		const arg = cd.arguments[i];
		if (arg.flags.has(NodeFlag.Closure)) continue;
		if (arg.kind == NodeKind.HiddenStdConv && arg.nodeType != null && isPlainFunctionPointer(arg.nodeType)) continue;
		const formal = i < calleeType.typeChildren.length ? peelSink(calleeType.typeChildren[i]) : null;
		if (formal != null && formal.kind == TypeKind.Ptr) continue;
		const pointerSlot = formal == null ? null : pointerSlotOf(formal);
		if (pointerSlot != null) {
			cd.arguments[i] = asPointerSlot(arg, pointerSlot);
			continue;
		}
		let argType = arg.nodeType;
		if (argType == null && arg.resolvedSym != null && arg.resolvedSym.symbolKind == SymbolKind.Function) {
			argType = arg.resolvedSym.symbolType;
		}
		if (argType == null) continue;
		const fnType = peelTransparentInstance(argType);
		if (fnType.kind != TypeKind.Function || fnType.callConv == CallingConvention.CcClosure) continue;
		const loc = arg.location;
		const nullNode = makeNull(loc);
		const thunk = makeObjectLiteral(["fn", "env"], [arg, nullNode], loc);
		thunk.flags = thunk.flags.incl(NodeFlag.Closure);
		thunk.nodeType = closureStorageType(fnType);
		cd.arguments[i] = thunk;
	}
}

function eraseFieldRoutines(node: Node): void {
	const od = node.data as ObjectLiteralData;
	const shape = peelToStructOrUnion(node.nodeType);
	if (shape == null || shape.typeNames == null) return;
	for (let i = 0; i < od.properties.length && i < od.keys.length; i += 1) {
		const at = shape.typeNames.indexOf(od.keys[i]);
		if (at >= 0) od.properties[i] = asPointerSlot(od.properties[i], shape.typeChildren[at]);
	}
}

function pointerSlotOf(slot: Type): Type | null {
	if (isPlainFunctionPointer(slot)) return slot;
	const bare = withoutNullMember(slot);
	return bare != slot && isPlainFunctionPointer(bare) ? bare : null;
}

function asPointerSlot(value: Node, slotType: Type | null): Node {
	const slot = slotType == null ? null : pointerSlotOf(slotType);
	if (slot == null) return value;
	if (value.resolvedSym == null || value.resolvedSym.symbolKind != SymbolKind.Function) return value;
	return makeHiddenStdConv(value, slot, value.location);
}

function isClosureTypedCallee(callee: Node): boolean {
	if (callee.nodeType == null) return false;
	const calleeType = peelTransparentInstance(callee.nodeType);
	if (calleeType.kind != TypeKind.Function) return false;
	return calleeType.callConv == CallingConvention.CcClosure;
}

function getCalleeType(cd: CallExprData): Type | null {
	if (cd.callee.nodeType != null) {
		const calleeType = peelTransparentInstance(cd.callee.nodeType);
		if (calleeType.kind == TypeKind.Function) return calleeType;
	}
	if (cd.callee.resolvedSym != null && cd.callee.resolvedSym.symbolType != null) {
		return cd.callee.resolvedSym.symbolType;
	}
	return null;
}

// ===== Tests =====
import { createFunction, createClosureType, numberType, voidType, createPtr } from "../../checker/types";
import { makeSymbol } from "../../checker/symbol";
import { createNode } from "../../ast/node";
import { makeIdentResolved, makeTypedIdent, makeTypedIdentResolved, makeCall, makeMember } from "../util";
import { makeCtx } from "../testUtil";
import { createToken, TokenKind } from "../../lexer/token";

// Helper: wrap statements in a Program node for markClosureCalls
function wrapProgram(stmts: Node[]): Node {
	return createNode(NodeKind.Program, { programStmts: stmts }, createToken(TokenKind.Number, "", 0));
}

// Helper: create an ExprStmt wrapping a CallExpr, return the CallExpr's data
// Returns the call NODE, never its `data`: a CallExprData carried out through a
// struct field is a copy, so a test reading it would observe the pre-walk value
// and pass no matter what the pass does.
function makeTestCall(sym: Symbol, calleeType: Type): { prog: Node, call: Node } {
	const loc = makeLoc(0, 0);
	const callee = makeTypedIdentResolved(sym, calleeType, loc);
	callee.nodeType = calleeType;
	const callNode = makeCall(callee, [], loc);
	const exprStmt = createNode(NodeKind.ExprStmt, { expr: callNode }, createToken(TokenKind.Number, "", 0));
	const prog = wrapProgram([exprStmt]);
	return { prog, call: callNode };
}

function isDirect(call: Node): boolean {
	return (call.data as CallExprData).isDirectCall;
}

// Helper: create a MemberExpr-based call (obj.method())
function makeMemberTestCall(): { prog: Node, call: Node } {
	const loc = makeLoc(0, 0);
	const obj = makeIdentResolved(makeSymbol("obj", SymbolKind.Variable, null, false), loc);
	const mem = makeMember(obj, "method", loc);
	const callNode = makeCall(mem, [], loc);
	const exprStmt = createNode(NodeKind.ExprStmt, { expr: callNode }, createToken(TokenKind.Number, "", 0));
	const prog = wrapProgram([exprStmt]);
	return { prog, call: callNode };
}

// The marker is the single site that fixes the calling convention: it runs last,
// on the fully lowered tree, so it also sees the callees that earlier lowering
// introduced (temps standing in for a call/ternary result).

test "MemberExpr holding a closure is a closure call" {
	// Simulates _envP.f from lambda lifting — a captured closure read back out
	// of the environment struct.
	const loc = makeLoc(0, 0);
	const obj = makeIdentResolved(makeSymbol("_envP", SymbolKind.Variable, null, false), loc);
	const mem = makeMember(obj, "handler", loc);
	mem.nodeType = createClosureType([numberType()], [], voidType());
	const callNode = makeCall(mem, [], loc);
	const exprStmt = createNode(NodeKind.ExprStmt, { expr: callNode }, createToken(TokenKind.Number, "", 0));
	const prog = wrapProgram([exprStmt]);
	markClosureCalls(prog, makeCtx());
	assert isDirect(callNode) == false;
}

test "MemberExpr without Function type stays direct" {
	const t = makeMemberTestCall();
	markClosureCalls(t.prog, makeCtx());
	assert isDirect(t.call) == true;
}

test "Closure-typed variable callee is a closure call" {
	const fnType = createClosureType([numberType()], [], voidType());
	const sym = makeSymbol("cb", SymbolKind.Variable, fnType, false);
	const t = makeTestCall(sym, fnType);
	markClosureCalls(t.prog, makeCtx());
	assert isDirect(t.call) == false;
}

test "Named function callee stays direct" {
	const fnType = createFunction([numberType()], [], voidType());
	const sym = makeSymbol("helper", SymbolKind.Function, fnType, false);
	const t = makeTestCall(sym, fnType);
	markClosureCalls(t.prog, makeCtx());
	assert isDirect(t.call) == true;
}

function callWithFunctionArg(formal: Type): { prog: Node, call: Node } {
	const loc = makeLoc(0, 0);
	const routineType = createFunction([numberType()], [], voidType());
	const routine = makeIdentResolved(makeSymbol("dispatch", SymbolKind.Function, routineType, false), loc);
	routine.nodeType = routineType;
	const calleeType = createFunction([formal], ["fn"], voidType());
	const callee = makeTypedIdentResolved(makeSymbol("register", SymbolKind.Function, calleeType, false), calleeType, loc);
	const callNode = makeCall(callee, [routine], loc);
	const exprStmt = createNode(NodeKind.ExprStmt, { expr: callNode }, createToken(TokenKind.Number, "", 0));
	return { prog: wrapProgram([exprStmt]), call: callNode };
}

test "A named function passed to a pointer formal stays the function's address" {
	const t = callWithFunctionArg(createPtr(voidType()));
	markClosureCalls(t.prog, makeCtx());
	assert (t.call.data as CallExprData).arguments[0].kind == NodeKind.Identifier;
}

test "A named function passed to a closure formal becomes a thunk" {
	const t = callWithFunctionArg(createClosureType([numberType()], [], voidType()));
	markClosureCalls(t.prog, makeCtx());
	assert (t.call.data as CallExprData).arguments[0].kind == NodeKind.ObjectLiteral;
}

test "Synthesized callee without a symbol stays direct" {
	// Per-type DRC hooks are emitted as plain calls with no symbol attached;
	// treating "no symbol" as a closure emits `hook.env` on a function pointer.
	const loc = makeLoc(0, 0);
	const callee = makeTypedIdent("HashMapEntry_copy", createFunction([numberType()], [], voidType()), loc);
	const callNode = makeCall(callee, [], loc);
	const exprStmt = createNode(NodeKind.ExprStmt, { expr: callNode }, createToken(TokenKind.Number, "", 0));
	markClosureCalls(wrapProgram([exprStmt]), makeCtx());
	assert isDirect(callNode) == true;
}

test "Closure symbol without a node type stays direct" {
	// The node's own type is the single source of truth (reference reads only
	// ri[0].typ); a checker that stops stamping nodeType must surface as a C
	// compile error at the call, not be silently repaired from the symbol.
	const fnType = createClosureType([numberType()], [], voidType());
	const sym = makeSymbol("cb", SymbolKind.Variable, fnType, false);
	const t = makeTestCall(sym, null as unknown as Type);
	markClosureCalls(t.prog, makeCtx());
	assert isDirect(t.call) == true;
}

test "Callee produced by another call is a closure call" {
	// `make(1)(2)` — the callee names nothing and carries no symbol, so only its
	// type can classify it.
	const loc = makeLoc(0, 0);
	const inner = makeCall(makeIdentResolved(makeSymbol("make", SymbolKind.Function, null, false), loc), [], loc);
	inner.nodeType = createClosureType([numberType()], [], voidType());
	const outer = makeCall(inner, [], loc);
	const exprStmt = createNode(NodeKind.ExprStmt, { expr: outer }, createToken(TokenKind.Number, "", 0));
	markClosureCalls(wrapProgram([exprStmt]), makeCtx());
	assert isDirect(outer) == false;
}

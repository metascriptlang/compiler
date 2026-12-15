// The reference holds a returned value in the routine's result until the routine exits, so a
// finally that raises or returns again releases it by the ordinary scope-exit and assignment rules.
// The Raiser re-runs its Ret after the finally bodies, so there every returned value is held,
// counted or not, and a finally that writes the returned variable leaves the result alone.

import {
	Node, NodeKind, DeclKind, Symbol, TypeKind,
	FunctionDeclData, MethodDeclData, ArrowFunctionData, FunctionExprData,
	TryCatchStmtData, ReturnStmtData, createNode, isEmptyBlock,
} from "../../ast/node";
import { TransformContext, freshOwnedSym } from "../context";
import { walkNode, mapChildren, isFuncBoundary } from "../walker";
import { makeBool, makeBlock, makeBreak, makeVarDecl, makeIdentResolved, makeAssign, makeExprStmt, makeReturn, syntheticToken } from "../util";
import { isGenericFn, routineKindFlag } from "../../checker/context";
import { classifyType, RcKind } from "../../analyzer/classify";
import { awaitedType } from "../../checker/types";

export function lowerReturnThroughFinally(program: Node, ctx: TransformContext, everyValue: boolean = false): Node {
	walkNode(program, (node: Node): Node => {
		match (node.kind) {
			NodeKind.FunctionDecl => {
				const d = node.data as FunctionDeclData;
				if (heldRoutine(d.fnFlags)) d.fnBody = processBody(node, d.fnBody, ctx, everyValue, routineKindFlag(d.fnFlags) == "async");
			},
			NodeKind.MethodDecl => {
				const d = node.data as MethodDeclData;
				if (heldRoutine(d.methodFlags)) d.methodBody = processBody(node, d.methodBody, ctx, everyValue, routineKindFlag(d.methodFlags) == "async");
			},
			NodeKind.ArrowFunction => {
				const d = node.data as ArrowFunctionData;
				if (heldRoutine(d.arrowFlags)) d.arrowBody = processBody(node, d.arrowBody, ctx, everyValue, routineKindFlag(d.arrowFlags) == "async");
			},
			NodeKind.FunctionExpr => {
				const d = node.data as FunctionExprData;
				if (heldRoutine(d.funcExprFlags)) d.funcExprBody = processBody(node, d.funcExprBody, ctx, everyValue, routineKindFlag(d.funcExprFlags) == "async");
			},
			_ => {},
		};
		return node;
	});
	return program;
}

function heldRoutine(flags: string): boolean {
	if (isGenericFn(flags)) return false;
	const kind = routineKindFlag(flags);
	return kind == "" || kind == "async";
}

function processBody(fn: Node, body: Node, ctx: TransformContext, everyValue: boolean, settlesFuture: boolean): Node {
	if (body == null || body.kind != NodeKind.BlockStmt) return body;
	if (fn.nodeType == null || fn.nodeType.kind != TypeKind.Function) return body;
	const retType = settlesFuture ? awaitedType(fn.nodeType.typeReturn) : fn.nodeType.typeReturn;
	const loc = body.location;
	if (settlesFuture && (retType == null || retType.kind == TypeKind.Void)) {
		if (!returnsThroughFinally(body, false, true)) return body;
		const exit = freshOwnedSym(ctx, "exit", null);
		return makeBlock([exitBlock(rewriteReturns(body, exit, false, true, ctx), exit)], loc);
	}
	if (retType == null || (!everyValue && !settlesFuture && classifyType(retType, ctx, false).rcKind == RcKind.None)) return body;
	if (!returnsThroughFinally(body, false, false)) return body;

	const result = freshOwnedSym(ctx, "result", retType);
	const wrapped = rewriteReturns(body, result, false, false, ctx);
	const decl = makeVarDecl(result.name, null as unknown as Node, DeclKind.Let, loc);
	decl.nodeType = retType;
	decl.resolvedSym = result;
	return makeBlock([decl, exitBlock(wrapped, result), makeReturn(makeIdentResolved(result, loc), loc)], loc);
}

export function holdResultPastBody(body: Node, result: Symbol, ctx: TransformContext): Node {
	return exitBlock(rewriteReturns(body, result, true, false, ctx), result);
}

function exitBlock(body: Node, label: Symbol): Node {
	return createNode(NodeKind.DoWhileStmt, { doBody: body, doCondition: makeBool(false, body.location), dwLabel: label.name, dwSwitchWrapper: false }, syntheticToken(body.location));
}

function returnsThroughFinally(n: Node | null, inside: boolean, bare: boolean): boolean {
	if (n == null || isFuncBoundary(n) || n.kind == NodeKind.MethodDecl || n.kind == NodeKind.ClassDecl) return false;
	if (n.kind == NodeKind.ReturnStmt) return inside && (bare || (n.data as ReturnStmtData).argument != null);
	const within = inside || runsAFinally(n);
	let found = false;
	mapChildren(n, (c: Node): Node => {
		if (!found) found = returnsThroughFinally(c, within, bare);
		return c;
	});
	return found;
}

function rewriteReturns(n: Node, result: Symbol, inside: boolean, bare: boolean, ctx: TransformContext): Node {
	if (n == null || isFuncBoundary(n) || n.kind == NodeKind.MethodDecl || n.kind == NodeKind.ClassDecl) return n;
	if (n.kind == NodeKind.ReturnStmt) {
		const arg = (n.data as ReturnStmtData).argument;
		if (!inside || (arg == null) != bare) return n;
		const brk = makeBreak(n.location);
		(brk.data as { breakLabel: string }).breakLabel = result.name;
		if (arg == null) return brk;
		if (arg.kind != NodeKind.AwaitExpr) return makeBlock([makeExprStmt(makeAssign(makeIdentResolved(result, n.location), arg, n.location), n.location), brk], n.location);
		const awaited = freshOwnedSym(ctx, "awaited", result.symbolType);
		const decl = makeVarDecl(awaited.name, arg, DeclKind.Const, n.location);
		decl.nodeType = result.symbolType;
		decl.resolvedSym = awaited;
		return makeBlock([decl, makeExprStmt(makeAssign(makeIdentResolved(result, n.location), makeIdentResolved(awaited, n.location), n.location), n.location), brk], n.location);
	}
	const within = inside || runsAFinally(n);
	mapChildren(n, (c: Node): Node => rewriteReturns(c, result, within, bare, ctx));
	return n;
}

function runsAFinally(n: Node): boolean {
	return n.kind == NodeKind.TryCatchStmt && (n.data as TryCatchStmtData).finallyBody != null && !isEmptyBlock((n.data as TryCatchStmtData).finallyBody);
}

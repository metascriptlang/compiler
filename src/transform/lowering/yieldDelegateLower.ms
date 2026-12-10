// Yield-delegate lowering — `yield* e;` becomes `for (const t of e) { yield t; }`, the reference's idiom for
// delegating from a closure iterator. It runs before for-of lowering and the generator split, so the split
// sees only a for-of and a plain yield. A string delegate yields each character as a one-character string.
// JS keeps its native `yield*` except for a delegate that is a SendingIterator, which the host's `yield*` cannot
// step: a hand-written one is no host iterable, and the host starts any delegate with `undefined`.
// A delegate that is an async iterator stays a `yield*` for the async generator desugar, which steps it with `for await`.
// A delegate's return value is not carried: the checker refuses reading `yield*` as a value. A delegate
// that is a SendingIterator is stepped by hand instead, so each value the outer next() sends reaches the
// delegate's next(), and the delegate is closed when the outer generator is closed at that yield.

import { Node, NodeKind, DeclKind, createNode, ExprStmtData, YieldExprData, ForOfStmtData, WhileStmtData, Symbol, FunctionDeclData, MethodDeclData, Type, TypeKind } from "../../ast/node";
import { TransformContext, freshOwnedSym, freshTempSym } from "../context";
import { mapChildren } from "../walker";
import { isGenericFn } from "../../checker/context";
import { syntheticToken, makeBlock, makeExprStmt, makeIdentResolved, makeVarDecl, makeWhile, makeIf, makeTryFinally, makeUnary, makeMember, makeCall, makeAssign, makeBool } from "../util";
import { closeIterator } from "./forOfLower";
import { sentDefault } from "./generatorLower";
import { charToString, isCharTyped } from "../native/stringOpLower";
import { asyncIteratorYield, isIterator, peelTransparentInstance, getIteratorYieldType, generatorNextFnType, sendingIteratorSent, booleanType, charType, hasGenericParams } from "../../checker/types";

export function lowerYieldDelegate(program: Node, ctx: TransformContext): Node {
	const visit = (node: Node): Node => {
		if (node == null) return node;
		if (isGenericTemplate(node)) return node;
		mapChildren(node, visit);
		if (node.kind != NodeKind.ExprStmt) return node;
		const expr = (node.data as ExprStmtData).expr;
		if (expr.kind != NodeKind.YieldExpr || !(expr.data as YieldExprData).isDelegate) return node;
		const delegate = (expr.data as YieldExprData).yieldArg.nodeType;
		if (asyncIteratorYield(delegate) != null) return node;
		if (ctx.jsBackend && sendingIteratorSent(delegate) == null) return node;
		return delegateLoop(node, expr, ctx);
	};
	return visit(program);
}

function isGenericTemplate(node: Node): boolean {
	let flags: string;
	if (node.kind == NodeKind.FunctionDecl) flags = (node.data as FunctionDeclData).fnFlags;
	else if (node.kind == NodeKind.MethodDecl) flags = (node.data as MethodDeclData).methodFlags;
	else return false;
	return isGenericFn(flags) || (node.resolvedSym != null && hasGenericParams(node.resolvedSym.symbolType));
}

function delegateElementType(iterable: Node): Type {
	const t = iterable.nodeType != null ? peelTransparentInstance(iterable.nodeType) : null;
	if (t == null) throw new Error("internal: yield* operand has no type");
	if (isIterator(t)) {
		const elem = getIteratorYieldType(t);
		if (elem == null) throw new Error("internal: yield* iterator operand has no yield type");
		return elem;
	}
	if (t.kind == TypeKind.String) return charType();
	const arr = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	if (arr.kind == TypeKind.Array && arr.typeReturn != null) return arr.typeReturn;
	throw new Error(`internal: yield* cannot delegate to an operand of type kind ${t.kind}`);
}

function delegateToSender(stmt: Node, iterable: Node, ctx: TransformContext): Node {
	const loc = stmt.location;
	const operand = peelTransparentInstance(iterable.nodeType!);
	const sent = sendingIteratorSent(operand)!;
	const nextFn = generatorNextFnType(operand);
	if (nextFn == null || nextFn.typeReturn == null || nextFn.typeReturn.typeChildren.length == 0) throw new Error("internal: yield* operand's next() has no IteratorResult type");
	const resultType = nextFn.typeReturn;
	const itemType = resultType.typeChildren[0];
	const dSym = freshTempSym(ctx, "dlg", iterable.nodeType);
	const rSym = freshTempSym(ctx, "dres", resultType);
	const sSym = freshTempSym(ctx, "dsent", sent);
	const liveSym = freshTempSym(ctx, "dlive", booleanType());
	const step = (arg: Node): Node => {
		const callee = makeMember(makeIdentResolved(dSym, loc), "next", loc);
		callee.nodeType = nextFn;
		const call = makeCall(callee, [arg], loc);
		call.nodeType = resultType;
		return call;
	};
	const declOf = (sym: Symbol, init: Node, kind: DeclKind, t: Type | null): Node => {
		const decl = makeVarDecl(sym.name, init, kind, loc);
		decl.resolvedSym = sym;
		if (t != null) decl.nodeType = t;
		return decl;
	};
	const setLive = (on: Node): Node => makeExprStmt(makeAssign(makeIdentResolved(liveSym, loc), on, loc), loc);
	const done = (): Node => {
		const d = makeMember(makeIdentResolved(rSym, loc), "done", loc);
		d.nodeType = booleanType();
		return d;
	};
	const yielded = makeMember(makeIdentResolved(rSym, loc), "value", loc);
	yielded.nodeType = itemType;
	const resume = createNode(NodeKind.YieldExpr, { yieldArg: yielded, isDelegate: false } as YieldExprData, syntheticToken(loc));
	resume.nodeType = sent;
	const notDone = makeUnary("!", done(), loc);
	notDone.nodeType = booleanType();
	const body = makeBlock([
		declOf(sSym, resume, DeclKind.Const, sent),
		setLive(makeBool(false, loc)),
		makeExprStmt(makeAssign(makeIdentResolved(rSym, loc), step(makeIdentResolved(sSym, loc)), loc), loc),
		setLive(notDone),
	], loc);
	const loop = makeWhile(makeUnary("!", done(), loc), body, loc);
	(loop.data as WhileStmtData).whileCondition.nodeType = booleanType();
	const closeIfLive = makeIf(makeIdentResolved(liveSym, loc), makeBlock([closeIterator(dSym, loc)], loc), null, loc);
	return makeBlock([
		declOf(dSym, iterable, DeclKind.Const, iterable.nodeType),
		declOf(rSym, step(sentDefault(sent, loc)), DeclKind.Let, resultType),
		declOf(liveSym, makeBool(false, loc), DeclKind.Let, booleanType()),
		makeTryFinally(makeBlock([setLive(makeUnary("!", done(), loc)), loop], loc), makeBlock([closeIfLive], loc), loc),
	], loc);
}

function delegateLoop(stmt: Node, expr: Node, ctx: TransformContext): Node {
	const loc = stmt.location;
	const iterable = (expr.data as YieldExprData).yieldArg;
	if (sendingIteratorSent(iterable.nodeType) != null) return delegateToSender(stmt, iterable, ctx);
	const elemSym = freshOwnedSym(ctx, "yd", delegateElementType(iterable));
	const item = makeIdentResolved(elemSym, loc);
	const yielded = isCharTyped(item) ? charToString(item, loc) : item;
	const step = makeExprStmt(createNode(NodeKind.YieldExpr, { yieldArg: yielded, isDelegate: false } as YieldExprData, syntheticToken(loc)), loc);
	const loop = createNode(NodeKind.ForOfStmt, {
		forOfBinding: elemSym.name,
		forOfIsConst: true,
		forOfIterable: iterable,
		forOfBody: makeBlock([step], loc),
		forOfPattern: null as unknown as Node,
		bindingLocation: loc,
		forOfLabel: "",
		forOfAwait: false, unrollHint: false,
	} as ForOfStmtData, syntheticToken(loc));
	loop.resolvedSym = elemSym;
	return loop;
}

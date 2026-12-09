// Yield-delegate lowering — `yield* e;` becomes `for (const t of e) { yield t; }`, the reference's idiom for
// delegating from a closure iterator. It runs before for-of lowering and the generator split, so the split
// sees only a for-of and a plain yield. A string delegate yields each character as a one-character string.
// JS keeps its native `yield*`.
// A delegate's return value and a value passed to next() are not carried: the checker refuses reading
// `yield*` as a value, and a generator's next() passes no value in.

import { Node, NodeKind, createNode, ExprStmtData, YieldExprData, ForOfStmtData, FunctionDeclData, MethodDeclData, Type, TypeKind } from "../../ast/node";
import { TransformContext, freshOwnedSym } from "../context";
import { mapChildren } from "../walker";
import { isGenericFn } from "../../checker/context";
import { syntheticToken, makeBlock, makeExprStmt, makeIdentResolved } from "../util";
import { charToString, isCharTyped } from "../native/stringOpLower";
import { isIterator, peelTransparentInstance, getIteratorYieldType, charType, hasGenericParams } from "../../checker/types";

export function lowerYieldDelegate(program: Node, ctx: TransformContext): Node {
	const visit = (node: Node): Node => {
		if (node == null) return node;
		if (isGenericTemplate(node)) return node;
		mapChildren(node, visit);
		if (node.kind != NodeKind.ExprStmt) return node;
		const expr = (node.data as ExprStmtData).expr;
		if (expr.kind != NodeKind.YieldExpr || !(expr.data as YieldExprData).isDelegate) return node;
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

function delegateLoop(stmt: Node, expr: Node, ctx: TransformContext): Node {
	const loc = stmt.location;
	const iterable = (expr.data as YieldExprData).yieldArg;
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
		forOfAwait: false,
	} as ForOfStmtData, syntheticToken(loc));
	loop.resolvedSym = elemSym;
	return loop;
}

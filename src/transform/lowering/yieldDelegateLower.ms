// Yield-delegate lowering — `yield* e;` becomes `for (const t of e) { yield t; }`, the reference's idiom for
// delegating from a closure iterator. It runs before for-of lowering and the generator split, so the split
// sees only a for-of and a plain yield. A string delegate yields each character as a one-character string.
// JS keeps its native `yield*` except for a delegate that is a SendingIterator, which the host's `yield*` cannot
// step: a hand-written one is no host iterable, and the host starts any delegate with `undefined`.
// A delegate that is an async iterator stays a `yield*` for the async generator desugar, which steps it with `for await`.
// A delegate that is a SendingIterator is stepped by hand instead, so each value the outer next() sends reaches
// the delegate's next(), and the delegate is closed when the outer generator is closed at that yield.
// `const r = yield* e;` and `r = yield* e;` read the value the delegate returns: the delegate is stepped by hand
// the same way, and r reads the value of the result that finished it.

import { Node, NodeKind, DeclKind, createNode, ExprStmtData, YieldExprData, ForOfStmtData, WhileStmtData, Symbol, FunctionDeclData, MethodDeclData, Type, TypeKind, BlockStmtData, SwitchCaseData, VariableDeclData, BinaryExprData, SourceLocation } from "../../ast/node";
import { TransformContext, freshOwnedSym, freshTempSym } from "../context";
import { mapChildren } from "../walker";
import { isGenericFn } from "../../checker/context";
import { syntheticToken, makeBlock, makeExprStmt, makeIdentResolved, makeVarDecl, makeWhile, makeIf, makeTryFinally, makeUnary, makeMember, makeCall, makeAssign, makeBool } from "../util";
import { closeIterator, stepValueRead } from "./forOfLower";
import { sentDefault } from "./generatorLower";
import { asyncIteratorYield, isSteppedIterator, peelTransparentInstance, getIteratorYieldType, generatorNextFnType, sendingIteratorSent, booleanType, stringType, hasGenericParams, generatorReturnType, isStepUnion, stepValueType } from "../../checker/types";

export function lowerYieldDelegate(program: Node, ctx: TransformContext): Node {
	const visit = (node: Node): Node => {
		if (node == null) return node;
		if (isGenericTemplate(node)) return node;
		mapChildren(node, visit);
		if (node.kind == NodeKind.BlockStmt) {
			const bd = node.data as BlockStmtData;
			bd.statements = spliceDelegateValues(bd.statements, ctx);
			return node;
		}
		if (node.kind == NodeKind.SwitchCase) {
			const cd = node.data as SwitchCaseData;
			cd.caseStmts = spliceDelegateValues(cd.caseStmts, ctx);
			return node;
		}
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
	if (isSteppedIterator(t)) {
		const elem = getIteratorYieldType(t);
		if (elem == null) throw new Error("internal: yield* iterator operand has no yield type");
		return elem;
	}
	if (t.kind == TypeKind.String) return stringType();
	const arr = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	if (arr.kind == TypeKind.Array && arr.typeReturn != null) return arr.typeReturn;
	throw new Error(`internal: yield* cannot delegate to an operand of type kind ${t.kind}`);
}

// The statement whose value is a `yield*` the delegate must finish by hand to give: `const r = yield* e;` or
// `r = yield* e;`. A JS host steps a delegate that is no SendingIterator itself and keeps its value.
function delegateValue(stmt: Node, ctx: TransformContext): Node | null {
	let read: Node | null = null;
	if (stmt.kind == NodeKind.VariableDecl) read = (stmt.data as VariableDeclData).initializer;
	else if (stmt.kind == NodeKind.ExprStmt) {
		const e = (stmt.data as ExprStmtData).expr;
		if (e.kind == NodeKind.BinaryExpr && (e.data as BinaryExprData).operator == "=") read = (e.data as BinaryExprData).right;
	}
	if (read == null || read.kind != NodeKind.YieldExpr || !(read.data as YieldExprData).isDelegate) return null;
	const delegate = (read.data as YieldExprData).yieldArg.nodeType;
	if (generatorReturnType(delegate) == null) return null;
	if (ctx.jsBackend && sendingIteratorSent(delegate) == null) return null;
	return read;
}

function spliceDelegateValues(stmts: Node[], ctx: TransformContext): Node[] {
	let out: Node[] | null = null;
	for (let i = 0; i < stmts.length; i += 1) {
		const stmt = stmts[i];
		const read = delegateValue(stmt, ctx);
		if (read == null) {
			if (out != null) out.push(stmt);
			continue;
		}
		if (out == null) out = stmts.slice(0, i);
		const iterable = (read.data as YieldExprData).yieldArg;
		const stepped = stepDelegate(stmt.location, iterable, ctx);
		for (const s of stepped.stmts) out.push(s);
		const returned = stepValueRead(stepped.result, stepped.resultType, true, generatorReturnType(iterable.nodeType), stmt.location);
		if (stmt.kind == NodeKind.VariableDecl) (stmt.data as VariableDeclData).initializer = returned;
		else ((stmt.data as ExprStmtData).expr.data as BinaryExprData).right = returned;
		out.push(stmt);
	}
	return out != null ? out : stmts;
}

function delegateToSender(stmt: Node, iterable: Node, ctx: TransformContext): Node {
	return makeBlock(stepDelegate(stmt.location, iterable, ctx).stmts, stmt.location);
}

interface SteppedDelegate {
	stmts: Node[];
	result: Symbol;
	resultType: Type;
}

// Steps a delegate by hand until its result is done: a SendingIterator's next() takes what the outer next() sent,
// and the delegate is closed when the outer generator is closed at its yield.
function stepDelegate(loc: SourceLocation, iterable: Node, ctx: TransformContext): SteppedDelegate {
	const operand = peelTransparentInstance(iterable.nodeType!);
	const sent = sendingIteratorSent(operand);
	const nextFn = generatorNextFnType(operand);
	if (nextFn == null || nextFn.typeReturn == null) throw new Error("internal: yield* operand's next() has no result type");
	const resultType = nextFn.typeReturn;
	const itemType = isStepUnion(resultType) ? stepValueType(resultType, false) : resultType.typeChildren.length > 0 ? resultType.typeChildren[0] : null;
	if (itemType == null) throw new Error("internal: yield* operand's next() result carries no yielded value");
	const dSym = freshTempSym(ctx, "dlg", iterable.nodeType);
	const rSym = freshTempSym(ctx, "dres", resultType);
	const liveSym = freshTempSym(ctx, "dlive", booleanType());
	const step = (arg: Node | null): Node => {
		const callee = makeMember(makeIdentResolved(dSym, loc), "next", loc);
		callee.nodeType = nextFn;
		const call = makeCall(callee, arg != null ? [arg] : [], loc);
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
	const yielded = stepValueRead(rSym, resultType, false, itemType, loc);
	const resume = createNode(NodeKind.YieldExpr, { yieldArg: yielded, isDelegate: false } as YieldExprData, syntheticToken(loc));
	const notDone = makeUnary("!", done(), loc);
	notDone.nodeType = booleanType();
	const body: Node[] = [];
	let sentRead: Node | null = null;
	if (sent != null) {
		const sSym = freshTempSym(ctx, "dsent", sent);
		resume.nodeType = sent;
		body.push(declOf(sSym, resume, DeclKind.Const, sent));
		sentRead = makeIdentResolved(sSym, loc);
	} else {
		body.push(makeExprStmt(resume, loc));
	}
	body.push(setLive(makeBool(false, loc)));
	body.push(makeExprStmt(makeAssign(makeIdentResolved(rSym, loc), step(sentRead), loc), loc));
	body.push(setLive(notDone));
	const loop = makeWhile(makeUnary("!", done(), loc), makeBlock(body, loc), loc);
	(loop.data as WhileStmtData).whileCondition.nodeType = booleanType();
	const closeIfLive = makeIf(makeIdentResolved(liveSym, loc), makeBlock([closeIterator(dSym, loc)], loc), null, loc);
	return {
		stmts: [
			declOf(dSym, iterable, DeclKind.Const, iterable.nodeType),
			declOf(rSym, step(sent != null ? sentDefault(sent, loc) : null), DeclKind.Let, resultType),
			declOf(liveSym, makeBool(false, loc), DeclKind.Let, booleanType()),
			makeTryFinally(makeBlock([setLive(makeUnary("!", done(), loc)), loop], loc), makeBlock([closeIfLive], loc), loc),
		],
		result: rSym,
		resultType,
	};
}

function delegateLoop(stmt: Node, expr: Node, ctx: TransformContext): Node {
	const loc = stmt.location;
	const iterable = (expr.data as YieldExprData).yieldArg;
	if (sendingIteratorSent(iterable.nodeType) != null) return delegateToSender(stmt, iterable, ctx);
	const elemSym = freshOwnedSym(ctx, "yd", delegateElementType(iterable));
	const item = makeIdentResolved(elemSym, loc);
	const step = makeExprStmt(createNode(NodeKind.YieldExpr, { yieldArg: item, isDelegate: false } as YieldExprData, syntheticToken(loc)), loc);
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

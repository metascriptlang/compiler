// `for await (x of source)`. An async iterator is stepped with `await it.next()` and closed with
// `await it.return()` when the body leaves early; any other iterable keeps its for-of and awaits
// each element before the body binds it.

import { Node, NodeKind, NodeFlag, DeclKind, SourceLocation, Type, Symbol, ForOfStmtData, WhileStmtData, createNodeAt } from "../../ast/node";
import { TransformContext, ModuleFact, freshTempSym, freshOwnedSym, noteFact } from "../context";
import { setFlag, SymbolFlag } from "../../checker/symbol";
import { walkExpandBlocks } from "../walker";
import {
	asyncIteratorYield, awaitedType, booleanType, isAwaitable, isMaybeType, iterableElemType, peelTransparentInstance, getProperty, withoutNullMember, typeDisplayName,
} from "../../checker/types";
import {
	makeIdentResolved, makeVarDecl, makeBlock, makeIf, makeWhile, makeBinary, makeAssign, makeExprStmt, makeMember, makeCall, makeBool, makeNull, makeBreak, makeTryFinally, takeOverDecl,
} from "../util";

export function lowerForAwait(program: Node, ctx: TransformContext): Node {
	walkExpandBlocks(program, expandForAwait, ctx);
	return program;
}

function awaitOf(arg: Node, resultType: Type, loc: SourceLocation, ctx: TransformContext): Node {
	noteFact(ctx, ModuleFact.Await);
	const call = createNodeAt(NodeKind.AwaitExpr, { awaitArg: arg }, loc);
	call.nodeType = resultType;
	return call;
}

function bindElement(d: ForOfStmtData, sym: Symbol | null, value: Node, loc: SourceLocation): Node {
	if (d.forOfPattern != null) {
		return createNodeAt(NodeKind.DestructuringDecl, { destrPattern: d.forOfPattern, destrInit: value, destrIsConst: d.forOfIsConst, destrType: "" }, loc);
	}
	if (sym == null) throw new Error("internal: a for-await binding reached the lowering with no symbol");
	const decl = makeVarDecl(d.forOfBinding, value, d.forOfIsConst ? DeclKind.Const : DeclKind.Let, loc);
	decl.resolvedSym = sym;
	takeOverDecl(decl, sym);
	return decl;
}

function expandForAwait(stmt: Node, ctx: TransformContext): Node[] {
	if (stmt.kind != NodeKind.ForOfStmt || !stmt.flags.has(NodeFlag.WasAsync)) return [stmt];
	const d = stmt.data as ForOfStmtData;
	const loc = stmt.location;
	const iterType = d.forOfIterable.nodeType!;
	if (asyncIteratorYield(iterType) == null) return [awaitEachElement(stmt, d, loc, ctx)];
	return stepAsyncIterator(stmt, d, iterType, loc, ctx);
}

function awaitEachElement(stmt: Node, d: ForOfStmtData, loc: SourceLocation, ctx: TransformContext): Node {
	const rawType = iterableElemType(d.forOfIterable.nodeType);
	if (!isAwaitable(rawType)) {
		stmt.flags = stmt.flags.excl(NodeFlag.WasAsync);
		return stmt;
	}
	const rawSym = freshOwnedSym(ctx, "awaitEach", rawType);
	const value = awaitOf(makeIdentResolved(rawSym, loc), awaitedType(rawType)!, loc, ctx);
	const body = makeBlock([bindElement(d, stmt.resolvedSym, value, loc), d.forOfBody], loc);
	const loop = createNodeAt(NodeKind.ForOfStmt, {
		forOfBinding: rawSym.name, forOfIsConst: true, forOfIterable: d.forOfIterable, forOfBody: body,
		forOfPattern: null as unknown as Node, bindingLocation: d.bindingLocation, forOfLabel: d.forOfLabel,
	}, loc);
	loop.resolvedSym = rawSym;
	return loop;
}

function stepAsyncIterator(stmt: Node, d: ForOfStmtData, iterType: Type, loc: SourceLocation, ctx: TransformContext): Node[] {
	const held = peelTransparentInstance(iterType);
	const nextFn = getProperty(held, "next");
	if (nextFn == null || nextFn.typeReturn == null || !isAwaitable(nextFn.typeReturn)) throw new Error("internal: a for-await over '" + typeDisplayName(iterType) + "' found no async next()");
	const resultType = awaitedType(nextFn.typeReturn)!;
	const itemType = asyncIteratorYield(iterType)!;
	const returnField = getProperty(held, "return");

	const iterSym = freshOwnedSym(ctx, "forAwait", iterType);
	const closingSym = freshTempSym(ctx, "closing", booleanType());
	setFlag(closingSym, SymbolFlag.Mutable);
	const iterDecl = makeVarDecl(iterSym.name, d.forOfIterable, DeclKind.Const, loc);
	iterDecl.resolvedSym = iterSym;
	const closingDecl = makeVarDecl(closingSym.name, makeBool(false, loc), DeclKind.Let, loc);
	closingDecl.resolvedSym = closingSym;
	const setClosing = (on: boolean): Node => makeExprStmt(makeAssign(makeIdentResolved(closingSym, loc), makeBool(on, loc), loc), loc);

	const step = makeMember(makeIdentResolved(iterSym, loc), "next", loc);
	step.nodeType = nextFn;
	const stepCall = makeCall(step, [], loc);
	stepCall.nodeType = nextFn.typeReturn;
	const resultSym = freshOwnedSym(ctx, "forAwaitStep", resultType);
	const resultDecl = makeVarDecl(resultSym.name, awaitOf(stepCall, resultType, loc, ctx), DeclKind.Const, loc);
	resultDecl.resolvedSym = resultSym;
	const done = makeMember(makeIdentResolved(resultSym, loc), "done", loc);
	done.nodeType = booleanType();
	const value = makeMember(makeIdentResolved(resultSym, loc), "value", loc);
	value.nodeType = itemType;

	const loopBody = makeBlock([
		setClosing(false),
		resultDecl,
		makeIf(done, makeBlock([makeBreak(loc)], loc), null as unknown as Node, loc),
		setClosing(true),
		bindElement(d, stmt.resolvedSym, value, loc),
		d.forOfBody,
	], loc);
	const loop = makeWhile(makeBool(true, loc), loopBody, loc);
	(loop.data as WhileStmtData).whileLabel = d.forOfLabel;

	const present = makeMember(makeIdentResolved(iterSym, loc), "return", loc);
	present.nodeType = returnField;
	const callee = makeMember(makeIdentResolved(iterSym, loc), "return", loc);
	callee.nodeType = isMaybeType(returnField) ? returnField.typeReturn : withoutNullMember(returnField);
	const closeCall = makeCall(callee, [], loc);
	closeCall.nodeType = callee.nodeType!.typeReturn;
	const close = makeIf(makeBinary(present, "!==", makeNull(loc), loc), makeBlock([makeExprStmt(awaitOf(closeCall, awaitedType(closeCall.nodeType)!, loc, ctx), loc)], loc), null as unknown as Node, loc);
	const closeIfLeft = makeIf(makeIdentResolved(closingSym, loc), makeBlock([close], loc), null as unknown as Node, loc);

	return [iterDecl, closingDecl, makeTryFinally(makeBlock([loop], loc), makeBlock([closeIfLeft], loc), loc)];
}

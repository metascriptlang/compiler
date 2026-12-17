// `for await (x of source)`. An async iterator is stepped with `await it.next()` and closed with
// `await it.return()` when the body leaves early; any other iterable keeps its for-of and awaits
// each element before the body binds it.

import { Node, NodeKind, DeclKind, SourceLocation, Type, Symbol, ForOfStmtData, WhileStmtData, createNodeAt } from "../../ast/node";
import { TransformContext, ModuleFact, freshTempSym, freshOwnedSym, noteFact } from "../context";
import { setFlag, SymbolFlag } from "../../checker/symbol";
import { walkExpandBlocks } from "../walker";
import {
	asyncIteratorYield, awaitedType, booleanType, isAwaitable, isMaybeType, iterableElemType, peelTransparentInstance, getProperty, withoutNullMember, typeDisplayName,
} from "../../checker/types";
import {
	makeIdentResolved, makeVarDecl, makeBlock, makeIf, makeWhile, makeBinary, makeAssign, makeExprStmt, makeMember, makeCall, makeBool, makeNull, makeBreak, makeTryFinally, takeOverDecl, makeUnary,
} from "../util";
import { stepValueRead } from "../lowering/forOfLower";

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

function bindElement(d: ForOfStmtData, sym: Symbol | null, value: Node, loc: SourceLocation, ctx: TransformContext): Node {
	if (d.forOfPattern != null) {
		return createNodeAt(NodeKind.DestructuringDecl, { destrPattern: d.forOfPattern, destrInit: value, destrIsConst: d.forOfIsConst, destrType: "" }, loc);
	}
	if (sym == null) throw new Error("internal: a for-await binding reached the lowering with no symbol");
	const decl = makeVarDecl(d.forOfBinding, value, d.forOfIsConst ? DeclKind.Const : DeclKind.Let, loc);
	decl.resolvedSym = sym;
	takeOverDecl(ctx, decl, sym);
	return decl;
}

export function expandForAwait(stmt: Node, ctx: TransformContext): Node[] {
	if (stmt.kind != NodeKind.ForOfStmt) return [stmt];
	const d = stmt.data as ForOfStmtData;
	if (!d.forOfAwait) return [stmt];
	const loc = stmt.location;
	const iterType = d.forOfIterable.nodeType!;
	if (asyncIteratorYield(iterType) == null) return [awaitEachElement(stmt, d, loc, ctx)];
	return stepAsyncIterator(stmt, d, iterType, loc, ctx);
}

function awaitEachElement(stmt: Node, d: ForOfStmtData, loc: SourceLocation, ctx: TransformContext): Node {
	const rawType = iterableElemType(d.forOfIterable.nodeType);
	if (!isAwaitable(rawType)) {
		d.forOfAwait = false;
		return stmt;
	}
	const rawSym = freshOwnedSym(ctx, "awaitEach", rawType);
	const value = awaitOf(makeIdentResolved(rawSym, loc), awaitedType(rawType)!, loc, ctx);
	const body = makeBlock([bindElement(d, stmt.resolvedSym, value, loc, ctx), d.forOfBody], loc);
	const loop = createNodeAt(NodeKind.ForOfStmt, {
		forOfBinding: rawSym.name, forOfIsConst: true, forOfIterable: d.forOfIterable, forOfBody: body,
		forOfPattern: null as unknown as Node, bindingLocation: d.bindingLocation, forOfLabel: d.forOfLabel, forOfAwait: false,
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
	const value = stepValueRead(resultSym, resultType, false, itemType, loc);

	const loopBody = makeBlock([
		setClosing(false),
		resultDecl,
		makeIf(done, makeBlock([makeBreak(loc)], loc), null as unknown as Node, loc),
		setClosing(true),
		bindElement(d, stmt.resolvedSym, value, loc, ctx),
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

export interface SteppedAsyncDelegate {
	stmts: Node[];
	result: Symbol;
	resultType: Type;
}

// `const r = yield* source` in an async generator: the source is stepped with `await next()` until its result is
// done, each value goes through `each`, and the source is closed with `await return()` when the generator leaves
// early. The result that finished it stays in `result` for r to read.
export function stepAsyncDelegate(source: Node, each: (value: Node) => Node[], loc: SourceLocation, ctx: TransformContext): SteppedAsyncDelegate {
	const iterType = source.nodeType!;
	const held = peelTransparentInstance(iterType);
	const nextFn = getProperty(held, "next");
	if (nextFn == null || nextFn.typeReturn == null || !isAwaitable(nextFn.typeReturn)) throw new Error("internal: a yield* over '" + typeDisplayName(iterType) + "' found no async next()");
	const resultType = awaitedType(nextFn.typeReturn)!;
	const itemType = asyncIteratorYield(iterType)!;
	const returnField = getProperty(held, "return");
	const iterSym = freshOwnedSym(ctx, "agenDelegate", iterType);
	const liveSym = freshTempSym(ctx, "agenLive", booleanType());
	setFlag(liveSym, SymbolFlag.Mutable);
	const resultSym = freshOwnedSym(ctx, "agenDelegateStep", resultType);
	setFlag(resultSym, SymbolFlag.Mutable);
	const decl = (sym: Symbol, init: Node, kind: DeclKind): Node => {
		const d = makeVarDecl(sym.name, init, kind, loc);
		d.resolvedSym = sym;
		return d;
	};
	const step = (): Node => {
		const callee = makeMember(makeIdentResolved(iterSym, loc), "next", loc);
		callee.nodeType = nextFn;
		const call = makeCall(callee, [], loc);
		call.nodeType = nextFn.typeReturn;
		return awaitOf(call, resultType, loc, ctx);
	};
	const done = (): Node => {
		const d = makeMember(makeIdentResolved(resultSym, loc), "done", loc);
		d.nodeType = booleanType();
		return d;
	};
	const setLive = (on: boolean): Node => makeExprStmt(makeAssign(makeIdentResolved(liveSym, loc), makeBool(on, loc), loc), loc);
	const body: Node[] = [setLive(true)];
	for (const s of each(stepValueRead(resultSym, resultType, false, itemType, loc))) body.push(s);
	body.push(setLive(false));
	body.push(makeExprStmt(makeAssign(makeIdentResolved(resultSym, loc), step(), loc), loc));
	const notDone = makeUnary("!", done(), loc);
	notDone.nodeType = booleanType();
	const loop = makeWhile(notDone, makeBlock(body, loc), loc);
	const present = makeMember(makeIdentResolved(iterSym, loc), "return", loc);
	present.nodeType = returnField;
	const callee = makeMember(makeIdentResolved(iterSym, loc), "return", loc);
	callee.nodeType = isMaybeType(returnField) ? returnField.typeReturn : withoutNullMember(returnField);
	const closeCall = makeCall(callee, [], loc);
	closeCall.nodeType = callee.nodeType!.typeReturn;
	const close = makeIf(makeBinary(present, "!==", makeNull(loc), loc), makeBlock([makeExprStmt(awaitOf(closeCall, awaitedType(closeCall.nodeType)!, loc, ctx), loc)], loc), null as unknown as Node, loc);
	const closeIfLeft = makeIf(makeIdentResolved(liveSym, loc), makeBlock([close], loc), null as unknown as Node, loc);
	return {
		stmts: [
			decl(iterSym, source, DeclKind.Const),
			decl(liveSym, makeBool(false, loc), DeclKind.Let),
			decl(resultSym, step(), DeclKind.Let),
			makeTryFinally(makeBlock([loop], loc), makeBlock([closeIfLeft], loc), loc),
		],
		result: resultSym,
		resultType,
	};
}

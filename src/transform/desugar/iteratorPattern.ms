// Array pattern over an iterator: `const [a, b = 1, , ...rest] = gen()`.
// One next() per element, a hole consumes one, a rest drains, and the iterator is
// closed when the pattern ends before it does.

import { Node, NodeKind, DeclKind, SourceLocation, Type, Symbol, TryCatchStmtData, createNodeAt } from "../../ast/node";
import { TransformContext, freshTempSym, freshOwnedSym } from "../context";
import { setFlag, SymbolFlag } from "../../checker/symbol";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { nullishLowered } from "../coercion/nullishCoalesce";
import { boundPushStmt } from "./arraySpreadLower";
import { cloneIfPure } from "../place";
import {
	booleanType, getIteratorNextFnType, getIteratorReturnFnType, isMaybeType, peelTransparentInstance, destrRestElemType, isUnresolvedType, typeDisplayName,
} from "../../checker/types";
import {
	makeIdentResolved, makeVarDecl, makeBlock, makeIf, makeWhile, makeUnary, makeBinary, makeAssign, makeExprStmt, makeMember, makeCall,
	makeBool, makeNull, makeConditional, makeTryFinally,
} from "../util";

export interface IteratorElement {
	bound: boolean;
	name: string;
	fallback: Node | null;
	fallbackType: Type | null;
	bindingMayThrow: boolean;
	bind: (value: Node, items: Node[]) => void;
}

export interface IteratorRest {
	bind: (value: Node, items: Node[]) => void;
}

function nextCall(iterSym: Symbol, resultType: Type, loc: SourceLocation): Node {
	const step = makeMember(makeIdentResolved(iterSym, loc), "next", loc);
	step.nodeType = getIteratorNextFnType(peelTransparentInstance(iterSym.symbolType));
	const call = makeCall(step, [], loc);
	call.nodeType = resultType;
	return call;
}

function closeIterator(iterSym: Symbol, loc: SourceLocation): Node {
	const retType = getIteratorReturnFnType(peelTransparentInstance(iterSym.symbolType));
	const field = (): Node => makeMember(makeIdentResolved(iterSym, loc), "return", loc);
	const present = field();
	present.nodeType = retType;
	const callee = field();
	callee.nodeType = retType != null && isMaybeType(retType) ? retType.typeReturn : retType;
	const call = makeCall(callee, [], loc);
	call.nodeType = callee.nodeType != null ? callee.nodeType.typeReturn : null;
	return makeIf(makeBinary(present, "!==", makeNull(loc), loc), makeBlock([makeExprStmt(call, loc)], loc), null as unknown as Node, loc);
}

function swallowingCatch(tryBody: Node, loc: SourceLocation): Node {
	const n = makeTryFinally(tryBody, null as unknown as Node, loc);
	(n.data as TryCatchStmtData).hasCatchClause = true;
	return n;
}

export function defaultMayThrow(fallback: Node | null): boolean {
	return fallback != null && fallback.kind != NodeKind.NullLiteral && cloneIfPure(fallback) == null;
}

function reassignable(sym: Symbol): Symbol {
	setFlag(sym, SymbolFlag.Mutable);
	return sym;
}

export function lowerIteratorPattern(
	source: Node, elements: IteratorElement[], rest: IteratorRest | null,
	loc: SourceLocation, ctx: TransformContext, items: Node[]
): void {
	const iterType = source.nodeType!;
	const nextFnType = getIteratorNextFnType(peelTransparentInstance(iterType));
	if (nextFnType == null || nextFnType.typeReturn == null) throw new Error("internal: an array pattern over an iterator found no next() on '" + typeDisplayName(iterType) + "'");
	const resultType = nextFnType.typeReturn;
	const itemType = resultType.typeChildren != null && resultType.typeChildren.length > 0 ? resultType.typeChildren[0] : null;
	if (itemType == null || isUnresolvedType(itemType)) throw new Error("internal: an array pattern over an iterator found no element type");

	const iterSym = freshOwnedSym(ctx, "destr", iterType);
	const openSym = reassignable(freshTempSym(ctx, "open", booleanType()));
	const iterDecl = makeVarDecl(iterSym.name, source, DeclKind.Const, loc);
	iterDecl.resolvedSym = iterSym;
	const openDecl = makeVarDecl(openSym.name, makeBool(true, loc), DeclKind.Let, loc);
	openDecl.resolvedSym = openSym;
	items.push(iterDecl);
	items.push(openDecl);

	const open = (on: boolean): Node => makeExprStmt(makeAssign(makeIdentResolved(openSym, loc), makeBool(on, loc), loc), loc);
	if (elements.some((element: IteratorElement): boolean => element.bindingMayThrow)) {
		const closeOnThrow = makeIf(makeIdentResolved(openSym, loc), makeBlock([open(false), swallowingCatch(makeBlock([closeIterator(iterSym, loc)], loc), loc)], loc), null as unknown as Node, loc);
		items.push(createNodeAt(NodeKind.DeferStmt, { deferExpr: makeBlock([closeOnThrow], loc) }, loc));
		ctx.deferPending = true;
	}
	const doneOf = (sym: Symbol): Node => makeMember(makeIdentResolved(sym, loc), "done", loc);
	const valueOf = (sym: Symbol): Node => {
		const read = makeMember(makeIdentResolved(sym, loc), "value", loc);
		read.nodeType = itemType;
		return read;
	};
	const stepInto = (previous: Symbol | null): Symbol => {
		const resultSym = freshOwnedSym(ctx, "destrStep", resultType);
		let advance = nextCall(iterSym, resultType, loc);
		if (previous != null) {
			const wasOpen = freshTempSym(ctx, "wasOpen", booleanType());
			const wasOpenDecl = makeVarDecl(wasOpen.name, makeIdentResolved(openSym, loc), DeclKind.Const, loc);
			wasOpenDecl.resolvedSym = wasOpen;
			items.push(wasOpenDecl);
			advance = makeConditional(makeIdentResolved(wasOpen, loc), advance, makeIdentResolved(previous, loc), loc);
			advance.nodeType = resultType;
		}
		items.push(open(false));
		const resultDecl = makeVarDecl(resultSym.name, advance, DeclKind.Const, loc);
		resultDecl.resolvedSym = resultSym;
		items.push(resultDecl);
		items.push(makeIf(doneOf(resultSym), makeBlock([], loc), makeBlock([open(true)], loc), loc));
		return resultSym;
	};

	let latest: Symbol | null = null;
	for (let i = 0; i < elements.length; i += 1) {
		const element = elements[i];
		latest = stepInto(latest);
		if (!element.bound) continue;
		let bound = valueOf(latest);
		if (element.fallback != null) {
			const present = nullishLowered(bound, cloneNodeKeepSem(element.fallback), loc, element.fallbackType, ctx);
			bound = makeConditional(doneOf(latest), element.fallback, present, loc);
			bound.nodeType = element.fallbackType;
		} else {
			const exhausted = createNodeAt(NodeKind.UnreachableStmt, { unreachableMsg: "the iterator ended before the array pattern bound '" + element.name + "'" }, loc);
			items.push(makeIf(doneOf(latest), makeBlock([exhausted], loc), makeBlock([], loc), loc));
		}
		element.bind(bound, items);
	}
	if (rest != null) {
		latest = stepInto(latest);
		const restType = destrRestElemType(iterType);
		if (restType == null) throw new Error("internal: a rest element over an iterator found no array type");
		const accSym = reassignable(freshOwnedSym(ctx, "destrRest", restType));
		const empty = createNodeAt(NodeKind.ArrayLiteral, { elements: [] }, loc);
		empty.nodeType = restType;
		const accDecl = makeVarDecl(accSym.name, empty, DeclKind.Let, loc);
		accDecl.resolvedSym = accSym;
		items.push(accDecl);
		const currentSym = reassignable(freshOwnedSym(ctx, "destrStep", resultType));
		const currentDecl = makeVarDecl(currentSym.name, makeIdentResolved(latest, loc), DeclKind.Let, loc);
		currentDecl.resolvedSym = currentSym;
		items.push(currentDecl);
		const accRef = makeIdentResolved(accSym, loc);
		const push = ctx.jsBackend
			? makeExprStmt(makeCall(makeMember(accRef, "push", loc), [valueOf(currentSym)], loc), loc)
			: boundPushStmt(accRef, valueOf(currentSym), ctx, loc);
		const advance = makeExprStmt(makeAssign(makeIdentResolved(currentSym, loc), nextCall(iterSym, resultType, loc), loc), loc);
		const body = [push, open(false), advance, makeIf(doneOf(currentSym), makeBlock([], loc), makeBlock([open(true)], loc), loc)];
		items.push(makeWhile(makeUnary("!", doneOf(currentSym), loc), makeBlock(body, loc), loc));
		rest.bind(makeIdentResolved(accSym, loc), items);
	} else {
		items.push(makeIf(makeIdentResolved(openSym, loc), makeBlock([open(false), closeIterator(iterSym, loc)], loc), null as unknown as Node, loc));
	}
}

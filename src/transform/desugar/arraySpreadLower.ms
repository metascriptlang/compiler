// [...a, x, ...b] becomes an accumulator filled by push loops (C backend; JS keeps
// native spread). Elements are pushed into an accumulator of the literal's own type,
// so the rewrite never crosses the Vec<T> / T[] boundary.
//
//   const b: Vec<int32> = [...a, 3];
//     → const $sps0 = a; let $spa1 = [];
//       reserveMore($spa1, $sps0.length + 1); appendBlock($spa1, $sps0);
//       $spa1.push(3);
//       const b: Vec<int32> = $spa1;
//
// A source of hook-free elements is block-copied into capacity reserved for it and the plain
// elements after it; any other array source reserves the same capacity and keeps its element
// loop (`$spa1.push($sps0[$spi2])`), so each element copy runs its copy hook. The Raiser
// keeps the loop alone.

import {
	Node, NodeKind, NodeFlag, DeclKind, SourceLocation, createNode,
	ArrayLiteralData, SpreadExprData, IdentifierData, Type, TypeKind, Symbol,
} from "../../ast/node";
import { TransformContext, freshTempSym, reportTransformError } from "../context";
import { int32Type, voidType, isPrimitiveKind, peelTransparentInstance, typeDisplayName } from "../../checker/types";
import { findAllExtensionsByName, findFirstMatchingExt } from "../../checker/context";
import { lowerExtNode } from "../lowering/extensionMethodLower";
import { walkExpandBlocks, walkOnceEvaluated, OnceEvalState } from "../walker";
import {
	makeVarDecl, makeIdentResolved, makeCall, makeMember, makeExprStmt, makeBlock,
	makeWhile, makeBinary, makeNumber, makeArrayAccess, makeHiddenAddr, makeHiddenDeref, syntheticToken, compilerProcRef, counterType, makeCounterStep,
} from "../util";

export function isLowerableSpreadLiteral(node: Node): boolean {
	if (node.kind != NodeKind.ArrayLiteral) return false;
	const t = node.nodeType;
	if (t == null) return false;
	let bare = t;
	if (bare.kind == TypeKind.Ref && bare.typeReturn != null) bare = bare.typeReturn;
	if (bare.kind != TypeKind.Array) return false;
	const d = node.data as ArrayLiteralData;
	for (const e of d.elements) {
		if (e != null && e.kind == NodeKind.SpreadExpr) return true;
	}
	return false;
}

function collectLeadingSpreadLiterals(stmt: Node, out: Node[]): void {
	const st: OnceEvalState = { effectSeen: false };
	walkOnceEvaluated(stmt, st, (n: Node, effectBefore: boolean): void => {
		if (!effectBefore && isLowerableSpreadLiteral(n)) out.push(n);
	});
}

function typedRef(sym: Symbol, t: Type | null, loc: SourceLocation): Node {
	const ref = makeIdentResolved(sym, loc);
	ref.nodeType = t;
	return ref;
}

function isRefArray(t: Type | null): boolean {
	const u = t != null ? peelTransparentInstance(t) : null;
	return u != null && u.kind == TypeKind.Ref && u.typeReturn != null && u.typeReturn.kind == TypeKind.Array;
}

export function bareArrayType(t: Type | null): Type | null {
	if (t == null) return null;
	const u = peelTransparentInstance(t);
	return u.kind == TypeKind.Ref && u.typeReturn != null ? u.typeReturn : u;
}

function tupleSource(t: Type | null): Type | null {
	const u = t != null ? peelTransparentInstance(t) : null;
	return u != null && u.kind == TypeKind.Tuple ? u : null;
}

function isIndexedSource(t: Type | null): boolean {
	const u = bareArrayType(t);
	return u != null && (u.kind == TypeKind.Array || u.kind == TypeKind.SizedArray || u.kind == TypeKind.Span || u.kind == TypeKind.String);
}

export function viewRef(sym: Symbol, t: Type | null, loc: SourceLocation): Node {
	if (!isRefArray(t)) return typedRef(sym, t, loc);
	const deref = makeHiddenDeref(typedRef(sym, t, loc), loc);
	deref.nodeType = bareArrayType(t);
	return deref;
}

// The push a written `acc.push(value)` binds, in the shape extension lowering gives it, so the element
// type decides whether the push counts it and a caller after that pass (ternary hoisting) emits it too.
// It is read from the prelude's extensions, which every module's call resolves against once checking
// is done, so the answer does not follow the order the prelude's own modules were checked in.
export function boundPushStmt(acc: Node, value: Node, ctx: TransformContext, loc: SourceLocation): Node {
	const accT = acc.nodeType != null ? peelTransparentInstance(acc.nodeType) : null;
	const checked = ctx.checkerCtx!;
	const system = checked.preludeCtx != null ? checked.preludeCtx : checked;
	const ext = accT != null ? findFirstMatchingExt(findAllExtensionsByName(system.extensionRegistry, "push"), accT) : null;
	if (ext == null || ext.sym == null) throw new Error(`internal: no push extension takes the '${typeDisplayName(acc.nodeType)}' a spread or rest element fills`);
	const method = makeMember(acc, "push", loc);
	method.resolvedSym = ext.sym;
	method.flags = method.flags.incl(NodeFlag.BoundSym);
	const call = makeCall(method, [value], loc);
	call.resolvedSym = ext.sym;
	call.flags = call.flags.incl(NodeFlag.ExtCall);
	call.nodeType = voidType();
	return makeExprStmt(lowerExtNode(call, ctx), loc);
}

function pushStmt(accSym: Symbol, accT: Type | null, arg: Node, ctx: TransformContext, loc: SourceLocation): Node {
	return boundPushStmt(typedRef(accSym, accT, loc), arg, ctx, loc);
}

function plainRunAfter(elements: Node[], index: number): number {
	let count = 0;
	for (let i = index + 1; i < elements.length; i += 1) {
		const e = elements[i];
		if (e == null) continue;
		if (e.kind == NodeKind.SpreadExpr) break;
		count += 1;
	}
	return count;
}

export function accumulatorCall(name: string, accSym: Symbol, accT: Type | null, arg: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const acc = typedRef(accSym, accT, loc);
	const target = isRefArray(accT) ? acc : makeHiddenAddr(acc, loc);
	return makeExprStmt(makeCall(compilerProcRef(ctx, name, loc), [target, arg], loc), loc);
}

export function beginSpreadLiteral(lit: Node, ctx: TransformContext, out: Node[]): Symbol {
	const litT = lit.nodeType;
	const loc = lit.location;
	const accSym = freshTempSym(ctx, "spra", litT);
	const emptyLit = createNode(NodeKind.ArrayLiteral, { elements: [] }, syntheticToken(loc));
	emptyLit.nodeType = litT;
	const accDecl = makeVarDecl(accSym.name, emptyLit, DeclKind.Let, loc);
	accDecl.resolvedSym = accSym;
	accDecl.nodeType = litT;
	out.push(accDecl);
	return accSym;
}

// Appends element `at` of the literal to the accumulator: a push, or the copy of a spread's source.
export function expandSpreadElement(lit: Node, at: number, accSym: Symbol, ctx: TransformContext, out: Node[]): void {
	const litT = lit.nodeType;
	const loc = lit.location;
	const d = lit.data as ArrayLiteralData;
	const litBare = bareArrayType(litT);
	const accElem = litBare != null ? litBare.typeReturn : null;
	const e = d.elements[at];
	if (e == null) return;
	if (e.kind != NodeKind.SpreadExpr) {
		out.push(pushStmt(accSym, litT, e, ctx, loc));
		return;
	}
	const sd = e.data as SpreadExprData;
	const srcT = sd.spreadArg.nodeType;
	const tuple = tupleSource(srcT);
	if (tuple == null && !isIndexedSource(srcT)) {
		reportTransformError(ctx, `a spread of '${typeDisplayName(srcT)}' is unsupported on this backend: spread an array, a tuple or a string`, sd.spreadArg.location);
		return;
	}
	const srcSym = freshTempSym(ctx, "sprs", srcT);
	const srcDecl = makeVarDecl(srcSym.name, sd.spreadArg, DeclKind.Const, loc);
	srcDecl.resolvedSym = srcSym;
	srcDecl.nodeType = srcT;
	out.push(srcDecl);
	if (tuple != null) {
		for (let i = 0; i < tuple.typeChildren.length; i += 1) {
			const item = makeArrayAccess(typedRef(srcSym, srcT, loc), makeNumber(i, loc), loc);
			item.nodeType = tuple.typeChildren[i];
			out.push(pushStmt(accSym, litT, item, ctx, loc));
		}
		return;
	}
	const bareSrc = bareArrayType(srcT);
	const srcElem = bareSrc != null ? bareSrc.typeReturn : null;
	if (!ctx.raiserBackend && bareSrc != null && bareSrc.kind == TypeKind.Array) {
		const length = makeMember(viewRef(srcSym, srcT, loc), "length", loc);
		length.nodeType = int32Type();
		const extra = plainRunAfter(d.elements, at);
		const room = extra == 0 ? length : makeBinary(length, "+", makeNumber(extra, loc), loc);
		room.nodeType = int32Type();
		out.push(accumulatorCall("msGenericArrayReserveMore", accSym, litT, room, loc, ctx));
		if (srcElem != null && accElem != null && isPrimitiveKind(srcElem.kind) && srcElem.kind == accElem.kind) {
			out.push(accumulatorCall("msGenericArrayAppendBlock", accSym, litT, viewRef(srcSym, srcT, loc), loc, ctx));
			return;
		}
	}
	const indexType = counterType(ctx);
	const iSym = freshTempSym(ctx, "spri", indexType);
	const iDecl = makeVarDecl(iSym.name, makeNumber(0, loc), DeclKind.Let, loc);
	iDecl.resolvedSym = iSym;
	iDecl.nodeType = indexType;
	out.push(iDecl);
	const elemAccess = makeArrayAccess(viewRef(srcSym, srcT, loc), typedRef(iSym, indexType, loc), loc);
	elemAccess.nodeType = srcElem;
	const bodyStmts = [pushStmt(accSym, litT, elemAccess, ctx, loc), makeCounterStep(iSym, indexType, loc)];
	const lenMember = makeMember(viewRef(srcSym, srcT, loc), "length", loc);
	lenMember.nodeType = int32Type();
	const cond = makeBinary(typedRef(iSym, indexType, loc), "<", lenMember, loc);
	out.push(makeWhile(cond, makeBlock(bodyStmts, loc), loc));
}

export function endSpreadLiteral(lit: Node, accSym: Symbol): void {
	const litData: IdentifierData = { name: accSym.name };
	lit.kind = NodeKind.Identifier;
	lit.data = litData;
	lit.resolvedSym = accSym;
}

export function expandSpreadLiteral(lit: Node, ctx: TransformContext, out: Node[]): void {
	const accSym = beginSpreadLiteral(lit, ctx, out);
	const d = lit.data as ArrayLiteralData;
	for (let at = 0; at < d.elements.length; at += 1) expandSpreadElement(lit, at, accSym, ctx, out);
	endSpreadLiteral(lit, accSym);
}

function expandLeading(stmt: Node, ctx: TransformContext): Node[] {
	const lits: Node[] = [];
	collectLeadingSpreadLiterals(stmt, lits);
	return expandBefore(stmt, lits, ctx);
}

function expandBefore(stmt: Node, lits: Node[], ctx: TransformContext): Node[] {
	if (lits.length == 0) return [stmt];
	const out: Node[] = [];
	for (const lit of lits) expandSpreadLiteral(lit, ctx, out);
	out.push(stmt);
	return out;
}

export function lowerArraySpread(program: Node, ctx: TransformContext): Node {
	walkExpandBlocks(program, expandLeading, ctx);
	return program;
}

import { Node, NodeKind, NodeFlag, ArrayAccessData, BinaryExprData, UpdateExprData, MemberExprData, SpreadExprData, NewExprData, CallExprData, SourceLocation, Type, TypeKind, DeclKind } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { isRoutineNode } from "../../ast/shape";
import { TransformContext, freshTempSym } from "../context";
import { addError } from "../../checker/context";
import { peelTransparentInstance, unknownType, peelToRepr, isIntegerType, isFloatType, isWideInteger } from "../../checker/types";
import { walkNode, walkWithinStatement, walkExpandBlocks } from "../walker";
import { isAssignOp } from "../../ast/operators";
import { makeBinary, makeCall, makeMember, makeArrayAccess, makeAssign, makeVarDecl, makeNull, makeNumber, makeConditional, jsGlobalProcRef, makeIdentResolved, compilerProcRef, isRuntimeProcCall, indexCannotLeave } from "../util";
import { cloneIfPure } from "../place";
import { asUnknown } from "./nullishCoalesce";

export function lowerAccessJS(program: Node, ctx: TransformContext): Node {
	const lowered = walkNode(program, (node: Node): Node => rewriteAccess(node, ctx));
	walkExpandBlocks(lowered, (stmt: Node, c: TransformContext): Node[] => holdPlacesStmt(stmt, c), ctx);
	return walkNode(lowered, (node: Node): Node => refuseUnheldPlace(node, ctx));
}

function rewriteAccess(node: Node, ctx: TransformContext): Node {
	if (node.kind == NodeKind.ArrayAccess) return checkedAccess(node, ctx);
	if (node.kind == NodeKind.MemberExpr) return spanLength(node);
	if (node.kind == NodeKind.SpreadExpr) return spreadSpanValues(node, ctx);
	if (node.kind == NodeKind.NewExpr) return checkedCount(node, ctx);
	return node;
}

function checkedCount(node: Node, ctx: TransformContext): Node {
	const d = node.data as NewExprData;
	if (d.newArguments.length != 1 || node.nodeType == null) return node;
	let t = peelTransparentInstance(node.nodeType);
	if (t.kind == TypeKind.Ref && t.typeReturn != null) t = peelTransparentInstance(t.typeReturn);
	if (t.kind != TypeKind.Array) return node;
	d.newArguments[0] = makeCall(compilerProcRef(ctx, "msChkCount", node.location), [d.newArguments[0]], node.location);
	return node;
}

function holdPlacesStmt(stmt: Node, ctx: TransformContext): Node[] {
	const temps: Node[] = [];
	holdPlaces(stmt, temps, ctx);
	const read = walkWithinStatement(stmt, (node: Node): Node => heldPlace(node, temps, ctx));
	temps.push(walkWithinStatement(read, (node: Node): Node => isRuntimeProcCall(node, "msOverflowI32") ? inlineOverflowCheck(node, temps, ctx) : inlineIndexCheck(node, temps, ctx)));
	return temps;
}

function holdPlaces(node: Node, temps: Node[], ctx: TransformContext): void {
	if (node == null) return;
	forEachChild(node, (c: Node): void => {
		if (c == null) return;
		if (isRoutineNode(c) || c.kind == NodeKind.BlockStmt) return;
		holdPlaces(c, temps, ctx);
	});
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (isAssignOp(d.operator)) d.left = heldPlace(d.left, temps, ctx);
	} else if (node.kind == NodeKind.UpdateExpr) {
		const d = node.data as UpdateExprData;
		d.updateArg = heldPlace(d.updateArg, temps, ctx);
	}
}

function inlineIndexCheck(node: Node, temps: Node[], ctx: TransformContext): Node {
	if (!isRuntimeProcCall(node, "msChkIndex")) return node;
	const args = (node.data as CallExprData).arguments;
	const loc = node.location;
	const truncated = truncatedBeforeBigInt(args[0]);
	if (truncated != null) args[0] = truncated;
	const repr = peelToRepr(args[0].nodeType);
	const wide = truncated == null && isWideInteger(repr);
	if (truncated == null && !wide && !isIntegerType(repr) && !isFloatType(repr)) return node;
	const len = cloneIfPure(args[1]);
	const lenAgain = cloneIfPure(args[1]);
	if (len == null || lenAgain == null) return node;
	let read: () => Node;
	let first: Node;
	if (cloneIfPure(args[0]) != null) {
		const index = args[0];
		first = index;
		read = (): Node => cloneIfPure(index) as Node;
	} else {
		const sym = freshTempSym(ctx, "idx", unknownType());
		const decl = makeVarDecl(sym.name, makeNull(loc), DeclKind.Var, loc);
		decl.resolvedSym = sym;
		decl.nodeType = sym.symbolType;
		temps.push(decl);
		first = makeAssign(makeIdentResolved(sym, loc), asUnknown(args[0], loc), loc);
		first.nodeType = sym.symbolType;
		read = (): Node => makeIdentResolved(sym, loc);
	}
	const inRange = makeBinary(makeBinary(first, ">=", makeNumber(0, loc), loc), "&&", makeBinary(read(), "<", len, loc), loc);
	const value = wide ? makeCall(jsGlobalProcRef(ctx, "Number", loc), [read()], loc) : read();
	const fail = makeCall(compilerProcRef(ctx, "msIndexFail", loc), [read(), lenAgain], loc);
	const checked = makeConditional(inRange, value, fail, loc);
	checked.nodeType = node.nodeType;
	return checked;
}

/**
 * The `Math.trunc(..)` a number-to-int64 conversion wraps in `BigInt(..)`. Compared with a length as a double,
 * that integer selects the same element and fails the same indexes as its BigInt does.
 */
function truncatedBeforeBigInt(index: Node): Node | null {
	if (!isGlobalCall(index, "globalThis.BigInt")) return null;
	const inner = (index.data as CallExprData).arguments[0];
	if (inner.kind != NodeKind.CallExpr) return null;
	const callee = (inner.data as CallExprData).callee;
	if (callee.kind != NodeKind.MemberExpr || (callee.data as MemberExprData).property != "trunc") return null;
	return isGlobalRef((callee.data as MemberExprData).object, "globalThis.Math") ? inner : null;
}

function isGlobalCall(node: Node, name: string): boolean {
	if (node.kind != NodeKind.CallExpr) return false;
	const d = node.data as CallExprData;
	return d.arguments.length == 1 && isGlobalRef(d.callee, name);
}

function isGlobalRef(node: Node, name: string): boolean {
	return node.kind == NodeKind.Identifier && node.resolvedSym != null && node.resolvedSym.nativeName == name;
}

function inlineOverflowCheck(node: Node, temps: Node[], ctx: TransformContext): Node {
	const loc = node.location;
	const sym = freshTempSym(ctx, "int", unknownType());
	const decl = makeVarDecl(sym.name, makeNull(loc), DeclKind.Var, loc);
	decl.resolvedSym = sym;
	decl.nodeType = sym.symbolType;
	temps.push(decl);
	const read = (): Node => makeIdentResolved(sym, loc);
	const first = makeAssign(read(), asUnknown((node.data as CallExprData).arguments[0], loc), loc);
	first.nodeType = sym.symbolType;
	const exact = makeBinary(first, "===", makeBinary(read(), "|", makeNumber(0, loc), loc), loc);
	const fail = makeCall(compilerProcRef(ctx, "msOverflowI32", loc), [read()], loc);
	fail.nodeType = node.nodeType;
	const checked = makeConditional(exact, read(), fail, loc);
	checked.nodeType = node.nodeType;
	return checked;
}

function heldPlace(target: Node, temps: Node[], ctx: TransformContext): Node {
	const span = isRuntimeProcCall(target, "msSpanAt");
	if (!span && !isRuntimeProcCall(target, "msArrayAt")) return target;
	const args = (target.data as CallExprData).arguments;
	const loc = target.location;
	const held = args[0];
	const sym = freshTempSym(ctx, "place", unknownType());
	const decl = makeVarDecl(sym.name, makeNull(loc), DeclKind.Var, loc);
	decl.resolvedSym = sym;
	decl.nodeType = sym.symbolType;
	temps.push(decl);
	const first = makeAssign(makeIdentResolved(sym, loc), asUnknown(held, loc), loc);
	first.nodeType = sym.symbolType;
	const place = span
		? makeArrayAccess(makeMember(first, "base", loc), makeBinary(makeMember(makeIdentResolved(sym, loc), "off", loc), "+", checkedIndex(args[1], makeMember(makeIdentResolved(sym, loc), "len", loc), loc, ctx), loc), loc)
		: makeArrayAccess(first, checkedIndex(args[1], makeMember(makeIdentResolved(sym, loc), "length", loc), loc, ctx), loc);
	place.nodeType = target.nodeType;
	return place;
}

function refuseUnheldPlace(node: Node, ctx: TransformContext): Node {
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (isAssignOp(d.operator)) refuseReadOnlyPlace(d.left, ctx);
	} else if (node.kind == NodeKind.UpdateExpr) {
		refuseReadOnlyPlace((node.data as UpdateExprData).updateArg, ctx);
	}
	return node;
}

export function indexedType(arr: Node): Type | null {
	if (arr.nodeType == null) return null;
	let t = peelTransparentInstance(arr.nodeType);
	if (t.kind == TypeKind.Ref && t.typeReturn != null) t = peelTransparentInstance(t.typeReturn);
	if (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray || t.kind == TypeKind.Span) return t;
	return null;
}

function isSpan(arr: Node): boolean {
	const t = indexedType(arr);
	return t != null && t.kind == TypeKind.Span;
}

function spanLength(node: Node): Node {
	const d = node.data as MemberExprData;
	if (d.property == "length" && isSpan(d.object)) d.property = "len";
	return node;
}

function spreadSpanValues(node: Node, ctx: TransformContext): Node {
	const d = node.data as SpreadExprData;
	if (!isSpan(d.spreadArg)) return node;
	d.spreadArg = makeCall(compilerProcRef(ctx, "msSpanValues", node.location), [d.spreadArg], node.location);
	return node;
}

function isRange(index: Node): boolean {
	if (index.kind != NodeKind.BinaryExpr) return false;
	const op = (index.data as BinaryExprData).operator;
	return op == ".." || op == "...";
}

function checkedIndex(index: Node, len: Node, loc: SourceLocation, ctx: TransformContext): Node {
	return makeCall(compilerProcRef(ctx, "msChkIndex", loc), [index, len], loc);
}

function checkedSpanPlace(view: Node, index: Node, inBounds: boolean, loc: SourceLocation, ctx: TransformContext): Node | null {
	const lenView = cloneIfPure(view);
	const offView = cloneIfPure(view);
	if (lenView == null || offView == null) return null;
	const at = makeBinary(makeMember(offView, "off", loc), "+", inBounds ? numberIndex(index, loc, ctx) : checkedIndex(index, makeMember(lenView, "len", loc), loc, ctx), loc);
	return makeArrayAccess(makeMember(view, "base", loc), at, loc);
}

function numberIndex(index: Node, loc: SourceLocation, ctx: TransformContext): Node {
	return isWideInteger(peelToRepr(index.nodeType)) ? makeCall(jsGlobalProcRef(ctx, "Number", loc), [index], loc) : index;
}

function checkedArrayPlace(arr: Node, index: Node, loc: SourceLocation, ctx: TransformContext): Node | null {
	const arrAgain = cloneIfPure(arr);
	if (arrAgain != null) return makeArrayAccess(arr, checkedIndex(index, makeMember(arrAgain, "length", loc), loc, ctx), loc);
	const indexAgain = cloneIfPure(index);
	if (indexAgain == null) return null;
	const arrChecked = makeCall(compilerProcRef(ctx, "msChkArray", loc), [arr, index], loc);
	arrChecked.nodeType = arr.nodeType;
	return makeArrayAccess(arrChecked, indexAgain, loc);
}

function checkedAccess(node: Node, ctx: TransformContext): Node {
	const d = node.data as ArrayAccessData;
	const t = indexedType(d.array);
	if (isRange(d.index) || t == null) return node;
	const loc = node.location;
	const span = t.kind == TypeKind.Span;
	const inBounds = node.flags.has(NodeFlag.InBounds) || sizedIndexCannotLeave(t, d.index);
	if (inBounds && !span) return node;
	let access = span ? checkedSpanPlace(d.array, d.index, inBounds, loc, ctx) : checkedArrayPlace(d.array, d.index, loc, ctx);
	if (access == null) access = makeCall(compilerProcRef(ctx, span ? "msSpanAt" : "msArrayAt", loc), [d.array, d.index], loc);
	access.nodeType = node.nodeType;
	return access;
}

function sizedIndexCannotLeave(t: Type, index: Node): boolean {
	return t.kind == TypeKind.SizedArray && !isWideInteger(peelToRepr(index.nodeType)) && indexCannotLeave(index, t.typeValue);
}

function refuseReadOnlyPlace(target: Node, ctx: TransformContext): void {
	if (!isRuntimeProcCall(target, "msArrayAt") && !isRuntimeProcCall(target, "msSpanAt")) return;
	if (ctx.checkerCtx == null) return;
	const loc = target.location;
	addError(ctx.checkerCtx, "a write to an element needs its array or its index read twice to check the bound; hoist the array or the index into a local first", loc.line, loc.column);
}

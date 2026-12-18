// Span Lowering - Transforms HiddenStdConv (Array -> Span) into explicit struct initializers
//
// Pattern: standard reference implementation (handled during emission, but moved to Transform)
//
// Array -> Span: ObjectLiteral(SpanType, { data: arr.p->data, len: arr.len })
// SizedArray -> Span: ObjectLiteral(SpanType, { data: arr.data, len: N })
// String -> Span<char>: ObjectLiteral(SpanType, { data: msStringBytesOf(str), len: str.len })
//
// Also handles:
// - Zero-copy slicing: arr[start..end] with Span result → { data: arr.data + start, len: end - start }
// - Stack-promoted literals: HiddenStdConv(ArrayLiteral, Span<T>) → SizedArray temp on stack

import { Node, NodeKind, DeclKind, HiddenStdConvData, ArrayAccessData, BinaryExprData, ArrayLiteralData, CallExprData, ObjectLiteralData, VariableDeclData, ExprStmtData, ReturnStmtData, IfStmtData, ThrowStmtData, SwitchStmtData, AssertStmtData, MemberExprData, HiddenDerefData, TypeAssertionData, VariableDeclData, SourceLocation, makeLoc, Type, TypeKind } from "../../ast/node";
import { createSpan, createSizedArray, createArray, createPtr, createPrimitive, peelToStructOrUnion, skipModifier, typedArrayElement, declaredFieldType, isBrandDistinct, brandBase, isViewType } from "../../checker/types";
import { takesAddressAtCArg, nonNullMemberOfNullable } from "../../checker/compat";
import { TransformContext, freshTempSym, freshOwnedSym } from "../context";
import { walkNode, walkExpandBlocks, replaceInExpr, containsConditionalEval } from "../walker";
import { cloneIfPure, cloneSpanPath } from "../place";
import {
	makeMember, makeTypedObjectLiteral, makeNumber, makeBinary, makeCall,
	makeVarDecl, makeIdentResolved, makeHiddenAddr, isRuntimeProcSym,
	makeHiddenStdConv, compilerProcRef, generatedProcRef,
} from "../util";
import { overloadRoutine } from "../../checker/symbol";
import { parseInput, makeCtx, checkedCtx } from "../testUtil";
import { checkProgram } from "../../checker/checkPass";
import { isViewCall, viewCallSources } from "../../checker/effects";
import { cloneNodeKeepSem } from "../../monomorphize/clone";

// `final`: run after conditionalExprLower. The first run splits only sources it
// could make pure — one under a ternary arm or `&&` keeps its conversion node.
export function spanLower(program: Node, ctx: TransformContext, final: boolean): Node {
	walkNode(program, (node: Node): Node => wrapSpanCoercions(node, false));
	if (!ctx.jsBackend) walkExpandBlocks(program, stabilizeSpanSources, ctx);
	return walkNode(program, (node: Node): Node => {
		if (!ctx.jsBackend && !final && !splitsPure(node)) return node;
		// Zero-copy slicing: ArrayAccess with range index and Span result type
		if (node.kind == NodeKind.ArrayAccess) {
			return ctx.jsBackend ? lowerRangeAccessJS(node, ctx) : lowerRangeAccess(node, ctx);
		}

		if (node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv) {
			const d = node.data as HiddenStdConvData;
			const targetType = d.convType;
			if (targetType == null) return node;

			// Unwrap Var/out modifier — reference parity: var openArray → openArray
			let spanTarget = targetType;
			if ((spanTarget.kind == TypeKind.Var || spanTarget.kind == TypeKind.Sink || spanTarget.kind == TypeKind.Lent) && spanTarget.typeReturn != null) {
				spanTarget = spanTarget.typeReturn;
			}
			if (spanTarget.kind == TypeKind.Span) {
				let srcType = d.convExpr.nodeType;
				if (isBrandDistinct(srcType)) srcType = brandBase(srcType);
				if (srcType != null && srcType.kind == TypeKind.Ref && srcType.typeReturn != null) srcType = srcType.typeReturn;
				if (srcType != null && ctx.jsBackend) {
					const view = spanViewJS(d.convExpr, srcType, node.location, ctx);
					if (view != null) {
						view.nodeType = targetType;
						return view;
					}
				} else if (srcType != null) {
					const loc = node.location;

					// Stack-promoted literal: [1,2,3] → Span → SizedArray temp on stack.
					// A spread makes the length a run-time value: the literal is a Vec the Span views.
					if (d.convExpr.kind == NodeKind.ArrayLiteral) {
						if (!hasSpreadElement(d.convExpr)) return lowerLiteralToSpan(d.convExpr, targetType, ctx);
						srcType = createArray(spanTarget.typeReturn);
						d.convExpr.nodeType = srcType;
					}

					if (srcType.kind == TypeKind.Array) {
						return arraySpanLiteral(d.convExpr, spanTarget.typeReturn, targetType, loc, ctx);
					} else if (typedArrayElement(srcType) != null) {
						return typedArraySpan(d.convExpr, spanTarget.typeReturn, targetType, loc);
					} else if (srcType.kind == TypeKind.SizedArray) {
						// SizedArray -> Span: { data: arr.data, len: N }
						const dataExpr = makeMember(d.convExpr, "data", loc);
						const lenExpr = makeNumber(srcType.typeValue, loc);
						return spanLiteral(dataExpr, lenExpr, targetType, loc);
					} else if (srcType.kind == TypeKind.String) {
						// String -> Span<char>: { data: msStringBytesOf(str), len: str.len }
						const bytes = stringBytesSlot(d.convExpr, loc, ctx);
						bytes.nodeType = createPtr(spanTarget.typeReturn);
						const dataExpr2 = makeHiddenStdConv(bytes, createPtr(spanTarget.typeReturn), loc);
						const lenExpr2 = makeMember(secondRead(d.convExpr), "len", loc);
						return spanLiteral(dataExpr2, lenExpr2, targetType, loc);
					}
				}
			}

			if (ctx.jsBackend) return node;
			if (takesAddressAtCArg(d.convExpr.nodeType, targetType)) {
				const addr = makeHiddenAddr(d.convExpr, node.location);
				addr.nodeType = nonNullMemberOfNullable(targetType);
				return addr;
			}
		}

		return node;
	});
}

// The type of a Span's `data` member: a pointer to one element slot. A Ptr
// over a Ref names the referent itself, so a slot holding a Ref is a Ptr to a
// Ptr of what the Ref points at.
// ===== Source stabilization =====
// The argument is evaluated once into a location, and data and len read that
// location — a call inside it becomes a temp (`T3_ = at()`), the remaining path
// is read twice. A statement's span sources are made pure paths before the split, which then reads each
// path through its own copy, so the tree stays a tree.

// `a[s..e]` as a Span: its own arm stabilizes the array and the start.
export function isRangeSlice(node: Node): boolean {
	if (node.kind != NodeKind.ArrayAccess) return false;
	const idx = (node.data as ArrayAccessData).index;
	if (idx == null || idx.kind != NodeKind.BinaryExpr) return false;
	const op = (idx.data as BinaryExprData).operator;
	return op == ".." || op == "...";
}

// Every source this node's split reads more than once is a pure path.
function splitsPure(node: Node): boolean {
	if (node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv) {
		const src = (node.data as HiddenStdConvData).convExpr;
		return src == null || (src.kind == NodeKind.ArrayLiteral && !hasSpreadElement(src)) || cloneSpanPath(src) != null;
	}
	if (node.kind == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		if (d.index == null || d.index.kind != NodeKind.BinaryExpr) return true;
		const bd = d.index.data as BinaryExprData;
		return cloneSpanPath(d.array) != null && cloneIfPure(bd.left) != null && (!slicesPointer(d) || cloneIfPure(bd.right) != null);
	}
	return true;
}

function slicesPointer(d: ArrayAccessData): boolean {
	const source = skipModifier(d.array.nodeType);
	return source != null && source.kind == TypeKind.Ptr;
}

export function secondRead(source: Node): Node {
	const copy = cloneSpanPath(source);
	if (copy == null) throw new Error(`internal: a span source at ${source.location.line}:${source.location.column} was not stabilized to a pure path before its (data, len) split`);
	return copy;
}

function unconditionalExprsOf(stmt: Node): (Node | null)[] {
	return match (stmt.kind) {
		NodeKind.VariableDecl => [(stmt.data as VariableDeclData).initializer],
		NodeKind.ExprStmt => [(stmt.data as ExprStmtData).expr],
		NodeKind.ReturnStmt => [(stmt.data as ReturnStmtData).argument],
		NodeKind.IfStmt => [(stmt.data as IfStmtData).condition],
		NodeKind.ThrowStmt => [(stmt.data as ThrowStmtData).throwArg],
		NodeKind.SwitchStmt => [(stmt.data as SwitchStmtData).switchDisc],
		NodeKind.AssertStmt => [(stmt.data as AssertStmtData).assertExpr],
		_ => [],
	};
}

function isArraySource(t: Type | null): boolean {
	let s = isBrandDistinct(t) ? brandBase(t) : t;
	if (s != null && s.kind == TypeKind.Ref && s.typeReturn != null) s = s.typeReturn;
	return s != null && (s.kind == TypeKind.Array || s.kind == TypeKind.String || s.kind == TypeKind.Span || typedArrayElement(s) != null);
}

function spanTargetOf(t: Type | null): Type | null {
	let s = t;
	if (s != null && (s.kind == TypeKind.Var || s.kind == TypeKind.Sink || s.kind == TypeKind.Lent) && s.typeReturn != null) s = s.typeReturn;
	return s != null && s.kind == TypeKind.Span ? s : null;
}

// A pure path of `source`: impure parts become temps placed before the statement.
// A location keeps its storage (only its calls and indexes are evaluated ahead);
// an rvalue is bound whole, owned by its temp like any call result.
function stabilize(source: Node, ctx: TransformContext, hoisted: Node[]): Node {
	if (source == null || cloneSpanPath(source) != null) return source;
	if (source.kind == NodeKind.MemberExpr) {
		const d = source.data as MemberExprData;
		d.object = stabilize(d.object, ctx, hoisted);
		return source;
	}
	if (source.kind == NodeKind.ArrayAccess) {
		const d = source.data as ArrayAccessData;
		d.array = stabilize(d.array, ctx, hoisted);
		d.index = stabilize(d.index, ctx, hoisted);
		return source;
	}
	if (source.kind == NodeKind.HiddenDeref) {
		const d = source.data as HiddenDerefData;
		d.expr = stabilize(d.expr, ctx, hoisted);
		return source;
	}
	if (source.kind == NodeKind.TypeAssertion && (source.data as TypeAssertionData).asType == "!") {
		const d = source.data as TypeAssertionData;
		d.asExpr = stabilize(d.asExpr, ctx, hoisted);
		return source;
	}
	return bindSource(source, source.nodeType, ctx, hoisted);
}

// An owned temp: a call result parked here is destroyed with the scope, as
// any call result is (a `$` temp would be a cursor the analyzer never frees).
function bindSource(source: Node, t: Type | null, ctx: TransformContext, hoisted: Node[]): Node {
	const sym = freshOwnedSym(ctx, "spansrc", t);
	const decl = makeVarDecl(sym.name, source, DeclKind.Const, source.location);
	decl.resolvedSym = sym;
	decl.nodeType = t;
	hoisted.push(decl);
	const ref = makeIdentResolved(sym, source.location);
	ref.nodeType = t;
	return ref;
}

function stabilizeSpanSources(stmt: Node, ctx: TransformContext): Node[] {
	const hoisted: Node[] = [];
	for (const root of unconditionalExprsOf(stmt)) {
		// A ternary arm or `&&` operand runs conditionally; the run after
		// conditionalExprLower meets it as a statement of its own.
		if (root == null || containsConditionalEval(root)) continue;
		replaceInExpr(root, (node: Node): Node => {
			if (node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv) {
				const d = node.data as HiddenStdConvData;
				const stackLiteral = d.convExpr != null && d.convExpr.kind == NodeKind.ArrayLiteral && !hasSpreadElement(d.convExpr);
				if (spanTargetOf(d.convType) != null && d.convExpr != null && !stackLiteral && (isArraySource(d.convExpr.nodeType) || d.convExpr.kind == NodeKind.ArrayLiteral)) {
					d.convExpr = stabilize(d.convExpr, ctx, hoisted);
				}
			} else if (node.kind == NodeKind.ArrayAccess && node.nodeType != null && node.nodeType.kind == TypeKind.Span) {
				const d = node.data as ArrayAccessData;
				if (d.index != null && d.index.kind == NodeKind.BinaryExpr) {
					const bd = d.index.data as BinaryExprData;
					if (bd.operator == ".." || bd.operator == "...") {
						d.array = stabilize(d.array, ctx, hoisted);
						// A bound is an int64 to msSliceLen whatever literal type it was read as.
						if (!ctx.raiserBackend && bd.left != null && cloneIfPure(bd.left) == null) bd.left = bindSource(bd.left, createPrimitive(TypeKind.Int64), ctx, hoisted);
						if (!ctx.raiserBackend && slicesPointer(d) && cloneIfPure(bd.right) == null) bd.right = bindSource(bd.right, createPrimitive(TypeKind.Int64), ctx, hoisted);
					}
				}
			} else if (node.kind == NodeKind.CallExpr) {
				const formals = calleeFnType(node);
				if (formals != null) {
					const cd = node.data as CallExprData;
					for (let i = 0; i < cd.arguments.length && i < formals.typeChildren.length; i += 1) {
						const arg = cd.arguments[i];
						if (arg != null && spanTargetOf(formals.typeChildren[i]) != null && arg.kind != NodeKind.HiddenStdConv
								&& arg.kind != NodeKind.HiddenSubConv && arg.kind != NodeKind.ArrayLiteral && !isRangeSlice(arg)) {
							cd.arguments[i] = stabilize(arg, ctx, hoisted);
						}
					}
				}
			}
			return node;
		});
	}
	if (hoisted.length == 0) return [stmt];
	hoisted.push(stmt);
	return hoisted;
}

export function stabilizeRaiserSpanSources(program: Node, ctx: TransformContext): Node {
	walkExpandBlocks(program, stabilizeSpanSources, ctx);
	return program;
}

function hasSpreadElement(literal: Node): boolean {
	for (const el of (literal.data as ArrayLiteralData).elements) {
		if (el.kind == NodeKind.SpreadExpr) return true;
	}
	return false;
}

// ===== A span over counted storage, built here and read back here =====
// Every span this file builds names its two members and reads the elements of an array or the bytes of a
// string through one of the slot procs below. `spanSources` recognises what these builders emit,
// so a constructor of a span over counted storage is written with them and the recogniser follows.

const SPAN_DATA = "data";
const SPAN_LEN = "len";
const ARRAY_FIRST_SLOT = "msArrDataOr0";
const ARRAY_SLOT_AT = "msArrDataAt";
const STRING_BYTES_SLOT = "msStringBytesOf";
const SPAN_CHAIN_LIMIT = 32;

function spanLiteral(data: Node, len: Node, spanType: Type, loc: SourceLocation): Node {
	return makeTypedObjectLiteral([SPAN_DATA, SPAN_LEN], [data, len], spanType, loc);
}

function arrayFirstSlot(array: Node, loc: SourceLocation, ctx: TransformContext): Node {
	return makeCall(generatedProcRef(ctx, ARRAY_FIRST_SLOT, loc), [makeMember(array, "p", loc)], loc);
}

function arraySlotAt(array: Node, offset: Node, loc: SourceLocation, ctx: TransformContext): Node {
	return makeCall(compilerProcRef(ctx, ARRAY_SLOT_AT, loc), [makeMember(array, "p", loc), offset], loc);
}

function stringBytesSlot(str: Node, loc: SourceLocation, ctx: TransformContext): Node {
	return makeCall(generatedProcRef(ctx, STRING_BYTES_SLOT, loc), [str], loc);
}

function skipConvDfa(n: Node): Node {
	let at = n;
	while (at.kind == NodeKind.HiddenStdConv || at.kind == NodeKind.HiddenSubConv || at.kind == NodeKind.TypeAssertion) {
		at = at.kind == NodeKind.TypeAssertion ? (at.data as TypeAssertionData).asExpr : (at.data as HiddenStdConvData).convExpr;
	}
	return at;
}

function isCountedStorage(t: Type | null): boolean {
	let at = skipModifier(t);
	while (at != null && at.kind == TypeKind.Ref && at.typeReturn != null) at = skipModifier(at.typeReturn);
	return at != null && (at.kind == TypeKind.Array || at.kind == TypeKind.String);
}

function isStoragePath(n: Node): boolean {
	let t = skipConvDfa(n);
	while (t.kind == NodeKind.HiddenDeref) t = skipConvDfa((t.data as HiddenDerefData).expr);
	return t.kind == NodeKind.Identifier || t.kind == NodeKind.MemberExpr || t.kind == NodeKind.ArrayAccess;
}

// A storage that is not a path is a temporary only this expression names, which nothing else can write.
// A storage that is a borrow local is read through its definition, which names what it borrows.
function addStorage(out: Node[], storage: Node, definitionOf: ((local: Node) => Node | null) | null, depth: int32): void {
	let at = skipConvDfa(storage);
	if (at.kind == NodeKind.MemberExpr && (at.data as MemberExprData).property == "p") at = (at.data as MemberExprData).object;
	let named = at;
	while (named.kind == NodeKind.HiddenDeref) named = skipConvDfa((named.data as HiddenDerefData).expr);
	if (named.kind == NodeKind.Identifier && isBorrowTyped(named)) {
		const def = definitionOf != null ? definitionOf(named) : null;
		if (def != null) collectSpanSources(def, definitionOf, out, depth + 1);
		return;
	}
	if (named.kind == NodeKind.CallExpr && isViewCall(named)) {
		collectSpanSources(named, definitionOf, out, depth + 1);
		return;
	}
	if (isStoragePath(at)) out.push(at);
}

function isBorrowTyped(n: Node): boolean {
	const t = skipModifier(n.nodeType);
	return t != null && t.kind == TypeKind.Borrow;
}

function isViewStruct(n: Node): boolean {
	const t = skipModifier(n.nodeType);
	return t != null && t.kind == TypeKind.Struct && isViewType(t);
}

function isSpanTyped(n: Node): boolean {
	const t = skipModifier(n.nodeType);
	return t != null && t.kind == TypeKind.Span;
}

function isSlotRead(read: Node): boolean {
	return read.kind == NodeKind.CallExpr && (isRuntimeProcSym(read.resolvedSym, ARRAY_FIRST_SLOT) || isRuntimeProcSym(read.resolvedSym, ARRAY_SLOT_AT) || isRuntimeProcSym(read.resolvedSym, STRING_BYTES_SLOT));
}

export function readsArraySlot(e: Node): boolean {
	return isSlotRead(skipConvDfa(e));
}

function slotReadThroughLocal(data: Node, definitionOf: ((local: Node) => Node | null) | null): Node {
	if (data.kind != NodeKind.Identifier || definitionOf == null) return data;
	const def = definitionOf(data);
	return def != null && isSlotRead(skipConvDfa(def)) ? skipConvDfa(def) : data;
}

// The array or string path each slot read takes its storage from; false when `read` is no slot read.
function addSlotStorage(out: Node[], read: Node, definitionOf: ((local: Node) => Node | null) | null, depth: int32): boolean {
	if (!isSlotRead(read)) return false;
	addStorage(out, (read.data as CallExprData).arguments[0], definitionOf, depth);
	return true;
}

// The counted arrays and strings, as paths inside `span`, that the span or view expression `span` reads;
// empty when it reads raw memory (a Ptr, a stack array, a literal) or a temporary. `definitionOf` gives a
// span local's single definition, or null.
export function spanSources(span: Node, definitionOf: ((local: Node) => Node | null) | null): Node[] {
	const out: Node[] = [];
	collectSpanSources(span, definitionOf, out, 0);
	return out;
}

// Field `i` of a literal as the view its struct declares: an array or string written there with no conversion is
// a view of the whole of it.
export function viewFieldValue(literal: Node, i: int32): Node | null {
	const ol = literal.data as ObjectLiteralData;
	const value = ol.properties[i];
	const declared = declaredFieldType(literal.nodeType, ol.keys[i]);
	if (value == null || value.nodeType == null || declared == null || skipModifier(declared)?.kind != TypeKind.Span || isSpanTyped(value) || !isCountedStorage(value.nodeType)) return value;
	return makeHiddenStdConv(value, declared, value.location);
}

function collectSpanSources(span: Node, definitionOf: ((local: Node) => Node | null) | null, out: Node[], depth: int32): void {
	if (depth > SPAN_CHAIN_LIMIT) throw new Error("internal: the span at " + span.location.line + ":" + span.location.column + " is cut from spans nested more than " + SPAN_CHAIN_LIMIT + " deep");
	let s = skipConvDfa(span);
	while (s.kind == NodeKind.HiddenDeref) s = skipConvDfa((s.data as HiddenDerefData).expr);
	if (isSpanTyped(span) && isCountedStorage(s.nodeType) && isStoragePath(s)) {
		addStorage(out, s, definitionOf, depth);
	} else if (s.kind == NodeKind.Identifier) {
		const def = definitionOf != null && (isSpanTyped(s) || isBorrowTyped(s) || isViewStruct(s)) ? definitionOf(s) : null;
		const whole = def != null && isSpanTyped(s) && !isSpanTyped(def) ? skipConvDfa(def) : null;
		if (whole != null && isCountedStorage(whole.nodeType) && isStoragePath(whole)) addStorage(out, whole, definitionOf, depth + 1);
		else if (def != null) collectSpanSources(def, definitionOf, out, depth + 1);
	} else if (s.kind == NodeKind.ArrayAccess) {
		if (!isRangeSlice(s) || !isSpanTyped(s)) return;
		const base = (s.data as ArrayAccessData).array;
		if (isSpanTyped(base)) collectSpanSources(base, definitionOf, out, depth + 1);
		else if (isCountedStorage(base.nodeType)) addStorage(out, base, definitionOf, depth);
	} else if (s.kind == NodeKind.ObjectLiteral) {
		const ol = s.data as ObjectLiteralData;
		if (!isSpanTyped(s)) {
			if (!isViewType(s.nodeType)) return;
			for (let i = 0; i < ol.properties.length; i += 1) {
				const field = viewFieldValue(s, i);
				if (field != null && isViewType(field.nodeType)) collectSpanSources(field, definitionOf, out, depth + 1);
			}
			return;
		}
		const at = ol.keys.indexOf(SPAN_DATA);
		if (at < 0) return;
		const data = slotReadThroughLocal(skipConvDfa(ol.properties[at]), definitionOf);
		if (addSlotStorage(out, data, definitionOf, depth)) return;
		if (data.kind == NodeKind.BinaryExpr && (data.data as BinaryExprData).operator == "+") {
			const from = skipConvDfa((data.data as BinaryExprData).left);
			if (from.kind == NodeKind.MemberExpr && (from.data as MemberExprData).property == SPAN_DATA && isSpanTyped((from.data as MemberExprData).object)) {
				collectSpanSources((from.data as MemberExprData).object, definitionOf, out, depth + 1);
			}
		}
	} else if (s.kind == NodeKind.CallExpr) {
		if (!isSpanTyped(s) && !isViewCall(s)) return;
		const sources: Node[] = [];
		viewCallSources(s, sources);
		const throughSpan = isSpanTyped(s);
		for (const source of sources) {
			if (isSpanTyped(source)) collectSpanSources(source, definitionOf, out, depth + 1);
			else if (!throughSpan || isCountedStorage(source.nodeType)) addStorage(out, source, definitionOf, depth);
		}
	}
}

// `span` with each counted source replaced by `rebase(source)`, on a copy that no longer reads the span
// locals `definitionOf` knows: they are replaced by copies of their definitions.
export function respanOver(span: Node, definitionOf: (local: Node) => Node | null, rebase: (source: Node) => Node): Node {
	const view = inlineSpanLocals(cloneNodeKeepSem(span), definitionOf, 0);
	const sources = spanSources(view, null);
	const rebased: Node[] = sources.map((source: Node): Node => rebase(source));
	return replaceInExpr(view, (n: Node): Node => {
		const k = sources.indexOf(n);
		return k >= 0 ? rebased[k] : n;
	});
}

function inlineSpanLocals(view: Node, definitionOf: (local: Node) => Node | null, depth: int32): Node {
	if (depth > SPAN_CHAIN_LIMIT) throw new Error("internal: the span at " + view.location.line + ":" + view.location.column + " is cut from spans nested more than " + SPAN_CHAIN_LIMIT + " deep");
	return replaceInExpr(view, (n: Node): Node => {
		if (n.kind != NodeKind.Identifier) return n;
		if (!(isSpanTyped(n) || isBorrowTyped(n) || isViewStruct(n))) {
			// the local's definition arrives without its conversion, which gives the slot read the local's pointer type
			const read = slotReadThroughLocal(n, definitionOf);
			return read === n ? n : makeHiddenStdConv(cloneNodeKeepSem(read), n.nodeType!, n.location);
		}
		const def = definitionOf(n);
		return def == null ? n : inlineSpanLocals(cloneNodeKeepSem(def), definitionOf, depth + 1);
	});
}

export function arraySpanLiteral(array: Node, elem: Type | null, spanType: Type, loc: SourceLocation, ctx: TransformContext): Node {
	const elems = arrayFirstSlot(array, loc, ctx);
	elems.nodeType = createPtr(elem);
	const dataExpr = makeHiddenStdConv(elems, spanDataPtr(elem), loc);
	const lenExpr = makeMember(secondRead(array), "length", loc);
	return spanLiteral(dataExpr, lenExpr, spanType, loc);
}

// A typed array's view of its bytes: { data, len: count }, where `data` is the address of its first byte,
// which its constructor sets and no later change of where the bytes live moves.
function typedArraySpan(view: Node, elem: Type | null, spanType: Type, loc: SourceLocation): Node {
	const first = fieldOf(view, "data", loc);
	const dataExpr = makeHiddenStdConv(first, spanDataPtr(elem), loc);
	const lenExpr = fieldOf(secondRead(view), "count", loc);
	return spanLiteral(dataExpr, lenExpr, spanType, loc);
}

function fieldOf(obj: Node, name: string, loc: SourceLocation): Node {
	const member = makeMember(obj, name, loc);
	member.nodeType = declaredFieldType(obj.nodeType, name);
	if (member.nodeType == null) throw new Error(`internal: a typed array span source at ${loc.line}:${loc.column} has no field '${name}'`);
	return member;
}

function spanDataPtr(elem: Type | null): Type {
	if (elem != null && elem.kind == TypeKind.Ref && elem.typeReturn != null) return createPtr(createPtr(elem.typeReturn));
	return createPtr(elem);
}

function calleeFnType(node: Node): Type {
	const cd = node.data as CallExprData;
	if (node.resolvedSym != null) {
		const t = overloadRoutine(node.resolvedSym, cd.resolvedOverloadIdx).symbolType;
		if (t != null && t.kind == TypeKind.Function) return t;
	}
	if (cd.callee != null && cd.callee.nodeType != null && cd.callee.nodeType.kind == TypeKind.Function) {
		return cd.callee.nodeType;
	}
	return null as unknown as Type;
}

function isSpanValued(t: Type): boolean {
	if (t == null) return false;
	if (t.kind == TypeKind.Span) return true;
	if ((t.kind == TypeKind.Var || t.kind == TypeKind.Sink || t.kind == TypeKind.Lent) && t.typeReturn != null) {
		return t.typeReturn.kind == TypeKind.Span;
	}
	return false;
}

// The Raiser reads an array or a string as a span with no conversion, but a typed array needs the view of
// its buffer that the conversion builds.
export function wrapTypedArraySpanSources(program: Node): Node {
	return walkNode(program, (node: Node): Node => wrapSpanCoercions(node, true));
}

function wrapsIntoSpan(source: Node | null, onlyTypedArrays: boolean): boolean {
	if (source == null || source.nodeType == null || isSpanValued(source.nodeType)) return false;
	return !onlyTypedArrays || typedArrayElement(source.nodeType) != null;
}

function wrapSpanCoercions(node: Node, onlyTypedArrays: boolean): Node {
	if (node.kind == NodeKind.VariableDecl) return wrapSpanDeclInit(node, onlyTypedArrays);
	if (node.kind == NodeKind.BinaryExpr) return wrapSpanAssign(node, onlyTypedArrays);
	if (node.kind == NodeKind.ObjectLiteral) return onlyTypedArrays ? node : wrapSpanObjectFields(node);
	if (node.kind != NodeKind.CallExpr) return node;
	const fnType = calleeFnType(node);
	if (fnType == null) return node;
	const cd = node.data as CallExprData;
	// A method call the backend keeps as `obj.m(args)` has its receiver in the method's type, not in the arguments.
	const receiver = cd.callee.kind == NodeKind.MemberExpr && fnType.typeNames != null && fnType.typeNames.length > 0 && fnType.typeNames[0] == "this" ? 1 : 0;
	let i = 0;
	while (i < cd.arguments.length) {
		if (i + receiver < fnType.typeChildren.length) {
			const formal = fnType.typeChildren[i + receiver];
			if (formal != null && formal.kind == TypeKind.Span && formal.typeReturn != null) {
				const arg = cd.arguments[i];
				if (wrapsIntoSpan(arg, onlyTypedArrays)) {
					cd.arguments[i] = makeHiddenStdConv(arg, formal, arg.location);
				}
			}
		}
		i = i + 1;
	}
	return node;
}

function wrapSpanAssign(node: Node, onlyTypedArrays: boolean): Node {
	const bd = node.data as BinaryExprData;
	if (bd.operator != "=") return node;
	if (bd.left.nodeType == null || bd.left.nodeType.kind != TypeKind.Span || bd.left.nodeType.typeReturn == null) return node;
	const rhs = bd.right;
	if (rhs != null && rhs.kind != NodeKind.NullLiteral && wrapsIntoSpan(rhs, onlyTypedArrays)) {
		bd.right = makeHiddenStdConv(rhs, bd.left.nodeType, rhs.location);
	}
	return node;
}

function wrapSpanDeclInit(node: Node, onlyTypedArrays: boolean): Node {
	let declType = node.nodeType;
	if (declType == null && node.resolvedSym != null) declType = node.resolvedSym.symbolType;
	if (declType == null || declType.kind != TypeKind.Span || declType.typeReturn == null) return node;
	const vd = node.data as VariableDeclData;
	const init = vd.initializer;
	if (init != null && init.kind != NodeKind.NullLiteral && wrapsIntoSpan(init, onlyTypedArrays)) {
		vd.initializer = makeHiddenStdConv(init, declType, init.location);
	}
	return node;
}

function wrapSpanObjectFields(node: Node): Node {
	if (node.nodeType != null && node.nodeType.kind == TypeKind.Span) return node;
	const t = peelToStructOrUnion(node.nodeType);
	if (t == null || t.kind != TypeKind.Struct) return node;
	const names = t.typeNames;
	const children = t.typeChildren;
	if (names == null || children == null) return node;
	const d = node.data as ObjectLiteralData;
	let i = 0;
	while (i < d.properties.length) {
		const keyName = i < d.keys.length ? d.keys[i] : "";
		if (keyName != "" && keyName != "..." && keyName != "__computed__") {
			let ni = 0;
			while (ni < names.length) {
				if (names[ni] == keyName) {
					if (ni < children.length) {
						const fieldType = children[ni];
						if (fieldType != null && fieldType.kind == TypeKind.Span && fieldType.typeReturn != null) {
							const prop = d.properties[i];
							if (prop != null && prop.nodeType != null && !isSpanValued(prop.nodeType)) {
								d.properties[i] = makeHiddenStdConv(prop, fieldType, prop.location);
							}
						}
					}
					break;
				}
				ni = ni + 1;
			}
		}
		i = i + 1;
	}
	return node;
}

// ===== Zero-Copy Slicing =====
// arr[start..end] where nodeType is Span → { data: arr.data + start, len: end - start }

function lowerRangeAccess(node: Node, ctx: TransformContext): Node {
	const d = node.data as ArrayAccessData;

	// Only handle range index (BinaryExpr with ".." or "..." operator)
	if (d.index.kind != NodeKind.BinaryExpr) return node;
	const bd = d.index.data as BinaryExprData;
	if (bd.operator != ".." && bd.operator != "...") return node;

	// Only handle when result type is Span
	const resultType = node.nodeType;
	if (resultType == null || resultType.kind != TypeKind.Span) return node;

	const arrType = d.array.nodeType;
	if (arrType == null) return node;

	const loc = node.location;
	const startExpr = bd.left;
	const endExpr = bd.right;

	let dataExpr: Node;
	if (arrType.kind == TypeKind.Array || arrType.kind == TypeKind.String) {
		const slot = arraySlotAt(d.array, startExpr, loc, ctx);
		slot.nodeType = createPtr(resultType.typeReturn);
		dataExpr = makeHiddenStdConv(slot, spanDataPtr(resultType.typeReturn), loc);
	} else if (arrType.kind == TypeKind.SizedArray || arrType.kind == TypeKind.Span) {
		dataExpr = makeBinary(makeMember(d.array, "data", loc), "+", startExpr, loc);
	} else if (slicesPointer(d)) {
		const shifted = makeBinary(d.array, "+", startExpr, loc);
		shifted.nodeType = d.array.nodeType;
		dataExpr = makeHiddenStdConv(shifted, spanDataPtr(resultType.typeReturn), loc);
	} else {
		return node;
	}

	if (dataExpr.kind != NodeKind.HiddenStdConv && resultType.typeReturn != null) {
		dataExpr.nodeType = createPtr(resultType.typeReturn);
	}

	const endExclusive = exclusiveEnd(bd.operator, endExpr, loc);
	const sourceLen = arrType.kind == TypeKind.SizedArray ? makeNumber(arrType.typeValue, loc)
		: slicesPointer(d) ? exclusiveEnd(bd.operator, secondRead(endExpr), loc)
		: makeMember(secondRead(d.array), "len", loc);
	const lenExpr = makeCall(compilerProcRef(ctx, "msSliceLen", loc), [secondRead(startExpr), endExclusive, sourceLen], loc);
	lenExpr.nodeType = createPrimitive(TypeKind.Int64);

	return spanLiteral(dataExpr, lenExpr, resultType, loc);
}

function exclusiveEnd(operator: string, end: Node, loc: SourceLocation): Node {
	return operator == "..." ? makeBinary(end, "+", makeNumber(1, loc), loc) : end;
}

function borrowedJS(src: Node, srcType: Type): Node {
	const addr = makeHiddenAddr(src, src.location);
	addr.nodeType = createPtr(srcType);
	return addr;
}

function spanViewJS(src: Node, srcType: Type, loc: SourceLocation, ctx: TransformContext): Node | null {
	if (srcType.kind == TypeKind.Span) return src;
	if (src.kind == NodeKind.ArrayLiteral || srcType.kind == TypeKind.Array || srcType.kind == TypeKind.SizedArray) {
		return makeCall(compilerProcRef(ctx, "msSpanOf", loc), [borrowedJS(src, srcType)], loc);
	}
	if (srcType.kind == TypeKind.String) {
		return makeCall(compilerProcRef(ctx, "asBytes", loc), [src], loc);
	}
	if (typedArrayElement(srcType) != null) return makeCall(compilerProcRef(ctx, "msSpanOf", loc), [src], loc);
	return null;
}

function lowerRangeAccessJS(node: Node, ctx: TransformContext): Node {
	const d = node.data as ArrayAccessData;
	if (d.index.kind != NodeKind.BinaryExpr) return node;
	const bd = d.index.data as BinaryExprData;
	if (bd.operator != ".." && bd.operator != "...") return node;
	const resultType = node.nodeType;
	if (resultType == null || resultType.kind != TypeKind.Span) return node;
	let arrType = d.array.nodeType;
	if (arrType != null && arrType.kind == TypeKind.Ref && arrType.typeReturn != null) arrType = arrType.typeReturn;
	if (arrType == null) return node;

	const loc = node.location;
	const endExclusive = bd.operator == "..." ? makeBinary(bd.right, "+", makeNumber(1, loc), loc) : bd.right;
	let slice: Node | null = null;
	if (arrType.kind == TypeKind.Span) {
		slice = makeCall(compilerProcRef(ctx, "msSliceSpan", loc), [d.array, bd.left, endExclusive], loc);
	} else if (arrType.kind == TypeKind.Array || arrType.kind == TypeKind.SizedArray) {
		slice = makeCall(compilerProcRef(ctx, "msSliceOf", loc), [borrowedJS(d.array, arrType), bd.left, endExclusive], loc);
	} else if (arrType.kind == TypeKind.String) {
		slice = makeCall(compilerProcRef(ctx, "msSliceSpan", loc), [makeCall(compilerProcRef(ctx, "asBytes", loc), [d.array], loc), bd.left, endExclusive], loc);
	}
	if (slice == null) return node;
	slice.nodeType = resultType;
	return slice;
}

// ===== Stack-Promoted Literals =====
// HiddenStdConv(ArrayLiteral, Span<T>) → synthetic SizedArray on stack + Span view
//
// Before: sum([1, 2, 3])  →  heap-allocate msNumberArray, take span
// After:  sum([1, 2, 3])  →  stack T[3] = {1,2,3}, pass (data, 3)

function lowerLiteralToSpan(literal: Node, spanType: Type, ctx: TransformContext): Node {
	const ld = literal.data as ArrayLiteralData;
	const elemCount = ld.elements.length;
	if (elemCount == 0) {
		// Empty literal → null span
		const loc = literal.location;
		const dataExpr = makeNumber(0, loc); // NULL pointer
		const lenExpr = makeNumber(0, loc);
		return spanLiteral(dataExpr, lenExpr, spanType, loc);
	}

	const loc = literal.location;
	const elemType = spanType.typeReturn;

	// Create SizedArray type: T[N]
	const sizedType = createSizedArray(elemType, elemCount);

	// Set the literal's nodeType to SizedArray so nativeLower skips heap allocation
	literal.nodeType = sizedType;

	// Create a temp variable: const $span_lit_N: T[elemCount] = [elements...]
	const sym = freshTempSym(ctx, "span_lit", sizedType);
	const tempDecl = makeVarDecl(sym.name, literal, DeclKind.Const, loc);
	tempDecl.resolvedSym = sym;
	tempDecl.nodeType = sizedType;

	// Create Span view of the temp: { data: temp.data, len: N }
	const tempRef = makeIdentResolved(sym, loc);
	const dataExpr = makeMember(tempRef, "data", loc);
	const lenExpr = makeNumber(elemCount, loc);
	const spanInit = spanLiteral(dataExpr, lenExpr, spanType, loc);

	// Wrap in a block expression: { const temp = [...]; { data: temp.data, len: N } }
	// Since we can't easily create block expressions, we use a pattern where
	// the temp decl is hoisted by returning a special "compound" node.
	// For now, return the span init and rely on the temp being created at statement level.
	// The parent spanParamExpand will extract the ObjectLiteral fields.
	//
	// Alternative: attach the temp decl to the span init via a wrapper.
	// We'll use a BlockStmt wrapper that evaluates to the last expression.

	// Actually, the simplest approach: since spanParamExpand extracts ObjectLiteral
	// { data, len } fields, we embed the temp decl's initializer directly.
	// The SizedArray literal stays as the array, and we take .data/.len from it.
	// No temp needed — the C compound literal (T[N]){e1,e2,...} is addressable.

	// Direct approach: create span from the literal itself as a SizedArray
	const dataExpr2 = makeMember(literal, "data", loc);
	const lenExpr2 = makeNumber(elemCount, loc);
	return spanLiteral(dataExpr2, lenExpr2, spanType, loc);
}

// ===== Tests: the span each construction builds names the storage it reads =====

const spanFixture = "function use(v: Readonly<Span<int32>>): void {} function useText(v: Readonly<Span<char>>): void {} function useBytes(v: Readonly<Span<uint8>>): void {} "
	+ "class Inner { items: int32[] = [1, 2, 3, 4]; } class Outer { b: Inner = new Inner(); } "
	+ "struct Held { s: Readonly<Span<int32>>; n: int32; } function useHeld(h: Held): void {} "
	+ "function f(xs: int32[], s: string, o: Outer, fixed: int32[4], p: Ptr<int32>, sp: Readonly<Span<int32>>): void { ";

function pathText(n: Node): string {
	const t = skipConvDfa(n);
	if (t.kind == NodeKind.Identifier) return t.resolvedSym != null ? t.resolvedSym.name : "?";
	if (t.kind == NodeKind.MemberExpr) return pathText((t.data as MemberExprData).object) + "." + (t.data as MemberExprData).property;
	if (t.kind == NodeKind.HiddenDeref) return pathText((t.data as HiddenDerefData).expr);
	return "?";
}

function lastCallArgument(prog: Node): Node | null {
	let found: Node | null = null;
	walkNode(prog, (node: Node): Node => {
		if (node.kind == NodeKind.CallExpr && node.resolvedSym != null && node.resolvedSym.name.startsWith("use") && (node.data as CallExprData).arguments.length == 1) found = (node.data as CallExprData).arguments[0];
		return node;
	});
	return found;
}

function sourcesOfLastView(body: string): string {
	const parsed = parseInput(spanFixture + body + " }");
	if (!parsed.ok) return "PARSE_ERROR";
	const ctx = checkedCtx(checkProgram(parsed.value));
	spanLower(parsed.value, ctx, false);
	spanLower(parsed.value, ctx, true);
	const arg = lastCallArgument(parsed.value);
	if (arg == null) return "NO_VIEW_ARGUMENT";
	const defs = new Map<string, Node>();
	walkNode(parsed.value, (node: Node): Node => {
		if (node.kind == NodeKind.VariableDecl && (node.data as VariableDeclData).initializer != null) defs.set((node.data as VariableDeclData).declName, (node.data as VariableDeclData).initializer!);
		return node;
	});
	const found = spanSources(arg, (local: Node): Node | null => local.resolvedSym != null ? defs.get(local.resolvedSym.name) ?? null : null);
	return found.map((n: Node): string => pathText(n)).join(",");
}

test "a whole array handed to a span names the array" { assert sourcesOfLastView("use(xs);") == "xs"; }

test "a slice of an array names the array" { assert sourcesOfLastView("use(xs[1..3]);") == "xs"; }

test "a slice of a field's array names the whole path" { assert sourcesOfLastView("use(o.b.items[1..3]);") == "o.b.items"; }

test "a whole string handed to a span names the string" { assert sourcesOfLastView("useText(s);") == "s"; }

test "a slice of a string names the string" { assert sourcesOfLastView("useText(s[1..3]);") == "s"; }

test "the bytes of a string name the string" { assert sourcesOfLastView("useBytes(s.asBytes());") == "s"; }

test "a slice of a span local names what the local was cut from" { assert sourcesOfLastView("const w = xs[1..3]; use(w[0..1]);") == "xs"; }

test "a struct literal holding a view names what the view reads" { assert sourcesOfLastView("useHeld({ s: xs, n: 1 });") == "xs"; }

test "a struct literal holding a slice names the sliced path" { assert sourcesOfLastView("useHeld({ s: o.b.items[1..3], n: 1 });") == "o.b.items"; }

test "a slice whose slot read a hoisted call left in a local names the array through that local" {
	const ctx = makeCtx();
	const loc = makeLoc(1, 1);
	const elem = createPrimitive(TypeKind.Int32);
	const xs = makeIdentResolved(freshTempSym(ctx, "xs", createArray(elem)), loc);
	const read = arraySlotAt(xs, makeNumber(1, loc), loc, ctx);
	const slot = makeIdentResolved(freshTempSym(ctx, "ord", createPtr(elem)), loc);
	const view = spanLiteral(slot, makeNumber(2, loc), createSpan(elem), loc);
	const definitionOf = (local: Node): Node | null => local.resolvedSym === slot.resolvedSym ? read : null;
	assert spanSources(view, null).length == 0;
	const found = spanSources(view, definitionOf);
	assert found.length == 1 && found[0] === xs;
	const copy = makeIdentResolved(freshTempSym(ctx, "copy", createArray(elem)), loc);
	const rebuilt = respanOver(view, definitionOf, (source: Node): Node => copy);
	const over = spanSources(rebuilt, null);
	assert over.length == 1 && over[0] === copy;
	const data = (rebuilt.data as ObjectLiteralData).properties[0];
	assert data.kind == NodeKind.HiddenStdConv && data.nodeType === slot.nodeType;
}

test "a slice of a span parameter names nothing" { assert sourcesOfLastView("use(sp[0..1]);") == ""; }

test "a stack array names nothing" { assert sourcesOfLastView("use(fixed);") == ""; }

test "a literal names nothing" { assert sourcesOfLastView("use([1, 2, 3]);") == ""; }

test "a slice of a pointer names nothing" { assert sourcesOfLastView("use(p[0..2]);") == ""; }

test "a typed array's view names no source, because it reads the address the view keeps" {
	const ctx = makeCtx();
	const loc = makeLoc(1, 1);
	const typed = makeIdentResolved(freshTempSym(ctx, "typed", createPtr(createPrimitive(TypeKind.Uint8))), loc);
	const first = makeMember(typed, "data", loc);
	const view = spanLiteral(makeHiddenStdConv(first, createPtr(createPrimitive(TypeKind.Uint8)), loc), makeNumber(0, loc), createSpan(createPrimitive(TypeKind.Uint8)), loc);
	assert spanSources(view, null).length == 0;
}

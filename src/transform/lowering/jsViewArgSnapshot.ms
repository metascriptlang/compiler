import { Node, NodeKind, Type, TypeKind, CallExprData, NewExprData, ObjectLiteralData, BinaryExprData } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { isRoutineNode } from "../../ast/shape";
import { routineBody } from "../../checker/effects";
import { CheckerContext } from "../../checker/context";
import { isReadonlyView, isViewType, skipModifier, withoutReadonlyView } from "../../checker/types";
import { WriteEffects, WriteSummaries, LocalDefs, borrowedArgsToCopy, assertKeptWritableViewsRefused, callerDefsOf, formalOfCall, noteUnitDecls, viewArgOf, viewSources, builtViewFields, spanLocalDefinition } from "../../analyzer/writeEffects";
import { skipConvDfa } from "../../analyzer/alias";
import { RcInfo, classifyCleanupOnly } from "../../analyzer/classify";
import { TransformHead } from "../index";
import { viewFieldValue } from "./spanLower";
import { makeCall, makeTypedIdentResolved, compilerProc } from "../util";

// NIM-REF AN-36: a view argument reads a snapshot of its source where the call may resize it. JS asks
// the question C's injector asks (`borrowedArgsToCopy`) over its own write tables, before spanLower.
export function snapshotJsViewArgs(units: TransformHead[], tables: WriteSummaries): void {
	tables.jsArrayResizes = true;
	for (const u of units) noteUnitDecls(tables, u.ctx.checkerCtx.modulePath, u.program);
	for (const u of units) {
		const ctx = u.ctx;
		const w: WriteEffects = { tables, checker: ctx.checkerCtx, unit: ctx.checkerCtx.modulePath, rcOf: (t: Type | null): RcInfo => classifyCleanupOnly(t, ctx), aliasMemo: new HashMap<Type, HashMap<Type, int32>>() };
		snapshotScope(w, u.program);
	}
}

function isReadonlySpanArg(call: Node, at: int32, a: Node | null): boolean {
	if (a == null || a.nodeType == null) return false;
	const t = skipModifier(a.nodeType);
	if (t == null || withoutReadonlyView(t).kind != TypeKind.Span) return false;
	const formal = formalOfCall(call, at);
	return isReadonlyView(t) || (formal != null && isReadonlyView(skipModifier(formal)));
}

// An array handed to a Span parameter, with no conversion yet written, is a view of the whole of it.
function isWholeView(call: Node, at: int32, arg: Node | null): boolean {
	return viewArgOf(call, at, arg) !== arg;
}

function isWholeReadonlyView(call: Node, at: int32, arg: Node | null): boolean {
	const view = viewArgOf(call, at, arg);
	return view !== arg && view != null && isReadonlyView(skipModifier(view.nodeType));
}

function isSpanArg(a: Node | null): boolean {
	const t = a != null && a.nodeType != null ? skipModifier(a.nodeType) : null;
	return t != null && withoutReadonlyView(t).kind == TypeKind.Span;
}

function holdsViewInStruct(a: Node | null): boolean {
	const t = a != null && a.nodeType != null ? skipModifier(a.nodeType) : null;
	return t != null && t.kind == TypeKind.Struct && isViewType(t);
}

function snapshotOf(view: Node, cc: CheckerContext): Node {
	const copy = makeCall(makeTypedIdentResolved(compilerProc(cc, "msSpanSnapshot"), null, view.location), [view], view.location);
	copy.nodeType = view.nodeType;
	return copy;
}

function readsReadonlySpan(view: Node | null): boolean {
	return view != null && view.nodeType != null && isReadonlyView(skipModifier(view.nodeType)) && isSpanArg(view);
}

// The readonly views of a struct literal, where it is written or in the one temporary it was hoisted to.
function snapshotHeldViews(w: WriteEffects, holder: Node, defs: LocalDefs): void {
	for (const write of builtViewFields(defs, holder)) {
		const d = write.data as BinaryExprData;
		if (readsReadonlySpan(d.right) && viewSources(w, d.right, defs).length > 0) d.right = snapshotOf(d.right, w.checker!);
		else snapshotHeldViews(w, d.right, defs);
	}
	const named = skipConvDfa(holder);
	const literal = named.kind == NodeKind.Identifier ? spanLocalDefinition(defs)(named) : named;
	if (literal == null || literal.kind != NodeKind.ObjectLiteral || !holdsViewInStruct(literal)) return;
	const fields = (literal.data as ObjectLiteralData).properties;
	for (let i = 0; i < fields.length; i += 1) {
		const view = viewFieldValue(literal, i as int32);
		if (readsReadonlySpan(view) && viewSources(w, view, defs).length > 0) fields[i] = snapshotOf(view!, w.checker!);
		else if (holdsViewInStruct(view)) snapshotHeldViews(w, view!, defs);
	}
}

function snapshotScope(w: WriteEffects, root: Node): void {
	let defs: LocalDefs | null = null;
	const step = (n: Node): void => {
		if (n !== root && isRoutineNode(n)) {
			const body = routineBody(n);
			if (body != null) snapshotScope(w, body);
			return;
		}
		forEachChild(n, step);
		if (n.kind != NodeKind.CallExpr && n.kind != NodeKind.NewExpr) return;
		const args = n.kind == NodeKind.NewExpr ? (n.data as NewExprData).newArguments : (n.data as CallExprData).arguments;
		if (!args.some((a: Node | null, at: number): boolean => isSpanArg(a) || holdsViewInStruct(a) || isWholeView(n, at as int32, a))) return;
		if (defs == null) defs = callerDefsOf(w, root);
		const flags = borrowedArgsToCopy(w, n, defs);
		assertKeptWritableViewsRefused(w, n, flags, defs);
		for (let i = 0; i < args.length; i += 1) {
			if (flags[i] && holdsViewInStruct(args[i])) {
				snapshotHeldViews(w, args[i], defs);
				continue;
			}
			const whole = isWholeReadonlyView(n, i as int32, args[i]);
			if (!flags[i] || !(whole || (isReadonlySpanArg(n, i as int32, args[i]) && viewSources(w, args[i], defs).length > 0))) continue;
			const view = whole ? viewArgOf(n, i as int32, args[i])! : args[i];
			args[i] = snapshotOf(view, w.checker!);
		}
	};
	step(root);
}

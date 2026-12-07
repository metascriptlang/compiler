import { Node, NodeKind, Type, TypeKind, CallExprData, NewExprData } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { isRoutineNode } from "../../ast/shape";
import { routineBody } from "../../checker/effects";
import { skipModifier, withoutReadonlyView } from "../../checker/types";
import { WriteEffects, WriteSummaries, LocalDefs, borrowedArgsToCopy, callerDefsOf, noteUnitDecls, viewSources } from "../../analyzer/writeEffects";
import { RcInfo, classifyCleanupOnly } from "../../analyzer/classify";
import { TransformHead } from "../index";
import { makeCall, runtimeRef } from "../util";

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

function isSpanArg(a: Node | null): boolean {
	if (a == null || a.nodeType == null) return false;
	const t = skipModifier(a.nodeType);
	return t != null && withoutReadonlyView(t).kind == TypeKind.Span;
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
		if (!args.some((a: Node | null): boolean => isSpanArg(a))) return;
		if (defs == null) defs = callerDefsOf(w, root);
		const flags = borrowedArgsToCopy(w, n, defs);
		for (let i = 0; i < args.length; i += 1) {
			if (!flags[i] || !isSpanArg(args[i]) || viewSources(w, args[i], defs).length == 0) continue;
			const copy = makeCall(runtimeRef("msSpanSnapshot", args[i].location), [args[i]], args[i].location);
			copy.nodeType = args[i].nodeType;
			args[i] = copy;
		}
	};
	step(root);
}

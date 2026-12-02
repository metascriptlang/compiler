import {
	Node, NodeKind, NodeFlag, Type, TypeKind, SymbolFlag,
	CallExprData, ObjectLiteralData, SpreadExprData, UnaryExprData, UpdateExprData,
} from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { isRoutineNode } from "../../ast/shape";
import { routineFlagSet, RoutineFlag } from "../../checker/symbol";
import { routineFlags } from "../../checker/context";
import { routineBody } from "../../checker/effects";
import { skipModifier } from "../../checker/types";
import { inferCursors } from "../../analyzer/cursors";
import { WriteEffects, WriteSummaries, createRoutineDecls, createWriteSummaries, noteUnitDecls } from "../../analyzer/writeEffects";
import { RcInfo, noRcInfo } from "../../analyzer/classify";
import { TransformContext } from "../context";
import { TransformHead } from "../index";

// An alias on JS shares the object, so it sees every write, even one that frees nothing on C.
function everyWriteSeen(t: Type | null): RcInfo {
	const rc = noRcInfo();
	rc.needsCleanup = true;
	return rc;
}

// Shapes the C pipeline lowers before its analyzer and JS keeps run code or write in a way
// cursor inference does not see as a call or an assignment.
function seesAllCode(n: Node | null): boolean {
	if (n == null) return true;
	if (isRoutineNode(n) || n.kind == NodeKind.ClassDecl) return false;
	if (n.nodeType != null && skipModifier(n.nodeType).kind == TypeKind.Ptr) return false;
	match (n.kind) {
		NodeKind.AwaitExpr | NodeKind.YieldExpr | NodeKind.ForOfStmt | NodeKind.ForInStmt | NodeKind.OutExpr
			| NodeKind.HiddenAddr | NodeKind.DestructuringDecl | NodeKind.ArrayPattern | NodeKind.ObjectPattern => { return false; },
		NodeKind.HiddenDeref => { if (n.flags.has(NodeFlag.ExplicitDeref)) return false; },
		NodeKind.Identifier => { return n.resolvedSym == null || !n.resolvedSym.symFlags.has(SymbolFlag.JsCell); },
		NodeKind.UpdateExpr => { return (n.data as UpdateExprData).updateArg.kind == NodeKind.Identifier && seesAllCode((n.data as UpdateExprData).updateArg); },
		NodeKind.BinaryExpr => { if (n.flags.has(NodeFlag.UserOp)) return false; },
		NodeKind.UnaryExpr => { if (n.flags.has(NodeFlag.UserOp) || (n.data as UnaryExprData).unaryOp == "delete") return false; },
		NodeKind.SpreadExpr => { return false; },
		NodeKind.MemberExpr => {
			const decl = n.resolvedSym != null ? n.resolvedSym.declNode : null;
			if (decl != null && decl.flags.has(NodeFlag.Accessor)) return false;
		},
		NodeKind.ObjectLiteral => {
			for (const prop of (n.data as ObjectLiteralData).properties) {
				if (!seesAllCode(prop.kind == NodeKind.SpreadExpr ? (prop.data as SpreadExprData).spreadArg : prop)) return false;
			}
			return true;
		},
		NodeKind.CallExpr => {
			const d = n.data as CallExprData;
			const callee = d.callee;
			if (callee != null && callee.kind == NodeKind.MemberExpr) {
				let ok = true;
				forEachChild(callee, (c: Node): void => { ok = ok && seesAllCode(c); });
				if (!ok) return false;
			} else if (!seesAllCode(callee)) return false;
			for (const a of d.arguments) {
				if (!seesAllCode(a)) return false;
			}
			return true;
		},
		_ => {},
	};
	let ok = true;
	forEachChild(n, (c: Node): void => { ok = ok && seesAllCode(c); });
	return ok;
}

function suspends(routine: Node): boolean {
	const flags = routineFlagSet(routineFlags(routine));
	return flags.has(RoutineFlag.Async) || flags.has(RoutineFlag.Generator) || routine.flags.has(NodeFlag.WasAsync);
}

// A call writes what its callee's summary says (NIM-REF AN-36); without a build's tables a callee outside
// this unit writes anything.
export function markJsCursors(program: Node, ctx: TransformContext, programTables: WriteSummaries | null): Node {
	let tables = programTables;
	if (tables == null) {
		tables = createWriteSummaries(createRoutineDecls(), [], ctx.checkerCtx.dispatchRegistry);
		tables.unloweredWritesAnything = true;
		noteUnitDecls(tables, ctx.checkerCtx.modulePath, program);
	}
	tables.valueCells = true;
	const w: WriteEffects = { tables, checker: ctx.checkerCtx, unit: ctx.checkerCtx.modulePath, rcOf: everyWriteSeen, aliasMemo: new HashMap<Type, HashMap<Type, int32>>() };
	const visit = (n: Node): void => {
		if (isRoutineNode(n) && !suspends(n)) {
			const body = routineBody(n);
			if (body != null && body.kind == NodeKind.BlockStmt) {
				let plain = true;
				forEachChild(body, (c: Node): void => { plain = plain && seesAllCode(c); });
				if (plain) inferCursors(w, body);
			}
		}
		forEachChild(n, visit);
	};
	visit(program);
	return program;
}

export function markJsProgramCursors(units: TransformHead[], tables: WriteSummaries): void {
	for (const u of units) noteUnitDecls(tables, u.ctx.checkerCtx.modulePath, u.program);
	for (const u of units) markJsCursors(u.program, u.ctx, tables);
}

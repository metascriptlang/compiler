// Cancel safe points of a timed spawn (PARALOCK E83): the top of every loop body in the thunk checks
// the group's cancel, and a cancelled thunk returns the empty slot value, as a child the cancel
// skipped before it started does (ULTRALOCK T5).

import { Node, NodeKind, SourceLocation, Type, TypeKind, BlockStmtData, WhileStmtData, DoWhileStmtData, ForOfStmtData, ForStmtData, ForInStmtData, ArrowFunctionData, FunctionExprData, BooleanLiteralData } from "../../ast/node";
import { cloneIdent, makeCall, makeIf, makeBlock, makeReturn, makeDefaultValue, compilerProcRef } from "../util";
import { mapChildren, isFuncBoundary } from "../../ast/visitor";
import { booleanType } from "../../checker/types";
import { TransformContext } from "../context";

// `thunk` has its slot return type already (a boxed result is a pointer), so the empty value is null or void.
export function injectCancelSafePoints(thunk: Node, groupIdent: Node, loc: SourceLocation, ctx: TransformContext): void {
	const body = thunk.kind == NodeKind.ArrowFunction ? (thunk.data as ArrowFunctionData).arrowBody
		: thunk.kind == NodeKind.FunctionExpr ? (thunk.data as FunctionExprData).funcExprBody
		: null;
	if (body == null) return;
	const fnType = thunk.nodeType;
	const slotType = fnType != null && fnType.kind == TypeKind.Function ? fnType.typeReturn : null;
	injectInLoops(body, { groupIdent, slotType, loc, ctx });
}

interface SafePoint {
	groupIdent: Node;
	slotType: Type | null;
	loc: SourceLocation;
	ctx: TransformContext;
}

function makeCancelCheck(sp: SafePoint): Node {
	const checkCall = makeCall(compilerProcRef(sp.ctx, "msSpawnCheckCancel", sp.loc), [cloneIdent(sp.groupIdent, sp.loc)], sp.loc);
	checkCall.nodeType = booleanType();
	const empty = sp.slotType == null || sp.slotType.kind == TypeKind.Void ? null : makeDefaultValue(sp.slotType, sp.loc);
	return makeIf(checkCall, makeBlock([makeReturn(empty, sp.loc)], sp.loc), null, sp.loc);
}

function injectInLoops(node: Node, sp: SafePoint): void {
	if (isFuncBoundary(node) || node.kind == NodeKind.ClassDecl || node.kind == NodeKind.MethodDecl) return;
	match (node.kind) {
		NodeKind.WhileStmt => { const d = node.data as WhileStmtData; d.whileBody = withCheck(d.whileBody, sp); },
		NodeKind.ForStmt => { const d = node.data as ForStmtData; d.forBody = withCheck(d.forBody, sp); },
		NodeKind.ForOfStmt => { const d = node.data as ForOfStmtData; d.forOfBody = withCheck(d.forOfBody, sp); },
		NodeKind.ForInStmt => { const d = node.data as ForInStmtData; d.forInBody = withCheck(d.forInBody, sp); },
		NodeKind.DoWhileStmt => {
			const d = node.data as DoWhileStmtData;
			if (!isFalseLiteral(d.doCondition)) d.doBody = withCheck(d.doBody, sp);
		},
		_ => {},
	};
	mapChildren(node, (child: Node): Node => {
		if (child != null) injectInLoops(child, sp);
		return child;
	});
}

function withCheck(body: Node, sp: SafePoint): Node {
	if (body.kind != NodeKind.BlockStmt) return makeBlock([makeCancelCheck(sp), body], body.location);
	const bd = body.data as BlockStmtData;
	bd.statements = [makeCancelCheck(sp), ...bd.statements];
	return body;
}

function isFalseLiteral(n: Node | null): boolean {
	return n != null && n.kind == NodeKind.BooleanLiteral && !(n.data as BooleanLiteralData).boolValue;
}

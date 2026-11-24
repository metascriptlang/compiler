// A conditional's arm that yields a view must not own the storage the view reads: the reference gives an
// if-expression's result a temp in the parent scope and moves each arm's value into it, so what an arm
// produces lives as long as the statement that reads the result. An arm here is a block, so a fresh value
// it declares dies with it while the view it cut lives on. Both lowerings of a conditional that put an
// arm in its own block (callHoist for a bound or assigned result, conditionalExprLower for the rest)
// declare such a value in the statement's scope, nil-initialised, and assign it in the arm.

import { Node, NodeKind, DeclKind, Symbol, Type, SourceLocation, HiddenStdConvData, MemberExprData, ArrayAccessData, CallExprData, VariableDeclData } from "../../ast/node";
import { TransformContext, freshTempSym } from "../context";
import { isViewType, isPrimitiveKind } from "../../checker/types";
import { isViewCall, viewCallSources, receiverOf } from "../../checker/effects";
import { cloneIfPure } from "../place";
import { replaceInExpr } from "../walker";
import { makeVarDecl, makeIdentResolved, makeAssign, makeExprStmt, resultPlaceholder } from "../util";

// `value` becomes `sym`, declared in `scope` and assigned by the returned statement, which the arm runs.
export function parkInStatementScope(sym: Symbol, ty: Type | null, value: Node, scope: Node[], loc: SourceLocation): Node {
	const decl = makeVarDecl(sym.name, resultPlaceholder(ty, loc), DeclKind.Let, loc);
	decl.resolvedSym = sym;
	decl.nodeType = ty;
	scope.push(decl);
	return makeExprStmt(makeAssign(makeIdentResolved(sym, loc), value, loc), loc);
}

// The `const $hoist = call()` statements of one arm, as the statements that give each a statement-scope temp.
export function liftArmTemps(pre: Node[], scope: Node[]): Node[] {
	const out: Node[] = [];
	for (const s of pre) {
		const init = s.kind == NodeKind.VariableDecl ? (s.data as VariableDeclData).initializer : null;
		if (init == null || s.resolvedSym == null) {
			out.push(s);
			continue;
		}
		out.push(parkInStatementScope(s.resolvedSym, s.nodeType, init, scope, s.location));
	}
	return out;
}

function ownsStorage(t: Type | null): boolean {
	return t != null && !isPrimitiveKind(t.kind) && !isViewType(t);
}

// What a call that returns a view reads: the sources of a view call, and for a call returning a struct that
// holds a view, as the borrow analysis takes it, its receiver and every argument.
function callReads(call: Node): Node[] {
	const read: Node[] = [];
	if (isViewCall(call)) {
		viewCallSources(call, read);
		return read;
	}
	const recv = receiverOf(call);
	if (recv != null) read.push(recv);
	for (const a of (call.data as CallExprData).arguments) read.push(a);
	return read;
}

// The values `e` is cut from that nothing but `e` keeps alive: a conversion's operand, what a view call
// reads, the root of a field or element path; a place that outlives the statement reads as itself.
function collectSources(e: Node, out: Node[]): void {
	if (e == null || cloneIfPure(e) != null) return;
	if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.HiddenSubConv) {
		collectSources((e.data as HiddenStdConvData).convExpr, out);
		return;
	}
	if (e.kind == NodeKind.MemberExpr) {
		collectSources((e.data as MemberExprData).object, out);
		return;
	}
	if (e.kind == NodeKind.ArrayAccess) {
		collectSources((e.data as ArrayAccessData).array, out);
		return;
	}
	if (e.kind == NodeKind.CallExpr && (isViewCall(e) || isViewType(e.nodeType))) {
		for (const r of callReads(e)) collectSources(r, out);
		return;
	}
	if (ownsStorage(e.nodeType)) out.push(e);
}

function yieldsView(arm: Node, result: Type | null): boolean {
	return isViewType(result) || isViewType(arm.nodeType);
}

// True when the arm, whose result is a view, reads a value the arm produces.
export function armReadsItsOwnValue(arm: Node, result: Type | null): boolean {
	if (!yieldsView(arm, result)) return false;
	const sources: Node[] = [];
	collectSources(arm, sources);
	return sources.length > 0;
}

// The arm with each value it produces for its view moved into a statement-scope temp: the assignments the
// arm runs first are pushed on `assigned`, the declarations on `scope`.
export function parkArmSources(arm: Node, result: Type | null, assigned: Node[], scope: Node[], ctx: TransformContext): Node {
	if (!yieldsView(arm, result)) return arm;
	const sources: Node[] = [];
	collectSources(arm, sources);
	if (sources.length == 0) return arm;
	const parked = new HashMap<Node, Node>();
	for (const source of sources) {
		const at = source.location;
		const sym = freshTempSym(ctx, "armsrc", source.nodeType);
		assigned.push(parkInStatementScope(sym, source.nodeType, source, scope, at));
		const read = makeIdentResolved(sym, at);
		read.nodeType = source.nodeType;
		parked.set(source, read);
	}
	return replaceInExpr(arm, (n: Node): Node => parked.get(n) ?? n);
}

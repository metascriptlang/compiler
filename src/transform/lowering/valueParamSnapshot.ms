import {
	Node, NodeKind, Symbol, SymbolKind, TypeKind, BlockStmtData, BinaryExprData,
	FunctionDeclData, FunctionExprData, ArrowFunctionData, MethodDeclData, CallExprData, Type,
} from "../../ast/node";
import { needsValueCopy, valueCopyRepr } from "../../checker/types";
import { CheckerContext, routineKindFlag, routineSuspends } from "../../checker/context";
import { TransformContext } from "../context";
import { TransformHead } from "../index";
import { walkNode } from "../walker";
import { makeIdentResolved, makeAssign, makeExprStmt } from "../util";
import { isRoutineNode } from "../../ast/shape";
import { isAssignOp } from "../../ast/operators";
import { anyDescendant, Visit } from "../../ast/visitor";
import { routineBodyBlock } from "./jsVarParamLower";
import { WriteEffects, WriteSummaries, createRoutineDecls, createWriteSummaries, noteUnitDecls, routineMayWriteValue } from "../../analyzer/writeEffects";
import { RcInfo, noRcInfo } from "../../analyzer/classify";

function runsAtFirstResume(routine: Node): boolean {
	const flags = match (routine.kind) {
		NodeKind.FunctionDecl => (routine.data as FunctionDeclData).fnFlags,
		NodeKind.FunctionExpr => (routine.data as FunctionExprData).funcExprFlags,
		NodeKind.ArrowFunction => (routine.data as ArrowFunctionData).arrowFlags,
		NodeKind.MethodDecl => (routine.data as MethodDeclData).methodFlags,
		_ => "",
	};
	const kind = routineKindFlag(flags);
	return kind == "generator" || kind == "async_generator";
}

function mayRunOtherCode(n: Node): Visit {
	match (n.kind) {
		NodeKind.CallExpr | NodeKind.NewExpr | NodeKind.AwaitExpr | NodeKind.YieldExpr | NodeKind.UpdateExpr
			| NodeKind.ForOfStmt | NodeKind.ForInStmt | NodeKind.ArrowFunction | NodeKind.FunctionExpr => { return Visit.Hit; },
		NodeKind.BinaryExpr => { return isAssignOp((n.data as BinaryExprData).operator) ? Visit.Hit : Visit.Descend; },
		NodeKind.MemberExpr => {
			const sym = n.resolvedSym;
			const decl = sym != null ? sym.declNode : null;
			return decl != null && decl.kind == NodeKind.MethodDecl ? Visit.Hit : Visit.Descend;
		},
		_ => { return Visit.Descend; },
	};
}

function passedByAddressOnEveryTarget(s: Symbol): boolean {
	const repr = valueCopyRepr(s.symbolType);
	return repr != null && repr.kind == TypeKind.Array;
}

// Code the routine's write summary does not see: a suspension lets the caller run, and a for-of or
// for-in runs the iteration protocol of its iterable.
function runsCodeUnsummarized(n: Node): Visit {
	if (isRoutineNode(n)) return Visit.Skip;
	match (n.kind) {
		NodeKind.AwaitExpr | NodeKind.YieldExpr | NodeKind.ForOfStmt | NodeKind.ForInStmt => { return Visit.Hit; },
		_ => { return Visit.Descend; },
	};
}

function names(n: Node, sym: Symbol): boolean {
	return anyDescendant(n, (m: Node): Visit => m.kind == NodeKind.Identifier && m.resolvedSym === sym ? Visit.Hit : Visit.Descend);
}

function capturedByNestedRoutine(body: Node, sym: Symbol): boolean {
	return anyDescendant(body, (n: Node): Visit => !isRoutineNode(n) ? Visit.Descend : names(n, sym) ? Visit.Hit : Visit.Skip);
}

// A suspending callee keeps its parameters past the call, as C's retainsParam counts it.
function handedToSuspendingCallee(body: Node, sym: Symbol): boolean {
	return anyDescendant(body, (n: Node): Visit => {
		if (isRoutineNode(n)) return Visit.Skip;
		if (n.kind != NodeKind.CallExpr || !routineSuspends(n.resolvedSym)) return Visit.Descend;
		return (n.data as CallExprData).arguments.some((a: Node | null): boolean => a != null && names(a, sym)) ? Visit.Hit : Visit.Descend;
	});
}

function snapshotSyms(routine: Node): Symbol[] {
	const out: Symbol[] = [];
	if (routine.paramSyms == null) return out;
	for (const s of routine.paramSyms!) {
		if (s.symbolKind == SymbolKind.Parameter && needsValueCopy(s.symbolType) && !passedByAddressOnEveryTarget(s)) out.push(s);
	}
	return out;
}

// JS frees nothing on a write, so every write a routine makes is one the parameter may see.
function writesSeen(t: Type | null): RcInfo {
	const rc = noRcInfo();
	rc.needsCleanup = true;
	return rc;
}

function jsSnapshotWrites(tables: WriteSummaries, checker: CheckerContext): WriteEffects {
	return { tables, checker, unit: checker.modulePath, rcOf: writesSeen, aliasMemo: new HashMap<Type, HashMap<Type, int32>>() };
}

// A by-value struct parameter binds the value the call passed, as the C parameter
// copy does, so a write through another path (a `ref` argument, a global, an
// element, a field) cannot reach it; the assignment is the parameter's own copy
// (it rebinds, like any assignment to a view binding). On JS only where something
// can reach the caller's object while the parameter still reads it (NIM-REF AN-36).
// An array is no copy on C (`ccgIntroducedPtr`), so a write elsewhere reaches it.
export function lowerValueParamSnapshot(program: Node, ctx: TransformContext): Node {
	let w: WriteEffects | null = null;
	if (ctx.jsBackend) {
		const tables = createWriteSummaries(createRoutineDecls(), [], ctx.checkerCtx.dispatchRegistry);
		tables.unloweredWritesAnything = true;
		noteUnitDecls(tables, ctx.checkerCtx.modulePath, program);
		w = jsSnapshotWrites(tables, ctx.checkerCtx);
	}
	snapshotParams(program, w);
	return program;
}

// Every unit is lowered to this pass and noted before any routine is decided, as the C analyzer
// reads summaries only after every unit's transform (NIM-REF AN-36), so no callee reads as a unit
// not lowered yet. The JS check lowerings come after, as C lowers access after its analyzer.
export function snapshotJsValueParams(units: TransformHead[], tables: WriteSummaries): void {
	for (const u of units) noteUnitDecls(tables, u.ctx.checkerCtx.modulePath, u.program);
	for (const u of units) snapshotParams(u.program, jsSnapshotWrites(tables, u.ctx.checkerCtx));
}

function snapshotParams(program: Node, w: WriteEffects | null): void {
	walkNode(program, (node: Node): Node => {
		if (!isRoutineNode(node) || runsAtFirstResume(node)) return node;
		const syms = snapshotSyms(node);
		if (syms.length == 0) return node;
		const body = routineBodyBlock(node);
		if (body == null || !anyDescendant(body, mayRunOtherCode)) return node;
		const copied = w == null || anyDescendant(body, runsCodeUnsummarized) ? syms
			: syms.filter((s: Symbol): boolean => capturedByNestedRoutine(body, s) || handedToSuspendingCallee(body, s) || routineMayWriteValue(w!, node, s.symbolType));
		if (copied.length == 0) return node;
		const bs = body.data as BlockStmtData;
		const pro: Node[] = [];
		for (const s of copied) {
			pro.push(makeExprStmt(makeAssign(makeIdentResolved(s, node.location), makeIdentResolved(s, node.location), node.location), node.location));
		}
		for (const st of bs.statements) pro.push(st);
		bs.statements = pro;
		return node;
	});
}

import { Node, NodeFlag, NodeKind, Symbol, SymbolKind, Type, TypeKind, CallingConvention, ProgramData, ExportDeclData, DecoratedDeclData, FunctionDeclData, BinaryExprData, CallExprData, MemberExprData, ObjectLiteralData, ArrayLiteralData } from "../ast/node";
import { Visit, anyDescendant, forEachChild } from "../ast/visitor";
import { RoutineFlag, hasFlag, routineFlagSet, SymbolFlag } from "../checker/symbol";
import { dispatchEntryFor, dispatchOverrideTable } from "../checker/context";
import { calledRoutineType } from "../checker/effects";
import { forEachNodeRunBeforeAnyExit } from "../checker/everyExit";
import { callMayRaise, newMayRaise } from "../checker/raises";
import { boundElement, createSink, getElementType, isUncountedElement } from "../checker/types";
import { TransformContext } from "../transform/context";
import { classifyType } from "./classify";
import { enterLowerReads, lowerReadsOn, lowerSymKey, recordLowerRead } from "../compiler/transam/lowerReads";
import { isGeneratorBody, isPtrField } from "./inject";

class Routine {
	decl: Node;
	sym: Symbol;
	ctx: TransformContext;
	at: int32;
}

function routineDecl(stmt: Node): Node | null {
	if (stmt.kind == NodeKind.ExportDecl) return routineDecl((stmt.data as ExportDeclData).exportedDecl);
	if (stmt.kind == NodeKind.DecoratedDecl) return routineDecl((stmt.data as DecoratedDeclData).decoratedNode);
	return stmt.kind == NodeKind.FunctionDecl ? stmt : null;
}

function inferable(decl: Node, overriding: HashSet<Symbol>, actorImpls: HashSet<Symbol>, ctx: TransformContext): boolean {
	const d = decl.data as FunctionDeclData;
	const sym = decl.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.Function || d.fnBody == null || d.fnBody.kind != NodeKind.BlockStmt) return false;
	const flags = routineFlagSet(d.fnFlags);
	if (flags.has(RoutineFlag.Generic) || flags.has(RoutineFlag.Extern)) return false;
	if (sym.overloads.length > 0 || sym.overloadIdx != 0 || sym.exportName != "" || sym.nativeName != "" || overriding.has(sym)) return false;
	const entry = dispatchEntryFor(ctx.checkerCtx.dispatchRegistry, sym);
	if (entry != null && entry.overloaded) return false;
	if (hasFlag(sym, SymbolFlag.ImportC) || hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.OverloadSig) || hasFlag(sym, SymbolFlag.Borrow) || hasFlag(sym, SymbolFlag.CompileTime)) return false;
	if (sym.instantiatedFrom != null) return false;
	if (hasFlag(sym, SymbolFlag.Forward) || hasFlag(sym, SymbolFlag.WasForwarded) || hasFlag(sym, SymbolFlag.Async)) return false;
	if (actorImpls.has(sym)) return false;
	const t = sym.symbolType;
	if (t == null || t.kind != TypeKind.Function || t.callConv == CallingConvention.CcInline || isGeneratorBody(d.fnBody)) return false;
	return decl.paramSyms != null && decl.paramSyms.length == t.typeChildren.length;
}

function noteObserved(n: Node, candidates: HashSet<Symbol>, observed: HashSet<Symbol>): void {
	if (n.kind == NodeKind.FunctionDecl || n.kind == NodeKind.ExportDecl || n.kind == NodeKind.DecoratedDecl) {
		forEachChild(n, (c: Node): void => noteObserved(c, candidates, observed));
		return;
	}
	if (n.kind == NodeKind.CallExpr) {
		const d = n.data as CallExprData;
		const callee = d.callee;
		if (callee.kind == NodeKind.MemberExpr) noteObserved((callee.data as MemberExprData).object, candidates, observed);
		else if (callee.kind != NodeKind.Identifier) noteObserved(callee, candidates, observed);
		for (const a of d.arguments) noteObserved(a, candidates, observed);
		return;
	}
	if (n.resolvedSym != null && candidates.has(n.resolvedSym)) observed.add(n.resolvedSym);
	forEachChild(n, (c: Node): void => noteObserved(c, candidates, observed));
}

function paramIndex(arg: Node, params: Symbol[]): int32 {
	if (arg == null || arg.kind != NodeKind.Identifier || arg.resolvedSym == null) return -1;
	return params.indexOf(arg.resolvedSym) as int32;
}

function isLocalOfFrame(target: Node): boolean {
	const sym = target.resolvedSym;
	if (target.kind != NodeKind.Identifier || sym == null) return false;
	if (sym.symbolKind == SymbolKind.Parameter) return true;
	return (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Temp)
		&& !hasFlag(sym, SymbolFlag.Global) && !hasFlag(sym, SymbolFlag.StaticLocal);
}

function countedSlot(t: Type | null, ctx: TransformContext): boolean {
	return t != null && classifyType(t, ctx).needsCleanup;
}

function noteSinkSite(n: Node, params: Symbol[], hits: boolean[], ctx: TransformContext): void {
	if (n.kind == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		const at = paramIndex(d.right, params);
		if (d.operator == "=" && at >= 0 && !isLocalOfFrame(d.left) && countedSlot(d.left.nodeType, ctx)) hits[at] = true;
	} else if (n.kind == NodeKind.CallExpr) {
		const d = n.data as CallExprData;
		const formals = calledRoutineType(n)?.typeChildren ?? null;
		if (formals != null && n.resolvedSym != null && lowerReadsOn()) recordLowerRead(n.resolvedSym!.modulePath, "sinkFormals", lowerSymKey(n.resolvedSym), formals.map((f: Type): string => f.kind == TypeKind.Sink ? "1" : "0").join(""));
		if (formals != null) {
			for (let i = 0; i < d.arguments.length && i < formals.length; i += 1) {
				const at = paramIndex(d.arguments[i], params);
				if (at >= 0 && formals[i].kind == TypeKind.Sink && !isUncountedElement(boundElement(formals, i, d.arguments, null, d.callee))) hits[at] = true;
			}
		}
	} else if (n.kind == NodeKind.ObjectLiteral) {
		const od = n.data as ObjectLiteralData;
		for (let i = 0; i < od.properties.length; i += 1) {
			const at = paramIndex(od.properties[i], params);
			if (at >= 0 && !(i < od.keys.length && isPtrField(n.nodeType, od.keys[i]))) hits[at] = true;
		}
	} else if (n.kind == NodeKind.ArrayLiteral) {
		const counted = n.nodeType != null && !isUncountedElement(getElementType(n.nodeType));
		for (const e of (n.data as ArrayLiteralData).elements) {
			const at = paramIndex(e, params);
			if (at >= 0 && counted) hits[at] = true;
		}
	}
}

function loweredCallMayRaise(call: Node): boolean {
	if (call.kind == NodeKind.NewExpr) return newMayRaise(call);
	return !call.flags.has(NodeFlag.IntCheck) && callMayRaise(call);
}

function movable(t: Type, ctx: TransformContext): boolean {
	if (t.kind == TypeKind.Sink || t.kind == TypeKind.Var || t.kind == TypeKind.Lent || t.kind == TypeKind.Borrow || t.kind == TypeKind.Cursor || t.kind == TypeKind.Varargs) return false;
	return classifyType(t, ctx).needsCleanup;
}

export function inferSinkParams(trees: Node[], ctxs: TransformContext[]): void {
	if (trees.length != ctxs.length) throw new Error("internal: sink inference tree/context count mismatch");
	if (ctxs.length == 0) return;
	const registry = ctxs[0].checkerCtx.dispatchRegistry;
	for (const ctx of ctxs) {
		if (ctx.checkerCtx.dispatchRegistry != registry) throw new Error("internal: sink inference mixes compilation owners");
	}
	const overriding = new HashSet<Symbol>();
	dispatchOverrideTable(registry).forEach((overrides: Symbol[], base: Symbol): void => {
		overriding.add(base);
		for (const o of overrides) overriding.add(o);
	});
	const actorImpls = new HashSet<Symbol>();
	for (const ctx of ctxs) ctx.actorImpls.forEach((impl: Symbol): void => { actorImpls.add(impl); });
	const routines: Routine[] = [];
	const candidates = new HashSet<Symbol>();
	for (let i = 0; i < trees.length; i += 1) {
		if (lowerReadsOn()) enterLowerReads(ctxs[i].checkerCtx.modulePath);
		for (const stmt of (trees[i].data as ProgramData).programStmts) {
			const decl = routineDecl(stmt);
			if (decl != null && decl.resolvedSym != null && lowerReadsOn()) recordLowerRead("", "sinkOverriding", lowerSymKey(decl.resolvedSym), overriding.has(decl.resolvedSym!) ? "1" : "0");
			if (decl == null || !inferable(decl, overriding, actorImpls, ctxs[i])) continue;
			routines.push({ decl, sym: decl.resolvedSym!, ctx: ctxs[i], at: i });
			candidates.add(decl.resolvedSym!);
		}
	}
	const observed = new HashSet<Symbol>();
	for (const tree of trees) noteObserved(tree, candidates, observed);
	const observedIn: HashSet<Symbol>[] = [];
	if (lowerReadsOn()) {
		for (const tree of trees) {
			const seen = new HashSet<Symbol>();
			noteObserved(tree, candidates, seen);
			observedIn.push(seen);
		}
	}
	for (const r of routines) {
		if (lowerReadsOn()) {
			enterLowerReads(r.ctx.checkerCtx.modulePath);
			let outside = false;
			for (let j = 0; j < observedIn.length; j += 1) if (j != r.at && observedIn[j].has(r.sym)) outside = true;
			recordLowerRead("", "sinkObserved", lowerSymKey(r.sym), outside ? "1" : "0");
		}
		if (observed.has(r.sym)) continue;
		const params = r.decl.paramSyms!;
		const formals = r.sym.symbolType.typeChildren;
		const body = (r.decl.data as FunctionDeclData).fnBody;
		if (anyDescendant(body, (n: Node): Visit => n.flags.has(NodeFlag.Closure) ? Visit.Hit : Visit.Descend)) continue;
		const hits: boolean[] = [];
		for (let i = 0; i < params.length; i += 1) hits.push(false);
		forEachNodeRunBeforeAnyExit([body], loweredCallMayRaise, (n: Node): void => noteSinkSite(n, params, hits, r.ctx));
		for (let i = 0; i < formals.length; i += 1) {
			const byAddress = i < 31 && (r.sym.mutatedParams & (1 << (i as int32))) != 0;
			if (hits[i] && !byAddress && r.sym.symbolType.typeNames[i] != "this" && movable(formals[i], r.ctx)) formals[i] = createSink(formals[i]);
		}
	}
	if (lowerReadsOn()) enterLowerReads("");
}

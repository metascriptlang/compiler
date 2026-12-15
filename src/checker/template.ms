// src/checker/template.ms
//
// Template expansion. A template's body is expanded at the call site with
// parameter substitution — no function call is emitted; the expanded AST is
// re-checked in the caller's context.
//
// Expansion forms:
//   - body `return <expr>;` or a single expression statement → expression
//     template, usable anywhere an expression is.
//   - any other body → statement template: statement position only, expanded
//     through SpliceMany (`return`/`break`/`continue` bind to the CALLER).
// A parameter referenced N times duplicates its argument expression N times.
// Body locals are gensym-renamed (declaration + references) for hygiene.

import { befriend, unfriend, expansionOf, markExpansion } from "./visibility";
import {
	Node, NodeKind, IdentifierData, CallExprData,
	FunctionDeclData, BlockStmtData, ExprStmtData, ReturnStmtData, VariableDeclData,
	ForOfStmtData, ForInStmtData, TryCatchStmtData, ArrowFunctionData, FunctionExprData,
	MatchCaseData, SpliceManyData,
	Type, Symbol, createNodeAt, NodeFlag,
} from "../ast/node";
import { CheckerContext, addError, extractGenericNames, instantiationOf } from "./context";
import type { InstantiationState } from "./instantiationState";
import { RoutineFlag, routineFlagSet } from "./symbol";
import { inferredType, errorType, voidType, typeDisplayName, hasGenericParams, isUnknownType, isUnresolvedType, boundSlot, bindParam, declaredTypeParams } from "./types";
import { isAssignable, unmetConstraint, foldTypeParamCandidates } from "./compat";
import { bindFromExplicitTypeArgs, checkExplicitTypeArgArity } from "./resolvePass";
import { cloneNodeForCheck, cloneNodeKeepSem } from "../monomorphize/clone";
import { callCheckExpr } from "./checkerCallbacks";
import { forEachChild, mapChildren } from "../ast/visitor";
import { recordBodyRead } from "./bodyReads";

// Check if a function symbol is a template (has "template" in fnFlags).
export function isTemplateSym(sym: Symbol): boolean {
	if (sym == null || sym.declNode == null) return false;
	if (sym.declNode.kind != NodeKind.FunctionDecl) return false;
	const flags = (sym.declNode.data as FunctionDeclData).fnFlags;
	return routineFlagSet(flags).has(RoutineFlag.Template);
}

const TEMPLATE_DEPTH_LIMIT: int32 = 100;

export function templateGensymMark(st: InstantiationState): int32 {
	return st.gensymCounter;
}

export function rewindTemplateGensym(st: InstantiationState, mark: int32): void {
	st.gensymCounter = mark;
}

function nextGensym(st: InstantiationState): string {
	st.gensymCounter += 1;
	return String(st.gensymCounter);
}

export function nextQuoteGensymSuffix(ctx: CheckerContext): string {
	return "$q" + nextGensym(instantiationOf(ctx));
}

export function beginGensymUnit(st: InstantiationState): int32 {
	const outer = st.gensymCounter;
	st.gensymCounter = 0;
	return outer;
}

export function expandTemplate(ctx: CheckerContext, sym: Symbol, callNode: Node, callData: CallExprData, expectedType: Type | null): Type {
	const st = instantiationOf(ctx);
	if (st.templateDepth >= TEMPLATE_DEPTH_LIMIT) {
		addError(ctx, `Template '${sym.name}' instantiation too deep (limit ${TEMPLATE_DEPTH_LIMIT})`,
			callNode.location.line, callNode.location.column);
		return errorType();
	}
	recordBodyRead(sym.modulePath);
	st.templateDepth += 1;
	const result = expandTemplateInner(ctx, sym, callNode, callData, expectedType);
	st.templateDepth -= 1;
	return result;
}

interface SubstState {
	ctx: CheckerContext;
	symName: string;
	paramNames: string[];
	args: Node[];
	used: boolean[];
	gsuffix: string;
	localNames: string[];
	rejectDestructuring: boolean;
}

function expandTemplateInner(ctx: CheckerContext, sym: Symbol, callNode: Node, callData: CallExprData, expectedType: Type | null): Type {
	const fnDecl = sym.declNode;
	if (fnDecl == null) return inferredType();
	const fd = fnDecl.data as FunctionDeclData;
	if (fd.fnBody == null) return inferredType();

	const paramNames: string[] = [];
	for (const p of fd.params) {
		if (p != "this") paramNames.push(p);
	}
	if (callData.arguments.length != paramNames.length) {
		addError(ctx, `Template '${sym.name}' expects ${paramNames.length} args, got ${callData.arguments.length}`,
			callNode.location.line, callNode.location.column);
		return errorType();
	}

	const args: Node[] = callData.arguments;
	for (const arg of args) {
		callCheckExpr(ctx, arg, null);
	}
	if (!templateArgsFit(ctx, sym, fd, paramNames, args, callNode)) {
		return errorType();
	}

	const cloned = cloneNodeForCheck(fd.fnBody);
	const bd = cloned.data as BlockStmtData;

	const gensym = nextGensym(instantiationOf(ctx));
	const used: boolean[] = [];
	for (const p of paramNames) used.push(false);
	const localNames = collectBodyLocals(cloned);
	for (const nm of localNames) {
		if (nameIndex(paramNames, nm) >= 0) {
			addError(ctx, `Template '${sym.name}' declares local '${nm}' shadowing a parameter`,
				callNode.location.line, callNode.location.column);
			return errorType();
		}
	}
	const st: SubstState = {
		ctx, symName: sym.name, paramNames, args, used,
		gsuffix: "$t" + gensym, localNames,
		rejectDestructuring: true,
	};
	const rootMask: string[] = [];
	mapChildren(cloned, (c: Node): Node => substituteInto(c, st, rootMask));

	let expandedExpr: Node = null as unknown as Node;
	if (bd.statements.length == 1) {
		const stmt = bd.statements[0];
		if (stmt.kind == NodeKind.ReturnStmt) {
			const rd = stmt.data as ReturnStmtData;
			if (rd.argument != null) expandedExpr = rd.argument;
		} else if (stmt.kind == NodeKind.ExprStmt) {
			expandedExpr = (stmt.data as ExprStmtData).expr;
		}
	}
	if (expandedExpr == null) {
		if (ctx.stmtPosExpr != callNode) {
			addError(ctx, `Template '${sym.name}' expands to statements — call it as a standalone statement`,
				callNode.location.line, callNode.location.column);
			return errorType();
		}
		callNode.kind = NodeKind.SpliceMany;
		callNode.data = { spliceNodes: bd.statements } as SpliceManyData;
		callNode.nodeType = voidType();
		callNode.resolvedSym = null;
		markExpansion(ctx, callNode, expansionOf(ctx, callNode, sym.modulePath));
		return voidType();
	}

	// Check the expanded expression in the caller's context
	const friends = expansionOf(ctx, callNode, sym.modulePath);
	const friendScope = befriend(ctx, friends);
	callCheckExpr(ctx, expandedExpr, expectedType);
	unfriend(friendScope, friends);

	// Mutate the call node in place (same pattern as macro eager expansion)
	callNode.kind = expandedExpr.kind;
	callNode.data = expandedExpr.data;
	if (expandedExpr.typeArg != "") callNode.typeArg = expandedExpr.typeArg;
	if (expandedExpr.typeExprs != null) callNode.typeExprs = expandedExpr.typeExprs;
	callNode.nodeType = expandedExpr.nodeType;
	callNode.resolvedSym = expandedExpr.resolvedSym;
	callNode.flags = callNode.flags.has(NodeFlag.Parenthesized) ? expandedExpr.flags.incl(NodeFlag.Parenthesized) : expandedExpr.flags;

	return expandedExpr.nodeType != null ? expandedExpr.nodeType : inferredType();
}

export function gensymSplicePrefix(ctx: CheckerContext, splice: Node): void {
	const d = splice.data as SpliceManyData;
	const localNames: string[] = [];
	for (let i = 0; i < d.spliceNodes.length - 1; i += 1) {
		const stmt = d.spliceNodes[i];
		if (stmt.kind == NodeKind.VariableDecl) localNames.push((stmt.data as VariableDeclData).declName);
	}
	if (localNames.length == 0) return;
	const st: SubstState = {
		ctx, symName: "", paramNames: [], args: [], used: [],
		gsuffix: "$h" + nextGensym(instantiationOf(ctx)), localNames,
		rejectDestructuring: false,
	};
	const rootMask: string[] = [];
	mapChildren(splice, (c: Node): Node => substituteInto(c, st, rootMask));
}

// ===== Declared-type check =====
// Generic params bind from the first argument at that name; later arguments
// must be assignable to the binding. Concrete param types check directly.
// Unshaped/unresolved signatures skip the check (fail open — expansion
// re-checks the substituted body anyway).
function templateArgsFit(ctx: CheckerContext, sym: Symbol, fd: FunctionDeclData, paramNames: string[], args: Node[], callNode: Node): boolean {
	const symType = sym.symbolType;
	if (symType == null || symType.typeChildren == null) return true;
	let offset: int32 = 0;
	if (symType.typeChildren.length == paramNames.length + 1 && fd.params.length > 0 && fd.params[0] == "this") {
		offset = 1;
	} else if (symType.typeChildren.length != paramNames.length) {
		return true;
	}
	const genNames = extractGenericNames(fd.fnFlags);
	if (!checkExplicitTypeArgArity(ctx, callNode, genNames, sym.name, declaredTypeParams(sym, genNames.length))) return false;
	const own = sym.typeParams.length == genNames.length ? sym.typeParams : [];
	const bound = bindFromExplicitTypeArgs(callNode, own, ctx);
	const boundFrom: int32[] = bound.params.map((_p: Type): int32 => -1);
	const candParams: Type[] = [];
	const candTypes: Type[] = [];
	const candFrom: int32[] = [];
	for (let i: int32 = 0; i < args.length; i++) {
		const declared = symType.typeChildren[i + offset];
		const argT = args[i].nodeType;
		if (declared == null || argT == null) continue;
		if (own.indexOf(declared) >= 0) {
			candParams.push(declared);
			candTypes.push(argT);
			candFrom.push(i);
			continue;
		}
		if (hasGenericParams(declared) || isUnknownType(declared) || isUnresolvedType(declared)) continue;
		if (!isAssignable(argT, declared)) {
			addError(ctx, `Template '${sym.name}': argument ${i + 1} expects ${typeDisplayName(declared)}, got ${typeDisplayName(argT)}`,
				callNode.location.line, callNode.location.column);
			return false;
		}
	}
	const skip: boolean[] = candParams.map((_p: Type): boolean => false);
	const fold = foldTypeParamCandidates(candParams, candTypes, skip, bound);
	for (let k = 0; k < fold.params.length; k += 1) {
		if (boundSlot(bound, fold.params[k]) >= 0) continue;
		bindParam(bound, fold.params[k], fold.types[k]);
		boundFrom.push(fold.chosen[k] >= 0 ? candFrom[fold.chosen[k]] : -1);
	}
	if (fold.misfits.length > 0) {
		const m = fold.misfits[0];
		const bidx = boundSlot(bound, candParams[m]);
		const origin = boundFrom[bidx] >= 0 ? ` — '${candParams[m].typeName}' was bound by argument ${boundFrom[bidx]}` : "";
		addError(ctx, `Argument type mismatch in '${sym.name}' arg ${candFrom[m]}: got ${typeDisplayName(candTypes[m])}, expected ${typeDisplayName(bound.types[bidx])}${origin}`,
			args[candFrom[m]].location.line, args[candFrom[m]].location.column);
		return false;
	}
	for (let bi = 0; bi < bound.params.length; bi += 1) {
		const unmet = unmetConstraint(bound.params[bi], bound.types[bi], bound.params, bound.types);
		if (unmet == null) continue;
		const at = boundFrom[bi] >= 0 ? args[boundFrom[bi]].location : callNode.location;
		addError(ctx, `Type '${typeDisplayName(bound.types[bi])}' does not satisfy constraint '${typeDisplayName(unmet)}' for type parameter '${bound.params[bi].typeName}' in '${sym.name}'`,
			at.line, at.column);
		return false;
	}
	return true;
}

// ===== Hygiene: body-local collection =====
// Nested function bodies keep their own locals (no escape into the caller);
// only names declared in the template body itself are gensym-renamed.
function collectBodyLocals(body: Node): string[] {
	const out: string[] = [];
	forEachChild(body, (c: Node): void => { collectLocalsWalk(c, out); });
	return out;
}

function collectLocalsWalk(n: Node, out: string[]): void {
	const k = n.kind;
	if (k == NodeKind.ArrowFunction || k == NodeKind.FunctionExpr || k == NodeKind.FunctionDecl) return;
	if (k == NodeKind.VariableDecl) {
		out.push((n.data as VariableDeclData).declName);
	} else if (k == NodeKind.ForOfStmt) {
		const d = n.data as ForOfStmtData;
		if (d.forOfBinding != "") out.push(d.forOfBinding);
	} else if (k == NodeKind.ForInStmt) {
		const d = n.data as ForInStmtData;
		if (d.forInBinding != "") out.push(d.forInBinding);
	} else if (k == NodeKind.TryCatchStmt) {
		const d = n.data as TryCatchStmtData;
		if (d.catchName != "") out.push(d.catchName);
	}
	forEachChild(n, (c: Node): void => { collectLocalsWalk(c, out); });
}

// ===== Substitution walker =====
// Universal traversal via mapChildren — every child slot of every NodeKind.
// `masked` holds names shadowed by nested function params or match bindings:
// those resolve to the inner binding, never to a template param or body local.
function substituteInto(n: Node, st: SubstState, masked: string[]): Node {
	if (n == null) return n;
	const k = n.kind;
	if (k == NodeKind.Identifier) {
		const idd = n.data as IdentifierData;
		const nm = idd.name;
		if (nameIndex(masked, nm) >= 0) return n;
		const pidx = nameIndex(st.paramNames, nm);
		if (pidx >= 0) {
			if (!st.used[pidx]) {
				st.used[pidx] = true;
				return st.args[pidx];
			}
			return cloneNodeKeepSem(st.args[pidx]);
		}
		if (nameIndex(st.localNames, nm) >= 0) {
			idd.name = nm + st.gsuffix;
		}
		return n;
	}
	if (k == NodeKind.VariableDecl) {
		const d = n.data as VariableDeclData;
		if (nameIndex(st.localNames, d.declName) >= 0) d.declName = d.declName + st.gsuffix;
	} else if (k == NodeKind.ForOfStmt) {
		const d = n.data as ForOfStmtData;
		if (nameIndex(st.localNames, d.forOfBinding) >= 0) d.forOfBinding = d.forOfBinding + st.gsuffix;
	} else if (k == NodeKind.ForInStmt) {
		const d = n.data as ForInStmtData;
		if (nameIndex(st.localNames, d.forInBinding) >= 0) d.forInBinding = d.forInBinding + st.gsuffix;
	} else if (k == NodeKind.TryCatchStmt) {
		const d = n.data as TryCatchStmtData;
		if (nameIndex(st.localNames, d.catchName) >= 0) d.catchName = d.catchName + st.gsuffix;
	} else if (k == NodeKind.DestructuringDecl && st.rejectDestructuring) {
		addError(st.ctx, `Template '${st.symName}': destructuring declarations in a template body are not supported yet`,
			n.location.line, n.location.column);
		return n;
	} else if (k == NodeKind.ArrowFunction) {
		const d = n.data as ArrowFunctionData;
		const ext = extendMask(masked, d.arrowParams, st);
		mapChildren(n, (c: Node): Node => substituteInto(c, st, ext));
		return n;
	} else if (k == NodeKind.FunctionExpr) {
		const d = n.data as FunctionExprData;
		const ext = extendMask(masked, d.funcExprParams, st);
		mapChildren(n, (c: Node): Node => substituteInto(c, st, ext));
		return n;
	} else if (k == NodeKind.FunctionDecl) {
		const d = n.data as FunctionDeclData;
		const ext = extendMask(masked, d.params, st);
		mapChildren(n, (c: Node): Node => substituteInto(c, st, ext));
		return n;
	} else if (k == NodeKind.MatchCase) {
		const d = n.data as MatchCaseData;
		const bindings: string[] = [];
		for (const pat of d.casePatterns) {
			if (pat != null && pat.kind == NodeKind.Identifier) {
				bindings.push((pat.data as IdentifierData).name);
			}
		}
		const ext = extendMask(masked, bindings, st);
		mapChildren(n, (c: Node): Node => substituteInto(c, st, ext));
		return n;
	}
	mapChildren(n, (c: Node): Node => substituteInto(c, st, masked));
	return n;
}

function extendMask(masked: string[], names: string[], st: SubstState): string[] {
	let ext: string[] = masked;
	let copied = false;
	for (const nm of names) {
		if (nameIndex(st.paramNames, nm) < 0 && nameIndex(st.localNames, nm) < 0) continue;
		if (!copied) {
			const c: string[] = [];
			for (const m of masked) c.push(m);
			ext = c;
			copied = true;
		}
		ext.push(nm);
	}
	return ext;
}

function paramSubstState(paramNames: string[], args: Node[]): SubstState {
	const used: boolean[] = [];
	for (const p of paramNames) used.push(false);
	return {
		ctx: null as unknown as CheckerContext, symName: "", paramNames, args, used,
		gsuffix: "", localNames: [], rejectDestructuring: false,
	};
}

export function referencedParams(node: Node, paramNames: string[]): boolean[] {
	const args: Node[] = [];
	for (const p of paramNames) args.push(createNodeAt(NodeKind.Identifier, { name: p }, node.location));
	const st = paramSubstState(paramNames, args);
	substituteInto(cloneNodeForCheck(node), st, []);
	return st.used;
}

export function substituteParams(node: Node, paramNames: string[], args: Node[]): Node {
	return substituteInto(node, paramSubstState(paramNames, args), []);
}

function nameIndex(list: string[], name: string): int32 {
	for (let i: int32 = 0; i < list.length; i++) {
		if (list[i] == name) return i;
	}
	return -1;
}

// Var (out/ref) param uses and Borrow<T> uses are locations behind a pointer. Materialize the
// deref in the AST (HiddenDeref) before the analyzer so lifecycle hooks see
// a location, not a raw pointer-typed identifier (Reference: tyVar use deref).
// Args bound to a Var formal get the implicit ADDR instead (Reference
// takeImplicitAddr): HiddenAddr around the lvalue, except forwarding — an
// arg that already denotes a Var param passes its pointer raw. Generated
// lifecycle ops are skipped: destructorLifting emits their derefs already.

import { Node, NodeKind, Type, TypeKind, CallExprData, OutExprData, HiddenDerefData } from "../../ast/node";
import { TransformContext } from "../context";
import { mapChildren } from "../walker";
import { makeHiddenDeref, makeHiddenAddr } from "../util";
import { hasFlag, SymbolFlag, overloadWinner } from "../../checker/symbol";

function isVarType(t: Type): boolean {
	return t != null && t.kind == TypeKind.Var;
}

function isGeneratedOp(n: Node): boolean {
	return n.resolvedSym != null && hasFlag(n.resolvedSym, SymbolFlag.GeneratedOp);
}

function calleeFormals(d: CallExprData): readonly Unowned<Type>[] {
	let t = d.callee.nodeType;
	if ((t == null || t.kind != TypeKind.Function) && d.callee.resolvedSym != null) {
		t = d.callee.resolvedSym.symbolType;
	}
	if (t == null || t.kind != TypeKind.Function) return [];
	return t.typeChildren;
}

// A `from "&name"` extern takes the address of its first argument at the call, which is the implicit
// ADDR a Var first formal asks for: taking it here too would pass the address of an address.
function externTakesReceiverAddress(d: CallExprData): boolean {
	const sym = d.callee.resolvedSym;
	return sym != null && overloadWinner(sym, d.resolvedOverloadIdx).nativeName.startsWith("&");
}

function readsThroughPointer(t: Type): boolean {
	return isVarType(t) || (t != null && t.kind == TypeKind.Borrow);
}

function wrapVarUse(node: Node): Node {
	const s = node.resolvedSym;
	if (s == null || !readsThroughPointer(s.symbolType)) return node;
	const hd = makeHiddenDeref(node, node.location);
	// ONE peel off the SYMBOL's Var type — the ident's own nodeType may already
	// be peeled by the checker's read path, and `(*ident)` is exactly one
	// deref of the T* the ident denotes.
	if (s.symbolType.typeReturn != null) {
		hd.nodeType = s.symbolType.typeReturn;
	}
	return hd;
}

function isForwardingVarIdent(n: Node): boolean {
	if (n == null || n.kind != NodeKind.Identifier) return false;
	if (n.resolvedSym != null) return isVarType(n.resolvedSym.symbolType);
	// Unannotated synthetic idents (synthesized forwarding args) pass raw;
	// checker-typed user idents always carry nodeType, so null means synthetic.
	if (n.nodeType == null) return true;
	return isVarType(n.nodeType);
}

function isHeapArray(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array;
}

// A `T[]` bound to a `ref Vec<T>` formal passes its payload: addr(deref(arg)) is the pointer
// the Ref already holds (Reference takeImplicitAddr: nkDerefExpr returns n[0]).
function takeArrayPayload(arg: Node, formal: Type): Node | null {
	if (formal.typeReturn == null || formal.typeReturn.kind != TypeKind.Array || !isHeapArray(arg.nodeType)) return null;
	return makeHiddenAddr(makeHiddenDeref(visit(arg), arg.location), arg.location);
}

function takeImplicitAddr(arg: Node): Node {
	if (arg.kind == NodeKind.Identifier) {
		if (isForwardingVarIdent(arg)) return arg;
		return makeHiddenAddr(arg, arg.location);
	}
	if (arg.kind == NodeKind.OutExpr) {
		const d = arg.data as OutExprData;
		if (d.outArg == null) return arg;
		if (isForwardingVarIdent(d.outArg)) return d.outArg;
		return makeHiddenAddr(visit(d.outArg), arg.location);
	}
	if (arg.kind == NodeKind.HiddenAddr) return arg;
	return makeHiddenAddr(visit(arg), arg.location);
}

function visit(node: Node): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.FunctionDecl && isGeneratedOp(node)) return node;
	if (node.kind == NodeKind.Identifier) return wrapVarUse(node);
	if (node.kind == NodeKind.HiddenDeref) {
		const d = node.data as HiddenDerefData;
		if (d.expr == null) return node;
		if (d.expr.kind == NodeKind.Identifier && d.expr.nodeType != null && d.expr.nodeType.kind == TypeKind.Borrow) return node;
		d.expr = visit(d.expr);
		return node;
	}
	if (node.kind == NodeKind.OutExpr) {
		const d = node.data as OutExprData;
		if (d.outArg != null && d.outArg.kind != NodeKind.Identifier) d.outArg = visit(d.outArg);
		return node;
	}
	if (node.kind == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		d.callee = visit(d.callee);
		const formals = calleeFormals(d);
		const addressedByNative = externTakesReceiverAddress(d);
		let i = 0;
		while (i < d.arguments.length) {
			const a = d.arguments[i];
			const varFormal = formals != null && i < formals.length && isVarType(formals[i]) && !(i == 0 && addressedByNative);
			if (a != null) {
				d.arguments[i] = varFormal ? (takeArrayPayload(a, formals[i]) ?? takeImplicitAddr(a)) : visit(a);
			}
			i += 1;
		}
		return node;
	}
	mapChildren(node, visit);
	return node;
}

export function insertVarParamDerefs(program: Node, ctx: TransformContext): Node {
	mapChildren(program, visit);
	return program;
}

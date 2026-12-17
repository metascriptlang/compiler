// Void bind lowering — a bound void result materializes its null carrier.
// `const n = f()` (f(): void) becomes `f(); const n = null;`, the binding's
// symbol is retyped to null (C repr: void*), and surviving void-stamped
// identifier uses are restamped, so no `void` local, array element, or async
// env field ever reaches the emitters. The checker has already applied the
// TS-strict refusals by the time this runs.

import { Node, NodeKind, SymbolKind, Type, TypeKind, DeclKind, VariableDeclData, BinaryExprData, MemberExprData, HiddenDerefData, HiddenStdConvData, ExprStmtData, BlockStmtData, ProgramData, ExportDeclData, ArrayLiteralData, ObjectLiteralData } from "../../ast/node";
import { nullType, createArray, createRef } from "../../checker/types";
import { TransformContext, freshOwnedSym, retypeChecked, retypeCheckedParts } from "../context";
import { walkBlockExpanding } from "../walker";
import { forEachChild, mapChildren } from "../../ast/visitor";
import { makeNull, makeExprStmt, makeVarDecl, makeIdentResolved, makeBinary } from "../util";

export function lowerVoidBind(program: Node, ctx: TransformContext): Node {
	eraseVoidParamReads(program);
	eraseVoidFieldReads(program);
	expandVoidBinds(program, ctx);
	restampVoidUse(program);
	return program;
}

// A void parameter has no runtime slot, so reading one yields the null carrier and
// leaves no name for a closure to capture. An assignment keeps its target.
export function eraseVoidParamReads(node: Node): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.BinaryExpr) {
		const bd = node.data as BinaryExprData;
		if (bd.operator == "=" && bd.left.kind == NodeKind.Identifier) {
			bd.right = eraseVoidParamReads(bd.right);
			return node;
		}
	}
	if (node.kind == NodeKind.Identifier && isVoidTyped(node) && node.resolvedSym != null
		&& node.resolvedSym.symbolKind == SymbolKind.Parameter) {
		const carrier = makeNull(node.location);
		carrier.nodeType = node.nodeType;
		return carrier;
	}
	mapChildren(node, eraseVoidParamReads);
	return node;
}

function isPlainPath(n: Node): boolean {
	if (n.kind == NodeKind.Identifier) return true;
	if (n.kind == NodeKind.HiddenDeref) return isPlainPath((n.data as HiddenDerefData).expr);
	if (n.kind == NodeKind.HiddenSubConv) return isPlainPath((n.data as HiddenStdConvData).convExpr);
	return n.kind == NodeKind.MemberExpr && isPlainPath((n.data as MemberExprData).object);
}

// A void-typed field has no C member, so reading one yields the null carrier.
// A field store keeps its target and only its object is walked.
function eraseVoidFieldReads(node: Node): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.BinaryExpr) {
		const bd = node.data as BinaryExprData;
		if (bd.operator == "=" && bd.left.kind == NodeKind.MemberExpr) {
			bd.right = eraseVoidFieldReads(bd.right);
			mapChildren(bd.left, eraseVoidFieldReads);
			return node;
		}
	}
	mapChildren(node, eraseVoidFieldReads);
	if (isVoidTyped(node) && node.kind == NodeKind.MemberExpr) {
		const carrier = makeNull(node.location);
		carrier.nodeType = node.nodeType;
		if (isPlainPath(node)) return carrier;
		const seq = makeBinary((node.data as MemberExprData).object, ",", carrier, node.location);
		seq.nodeType = node.nodeType;
		return seq;
	}
	return node;
}

function expandVoidBinds(node: Node, ctx: TransformContext): void {
	forEachChild(node, (child: Node): void => expandVoidBinds(child, ctx));
	if (node.kind == NodeKind.BlockStmt) {
		const d = node.data as BlockStmtData;
		d.statements = walkBlockExpanding(d.statements, (s: Node): Node[] => rewriteStmt(s, ctx));
	} else if (node.kind == NodeKind.Program) {
		const d = node.data as ProgramData;
		d.programStmts = walkBlockExpanding(d.programStmts, (s: Node): Node[] => rewriteStmt(s, ctx));
	}
}

function isVoidTyped(n: Node): boolean {
	return n != null && n.nodeType != null && n.nodeType.kind == TypeKind.Void;
}

function isEffectFree(n: Node): boolean {
	return n.kind == NodeKind.Identifier || n.kind == NodeKind.NullLiteral;
}

export function retypeDeclSymbol(decl: Node): void {
	if (decl.resolvedSym != null && decl.resolvedSym.symbolType != null
		&& decl.resolvedSym.symbolType.kind == TypeKind.Void) {
		retypeChecked(decl.resolvedSym, nullType());
	}
	if (decl.nodeType != null && decl.nodeType.kind == TypeKind.Void) {
		decl.nodeType = nullType();
	}
}

// An array slot holding a void call has no value to store: the call runs as its own
// statement and the slot keeps the null carrier. Effectful siblings ahead of the last
// void slot move to temps, so hoisting cannot reorder evaluation.
function materializeVoidSlots(expr: Node, ctx: TransformContext): Node[] {
	const pre: Node[] = [];
	if (expr == null) return pre;
	if (expr.kind == NodeKind.ArrayLiteral) {
		const d = expr.data as ArrayLiteralData;
		const voidCount = materializeSlotList(d.elements, pre, ctx);
		if (voidCount > 0 && voidCount == d.elements.length) {
			const nt = withNullElement(expr.nodeType);
			if (nt != null) expr.nodeType = nt;
		}
		return pre;
	}
	if (expr.kind == NodeKind.ObjectLiteral) {
		const d = expr.data as ObjectLiteralData;
		const voidCount = materializeSlotList(d.properties, pre, ctx);
		// The literal's struct type is the binding's own type object, so retyping the
		// void fields in place reaches the declaration too.
		if (voidCount > 0) {
			const lit = expr.nodeType;
			const t = lit != null && lit.kind == TypeKind.Ref && lit.typeReturn != null ? lit.typeReturn : lit;
			if (t != null && t.typeChildren != null) {
				const fields: Type[] = [];
				for (const c of t.typeChildren) fields.push(c != null && c.kind == TypeKind.Void ? nullType() : c);
				retypeCheckedParts(t, fields, t.typeReturn, t.typeExtra, t.typeInst, t.typeFlags);
			}
		}
		return pre;
	}
	return pre;
}

function materializeSlotList(items: Node[], pre: Node[], ctx: TransformContext): int32 {
	let lastVoid = -1;
	let voidCount = 0;
	for (let i = 0; i < items.length; i += 1) {
		if (isVoidTyped(items[i])) { lastVoid = i; voidCount += 1; }
	}
	if (lastVoid < 0) return 0;
	for (let i = 0; i <= lastVoid; i += 1) {
		const it = items[i];
		if (isVoidTyped(it)) {
			if (!isEffectFree(it)) pre.push(makeExprStmt(it, it.location));
			const carrier = makeNull(it.location);
			carrier.nodeType = nullType();
			items[i] = carrier;
		} else if (!isEffectFree(it)) {
			const sym = freshOwnedSym(ctx, "voidslot", it.nodeType);
			const decl = makeVarDecl(sym.name, it, DeclKind.Const, it.location);
			decl.nodeType = it.nodeType;
			decl.resolvedSym = sym;
			pre.push(decl);
			items[i] = makeIdentResolved(sym, it.location);
		}
	}
	return voidCount;
}

// Element retype only — the Ref wrapper decides the C repr, so rebuilding the array
// type without it turns a pointer local into a by-value one.
function withNullElement(t: Type | null): Type | null {
	if (t == null) return null;
	if (t.kind == TypeKind.Array) return createArray(nullType());
	if (t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array) {
		return createRef(createArray(nullType()));
	}
	return null;
}

function rewriteStmt(stmt: Node, ctx: TransformContext): Node[] {
	if (stmt.kind == NodeKind.ExportDecl) {
		const inner = (stmt.data as ExportDeclData).exportedDecl;
		if (inner == null || inner.kind != NodeKind.VariableDecl) return [stmt];
		const out = rewriteStmt(inner, ctx);
		out[out.length - 1] = stmt;
		return out;
	}
	if (stmt.kind == NodeKind.VariableDecl) {
		const d = stmt.data as VariableDeclData;
		if (d.initializer != null && isVoidTyped(d.initializer)) {
			const init = d.initializer;
			d.initializer = makeNull(stmt.location);
			retypeDeclSymbol(stmt);
			if (isEffectFree(init)) return [stmt];
			return [makeExprStmt(init, init.location), stmt];
		}
		if (d.initializer != null) {
			const pre = materializeVoidSlots(d.initializer, ctx);
			if (pre.length > 0) {
				const nt = withNullElement(stmt.nodeType);
				if (nt != null) stmt.nodeType = nt;
				if (stmt.resolvedSym != null) {
					const st = withNullElement(stmt.resolvedSym.symbolType);
					if (st != null) retypeChecked(stmt.resolvedSym, st);
				}
				pre.push(stmt);
				return pre;
			}
		}
		return [stmt];
	}
	if (stmt.kind == NodeKind.ExprStmt) {
		const ed = stmt.data as ExprStmtData;
		const e = ed.expr;
		if (e != null && e.kind == NodeKind.BinaryExpr) {
			const bd = e.data as BinaryExprData;
			if (bd.operator == "=" && bd.left.kind == NodeKind.MemberExpr && isVoidTyped(bd.left)) {
				const effects: Node[] = [];
				const target = (bd.left.data as MemberExprData).object;
				if (!isEffectFree(target)) effects.push(makeExprStmt(target, target.location));
				if (!isEffectFree(bd.right)) effects.push(makeExprStmt(bd.right, bd.right.location));
				return effects;
			}
			if (bd.operator == "=" && isVoidTyped(bd.right)) {
				const rhs = bd.right;
				bd.right = makeNull(stmt.location);
				if (isEffectFree(rhs)) return [stmt];
				return [makeExprStmt(rhs, rhs.location), stmt];
			}
			if (bd.operator == "=") {
				const pre = materializeVoidSlots(bd.right, ctx);
				if (pre.length > 0) { pre.push(stmt); return pre; }
			}
		}
	}
	return [stmt];
}

function restampVoidUse(node: Node): void {
	forEachChild(node, restampVoidUse);
	if (node.kind == NodeKind.Identifier && node.nodeType != null
		&& node.nodeType.kind == TypeKind.Void
		&& node.resolvedSym != null && node.resolvedSym.symbolType != null
		&& node.resolvedSym.symbolType.kind == TypeKind.Null) {
		node.nodeType = nullType();
	}
	// Every void bind and slot has been materialized by now, so a surviving void-typed
	// element read is a carrier read — leaving the stamp makes it stringify as <object>.
	if ((node.kind == NodeKind.ArrayAccess || node.kind == NodeKind.MemberExpr)
		&& node.nodeType != null && node.nodeType.kind == TypeKind.Void) {
		node.nodeType = nullType();
	}
}

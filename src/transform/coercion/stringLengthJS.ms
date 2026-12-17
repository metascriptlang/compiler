// String TS-tier coherence (JS backend) — LANG.md "The Index-Space Contract".
// JS strings are UTF-8 byte arrays, so the native property/index fall in BYTE
// space; the TS-named surface must be UTF-16 code units:
//   .length on String  → msStringLength(s)   (C routes via nativeLower, JS-only gap)
//   .byteLength on uint8[] → .length   (a plain array literal is not a typed array)
//   s[i]    on String  → charAt(s, i)        (C emits msStringArrayAccess already)
// Range access s[a..b] (Span<char>, byte tier) is left alone.

import { Node, NodeKind, MemberExprData, ArrayAccessData, BinaryExprData, HiddenStdConvData, TypeKind } from "../../ast/node";
import { TransformContext } from "../context";
import { walkNode } from "../walker";
import { makeCall, makeMember, compilerProcRef } from "../util";
import { unwrapRef, peelTransparentInstance, peelToRepr, createPrimitive } from "../../checker/types";
import { isFloatKind } from "../numKinds";

export function lowerStringLengthJS(program: Node, ctx: TransformContext): Node {
	walkNode(program, (n: Node): Node => rewriteStringTsTier(n, ctx));
	return program;
}

function rewriteStringTsTier(node: Node, ctx: TransformContext): Node {
	if (node.kind == NodeKind.MemberExpr) return rewriteLength(node, ctx);
	if (node.kind == NodeKind.ArrayAccess) return rewriteIndex(node, ctx);
	return node;
}

function rewriteLength(node: Node, ctx: TransformContext): Node {
	const d = node.data as MemberExprData;
	if (d.property != "length" && d.property != "byteLength" && d.property != "unicodeLength") return node;
	const objType = d.object.nodeType;
	if (d.property == "byteLength" && objType != null && unwrapRef(peelTransparentInstance(unwrapRef(objType))).kind == TypeKind.Array) {
		const bytes = makeMember(d.object, "length", node.location);
		bytes.nodeType = node.nodeType;
		return bytes;
	}
	if (objType == null || objType.kind != TypeKind.String) return node;
	const callee = d.property == "length" ? "msStringLength" : d.property;
	const result = makeCall(compilerProcRef(ctx, callee, node.location), [d.object], node.location);
	result.nodeType = node.nodeType;
	return result;
}

function rewriteIndex(node: Node, ctx: TransformContext): Node {
	const d = node.data as ArrayAccessData;
	const objType = d.array.nodeType;
	if (objType == null || objType.kind != TypeKind.String) return node;
	if (d.index.kind == NodeKind.BinaryExpr) {
		const bd = d.index.data as BinaryExprData;
		if (bd.operator == ".." || bd.operator == "...") return node;
	}
	const result = makeCall(compilerProcRef(ctx, "charAt", node.location), [d.array, charIndex(d.index, ctx)], node.location);
	result.nodeType = node.nodeType;
	return result;
}

function charIndex(index: Node, ctx: TransformContext): Node {
	if (index.kind != NodeKind.HiddenStdConv) return index;
	const d = index.data as HiddenStdConvData;
	const src = d.convExpr != null ? peelToRepr(d.convExpr.nodeType) : null;
	if (src == null || !isFloatKind(src.kind)) return index;
	if (ctx.rangeChecks) {
		const whole = makeCall(compilerProcRef(ctx, "msCheckIndexI64", index.location), [d.convExpr], index.location);
		whole.nodeType = d.convExpr.nodeType;
		d.convExpr = whole;
	}
	d.convType = createPrimitive(TypeKind.Int32);
	index.nodeType = d.convType;
	return index;
}

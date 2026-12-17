// Integer division, modulo and power on the C backend:
//
//   a / b    → msDivI32(a, b)         (a zero divisor and MIN / -1 raise)
//   a % b    → msModI32(a, b)
//   a /= b   → msDivAssignI32(a, b)   (the left side is evaluated once)
//   a ** b   → msPowI64(a, b)         (msPowWrapI64 under --danger)
//   x ** y   → msPowF64(x, y)         (a float power, ECMAScript's NaN cases)
//   a **= b  → msPowAssignI64(a, b)   (msPowAssignF64 on a float target, msPowWrapAssign under --danger)
//   f %= b   → msModAssignF64(f, b)   (a float target; fmod, the left side evaluated once)
//   n |= b   → msOrAssignF64(n, b)    (a number target of & | ^ << >> >>>, as n = n | b)
//
// Division by a literal that is neither 0 nor -1 cannot raise and stays an operator,
// as do all divisions under --danger. An 8- or 16-bit operation runs at 32 bits
// and its result is converted back, so it wraps at its own width.

import { Node, NodeKind, NodeFlag, CallExprData, BinaryExprData, UnaryExprData, UpdateExprData, HiddenStdConvData, NumberLiteralData, Type, TypeKind } from "../../ast/node";
import { peelStdConv } from "../../ast/shape";
import { peelToRepr, createPrimitive, typeDisplayName } from "../../checker/types";
import { wrapInConv, isBitwiseBinaryOp, isBitwiseCompoundOp } from "../../checker/fit";
import { TransformContext } from "../context";
import { walkNode, walkNodeChecked } from "../walker";
import { makeCall, compilerProcRef, makeNumber, isRuntimeProcCall } from "../util";
import { is64Kind, isSignedKind, isFloatKind } from "../numKinds";

export function lowerNumberBitwiseOperands(program: Node, ctx: TransformContext): Node {
	walkNode(program, (n: Node): Node => toInt32Visitor(n, ctx));
	return program;
}

function toInt32Visitor(node: Node, ctx: TransformContext): Node {
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (isBitwiseCompoundOp(d.operator)) {
			d.right = toInt32Operand(d.right, ctx);
			return node;
		}
		if (!isBitwiseBinaryOp(d.operator)) return node;
		d.left = toInt32Operand(d.left, ctx);
		d.right = toInt32Operand(d.right, ctx);
	} else if (node.kind == NodeKind.UnaryExpr) {
		const d = node.data as UnaryExprData;
		if (d.unaryOp == "~") d.operand = toInt32Operand(d.operand, ctx);
	}
	return node;
}

function toInt32Operand(operand: Node, ctx: TransformContext): Node {
	if (operand == null || operand.kind != NodeKind.HiddenStdConv) return operand;
	const d = operand.data as HiddenStdConvData;
	const dest = peelToRepr(d.convType);
	if (dest == null || dest.kind != TypeKind.Int32 || d.convExpr == null) return operand;
	const src = peelToRepr(d.convExpr.nodeType);
	if (src == null || !isFloatKind(src.kind)) return operand;
	const call = makeCall(compilerProcRef(ctx, "msToInt32", operand.location), [d.convExpr], operand.location);
	call.nodeType = d.convType;
	return call;
}

export function checkedScalarTarget(n: Node): Node | null {
	return n.kind == NodeKind.CallExpr && n.flags.has(NodeFlag.WritesOperand) ? (n.data as CallExprData).arguments[0] : null;
}

export function injectIntChecks(program: Node, ctx: TransformContext): Node {
	walkNodeChecked(program, ctx, (n: Node): Node => intCheckVisitor(n, ctx));
	return program;
}

function intCheckVisitor(node: Node, ctx: TransformContext): Node {
	if (node.kind == NodeKind.UnaryExpr) return ctx.rangeChecks ? checkedNegate(node, ctx) : node;
	if (node.kind == NodeKind.UpdateExpr) return ctx.rangeChecks && !node.flags.has(NodeFlag.NoOverflowCheck) ? checkedStep(node, ctx) : node;
	if (node.kind != NodeKind.BinaryExpr) return node;
	const d = node.data as BinaryExprData;
	if (d.operator == "**") return lowerPow(node, d, ctx);
	if (d.operator == "**=") return lowerPowAssign(node, d, ctx);
	const floatAssign = floatAssignHelper(d);
	if (floatAssign != "") {
		const call = makeCall(compilerProcRef(ctx, floatAssign, node.location), [d.left, d.right], node.location);
		call.nodeType = d.left.nodeType;
		return marked(call, false, true);
	}
	if (!ctx.rangeChecks) return node;
	if (d.operator == "/" || d.operator == "%") {
		const t = integerRepr(node.nodeType);
		if (t == null || cannotRaise(d.right, t)) return node;
		if (d.operator == "/" && isSubIntSigned(t.kind)) return checkedCall(ownWidthName("msDiv", t), [d.left, d.right], node, false, ctx);
		return atOwnWidth(marked(makeCall(compilerProcRef(ctx, helperName(d.operator == "/" ? "msDiv" : "msMod", t), node.location), [d.left, d.right], node.location), true, false), t, node);
	}
	if (d.operator == "/=" || d.operator == "%=") {
		const t = integerRepr(d.left.nodeType);
		if (t == null || cannotRaise(d.right, t)) return node;
		const name = d.operator == "/=" && isSubIntSigned(t.kind) ? ownWidthName("msDivAssign", t) : helperName(d.operator == "/=" ? "msDivAssign" : "msModAssign", t);
		const call = makeCall(compilerProcRef(ctx, name, node.location), [d.left, d.right], node.location);
		call.nodeType = d.left.nodeType;
		return marked(call, true, true);
	}
	const arith = node.flags.has(NodeFlag.NoOverflowCheck) ? "" : overflowPrefix(d.operator);
	if (arith != "") {
		const t = signedRepr(node.nodeType);
		if (t == null || isPointerRepr(d.left.nodeType) || isPointerRepr(d.right.nodeType)) return node;
		return checkedCall(ownWidthName(arith, t), [d.left, d.right], node, false, ctx);
	}
	const assign = overflowAssign(d.operator);
	if (assign != "" && !node.flags.has(NodeFlag.NoOverflowCheck) && (signedRepr(d.left.nodeType) != null || isChar(d.left.nodeType))) {
		const call = makeCall(compilerProcRef(ctx, assign, node.location), [d.left, d.right], node.location);
		call.nodeType = d.left.nodeType;
		return marked(call, true, true);
	}
	return node;
}

function overflowPrefix(op: string): string {
	return match (op) {
		"+" => "msAdd",
		"-" => "msSub",
		"*" => "msMul",
		_ => "",
	};
}

function overflowAssign(op: string): string {
	return match (op) {
		"+=" => "msAddAssign",
		"-=" => "msSubAssign",
		"*=" => "msMulAssign",
		_ => "",
	};
}

function checkedNegate(node: Node, ctx: TransformContext): Node {
	const d = node.data as UnaryExprData;
	if (d.unaryOp != "-" || isLiteral(d.operand)) return node;
	const t = signedRepr(node.nodeType);
	if (t == null) return node;
	return checkedCall(ownWidthName("msNeg", t), [d.operand], node, false, ctx);
}

function checkedStep(node: Node, ctx: TransformContext): Node {
	const d = node.data as UpdateExprData;
	if (signedRepr(d.updateArg.nodeType) == null && !isChar(d.updateArg.nodeType)) return node;
	const increment = d.updateOp == "++";
	if (!d.isPrefix) return checkedCall(increment ? "msPostInc" : "msPostDec", [d.updateArg], node, true, ctx);
	return checkedCall(increment ? "msAddAssign" : "msSubAssign", [d.updateArg, makeNumber(1, node.location)], node, true, ctx);
}

function typedCall(name: string, args: Node[], node: Node, ctx: TransformContext): Node {
	const call = makeCall(compilerProcRef(ctx, name, node.location), args, node.location);
	call.nodeType = node.nodeType;
	return call;
}

function checkedCall(name: string, args: Node[], node: Node, writes: boolean, ctx: TransformContext): Node {
	return marked(typedCall(name, args, node, ctx), true, writes);
}

function marked(call: Node, check: boolean, writes: boolean): Node {
	if (check) call.flags = call.flags.incl(NodeFlag.IntCheck);
	if (writes) call.flags = call.flags.incl(NodeFlag.WritesOperand);
	return call;
}

function isLiteral(n: Node): boolean {
	return peelStdConv(n).kind == NodeKind.NumberLiteral;
}

function floatAssignHelper(d: BinaryExprData): string {
	const t = peelToRepr(d.left.nodeType);
	if (t == null) return "";
	const isFloat = isFloatKind(t.kind);
	if (d.operator == "%=") return isFloat ? "msModAssignF64" : "";
	if (t.kind != TypeKind.Number) return "";
	return match (d.operator) {
		"&=" => "msAndAssignF64",
		"|=" => "msOrAssignF64",
		"^=" => "msXorAssignF64",
		"<<=" => "msShlAssignF64",
		">>=" => "msShrAssignF64",
		">>>=" => "msShrUAssignF64",
		_ => "",
	};
}

function lowerPow(node: Node, d: BinaryExprData, ctx: TransformContext): Node {
	const t = integerRepr(node.nodeType);
	if (t != null) {
		const prefix = ctx.rangeChecks ? "msPow" : "msPowWrap";
		if (ctx.rangeChecks && isSubIntSigned(t.kind)) return typedCall(ownWidthName(prefix, t), [d.left, d.right], node, ctx);
		return atOwnWidth(makeCall(compilerProcRef(ctx, helperName(prefix, t), node.location), [d.left, d.right], node.location), t, node);
	}
	if (!isFloatRepr(node.nodeType)) return node;
	const call = makeCall(compilerProcRef(ctx, "msPowF64", node.location), [d.left, d.right], node.location);
	call.nodeType = node.nodeType;
	return call;
}

function lowerPowAssign(node: Node, d: BinaryExprData, ctx: TransformContext): Node {
	const t = integerRepr(d.left.nodeType);
	if (t == null && !isFloatRepr(d.left.nodeType)) return node;
	const prefix = ctx.rangeChecks ? "msPowAssign" : "msPowWrapAssign";
	const helper = t != null ? exactWidthName(prefix, t) : "msPowAssignF64";
	const call = makeCall(compilerProcRef(ctx, helper, node.location), [d.left, d.right], node.location);
	call.nodeType = d.left.nodeType;
	return marked(call, false, true);
}

function exactWidthName(prefix: string, t: Type): string {
	const suffix = match (t.kind) {
		TypeKind.Int8 => "I8",
		TypeKind.Int16 => "I16",
		TypeKind.Int32 => "I32",
		TypeKind.Int64 => "I64",
		TypeKind.Uint8 => "U8",
		TypeKind.Uint16 => "U16",
		TypeKind.Uint32 => "U32",
		TypeKind.Uint64 => "U64",
		_ => "",
	};
	if (suffix == "") throw new Error(`internal: '${prefix}' asked for the width of ${typeDisplayName(t)}, which is not an integer`);
	return prefix + suffix;
}

function isFloatRepr(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && isFloatKind(r.kind);
}

function isPointerRepr(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && r.kind == TypeKind.Ptr;
}

function integerRepr(t: Type | null): Type | null {
	const r = peelToRepr(t);
	if (r == null) return null;
	return match (r.kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64 => r,
		TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64 => r,
		_ => null,
	};
}

function isChar(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && r.kind == TypeKind.Char;
}

function signedRepr(t: Type | null): Type | null {
	const r = integerRepr(t);
	return r != null && isSignedKind(r.kind) ? r : null;
}

function isSubIntSigned(kind: TypeKind): boolean {
	return kind == TypeKind.Int8 || kind == TypeKind.Int16;
}

function ownWidthName(prefix: string, t: Type): string {
	const suffix = match (t.kind) {
		TypeKind.Int8 => "I8",
		TypeKind.Int16 => "I16",
		TypeKind.Int32 => "I32",
		_ => "I64",
	};
	return prefix + suffix;
}

export function isIntCheckCall(n: Node): boolean {
	return n.kind == NodeKind.CallExpr && n.flags.has(NodeFlag.IntCheck);
}

export function isIntCheckWrite(n: Node): boolean {
	return isIntCheckCall(n) && n.flags.has(NodeFlag.WritesOperand);
}

export type CheckedAccumulation = { acc: Node, sub: boolean, term: Node };

export function checkedAccumulation(e: Node): CheckedAccumulation | null {
	const compound = isRuntimeProcCall(e, "msAddAssign") || isRuntimeProcCall(e, "msSubAssign");
	if (compound) {
		const args = (e.data as CallExprData).arguments;
		return args.length == 2 ? { acc: args[0], sub: isRuntimeProcCall(e, "msSubAssign"), term: args[1] } : null;
	}
	if (e.kind != NodeKind.BinaryExpr || (e.data as BinaryExprData).operator != "=") return null;
	const d = e.data as BinaryExprData;
	const t = d.left.kind == NodeKind.Identifier && d.left.resolvedSym != null ? signedRepr(d.left.nodeType) : null;
	const r = signedRepr(d.right.nodeType);
	if (t == null || r == null || r.kind != t.kind || !isIntCheckCall(d.right)) return null;
	const args = (d.right.data as CallExprData).arguments;
	if (args.length != 2) return null;
	const isAcc = (n: Node): boolean => n.kind == NodeKind.Identifier && n.resolvedSym == d.left.resolvedSym;
	if (isRuntimeProcCall(d.right, ownWidthName("msSub", t))) return isAcc(args[0]) ? { acc: d.left, sub: true, term: args[1] } : null;
	if (!isRuntimeProcCall(d.right, ownWidthName("msAdd", t))) return null;
	if (isAcc(args[0])) return { acc: d.left, sub: false, term: args[1] };
	return isAcc(args[1]) ? { acc: d.left, sub: false, term: args[0] } : null;
}

function helperKind(t: Type): TypeKind {
	if (is64Kind(t.kind)) return t.kind;
	return isSignedKind(t.kind) ? TypeKind.Int32 : TypeKind.Uint32;
}

function helperName(prefix: string, t: Type): string {
	const suffix = match (helperKind(t)) {
		TypeKind.Int32 => "I32",
		TypeKind.Int64 => "I64",
		TypeKind.Uint32 => "U32",
		_ => "U64",
	};
	return prefix + suffix;
}

function atOwnWidth(call: Node, t: Type, node: Node): Node {
	const hk = helperKind(t);
	call.nodeType = createPrimitive(hk);
	if (hk == t.kind) {
		call.nodeType = node.nodeType;
		return call;
	}
	return wrapInConv(call, node.nodeType != null ? node.nodeType : t);
}

// A literal divisor other than 0 and -1 can neither be zero nor overflow MIN / -1.
function cannotRaise(divisor: Node, t: Type): boolean {
	const n = peelStdConv(divisor);
	if (n.kind != NodeKind.NumberLiteral) return false;
	const lit = n.data as NumberLiteralData;
	if (lit.isFloat) return false;
	if (lit.intVal == 0) return false;
	return !(isSignedKind(t.kind) && lit.intVal == -1);
}

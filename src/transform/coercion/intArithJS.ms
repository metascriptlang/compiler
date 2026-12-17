// Integer arithmetic materialization (JS backend) — docs/JS-NUMERIC.md §5.
//
// Two separate defects share this pass, because both are decided by the
// operand types and both are spelled with the same width table:
//
//   division — MS spells integer and float division with one `/`, so only the
//   type says which is meant. C truncates; JS kept the fraction, and a digit
//   loop `n = n / 10` decayed through denormals instead of reaching 0.
//
//   uint32 and the 8/16-bit widths — C wraps them (the 8/16-bit results are
//   cast back to their own width), while every JS operator hands back either an
//   int32 (bitwise, shifts) or an unbounded double (+ - *).
//
// Reference parity is deliberate and partial. The reference emits, for uint32,
// `(a OP b) >>> 0` for the bitwise trio, `~(a) >>> 0`, and — the trick worth
// copying — `a >>> b` for a right shift, substituting the OPERATOR because no
// trailing mask can undo an arithmetic shift of the int32 view. It also emits
// `(a * b) >>> 0` for multiplication, and that one is a defect measured against
// its own C backend: 4294967295² is 1 in C and 0 in JS. Math.imul is exact, so
// MS uses it.
//
// Signed + - *, unary minus and steps, and char steps, stop on overflow (msOverflow*), as the
// C backend's checkedArith.h does. Under --danger the same operations wrap two's
// complement like C (`| 0`, Math.imul, BigInt.asIntN), so both backends print one value.
//
// Tests: src/test/js/intArith.ms — every decision reads a resolved type, which
// a parse-only fixture cannot supply.

import { Node, NodeKind, NodeFlag, DeclKind, createNodeAt, ForStmtData, VariableDeclData, BinaryExprData, ConditionalExprData, UnaryExprData, CallExprData, MemberExprData, UpdateExprData, NumberLiteralData, BigIntLiteralData, SourceLocation, Type, TypeKind } from "../../ast/node";
import { peelStdConv } from "../../ast/shape";
import { TransformContext } from "../context";
import { peelToRepr, createPrimitive } from "../../checker/types";
import { addError } from "../../checker/context";
import { walkNode, walkNodeChecked } from "../walker";
import { makeBinary, makeCall, compilerProcRef, makeMember, makeNumber, jsGlobalProcRef, markBoundedCounterStep } from "../util";
import { truncateTo, isIntConvKind } from "./intConvJS";
import { cloneIfPure } from "../place";
import { is64Kind, isSignedKind, bitsOfKind, isNarrowIntKind, isFloatKind } from "../numKinds";
import { isShiftOp } from "../../ast/operators";

export { cloneIfPure } from "../place";

export function lowerIntArithJS(program: Node, ctx: TransformContext): Node {
	walkNode(program, markForCounterStep);
	walkNodeChecked(program, ctx, (node: Node): Node => materializeIntOp(node, ctx));
	return program;
}

function markForCounterStep(node: Node): Node {
	if (node.kind != NodeKind.ForStmt) return node;
	const d = node.data as ForStmtData;
	if (d.forInit == null || d.forCondition == null || d.forUpdate == null || d.forInit.kind != NodeKind.VariableDecl) return node;
	const sym = d.forInit.resolvedSym;
	if (sym != null && (d.forInit.data as VariableDeclData).declKind == DeclKind.Let) markBoundedCounterStep(sym, d.forCondition, [d.forBody], d.forUpdate);
	return node;
}

function materializeIntOp(node: Node, ctx: TransformContext): Node {
	if (node.kind == NodeKind.UnaryExpr) return unaryAsUnsigned(node, ctx);
	if (node.kind == NodeKind.UpdateExpr) return updateAtWidth(node, ctx);
	if (node.kind == NodeKind.ConditionalExpr) return bitOfBoolean(node);
	if (node.kind != NodeKind.BinaryExpr) return node;
	const d = node.data as BinaryExprData;
	const base = compoundBaseOf(d.operator);
	if (base != "") return compoundAsInteger(node, d, base, ctx);
	if (d.operator == "/" || d.operator == "%" || d.operator == "**") return divideAsInteger(node, d, ctx);
	if (isShiftOp(d.operator) && subIntKind(d.left.nodeType) != TypeKind.Unknown) return shiftAtLeftWidth(node, d, ctx);
	const signed = signedType(node.nodeType);
	if (signed != null && wrapsAtWidth(d.operator) && !node.flags.has(NodeFlag.NoOverflowCheck)) return overflowChecked(node, signed, node.location, ctx);
	const narrow = subIntKind(node.nodeType);
	if (narrow != TypeKind.Unknown && wrapsAtWidth(d.operator)) return wrapTo(node, narrow, node.location, ctx);
	return binaryAsUnsigned(node, ctx);
}

function bitOfBoolean(node: Node): Node {
	const d = node.data as ConditionalExprData;
	const t = peelToRepr(node.nodeType);
	const cond = peelToRepr(d.ternaryCondition.nodeType);
	if (t == null || cond == null || cond.kind != TypeKind.Boolean) return node;
	if (!isNarrowIntKind(t.kind) && !isFloatKind(t.kind)) return node;
	if (!isLiteralInt(d.ternaryConsequent, 1) || !isLiteralInt(d.ternaryAlternate, 0)) return node;
	const bit = makeBinary(d.ternaryCondition, "|", makeNumber(0, node.location), node.location);
	bit.nodeType = node.nodeType;
	return bit;
}

function isLiteralInt(node: Node, value: number): boolean {
	const lit = peelStdConv(node);
	return lit.kind == NodeKind.NumberLiteral && (lit.data as NumberLiteralData).value == value;
}

function divideAsInteger(node: Node, d: BinaryExprData, ctx: TransformContext): Node {
	const t = peelToRepr(node.nodeType);
	if (t == null || !isIntConvKind(t.kind)) return node;
	if (d.operator == "**" || !cannotRaise(d.right, t)) return checkedIntOp(d.operator, d.left, d.right, t, node.nodeType, node.location, ctx);
	if (d.operator != "/") return node;
	// BigInt division already truncates; Math.trunc on a BigInt throws.
	if (is64Kind(t.kind)) return node;
	const narrow = subIntKind(t);
	if (narrow != TypeKind.Unknown) return wrapTo(node, narrow, node.location, ctx);
	return truncateTo(node, t.kind, node.location, ctx);
}

// The same helpers as C (runtime/core/checkedArith.h), declared for JS in
// std/core/system/index.jms: a zero divisor, MIN / -1 and an overflowing power raise.
function checkedIntOp(op: string, left: Node, right: Node, t: Type, resultType: Type | null, loc: SourceLocation, ctx: TransformContext): Node {
	const prefix = match (op) {
		"/" => "msDiv",
		"%" => "msMod",
		_ => "msPow",
	};
	const hk = is64Kind(t.kind) ? t.kind : (isSignedKind(t.kind) ? TypeKind.Int32 : TypeKind.Uint32);
	const suffix = match (hk) {
		TypeKind.Int32 => "I32",
		TypeKind.Int64 => "I64",
		TypeKind.Uint32 => "U32",
		_ => "U64",
	};
	const wrapPow = op == "**" && !ctx.jsOverflowChecks && (hk == TypeKind.Int32 || hk == TypeKind.Int64);
	const call = makeCall(compilerProcRef(ctx, (wrapPow ? "msPowWrap" : prefix) + suffix, loc), [left, right], loc);
	call.nodeType = createPrimitive(hk);
	const narrow = subIntKind(t);
	if (narrow != TypeKind.Unknown) return isSignedKind(narrow) ? overflowChecked(call, t, loc, ctx) : wrapTo(call, narrow, loc, ctx);
	if (resultType != null) call.nodeType = resultType;
	return call;
}

// A double product of two int32 operands may round, but never back into range,
// so the test needs no Math.imul.
function overflowChecked(inner: Node, t: Type, loc: SourceLocation, ctx: TransformContext): Node {
	if (!ctx.jsOverflowChecks) return wrapSigned(inner, t, loc, ctx);
	const suffix = match (t.kind) {
		TypeKind.Int8 => "I8",
		TypeKind.Int16 => "I16",
		TypeKind.Int32 => "I32",
		TypeKind.Char => "Char",
		_ => "I64",
	};
	const call = makeCall(compilerProcRef(ctx, "msOverflow" + suffix, loc), [inner], loc);
	call.nodeType = t;
	return call;
}

function wrapSigned(inner: Node, t: Type, loc: SourceLocation, ctx: TransformContext): Node {
	if (t.kind == TypeKind.Int64) {
		const call = makeCall(makeMember(jsGlobalProcRef(ctx, "BigInt", loc), "asIntN", loc), [makeNumber(64, loc), inner], loc);
		call.nodeType = t;
		return call;
	}
	if (t.kind == TypeKind.Int32 && inner.kind == NodeKind.BinaryExpr && (inner.data as BinaryExprData).operator == "*") {
		const d = inner.data as BinaryExprData;
		const product = exactMul(d.left, d.right, loc, ctx);
		product.nodeType = t;
		return product;
	}
	const narrow = subIntKind(t);
	return narrow != TypeKind.Unknown ? wrapTo(inner, narrow, loc, ctx) : truncateTo(inner, t.kind, loc, ctx);
}

function signedType(t: Type | null): Type | null {
	const r = peelToRepr(t);
	return r != null && isSignedKind(r.kind) ? r : null;
}

function isLiteral(n: Node): boolean {
	const e = peelStdConv(n);
	return e.kind == NodeKind.NumberLiteral || e.kind == NodeKind.BigIntLiteral;
}

function stepOne(t: Type, loc: SourceLocation): Node {
	if (t.kind != TypeKind.Int64) return makeNumber(1, loc);
	const one = createNodeAt(NodeKind.BigIntLiteral, { bigintValue: "1n" }, loc);
	one.nodeType = t;
	return one;
}

// A literal divisor other than 0 and -1 can neither be zero nor overflow MIN / -1.
function cannotRaise(divisor: Node, t: Type): boolean {
	const n = peelStdConv(divisor);
	if (n.kind == NodeKind.BigIntLiteral) {
		const text = (n.data as BigIntLiteralData).bigintValue;
		return text != "0n" && text != "-1n" && text.charAt(0) != "-";
	}
	if (n.kind != NodeKind.NumberLiteral) return false;
	const lit = n.data as NumberLiteralData;
	if (lit.isFloat || lit.intVal == 0) return false;
	return !(isSignedKind(t.kind) && lit.intVal == -1);
}

function subIntKind(t: Type | null): TypeKind {
	const r = peelToRepr(t);
	if (r == null) return TypeKind.Unknown;
	return match (r.kind) {
		TypeKind.Int8 | TypeKind.Uint8 | TypeKind.Int16 | TypeKind.Uint16 => r.kind,
		_ => TypeKind.Unknown,
	};
}

function wrapsAtWidth(op: string): boolean {
	return op == "+" || op == "-" || op == "*";
}

function wrapTo(inner: Node, kind: TypeKind, loc: SourceLocation, ctx: TransformContext): Node {
	if (kind == TypeKind.Uint8 || kind == TypeKind.Uint16) return truncateTo(inner, kind, loc, ctx);
	const up = 32 - bitsOfKind(kind);
	const result = makeBinary(makeBinary(inner, "<<", makeNumber(up, loc), loc), ">>", makeNumber(up, loc), loc);
	result.nodeType = createPrimitive(kind);
	return result;
}

// The count is masked to the left operand's width and the result wraps there,
// before it widens to the node's type, as C computes it.
function shiftAtLeftWidth(node: Node, d: BinaryExprData, ctx: TransformContext): Node {
	const kind = subIntKind(d.left.nodeType);
	const bits = bitsOfKind(kind);
	const loc = node.location;
	const count = makeBinary(d.right, "&", makeNumber(bits - 1, loc), loc);
	const unsigned = kind == TypeKind.Uint8 || kind == TypeKind.Uint16;
	if (d.operator == "<<") return wrapTo(makeBinary(d.left, "<<", count, loc), kind, loc, ctx);
	if (d.operator == ">>") return makeBinary(d.left, unsigned ? ">>>" : ">>", count, loc);
	if (unsigned) return makeBinary(d.left, ">>>", count, loc);
	const asUnsigned = makeBinary(d.left, "&", makeNumber(bits == 8 ? 255 : 65535, loc), loc);
	const shifted = makeBinary(asUnsigned, ">>>", count, loc);
	shifted.nodeType = node.nodeType;
	return shifted;
}

function binaryAsUnsigned(node: Node, ctx: TransformContext): Node {
	const d = node.data as BinaryExprData;
	const t = peelToRepr(node.nodeType);
	if (t == null || t.kind != TypeKind.Uint32) return node;
	if (d.operator == ">>") {
		d.operator = ">>>";
		d.left = peelTrim(d.left);
		d.right = peelTrim(d.right);
		return node;
	}
	if (d.operator == "*") return truncateTo(exactMul(peelTrim(d.left), peelTrim(d.right), node.location, ctx), t.kind, node.location, ctx);
	if (!wrapsOnUint32(d.operator)) return node;
	d.left = peelTrim(d.left);
	d.right = peelTrim(d.right);
	return truncateTo(node, t.kind, node.location, ctx);
}

/**
 * The integer under a uint32 trim this pass placed, for an operand whose consumer reduces it modulo 2^32 again:
 * a bitwise operator, a shift, Math.imul, or a + or - that is trimmed itself. Only a trim over an integer
 * result is taken off, so the result keeps its value; a trim over a float, as a conversion places, stays.
 */
function peelTrim(operand: Node): Node {
	if (operand.kind != NodeKind.BinaryExpr) return operand;
	const d = operand.data as BinaryExprData;
	if (d.operator != ">>>" || !isLiteralInt(d.right, 0) || !isIntegerOperation(d.left)) return operand;
	return d.left;
}

function isIntegerOperation(node: Node): boolean {
	if (node.kind == NodeKind.UnaryExpr) return (node.data as UnaryExprData).unaryOp == "~";
	if (node.kind == NodeKind.CallExpr) {
		const callee = (node.data as CallExprData).callee;
		return callee.kind == NodeKind.MemberExpr && (callee.data as MemberExprData).property == "imul";
	}
	if (node.kind != NodeKind.BinaryExpr) return false;
	return match ((node.data as BinaryExprData).operator) {
		"<<" | ">>" | ">>>" | "&" | "|" | "^" => true,
		"+" | "-" => isInt32Wide(node.nodeType),
		_ => false,
	};
}

function isInt32Wide(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && (r.kind == TypeKind.Uint32 || r.kind == TypeKind.Int32 || subIntKind(r) != TypeKind.Unknown);
}

function unaryAsUnsigned(node: Node, ctx: TransformContext): Node {
	const t = peelToRepr(node.nodeType);
	if (t == null) return node;
	const d = node.data as UnaryExprData;
	if (d.unaryOp != "-" && d.unaryOp != "~") return node;
	if (d.unaryOp == "-" && isSignedKind(t.kind)) return isLiteral(d.operand) ? node : overflowChecked(node, t, node.location, ctx);
	const narrow = subIntKind(t);
	if (narrow != TypeKind.Unknown) return wrapTo(node, narrow, node.location, ctx);
	if (t.kind != TypeKind.Uint32) return node;
	if (d.unaryOp == "~") d.operand = peelTrim(d.operand);
	return truncateTo(node, t.kind, node.location, ctx);
}

// A step at a wrapping width is stored as `x = wrap(x ± 1)`, which reads its
// operand twice (updateAtWidth here, updateAsBigInt for uint64).
export function needsIntegerUpdateRewrite(d: UpdateExprData): boolean {
	const t = peelToRepr(d.updateArg.nodeType);
	if (t == null) return false;
	return t.kind == TypeKind.Uint32 || t.kind == TypeKind.Uint64 || t.kind == TypeKind.Char || isSignedKind(t.kind) || subIntKind(t) != TypeKind.Unknown;
}

// A postfix step reads back the value before the step: on a wrapping width that
// is the wrapped new value stepped back, so no temporary is needed.
function updateAtWidth(node: Node, ctx: TransformContext): Node {
	const d = node.data as UpdateExprData;
	const t = peelToRepr(d.updateArg.nodeType);
	if (t == null) return node;
	if (subIntKind(t) == TypeKind.Unknown && t.kind != TypeKind.Uint32 && t.kind != TypeKind.Char && !isSignedKind(t.kind)) return node;
	const readBack = cloneIfPure(d.updateArg);
	if (readBack == null) {
		if (ctx.checkerCtx != null) {
			addError(ctx.checkerCtx, "integer '" + d.updateOp + "' needs an operand that can be read twice; hoist the receiver or index into a local first", node.location.line, node.location.column);
		}
		return node;
	}
	const loc = node.location;
	const step = d.updateOp == "++" ? "+" : "-";
	if (isSignedKind(t.kind) || t.kind == TypeKind.Char) {
		const sum = makeBinary(readBack, step, stepOne(t, loc), loc);
		const checked = makeBinary(d.updateArg, "=", node.flags.has(NodeFlag.NoOverflowCheck) ? wrapSigned(sum, t, loc, ctx) : overflowChecked(sum, t, loc, ctx), loc);
		if (d.isPrefix) return checked;
		const before = makeBinary(checked, d.updateOp == "++" ? "-" : "+", stepOne(t, loc), loc);
		before.nodeType = t;
		return ctx.jsOverflowChecks ? before : wrapSigned(before, t, loc, ctx);
	}
	const stored = makeBinary(d.updateArg, "=", atWidth(makeBinary(readBack, step, makeNumber(1, loc), loc), t, loc, ctx), loc);
	if (d.isPrefix) return stored;
	return atWidth(makeBinary(stored, d.updateOp == "++" ? "-" : "+", makeNumber(1, loc), loc), t, loc, ctx);
}

function atWidth(inner: Node, t: Type, loc: SourceLocation, ctx: TransformContext): Node {
	const narrow = subIntKind(t);
	return narrow != TypeKind.Unknown ? wrapTo(inner, narrow, loc, ctx) : truncateTo(inner, t.kind, loc, ctx);
}

// `%` is absent on purpose: a remainder is bounded by its operands, so it never
// leaves the width. Comparisons and logical operators do not produce integers.
function wrapsOnUint32(op: string): boolean {
	return match (op) {
		"+" | "-" | "<<" => true,
		"&" | "|" | "^" => true,
		_ => false,
	};
}

// A double multiply of two uint32 operands can reach 2^64, and the low bits are
// already gone by the time any mask sees the result. Math.imul is an exact
// 32-bit multiply; it answers signed, so the width mask still follows.
function exactMul(left: Node, right: Node, loc: SourceLocation, ctx: TransformContext): Node {
	return makeCall(makeMember(jsGlobalProcRef(ctx, "Math", loc), "imul", loc), [left, right], loc);
}

function compoundBaseOf(op: string): string {
	return match (op) {
		"/=" => "/",
		"%=" => "%",
		"+=" => "+",
		"-=" => "-",
		"*=" => "*",
		"**=" => "**",
		"&=" => "&",
		"|=" => "|",
		"^=" => "^",
		"<<=" => "<<",
		">>=" => ">>",
		">>>=" => ">>>",
		_ => "",
	};
}

export function needsIntegerCompoundRewrite(d: BinaryExprData): boolean {
	const base = compoundBaseOf(d.operator);
	if (base == "") return false;
	const t = peelToRepr(d.left.nodeType);
	if (t == null || !isIntConvKind(t.kind)) return false;
	if (isShiftOp(base)) return is64Kind(t.kind) || subIntKind(t) != TypeKind.Unknown || (base == "<<" && t.kind == TypeKind.Uint32);
	if (base == "&" || base == "|" || base == "^") return t.kind == TypeKind.Uint32;
	if (base == "**" || ((base == "/" || base == "%") && !cannotRaise(d.right, t))) return true;
	if (wrapsAtWidth(base) && isSignedKind(t.kind)) return true;
	if (base == "%" || is64Kind(t.kind)) return false;
	return base == "/" || t.kind == TypeKind.Uint32 || subIntKind(t) != TypeKind.Unknown;
}

function compoundAsInteger(node: Node, d: BinaryExprData, base: string, ctx: TransformContext): Node {
	const t = peelToRepr(d.left.nodeType);
	if (t == null) return node;
	if (base == ">>" && t.kind == TypeKind.Uint32) {
		d.operator = ">>>=";
		return node;
	}
	if (!needsIntegerCompoundRewrite(d) || (is64Kind(t.kind) && isShiftOp(base))) return node;
	const checked = base == "**" || ((base == "/" || base == "%") && !cannotRaise(d.right, t));
	const unsigned = t.kind == TypeKind.Uint32;
	const narrow = subIntKind(t);
	const readBack = cloneIfPure(d.left);
	if (readBack == null) {
		if (ctx.checkerCtx != null) {
			addError(ctx.checkerCtx, "integer '" + base + "=' needs a left side that can be read twice; hoist the receiver or index into a local first", node.location.line, node.location.column);
		}
		return node;
	}
	if (checked) return makeBinary(d.left, "=", checkedIntOp(base, readBack, d.right, t, d.left.nodeType, node.location, ctx), node.location);
	if (wrapsAtWidth(base) && isSignedKind(t.kind)) {
		const sum = makeBinary(readBack, base, d.right, node.location);
		return makeBinary(d.left, "=", node.flags.has(NodeFlag.NoOverflowCheck) ? wrapSigned(sum, t, node.location, ctx) : overflowChecked(sum, t, node.location, ctx), node.location);
	}
	if (isShiftOp(base) || base == "&" || base == "|" || base == "^") {
		const bin = makeBinary(readBack, base, d.right, node.location);
		const stored = isShiftOp(base) && narrow != TypeKind.Unknown ? shiftAtLeftWidth(bin, bin.data as BinaryExprData, ctx) : binaryAsUnsigned(bin, ctx);
		return makeBinary(d.left, "=", stored, node.location);
	}
	// makeBinary carries the left operand's type onto the result, which is what
	// keeps this synthesized node visible to the width table above.
	const widened = base == "*" && unsigned
		? exactMul(readBack, d.right, node.location, ctx)
		: makeBinary(readBack, base, d.right, node.location);
	const stored = narrow != TypeKind.Unknown ? wrapTo(widened, narrow, node.location, ctx) : truncateTo(widened, t.kind, node.location, ctx);
	return makeBinary(d.left, "=", stored, node.location);
}

// String Operation Lowering — rewrite string operators to runtime function calls
// Moves business logic from codegen to transform phase (standard dumb codegen parity)
//
// Rewrites:
//   s == t       →  msStringEquals(s, t)
//   s !== t      →  !msStringEquals(s, t)
//   s == ""      →  s.length === 0        (optimization)
//   s < t        →  msStringCompare(s, t) < 0
//   s + t        →  msStringConcat(s, t)  (2-part; 3+ already handled by stringConcatFlatten)
//
// Self-append fast paths (route to in-place amortized append):
//   x = x + y                         → msStringAppend(&x, y)
//   x += y                            → msStringAppend(&x, y)
//   x = msStringConcat(x, p)          → msStringAppend(&x, p)
//   x = msStringConcatArr(N, x, ...)  → msStringAppendArr(&x, N-1, ...)
//                                       (covers `x + a + b + c` chains and
//                                        `` `${x}${a}${b}` `` templates that
//                                        stringConcatFlatten already flattened)
//
// isSameIdent handles Identifier, MemberExpr, ArrayAccess, NumberLiteral —
// conservative syntactic match. Side-effecting indexes (arr[i++]) fall through.

import { Node, NodeKind, SourceLocation, Symbol, BinaryExprData, ArrayAccessData, StringLiteralData, IdentifierData, MemberExprData, NumberLiteralData, CallExprData, HiddenDerefData, UpdateExprData, ExprStmtData, TypeKind } from "../../ast/node";
import { isNumeric, isStringLike, isIntegerType, peelTransparentInstance, stringType, booleanType } from "../../checker/types";
import { TransformContext, reportTransformError } from "../context";
import { walkNode, isFuncBoundary, hasEffect } from "../walker";
import { makeCall, makeNumber, makeHiddenAddr, makeUnary, runtimeRef, isRuntimeProcCall } from "../util";
import { clonePlace } from "../place";
import { anyDescendant, Visit } from "../../ast/visitor";
import { isAssignOp } from "../../ast/operators";
import { ANY_HEAP_SLOT, WriteEffects, addressSlots, mayWrite, pathSlots } from "../../analyzer/writeEffects";
import { liftWrites } from "../lowering/lambdaLiftingEnv";

// ===== Main Entry Point =====

export function lowerStringOps(program: Node, ctx: TransformContext): Node {
	const w = liftWrites(ctx);
	const readFirst: Node[] = [];
	walkNode(program, (node: Node): Node => rewriteStringOp(node, w, readFirst, ctx));
	for (const n of readFirst) { concatReadingTargetFirst(n, ctx); }
	return program;
}

export function fuseSliceCompares(program: Node): Node {
	return walkNode(program, fuseSliceCompare);
}

function fuseSliceCompare(node: Node): Node {
	if (node.kind != NodeKind.BinaryExpr) return node;
	const d = node.data as BinaryExprData;
	const negated = d.operator == "!=" || d.operator == "!==";
	if (!negated && d.operator != "==" && d.operator != "===") return node;
	const parts = stringSliceParts(d.left);
	if (parts == null || !isStringTyped(d.right) || hasEffect(d.right)) return node;
	const loc = node.location;
	const fused = makeCall(runtimeRef("msStringSliceEquals", loc), [parts![0], parts![1], parts![2], d.right], loc);
	fused.nodeType = booleanType();
	return negated ? makeUnary("!", fused, loc) : fused;
}

function stringSliceParts(n: Node): Node[] | null {
	if (n.kind != NodeKind.CallExpr || n.resolvedSym == null || n.resolvedSym!.nativeName != "msStringSlice") return null;
	const d = n.data as CallExprData;
	const parts: Node[] = d.callee.kind == NodeKind.MemberExpr ? [(d.callee.data as MemberExprData).object].concat(d.arguments) : d.arguments.slice(0);
	return parts.length == 3 && isStringTyped(parts[0]) ? parts : null;
}

// ===== Rewriter =====

function rewriteStringOp(node: Node, w: WriteEffects, readFirst: Node[], ctx: TransformContext): Node {
	if (node.kind == NodeKind.ExprStmt) {
		const at = readFirst.indexOf((node.data as ExprStmtData).expr);
		if (at >= 0) readFirst.splice(at, 1);
		return node;
	}
	if (node.kind != NodeKind.BinaryExpr) return node;
	const d = node.data as BinaryExprData;

	// String self-append: x = x + y → msStringAppend(&x, y)
	// Reference parity: standard compiler recognizes this pattern and rewrites to in-place append.
	// Avoids O(n) allocation per concat — uses amortized O(1) append with capacity growth.
	if (d.operator == "=" && d.right.kind == NodeKind.BinaryExpr) {
		const rd = d.right.data as BinaryExprData;
		if (rd.operator == "+" && isStringTyped(d.left) && isSameIdent(d.left, rd.left) && !rightSideWritesTarget(w, d.left, rd.right)) {
			const loc = node.location;
			const addrOf = makeHiddenAddr(d.left, loc);
			const code = asAsciiCharCode(rd.right);
			if (code >= 0) {
				const result = makeCall(runtimeRef("msStringAppendChar", loc), [addrOf, makeNumber(code, loc)], loc);
				result.nodeType = node.nodeType;
				return result;
			}
			const right = coercePartToString(rd.right, loc);
			const result = makeCall(runtimeRef("msStringAppend", loc), [addrOf, right], loc);
			result.nodeType = node.nodeType;
			return result;
		}
	}

	// Post-flatten self-append: stringConcatFlatten (runs before this pass) turned
	// `x = x + a + b + c` and `x = `${x}${a}${b}`` into `x = msStringConcatArr(N, x, ...)`
	// or the 2-part coerced form `x = msStringConcat(x, p)`. Detect those shapes
	// AFTER flattening so the fast path still fires for chains and templates.
	if (d.operator == "=" && isStringTyped(d.left) && d.right.kind == NodeKind.CallExpr) {
		const cd = d.right.data as CallExprData;
		if (cd.callee.kind == NodeKind.Identifier && !rightSideWritesTarget(w, d.left, d.right)) {
			const loc = node.location;
			// msStringConcat(x, p) — 2-part with self-first → msStringAppend(&x, p)
			if (isRuntimeProcCall(d.right, "msStringConcat") && cd.arguments.length == 2
					&& isSameIdent(d.left, cd.arguments[0])) {
				const addrOf = makeHiddenAddr(d.left, loc);
				const code = asAsciiCharCode(cd.arguments[1]);
				if (code >= 0) {
					const result = makeCall(runtimeRef("msStringAppendChar", loc), [addrOf, makeNumber(code, loc)], loc);
					result.nodeType = node.nodeType;
					return result;
				}
				const result = makeCall(runtimeRef("msStringAppend", loc),
						[addrOf, cd.arguments[1]], loc);
				result.nodeType = node.nodeType;
				return result;
			}

			// msStringConcatArr(count, x, a, b, ...) — N-part with self-first
			// → msStringAppendArr(&x, N-1, a, b, ...)
			if (isRuntimeProcCall(d.right, "msStringConcatArr") && cd.arguments.length >= 3
					&& isSameIdent(d.left, cd.arguments[1])) {
				const newCount = cd.arguments.length - 2;
				const addrOf = makeHiddenAddr(d.left, loc);
				const newArgs: Node[] = [addrOf, makeNumber(newCount, loc)];
				let i = 2;
				while (i < cd.arguments.length) {
					newArgs.push(cd.arguments[i]);
					i += 1;
				}
				const result = makeCall(runtimeRef("msStringAppendArr", loc), newArgs, loc);
				result.nodeType = node.nodeType;
				return result;
			}
		}
	}

	// Need at least one string-typed operand
	if (!isStringTyped(d.left) && !isStringTyped(d.right)) return node;

	const loc = node.location;

	// String equality/inequality/comparison: handled by operator overloads in prelude
	// (`==`, `<`, `<=` defined in .cms/.jms, found via lowerOperators extension registry)
	// Derived operators (!=, >, >=) auto-derived by lowerOperators.

	// String concatenation: s + t → msStringConcat(s, t)
	// Note: 3+ chains already handled by stringConcatFlatten (runs earlier)
	// Coerce non-string operands (number/boolean) to string
	if (d.operator == "+") {
		const left = coercePartToString(d.left, loc);
		const right = coercePartToString(d.right, loc);
		const result = makeCall(runtimeRef("msStringConcat", loc), [left, right], loc);
		result.nodeType = node.nodeType;
		return result;
	}

	// String compound assignment: s += t → msStringAppend(&s, t)
	// Reference parity: semantic analysis resolves &= to an append call with a hidden address.
	// We do the same rewrite here so DRC sees a normal call (no special-casing)
	// and codegen emits a normal call (no special-casing).
	if (d.operator == "+=" && isStringTyped(d.left)) {
		if (rightSideWritesTarget(w, d.left, d.right)) {
			d.right = coercePartToString(d.right, loc);
			readFirst.push(node);
			return node;
		}
		const addrOf = makeHiddenAddr(d.left, loc);
		const code = asAsciiCharCode(d.right);
		if (code >= 0) {
			const result = makeCall(runtimeRef("msStringAppendChar", loc), [addrOf, makeNumber(code, loc)], loc);
			result.nodeType = node.nodeType;
			return result;
		}
		if (isFromCodePointCall(d.right)) {
			const cp = (d.right.data as CallExprData).arguments[0];
			const result = makeCall(runtimeRef("msStringAppendCodePoint", loc), [addrOf, cp], loc);
			result.nodeType = node.nodeType;
			return result;
		}
		const right = coercePartToString(d.right, loc);
		const result = makeCall(runtimeRef("msStringAppend", loc), [addrOf, right], loc);
		result.nodeType = node.nodeType;
		return result;
	}

	return node;
}

function rightSideWritesTarget(w: WriteEffects, target: Node, right: Node): boolean {
	const slots: string[] = [];
	const roots: Symbol[] = [];
	targetReads(w, target, slots, roots);
	const reads = addressSlots(slots);
	return anyDescendant(right, (n: Node): Visit => {
		if (isFuncBoundary(n)) return Visit.Skip;
		if (writesRoot(w, n, roots)) return Visit.Hit;
		const site = n.kind == NodeKind.CallExpr || n.kind == NodeKind.NewExpr || n.kind == NodeKind.BinaryExpr;
		return site && reads.length > 0 && mayWrite(w, n, reads, null) ? Visit.Hit : Visit.Descend;
	});
}

function targetReads(w: WriteEffects, n: Node, slots: string[], roots: Symbol[]): void {
	const root = pathSlots(w, n, slots);
	if (root != null) {
		roots.push(root!);
		const t = root!.symbolType;
		if (t != null && t.kind == TypeKind.Ptr) slots.push(ANY_HEAP_SLOT);
	}
	let cur: Node | null = n;
	while (cur != null) {
		match (cur!.kind) {
			NodeKind.ArrayAccess => {
				targetReads(w, (cur!.data as ArrayAccessData).index, slots, roots);
				cur = (cur!.data as ArrayAccessData).array;
			},
			NodeKind.MemberExpr => { cur = (cur!.data as MemberExprData).object; },
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => { cur = (cur!.data as HiddenDerefData).expr; },
			_ => { cur = null; },
		};
	}
}

function writesRoot(w: WriteEffects, n: Node, roots: Symbol[]): boolean {
	const place = n.kind == NodeKind.HiddenAddr ? n
		: n.kind == NodeKind.UpdateExpr ? (n.data as UpdateExprData).updateArg
		: n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator) ? (n.data as BinaryExprData).left
		: null;
	if (place == null) return false;
	const root = pathSlots(w, place, []);
	return root != null && roots.includes(root!);
}

function concatReadingTargetFirst(node: Node, ctx: TransformContext): void {
	const d = node.data as BinaryExprData;
	const loc = node.location;
	if (anyDescendant(d.left, (n: Node): Visit => n.kind == NodeKind.CallExpr ? Visit.Hit : Visit.Descend)) {
		reportTransformError(ctx, "a string `+=` used as a value, whose target calls a routine, has a right side that can write the target; write the `+=` as its own statement", loc);
		return;
	}
	const concat = makeCall(runtimeRef("msStringConcat", loc), [clonePlace(d.left, loc), d.right], loc);
	concat.nodeType = d.left.nodeType;
	d.operator = "=";
	d.right = concat;
}

// ===== Helpers =====

// Coerce non-string operands in string concat context
function coercePartToString(node: Node, loc: SourceLocation): Node {
	if (node.kind == NodeKind.StringLiteral) return node;
	if (node.nodeType != null && node.nodeType.kind == TypeKind.String) return node;
	if (node.nodeType != null) {
		if (isCharTyped(node)) return charToString(node, loc);
		if (isIntegerType(node.nodeType)) {
			const fn = node.nodeType.kind == TypeKind.Uint64 ? "msUint64ToString" : "msIntToString";
			return makeCall(runtimeRef(fn, loc), [node], loc);
		}
		if (isNumeric(node.nodeType)) {
			return makeCall(runtimeRef("msNumberToString", loc), [node], loc);
		}
		if (node.nodeType.kind == TypeKind.Boolean) {
			return makeCall(runtimeRef("msBoolToString", loc), [node], loc);
		}
	}
	if (node.kind == NodeKind.NumberLiteral) {
		return makeCall(runtimeRef("msNumberToString", loc), [node], loc);
	}
	return node;
}

export function charToString(node: Node, loc: SourceLocation): Node {
	const call = makeCall(runtimeRef("msCharToString", loc), [node], loc);
	call.nodeType = stringType();
	return call;
}

export function isCharTyped(node: Node): boolean {
	return node.nodeType != null && peelTransparentInstance(node.nodeType).kind == TypeKind.Char;
}

export function stringifyCharOperand(node: Node): Node {
	if (node.kind != NodeKind.BinaryExpr) return node;
	const d = node.data as BinaryExprData;
	if (d.operator != "+" && d.operator != "+=") return node;
	if (isCharTyped(d.right) && isStringTyped(d.left)) d.right = charToString(d.right, d.right.location);
	else if (d.operator == "+" && isCharTyped(d.left) && isStringTyped(d.right)) d.left = charToString(d.left, d.left.location);
	return node;
}

function isFromCodePointCall(node: Node): boolean {
	return node.kind == NodeKind.CallExpr && node.resolvedSym != null
		&& node.resolvedSym.nativeName == "msStringFromCodePoint"
		&& (node.data as CallExprData).arguments.length == 1;
}

function asAsciiCharCode(node: Node): int32 {
	if (node.kind != NodeKind.StringLiteral) return -1;
	const d = node.data as StringLiteralData;
	if (d.value.length != 1) return -1;
	const code = d.value.charCodeAt(0);
	if (code >= 128) return -1;
	return code as int32;
}

function isStringTyped(node: Node): boolean {
	if (node == null) return false;
	let t = node.nodeType;
	if (t == null) return false;
	if (t.kind == TypeKind.Var && t.typeReturn != null) t = t.typeReturn;
	return isStringLike(peelTransparentInstance(t));
}

// Check if two nodes refer to the same lvalue path (syntactic equality).
// Handles Identifier, MemberExpr, ArrayAccess, NumberLiteral — the shapes
// that appear in lvalue chains without side effects. Side-effecting forms
// (CallExpr, UpdateExpr like i++, assignment-as-expression) return false
// so the caller never rewrites something with a hidden side effect.
//
// HiddenDeref / HiddenAddr are transparent wrappers the checker inserts for
// Ref<Struct> field access (e.g. on interface[]). Unwrap them at the start
// so `arr[0].buf` on both sides compares as equal even when one side has
// the hidden node and the other has been freshly synthesized.
function isSameIdent(a: Node, b: Node): boolean {
	while (a != null && (a.kind == NodeKind.HiddenDeref || a.kind == NodeKind.HiddenAddr)) {
		a = (a.data as HiddenDerefData).expr;
	}
	while (b != null && (b.kind == NodeKind.HiddenDeref || b.kind == NodeKind.HiddenAddr)) {
		b = (b.data as HiddenDerefData).expr;
	}
	if (a == null || b == null) return false;
	if (a.kind != b.kind) return false;
	if (a.kind == NodeKind.Identifier) {
		return (a.data as IdentifierData).name == (b.data as IdentifierData).name;
	}
	if (a.kind == NodeKind.MemberExpr) {
		const ad = a.data as MemberExprData;
		const bd = b.data as MemberExprData;
		return ad.property == bd.property && isSameIdent(ad.object, bd.object);
	}
	if (a.kind == NodeKind.ArrayAccess) {
		const ad = a.data as ArrayAccessData;
		const bd = b.data as ArrayAccessData;
		return isSameIdent(ad.array, bd.array) && isSameIdent(ad.index, bd.index);
	}
	if (a.kind == NodeKind.NumberLiteral) {
		const ad = a.data as NumberLiteralData;
		const bd = b.data as NumberLiteralData;
		return ad.value == bd.value;
	}
	return false;
}

function isEmptyStringLiteral(node: Node): boolean {
	if (node.kind != NodeKind.StringLiteral) return false;
	const d = node.data as StringLiteralData;
	return d.value == "";
}

import { createNode } from "../../ast/node";
import { createToken, TokenKind } from "../../lexer/token";

function makeNumberLit(val: number, loc: SourceLocation): Node {
	const tok = createToken(TokenKind.Number, val.toString(), loc.line);
	return createNode(NodeKind.NumberLiteral, { value: val, isFloat: val % 1 != 0, intVal: val as int64 }, tok);
}

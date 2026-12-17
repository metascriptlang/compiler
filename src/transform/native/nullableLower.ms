// Nullable Lower — Maybe<T> structural rewrites (Reference parity)
//
// After checker resolves `T | null` → Maybe_T and operatorLower/stringTruthiness
// handle null comparisons + truthiness, this late pass handles structural rewrites:
//
//   1. Narrowed identifiers: x (nodeType=T, symbolType=Maybe_T) → x.value
//   2. Member access on Maybe: x.field → x.value.field
//   3. Null expression unwrap: null as unknown as T → NullLiteral (codegen {0})
//   4. Value wrapping (decl): const x: T|null = tok → const x = { value: tok, present: true }
//   5. Value wrapping (assign): x = tok → x = { value: tok, present: true }

import { Node, NodeKind, NodeFlag, MemberExprData, TypeAssertionData, VariableDeclData, BinaryExprData, Type } from "../../ast/node";
import { isStructType, isMaybeType, isTagCarriedUnion, declaredFieldOfRead } from "../../checker/types";
import { isLocation } from "../../checker/assignable";
import { sameType } from "../../checker/compat";
import { TransformContext } from "../context";
import { walkNode } from "../walker";
import { forEachChild } from "../../ast/visitor";
import { makeMember, makeNull, makeCall, makeString, compilerProcRef } from "../util";
import { wrapMaybeValue, unwrapRefusesNull, nullAccessHead } from "../maybeCarrier";
import { isNullExpr } from "../../ast/shape";

// Payload nodeType for a synthesized .value access: when the Maybe payload is
// a primitive union (float32 | string), the C storage is the tagged union —
// downstream lowering (as-cast extraction, typeof tag-switch) must see the
// union, not the flow-narrowed member.
function maybePayloadType(maybeT: Type | null, narrowed: Type): Type {
	if (maybeT == null || maybeT.typeReturn == null) return narrowed;
	// Tagged primitive unions only — all-strlit payloads are msString-carried
	// and keep the narrowed type (identity at the C level).
	if (isTagCarriedUnion(maybeT.typeReturn)) return maybeT.typeReturn;
	return narrowed;
}

// Storage Maybe type of a slot expression (local via resolvedSym, struct
// field via the object's declared field type) — flow narrowing never changes
// these, unlike nodeType.
function maybeSlotType(n: Node): Type | null {
	if (n == null) return null;
	if (n.kind == NodeKind.Identifier && n.resolvedSym != null
		&& isMaybeType(n.resolvedSym.symbolType)) {
		return n.resolvedSym.symbolType;
	}
	if (n.kind == NodeKind.MemberExpr) {
		const d = n.data as MemberExprData;
		if (d.object != null && d.object.nodeType != null
			&& d.property != "value" && d.property != "present") {
			const ft = declaredFieldOfRead(d.object.nodeType, d.property, n.resolvedSym != null ? n.resolvedSym.duVariantSlot : 0);
			if (isMaybeType(ft)) return ft;
		}
	}
	return null;
}

// ===== Main Entry Point =====

// Keep this after the analyzer: it must see a plain `.value` read to own it.
export function checkMaybeReads(program: Node, ctx: TransformContext): void {
	checkMaybeRead(program, ctx);
}

function checkMaybeRead(n: Node, ctx: TransformContext): void {
	const located = n.kind == NodeKind.MemberExpr && (n.data as MemberExprData).object != null
		&& isLocation(withoutIdentityCasts((n.data as MemberExprData).object));
	forEachChild(n, (c: Node): void => checkMaybeRead(c, ctx));
	if (n.kind != NodeKind.MemberExpr || !n.flags.has(NodeFlag.ConvCheck)) return;
	const d = n.data as MemberExprData;
	const carrier = d.object != null ? d.object.nodeType : null;
	if (d.property != "value" || carrier == null || !isMaybeType(carrier)) return;
	const loc = n.location;
	d.object = withoutIdentityCasts(d.object);
	const check = located ? "msMaybeAccess" : "msMaybeAccessVal";
	const call = makeCall(compilerProcRef(ctx, check, loc), [d.object, makeString(nullAccessHead(carrier), loc), makeString("null", loc)], loc);
	call.nodeType = carrier;
	d.object = call;
	n.flags = n.flags.excl(NodeFlag.ConvCheck);
}

function withoutIdentityCasts(n: Node): Node {
	let cur = n;
	while (cur.kind == NodeKind.TypeAssertion && !cur.flags.has(NodeFlag.ObjCheck) && !cur.flags.has(NodeFlag.ConvCheck)) {
		const inner = (cur.data as TypeAssertionData).asExpr;
		if (inner == null || !sameType(inner.nodeType, cur.nodeType)) break;
		cur = inner;
	}
	return cur;
}

export function lowerNullable(program: Node, ctx: TransformContext): Node {
	walkNode(program, lowerNullableNode);
	return program;
}

function lowerNullableNode(node: Node): Node {
	if (node == null) return node;
	const loc = node.location;

	// 1. Narrowed identifier: symbolType=Maybe_T, nodeType=T (narrowed by checker)
	//    → replace x with x.value so codegen accesses the inner struct
	if (node.kind == NodeKind.Identifier && node.resolvedSym != null
		&& isMaybeType(node.resolvedSym.symbolType)
		&& node.nodeType != null && !isMaybeType(node.nodeType)) {
		const member = makeMember(node, "value", loc);
		member.nodeType = maybePayloadType(node.resolvedSym.symbolType, node.nodeType);
		return member;
	}

	// 1c. Type assertion peeling a Maybe: `maybeExpr as V` (V = payload) → maybeExpr.value
	if (node.kind == NodeKind.TypeAssertion) {
		const d = node.data as TypeAssertionData;
		if (d.asExpr != null && d.asExpr.nodeType != null
			&& isMaybeType(d.asExpr.nodeType)
			&& node.nodeType != null && !isMaybeType(node.nodeType)) {
			const member = makeMember(d.asExpr, "value", loc);
			if (unwrapRefusesNull(node.nodeType)) member.flags = member.flags.incl(NodeFlag.ConvCheck);
			if (node.flags.has(NodeFlag.ConvCheck)) {
				member.nodeType = d.asExpr.nodeType.typeReturn;
				d.asExpr = member;
				return node;
			}
			member.nodeType = node.nodeType;
			return member;
		}
	}

	// 1b. Narrowed member access: c.cursor where the field type in c's struct
	//     is Maybe<T> but the checker narrowed nodeType to inner T (e.g. inside
	//     `if (c.cursor !== null) { ... c.cursor ... }`). Rewrite to
	//     c.cursor.value so codegen reads the inner value, not the Maybe struct.
	//     Skip when property is "value"/"present" (already accessing the wrapper
	//     directly) or when accessing through an already-Maybe object (handled
	//     by rule 2 below).
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		if (d.object != null && d.object.nodeType != null
				&& d.property != "value" && d.property != "present"
				&& !isMaybeType(d.object.nodeType)
				&& node.nodeType != null && !isMaybeType(node.nodeType)) {
			const fieldType = declaredFieldOfRead(d.object.nodeType, d.property, node.resolvedSym != null ? node.resolvedSym.duVariantSlot : 0);
			if (isMaybeType(fieldType)) {
				const member = makeMember(node, "value", loc);
				member.nodeType = maybePayloadType(fieldType, node.nodeType);
				return member;
			}
		}
	}

	// 2. Member access on Maybe object: x.field → x.value.field
	//    Skip .present and .value (direct Maybe struct fields)
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		if (d.object != null && d.property != "present" && d.property != "value"
			&& d.object.nodeType != null && isMaybeType(d.object.nodeType)) {
			d.object = makeMember(d.object, "value", loc);
		}
	}

	// 3. Null expression unwrap: null as unknown as InterfaceType → NullLiteral
	//    Codegen's existing {0} handler works for NullLiteral + struct type
	if (isNullExpr(node) && node.kind != NodeKind.NullLiteral
		&& node.nodeType != null && isStructType(node.nodeType)) {
		const nullNode = makeNull(loc);
		nullNode.nodeType = node.nodeType;
		return nullNode;
	}

	// 4. Value wrapping: Maybe var initialized with non-Maybe value
	//    const x: Token | null = tok → const x = { value: tok, present: true }
	if (node.kind == NodeKind.VariableDecl) {
		const d = node.data as VariableDeclData;
		if (d.initializer != null && node.nodeType != null && isMaybeType(node.nodeType)) {
			d.initializer = wrapMaybeValue(d.initializer, node.nodeType, loc);
		}
	}

	// 5. Assignment wrapping: Maybe slot assigned non-Maybe value
	//    x = tok → x = { value: tok, present: true }
	//    Bottom-up walk order means a flow-narrowed LHS was ALREADY rewritten
	//    to `slot.value` by rules 1/1b — assignment targets the SLOT, so peel
	//    that rewrite back before wrapping the RHS.
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.operator == "=") {
			if (d.left.kind == NodeKind.MemberExpr) {
				const ld = d.left.data as MemberExprData;
				if (ld.property == "value" && ld.object != null) {
					const slotT = maybeSlotType(ld.object);
					if (slotT != null) {
						d.left = ld.object;
						d.left.nodeType = slotT;
					}
				}
			}
			const mt = maybeSlotType(d.left);
			if (mt != null) {
				d.right = wrapMaybeValue(d.right, mt, loc);
			}
		}
	}

	return node;
}

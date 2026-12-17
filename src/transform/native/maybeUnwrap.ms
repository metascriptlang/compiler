// Maybe Unwrap — JS backend ONLY. Normalizes the Maybe<T> representation back to
// native JS null.
//
// `T | null` (for value types) is represented in C as a Maybe struct
// { value, present } because C has no native null for value types. The checker
// (synthMaybeWrap) and operatorLower / stringTruthiness materialize + read that
// struct for BOTH backends. JS has native null and must NOT carry the struct — it
// also breaks platform interop (e.g. `document.querySelector()` returns real null,
// not `{present:false}`).
//
// This pass runs ONLY for the JS backend and strips every Maybe artifact to native
// null, regardless of which upstream pass produced it (checker wrap, operatorLower
// read, stringTruthiness read). It is a normalizer, not a targeted patch — that is
// what makes "JS never sees Maybe" enforceable in one place:
//
//   { value: x, present: true }   (Maybe wrapper literal)   →  x
//   x.present   (x is Maybe-typed)                          →  x !== null
//   x.value     (x is Maybe-typed)                          →  x
//   x.value     (checked narrowed read)                     →  msMaybeGet(x, …)
//
// The absent case (null-typed-as-Maybe) already lowers to native `null` via JS
// codegen's emitNullLiteral, so construction needs no rewrite — only the reads above.

import { Node, NodeKind, NodeFlag, Type, MemberExprData, CallExprData, BinaryExprData, ObjectLiteralData, TypeAssertionData } from "../../ast/node";
import { isMaybeType, peelTransparentInstance, isNullableBigInt } from "../../checker/types";
import { raiserPackedEligible } from "../../analyzer/classify";
import { nullAccessHead, unwrapRefusesNull } from "../maybeCarrier";
import { TransformContext, transformInstantiation } from "../context";
import { walkNode, walkExpandBlocks, walkWithinStatement } from "../walker";
import { makeBinary, makeNull, makeCall, makeMember, makeIdentResolved, makeString, compilerProcRef } from "../util";
import { bindOnce, blockifyArrowsReading } from "../coercion/nullishCoalesce";
import { cloneIfPure } from "../place";

export function unwrapMaybe(program: Node, ctx: TransformContext): Node {
	blockifyArrowsReading(program, (node: Node): boolean => heldCallReceiver(node, ctx) != null);
	walkExpandBlocks(program, (stmt: Node, c: TransformContext): Node[] => bindHeldCalls(stmt, c), ctx);
	walkNode(program, (node: Node): Node => unwrapMaybeNode(node, ctx));
	return program;
}

// The null-refusing read of an `x.m!` or `x?.m` callee. It stays a call on `x`: a method read off
// its receiver and called bare runs with no `this`, so the call carries the receiver as the
// reference's optional-chain lowering does (`x.m.call(x, …)`).
function heldCallReceiver(node: Node, ctx: TransformContext): Node | null {
	if (node.kind != NodeKind.CallExpr || ctx.raiserBackend) return null;
	const callee = (node.data as CallExprData).callee;
	if (nullRefusingCarrier(callee, ctx) == null) return null;
	const held = (callee.data as TypeAssertionData).asExpr;
	return held.kind == NodeKind.MemberExpr ? (held.data as MemberExprData).object : null;
}

function nullRefusingCarrier(node: Node, ctx: TransformContext): Type | null {
	if (node.kind != NodeKind.TypeAssertion || node.nodeType == null || !unwrapRefusesNull(node.nodeType)) return null;
	const held = (node.data as TypeAssertionData).asExpr;
	if (held == null || held.nodeType == null) return null;
	const carrier = peelTransparentInstance(held.nodeType);
	if (!isMaybeType(carrier) && !isNullableBigInt(carrier)) return null;
	return carrier;
}

function bindHeldCalls(stmt: Node, ctx: TransformContext): Node[] {
	const temps: Node[] = [];
	const lowered = walkWithinStatement(stmt, (node: Node): Node => bindHeldCall(node, ctx, temps));
	temps.push(lowered);
	return temps;
}

function bindHeldCall(node: Node, ctx: TransformContext, temps: Node[]): Node {
	const receiver = heldCallReceiver(node, ctx);
	if (receiver == null) return node;
	const loc = node.location;
	const call = node.data as CallExprData;
	const assertion = call.callee;
	const held = (assertion.data as TypeAssertionData).asExpr;
	const carrier = nullRefusingCarrier(assertion, ctx)!;
	let thisArg = cloneIfPure(receiver);
	if (thisArg == null) {
		const bound = bindOnce(receiver, ctx, temps, loc);
		(held.data as MemberExprData).object = bound;
		thisArg = makeIdentResolved((bound.data as BinaryExprData).left.resolvedSym!, loc);
	}
	const read = makeCall(compilerProcRef(ctx, "msMaybeGet", loc), [held, makeString(nullAccessHead(carrier), loc), makeString("null", loc)], loc);
	read.nodeType = isMaybeType(carrier) ? carrier.typeReturn : assertion.nodeType;
	call.callee = makeMember(read, "call", loc);
	call.arguments = [thisArg].concat(call.arguments);
	return node;
}

function unwrapMaybeNode(node: Node, ctx: TransformContext): Node {
	if (ctx.raiserBackend) {
		if (node.nodeType != null && isMaybeType(peelTransparentInstance(node.nodeType)) && raiserPackedEligible(transformInstantiation(ctx), node.nodeType)) return node;
		if (node.kind == NodeKind.MemberExpr && raiserPackedEligible(transformInstantiation(ctx), (node.data as MemberExprData).object.nodeType) && isMaybeType(peelTransparentInstance((node.data as MemberExprData).object.nodeType!))) return node;
		if (node.kind == NodeKind.TypeAssertion && raiserPackedEligible(transformInstantiation(ctx), (node.data as TypeAssertionData).asExpr.nodeType) && isMaybeType(peelTransparentInstance((node.data as TypeAssertionData).asExpr.nodeType!))) return node;
	}
	if (node == null) return node;
	const loc = node.location;

	// 1. Maybe wrapper object literal `{ value: x, present: true }` → inner value x
	if (node.kind == NodeKind.ObjectLiteral && node.nodeType != null && isMaybeType(peelTransparentInstance(node.nodeType))) {
		const d = node.data as ObjectLiteralData;
		if (d.keys.length == 2 && d.keys[0] == "value" && d.keys[1] == "present") {
			return d.properties[0];
		}
	}

	const carrier = nullRefusingCarrier(node, ctx);
	if (carrier != null) {
		const d = node.data as TypeAssertionData;
		const call = makeCall(compilerProcRef(ctx, "msMaybeGet", loc), [d.asExpr, makeString(nullAccessHead(carrier), loc), makeString("null", loc)], loc);
		call.nodeType = isMaybeType(carrier) ? carrier.typeReturn : node.nodeType;
		d.asExpr = call;
		return node;
	}

	// 2/3. Reads on a Maybe-typed object collapse to native null semantics.
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		if (d.object != null && d.object.nodeType != null && isMaybeType(peelTransparentInstance(d.object.nodeType))) {
			// x.present → x !== null
			if (d.property == "present") {
				const cmp = makeBinary(d.object, "!==", makeNull(loc), loc);
				cmp.nodeType = node.nodeType;
				return cmp;
			}
			// x.value → x  (native value IS the payload once null-collapsed)
			if (d.property == "value") {
				if (node.flags.has(NodeFlag.ConvCheck)) {
					const carrier = peelTransparentInstance(d.object.nodeType);
					const call = makeCall(compilerProcRef(ctx, "msMaybeGet", loc), [d.object, makeString(nullAccessHead(carrier), loc), makeString("null", loc)], loc);
					call.nodeType = node.nodeType;
					return call;
				}
				if (node.nodeType != null) d.object.nodeType = node.nodeType;
				return d.object;
			}
		}
	}

	return node;
}

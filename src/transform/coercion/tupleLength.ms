// Tuple length lowering — `t.length` on a tuple is its element count: a constant, or with optional slots
// the position of the last slot that is not null, never below the required count.
//   t.length         → 2                              // [string, number]
//   t.length         → t[1] != null ? 2 : 1           // [string, number?]
//   make().length    → (__tuple_N = make(), 2)        // the operand still runs exactly once, in place

import { Node, NodeKind, MemberExprData, TypeKind, DeclKind, Type, SourceLocation } from "../../ast/node";
import { booleanType, getMinArity, int32Type } from "../../checker/types";
import { TransformContext, freshOwnedSym } from "../context";
import { walkExpandBlocks, walkWithinStatement, walkOutsideInstanceFieldInits } from "../walker";
import { makeNumber, makeVarDecl, makeAssign, makeBinary, makeIdentResolved, makeArrayAccess, makeConditional, makeNull } from "../util";
import { cloneIfPure } from "../place";
import { blockifyArrowsReading } from "./nullishCoalesce";

export function lowerTupleLength(program: Node, ctx: TransformContext): Node {
	blockifyArrowsReading(program, (node: Node): boolean => tupleLengthOperand(node) != null && cloneIfPure(tupleLengthOperand(node)!) == null);
	walkExpandBlocks(program, (stmt: Node, c: TransformContext): Node[] => {
		const temps: Node[] = [];
		const lowered = walkWithinStatement(stmt, (node: Node): Node => foldTupleLength(node, ctx, temps));
		temps.push(lowered);
		return temps;
	}, ctx);
	return walkOutsideInstanceFieldInits(program, (node: Node): Node => foldTupleLength(node, ctx, null));
}

function tupleLengthOperand(node: Node): Node | null {
	if (node.kind != NodeKind.MemberExpr) return null;
	const d = node.data as MemberExprData;
	return d.property == "length" && d.object.nodeType != null && d.object.nodeType.kind == TypeKind.Tuple ? d.object : null;
}

function foldTupleLength(node: Node, ctx: TransformContext, temps: Node[] | null): Node {
	const operand = tupleLengthOperand(node);
	if (operand == null) return node;
	const loc = node.location;
	const type = operand.nodeType!;
	if (cloneIfPure(operand) != null) return presentCount(type, (): Node => cloneIfPure(operand)!, loc);
	if (temps == null) throw new Error(`internal: tuple .length on an operand with effects outside any statement at line ${loc.line}`);
	const sym = freshOwnedSym(ctx, "tuple", operand.nodeType);
	const decl = makeVarDecl(sym.name, null as unknown as Node, DeclKind.Let, loc);
	decl.resolvedSym = sym;
	decl.nodeType = sym.symbolType;
	temps.push(decl);
	const bound = makeAssign(makeIdentResolved(sym, loc), operand, loc);
	bound.nodeType = type;
	const result = makeBinary(bound, ",", presentCount(type, (): Node => makeIdentResolved(sym, loc), loc), loc);
	result.nodeType = int32Type();
	return result;
}

function presentCount(type: Type, tuple: () => Node, loc: SourceLocation): Node {
	let count = makeNumber(getMinArity(type), loc);
	count.nodeType = int32Type();
	for (let at = getMinArity(type); at < type.typeChildren.length; at += 1) {
		const element = makeArrayAccess(tuple(), makeNumber(at, loc), loc);
		element.nodeType = type.typeChildren[at];
		const present = makeBinary(element, "!=", makeNull(loc), loc);
		present.nodeType = booleanType();
		const next = makeNumber(at + 1, loc);
		next.nodeType = int32Type();
		count = makeConditional(present, next, count, loc);
		count.nodeType = int32Type();
	}
	return count;
}

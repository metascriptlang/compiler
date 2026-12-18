import { Node, NodeKind, NodeData, BinaryExprData, CallExprData, TypeAssertionData, NumberLiteralData, IfStmtData, WhileStmtData, DoWhileStmtData, ForStmtData, VariableDeclData, ExprStmtData, ArrowFunctionData, ArrayAccessData, MemberExprData, HiddenDerefData, Type, TypeKind, SourceLocation, DeclKind, createNodeAt, BuiltinKind } from "../../ast/node";
import { bitSetElemType, setRepr, booleanType, createPrimitive } from "../../checker/types";
import { TransformContext, freshTempSym, reportTransformError } from "../context";
import { walkNode, walkExpandBlocks, mapExprChildren, mapExprChildrenWith } from "../walker";
import { makeBinary, makeUnary, makeNumber, makeIdentResolved, makeArrayAccess, makeCall, makeConditional, makeVarDecl, makeBlock, makeReturn, compilerProcRef } from "../util";
import { cloneIfPure } from "../place";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { hoistStmtValue } from "../blockExpand";
import { moveWhileTestIntoBody, moveDoWhileTestIntoBody, wrapElseIfWhen } from "./jumpRetarget";
import { lowerForStmt } from "./forLoopLower";

function byteType(): Type { return createPrimitive(TypeKind.Uint8); }
function int32Type(): Type { return createPrimitive(TypeKind.Int32); }

function typedNumber(val: float64, t: Type, loc: SourceLocation): Node {
	const n = makeNumber(val, loc);
	n.nodeType = t;
	return n;
}

function typedBinary(left: Node, op: string, right: Node, t: Type | null, loc: SourceLocation): Node {
	const n = makeBinary(left, op, right, loc);
	n.nodeType = t;
	return n;
}

function shiftMember(operand: Node, repr: Type): Node {
	const one = typedNumber(1, repr, operand.location);
	return typedBinary(one, "<<", operand, repr, operand.location);
}

function isEnumOperand(n: Node | null): boolean {
	return n != null && n.nodeType != null && n.nodeType.kind == TypeKind.Enum;
}

function isSetOperand(n: Node | null): boolean {
	return n != null && bitSetElemType(n.nodeType) != null;
}

function arrayRepr(t: Type | null): Type | null {
	if (bitSetElemType(t) == null) return null;
	const repr = setRepr(t);
	if (repr == null || repr.kind != TypeKind.SizedArray) return null;
	return repr;
}

enum SetOp { Has, Incl, Excl, IsEmpty, Size, Hash, Union, Intersection, Difference, SymmetricDifference, IsSubsetOf, IsSupersetOf, IsDisjointFrom }

function setOpOf(callee: Node): SetOp | null {
	if (callee.kind != NodeKind.Identifier || callee.resolvedSym == null) return null;
	return match (callee.resolvedSym.builtinKind) {
		BuiltinKind.SetHas => SetOp.Has,
		BuiltinKind.SetIncl => SetOp.Incl,
		BuiltinKind.SetExcl => SetOp.Excl,
		BuiltinKind.SetIsEmpty => SetOp.IsEmpty,
		BuiltinKind.SetSize => SetOp.Size,
		BuiltinKind.SetHash => SetOp.Hash,
		BuiltinKind.SetUnion => SetOp.Union,
		BuiltinKind.SetIntersection => SetOp.Intersection,
		BuiltinKind.SetDifference => SetOp.Difference,
		BuiltinKind.SetSymmetricDifference => SetOp.SymmetricDifference,
		BuiltinKind.SetIsSubsetOf => SetOp.IsSubsetOf,
		BuiltinKind.SetIsSupersetOf => SetOp.IsSupersetOf,
		BuiltinKind.SetIsDisjointFrom => SetOp.IsDisjointFrom,
		_ => null,
	};
}

function isUnarySetOp(op: SetOp): boolean {
	return op == SetOp.IsEmpty || op == SetOp.Size || op == SetOp.Hash;
}

function isSetBinaryOp(op: string): boolean {
	return op == "|" || op == "&" || op == "^";
}

function isSetCompoundOp(op: string): boolean {
	return op == "|=" || op == "&=" || op == "^=";
}

// ===== word class (uint32 / uint64) =====

function setWordOperator(op: SetOp): string | null {
	return match (op) {
		SetOp.Union => "|",
		SetOp.Intersection | SetOp.Difference => "&",
		SetOp.SymmetricDifference => "^",
		_ => null,
	};
}

function complementOf(operand: Node, t: Type, loc: SourceLocation): Node {
	const c = makeUnary("~", operand, loc);
	c.nodeType = t;
	return c;
}

function isZero(expr: Node, t: Type, loc: SourceLocation): Node {
	return typedBinary(expr, "==", typedNumber(0, t, loc), booleanType(), loc);
}

function lowerWordCall(node: Node, op: SetOp, recv: Node, repr: Type, ctx: TransformContext): Node {
	const d = node.data as CallExprData;
	const loc = node.location;
	return match (op) {
		SetOp.IsEmpty => typedBinary(recv, "==", typedNumber(0, repr, loc), booleanType(), loc),
		SetOp.Size => lowerWordCard(recv, repr, loc, ctx),
		SetOp.Hash => lowerWordHash(recv, repr, loc, ctx),
		SetOp.Has => typedBinary(typedBinary(recv, "&", shiftMember(d.arguments[1], repr), repr, loc), "!=", typedNumber(0, repr, loc), booleanType(), loc),
		SetOp.Incl => typedBinary(recv, "|", shiftMember(d.arguments[1], repr), recv.nodeType, loc),
		SetOp.Excl => typedBinary(recv, "&", complementOf(shiftMember(d.arguments[1], repr), repr, loc), recv.nodeType, loc),
		_ => lowerWordSetOp(op, recv, d.arguments[1], repr, loc),
	};
}

function lowerWordBinary(node: Node, repr: Type): Node {
	const d = node.data as BinaryExprData;
	if (isEnumOperand(d.left)) { d.left = shiftMember(d.left, repr); }
	if (isEnumOperand(d.right)) { d.right = shiftMember(d.right, repr); }
	return node;
}

function cardCall(word: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const call = makeCall(compilerProcRef(ctx, "msSetCard32", loc), [word], loc);
	call.nodeType = int32Type();
	return call;
}

function asUint32(operand: Node, loc: SourceLocation): Node {
	const cast = createNodeAt(NodeKind.TypeAssertion, { asExpr: operand, asType: "uint32" } as NodeData, loc);
	cast.nodeType = createPrimitive(TypeKind.Uint32);
	return cast;
}

function hashWordInto(acc: Node, word: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const call = makeCall(compilerProcRef(ctx, "msSetHashWord", loc), [acc, word], loc);
	call.nodeType = createPrimitive(TypeKind.Int64);
	return call;
}

function foldWordHashes(words: Node[], loc: SourceLocation, ctx: TransformContext): Node {
	let acc = typedNumber(0, createPrimitive(TypeKind.Int64), loc);
	for (const word of words) acc = hashWordInto(acc, word, loc, ctx);
	return acc;
}

function lowerWordHash(recv: Node, repr: Type, loc: SourceLocation, ctx: TransformContext): Node {
	if (repr.kind != TypeKind.Uint64) return foldWordHashes([recv], loc, ctx);
	const shifted = typedBinary(cloneNodeKeepSem(recv), ">>", typedNumber(32, int32Type(), loc), repr, loc);
	return foldWordHashes([asUint32(recv, loc), asUint32(shifted, loc)], loc, ctx);
}

function lowerWordCard(recv: Node, repr: Type, loc: SourceLocation, ctx: TransformContext): Node {
	if (repr.kind != TypeKind.Uint64) return cardCall(recv, loc, ctx);
	const low = cardCall(asUint32(recv, loc), loc, ctx);
	const shifted = typedBinary(cloneNodeKeepSem(recv), ">>", typedNumber(32, int32Type(), loc), repr, loc);
	const high = cardCall(asUint32(shifted, loc), loc, ctx);
	return typedBinary(low, "+", high, int32Type(), loc);
}

function lowerWordSetOp(op: SetOp, recv: Node, other: Node, repr: Type, loc: SourceLocation): Node {
	const wordOp = setWordOperator(op);
	if (wordOp != null) {
		const right = op == SetOp.Difference ? complementOf(other, repr, loc) : other;
		return typedBinary(recv, wordOp, right, recv.nodeType, loc);
	}
	match (op) {
		SetOp.IsSubsetOf => { return isZero(typedBinary(recv, "&", complementOf(other, repr, loc), repr, loc), repr, loc); },
		SetOp.IsSupersetOf => { return isZero(typedBinary(other, "&", complementOf(recv, repr, loc), repr, loc), repr, loc); },
		SetOp.IsDisjointFrom => { return isZero(typedBinary(recv, "&", other, repr, loc), repr, loc); },
		_ => {},
	};
	throw new Error(`internal: BitSet operation ${op.toString()} reached the word-class set-operation lowering`);
}

// ===== array class (SizedArray<uint8, N>) — the reference's ctArray branch =====

function wordCount(repr: Type): int32 { return repr.typeValue; }

function readAgain(operand: Node): Node {
	const copy = cloneIfPure(operand);
	if (copy == null) throw new Error(`internal: a ${operand.kind.toString()} BitSet operand over 64 members reached its per-word read without being hoisted`);
	return copy;
}

function wordAtIndex(recv: Node, index: Node, loc: SourceLocation): Node {
	const access = makeArrayAccess(readAgain(recv), index, loc);
	access.nodeType = byteType();
	return access;
}

function wordAt(recv: Node, i: int32, loc: SourceLocation): Node {
	return wordAtIndex(recv, typedNumber(i, int32Type(), loc), loc);
}

function memberWordIndex(member: Node, loc: SourceLocation): Node {
	return typedBinary(readAgain(member), ">>", typedNumber(3, int32Type(), loc), int32Type(), loc);
}

function memberBitInWord(member: Node, loc: SourceLocation): Node {
	const offset = typedBinary(readAgain(member), "&", typedNumber(7, int32Type(), loc), int32Type(), loc);
	return typedBinary(typedNumber(1, byteType(), loc), "<<", offset, byteType(), loc);
}

function memberBit(member: Node, i: int32, loc: SourceLocation): Node {
	const inWord = typedBinary(memberWordIndex(member, loc), "==", typedNumber(i, int32Type(), loc), booleanType(), loc);
	const picked = makeConditional(inWord, memberBitInWord(member, loc), typedNumber(0, byteType(), loc), loc);
	picked.nodeType = byteType();
	return picked;
}

function wordOf(operand: Node, i: int32, loc: SourceLocation): Node {
	if (isSetOperand(operand)) return wordAt(operand, i, loc);
	return memberBit(operand, i, loc);
}

function arrayLiteral(elements: Node[], t: Type | null, loc: SourceLocation): Node {
	const lit = createNodeAt(NodeKind.ArrayLiteral, { elements } as NodeData, loc);
	lit.nodeType = t;
	return lit;
}

function arrayIsEmpty(recv: Node, n: int32, loc: SourceLocation): Node {
	let acc = wordAt(recv, 0, loc);
	for (let i = 1; i < n; i += 1) acc = typedBinary(acc, "|", wordAt(recv, i, loc), byteType(), loc);
	return typedBinary(acc, "==", typedNumber(0, byteType(), loc), booleanType(), loc);
}

function arrayHash(recv: Node, n: int32, loc: SourceLocation, ctx: TransformContext): Node {
	const words: Node[] = [];
	for (let i = 0; i < n; i += 1) words.push(wordAt(recv, i, loc));
	return foldWordHashes(words, loc, ctx);
}

function arraySize(recv: Node, n: int32, loc: SourceLocation, ctx: TransformContext): Node {
	let total = cardCall(wordAt(recv, 0, loc), loc, ctx);
	for (let i = 1; i < n; i += 1) total = typedBinary(total, "+", cardCall(wordAt(recv, i, loc), loc, ctx), int32Type(), loc);
	return total;
}

function arrayHas(recv: Node, member: Node, loc: SourceLocation): Node {
	const word = wordAtIndex(recv, memberWordIndex(member, loc), loc);
	const masked = typedBinary(word, "&", memberBitInWord(member, loc), byteType(), loc);
	return typedBinary(masked, "!=", typedNumber(0, byteType(), loc), booleanType(), loc);
}

function arrayInclExcl(op: SetOp, recv: Node, member: Node, repr: Type, loc: SourceLocation): Node {
	const elements: Node[] = [];
	for (let i = 0; i < wordCount(repr); i += 1) {
		const bit = memberBit(member, i, loc);
		if (op == SetOp.Incl) {
			elements.push(typedBinary(wordAt(recv, i, loc), "|", bit, byteType(), loc));
		} else {
			elements.push(typedBinary(wordAt(recv, i, loc), "&", complementOf(bit, byteType(), loc), byteType(), loc));
		}
	}
	return arrayLiteral(elements, repr, loc);
}

function lowerArrayCall(node: Node, op: SetOp, recv: Node, repr: Type, ctx: TransformContext): Node {
	const d = node.data as CallExprData;
	const loc = node.location;
	const n = wordCount(repr);
	return match (op) {
		SetOp.IsEmpty => arrayIsEmpty(recv, n, loc),
		SetOp.Hash => arrayHash(recv, n, loc, ctx),
		SetOp.Size => arraySize(recv, n, loc, ctx),
		SetOp.Has => arrayHas(recv, d.arguments[1], loc),
		SetOp.Incl | SetOp.Excl => arrayInclExcl(op, recv, d.arguments[1], repr, loc),
		_ => lowerArraySetOp(op, recv, d.arguments[1], repr, loc),
	};
}

function arrayPredicateWord(op: SetOp, recv: Node, other: Node, i: int32, loc: SourceLocation): Node {
	const t = byteType();
	match (op) {
		SetOp.IsSupersetOf => { return isZero(typedBinary(wordAt(other, i, loc), "&", complementOf(wordAt(recv, i, loc), t, loc), t, loc), t, loc); },
		SetOp.IsDisjointFrom => { return isZero(typedBinary(wordAt(recv, i, loc), "&", wordAt(other, i, loc), t, loc), t, loc); },
		SetOp.IsSubsetOf => { return isZero(typedBinary(wordAt(recv, i, loc), "&", complementOf(wordAt(other, i, loc), t, loc), t, loc), t, loc); },
		_ => {},
	};
	throw new Error(`internal: BitSet operation ${op.toString()} reached the array-class set predicate lowering`);
}

function lowerArraySetOp(op: SetOp, recv: Node, other: Node, repr: Type, loc: SourceLocation): Node {
	const n = wordCount(repr);
	const wordOp = setWordOperator(op);
	if (wordOp != null) {
		const elements: Node[] = [];
		for (let i = 0; i < n; i += 1) {
			const right = op == SetOp.Difference
				? complementOf(wordAt(other, i, loc), byteType(), loc)
				: wordAt(other, i, loc);
			elements.push(typedBinary(wordAt(recv, i, loc), wordOp, right, byteType(), loc));
		}
		return arrayLiteral(elements, repr, loc);
	}
	let acc = arrayPredicateWord(op, recv, other, 0, loc);
	for (let i = 1; i < n; i += 1) {
		acc = typedBinary(acc, "&&", arrayPredicateWord(op, recv, other, i, loc), booleanType(), loc);
	}
	return acc;
}

function lowerArrayBinary(node: Node, repr: Type): Node {
	const d = node.data as BinaryExprData;
	const loc = node.location;
	const n = wordCount(repr);
	if (isSetBinaryOp(d.operator)) {
		const elements: Node[] = [];
		for (let i = 0; i < n; i += 1) {
			elements.push(typedBinary(wordOf(d.left, i, loc), d.operator, wordOf(d.right, i, loc), byteType(), loc));
		}
		return arrayLiteral(elements, repr, loc);
	}
	if (d.operator == "==" || d.operator == "!=") {
		let acc = typedBinary(wordAt(d.left, 0, loc), "==", wordAt(d.right, 0, loc), booleanType(), loc);
		for (let i = 1; i < n; i += 1) {
			const same = typedBinary(wordAt(d.left, i, loc), "==", wordAt(d.right, i, loc), booleanType(), loc);
			acc = typedBinary(acc, "&&", same, booleanType(), loc);
		}
		if (d.operator == "==") return acc;
		const negated = makeUnary("!", acc, loc);
		negated.nodeType = booleanType();
		return negated;
	}
	return node;
}

function lowerArrayZero(node: Node, repr: Type): Node {
	const d = node.data as TypeAssertionData;
	if (d.asExpr == null || d.asExpr.kind != NodeKind.NumberLiteral) return node;
	if ((d.asExpr.data as NumberLiteralData).intVal != 0) return node;
	const elements: Node[] = [];
	for (let i = 0; i < wordCount(repr); i += 1) elements.push(typedNumber(0, byteType(), node.location));
	return arrayLiteral(elements, repr, node.location);
}

// ===== dispatch =====

function lowerCall(node: Node, ctx: TransformContext): Node {
	const d = node.data as CallExprData;
	if (d.arguments.length == 0) return node;
	const recv = d.arguments[0];
	if (!isSetOperand(recv)) return node;
	const repr = setRepr(recv.nodeType);
	if (repr == null) return node;
	const op = setOpOf(d.callee);
	if (op == null || d.arguments.length != (isUnarySetOp(op) ? 1 : 2)) return node;
	if (ctx.keepBuiltinMemberCalls && op == SetOp.Size) return node;
	if (repr.kind == TypeKind.SizedArray) return lowerArrayCall(node, op, recv, repr, ctx);
	return lowerWordCall(node, op, recv, repr, ctx);
}

function lowerCompound(node: Node, ctx: TransformContext): Node {
	const d = node.data as BinaryExprData;
	const repr = setRepr(d.left.nodeType);
	if (repr == null) return node;
	if (repr.kind != TypeKind.SizedArray) {
		if (isEnumOperand(d.right)) d.right = shiftMember(d.right, repr);
		return node;
	}
	const readBack = cloneIfPure(d.left);
	if (readBack == null) {
		reportTransformError(ctx, "'" + d.operator + "' on a BitSet over 64 members needs a left side that can be read twice; hoist the receiver or index into a local first", node.location);
		return node;
	}
	const op = d.operator.slice(0, d.operator.length - 1);
	return makeBinary(d.left, "=", lowerArrayBinary(typedBinary(readBack, op, d.right, d.left.nodeType, node.location), repr), node.location);
}

function lowerBinary(node: Node, ctx: TransformContext): Node {
	const d = node.data as BinaryExprData;
	if (isSetCompoundOp(d.operator) && isSetOperand(d.left)) return lowerCompound(node, ctx);
	if (isSetBinaryOp(d.operator)) {
		if (bitSetElemType(node.nodeType) == null) return node;
		const repr = setRepr(node.nodeType);
		if (repr == null) return node;
		if (repr.kind == TypeKind.SizedArray) return lowerArrayBinary(node, repr);
		return lowerWordBinary(node, repr);
	}
	if (d.operator == "==" || d.operator == "!=") {
		const repr = arrayRepr(d.left.nodeType);
		if (repr == null || arrayRepr(d.right.nodeType) == null) return node;
		return lowerArrayBinary(node, repr);
	}
	return node;
}

function refuseUnhoistedOperand(node: Node, ctx: TransformContext): boolean {
	if (node.kind == NodeKind.BinaryExpr && isSetCompoundOp((node.data as BinaryExprData).operator)) return false;
	if (!isImpureArrayOp(node)) return false;
	reportTransformError(ctx, "a BitSet operation over 64 members here needs operands that can be read twice; bind each operand to a local first", node.location);
	return true;
}

function lowerNode(node: Node, ctx: TransformContext): Node {
	if (refuseUnhoistedOperand(node, ctx)) return node;
	if (node.kind == NodeKind.CallExpr) return lowerCall(node, ctx);
	if (node.kind == NodeKind.BinaryExpr) return lowerBinary(node, ctx);
	if (node.kind == NodeKind.TypeAssertion) {
		const repr = arrayRepr(node.nodeType);
		if (repr != null) return lowerArrayZero(node, repr);
	}
	return node;
}

// ===== operand hoisting: array-class operands are read once per word =====

function isTwoWordCountOp(d: CallExprData): boolean {
	const op = setOpOf(d.callee);
	if (op != SetOp.Size && op != SetOp.Hash) return false;
	const repr = isSetOperand(d.arguments[0]) ? setRepr(d.arguments[0].nodeType) : null;
	return repr != null && repr.kind == TypeKind.Uint64;
}

function isArrayOp(node: Node): boolean {
	if (node.kind == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		if (d.arguments.length == 0) return false;
		return arrayRepr(d.arguments[0].nodeType) != null && setOpOf(d.callee) != null || isTwoWordCountOp(d);
	}
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (isSetBinaryOp(d.operator)) return arrayRepr(node.nodeType) != null;
		if (isSetCompoundOp(d.operator)) return arrayRepr(d.left.nodeType) != null;
		if (d.operator == "==" || d.operator == "!=") return arrayRepr(d.left.nodeType) != null;
	}
	return false;
}

function hoistOperand(operand: Node, pre: Node[], ctx: TransformContext): Node {
	if (cloneIfPure(operand) != null) return operand;
	const t = operand.nodeType;
	const sym = freshTempSym(ctx, "bitset", t);
	const decl = makeVarDecl(sym.name, operand, DeclKind.Const, operand.location);
	decl.resolvedSym = sym;
	decl.nodeType = t;
	pre.push(decl);
	const ref = makeIdentResolved(sym, operand.location);
	ref.nodeType = t;
	return ref;
}

class ArrayHoist {
	pre: Node[] = [];
	ctx: TransformContext;
}

function hoistArrayOperands(expr: Node, pre: Node[], ctx: TransformContext): Node {
	const st: ArrayHoist = { ctx };
	const result = hoistArrayIn(st, expr);
	for (let i = 0; i < st.pre.length; i += 1) pre.push(st.pre[i]);
	return result;
}

function hoistArrayIn(st: ArrayHoist, expr: Node): Node {
	if (expr == null || expr.kind == NodeKind.ArrowFunction || expr.kind == NodeKind.FunctionExpr) return expr;
	mapExprChildrenWith(expr, st, hoistArrayIn);
	if (!isArrayOp(expr)) return expr;
	if (expr.kind == NodeKind.CallExpr) {
		const d = expr.data as CallExprData;
		for (let i = 0; i < d.arguments.length; i += 1) d.arguments[i] = hoistOperand(d.arguments[i], st.pre, st.ctx);
		return expr;
	}
	const d = expr.data as BinaryExprData;
	d.left = isSetCompoundOp(d.operator) ? hoistTargetEffects(d.left, st.pre, st.ctx) : hoistOperand(d.left, st.pre, st.ctx);
	d.right = hoistOperand(d.right, st.pre, st.ctx);
	return expr;
}

function hoistTargetEffects(target: Node, pre: Node[], ctx: TransformContext): Node {
	if (target.kind == NodeKind.ArrayAccess) {
		const d = target.data as ArrayAccessData;
		d.array = hoistTargetEffects(d.array, pre, ctx);
		d.index = hoistOperand(d.index, pre, ctx);
		return target;
	}
	if (target.kind == NodeKind.MemberExpr) {
		const d = target.data as MemberExprData;
		d.object = hoistTargetEffects(d.object, pre, ctx);
		return target;
	}
	if (target.kind == NodeKind.HiddenDeref || target.kind == NodeKind.HiddenAddr) {
		const d = target.data as HiddenDerefData;
		d.expr = hoistTargetEffects(d.expr, pre, ctx);
		return target;
	}
	if (target.kind == NodeKind.CallExpr || target.kind == NodeKind.NewExpr) return hoistOperand(target, pre, ctx);
	return target;
}

export function isImpureArrayOp(node: Node): boolean {
	if (!isArrayOp(node)) return false;
	if (node.kind == NodeKind.CallExpr) {
		for (const arg of (node.data as CallExprData).arguments) {
			if (cloneIfPure(arg) == null) return true;
		}
		return false;
	}
	const d = node.data as BinaryExprData;
	return cloneIfPure(d.left) == null || cloneIfPure(d.right) == null;
}

export function containsImpureArrayOp(expr: Node | null): boolean {
	if (expr == null || expr.kind == NodeKind.ArrowFunction || expr.kind == NodeKind.FunctionExpr) return false;
	if (isImpureArrayOp(expr)) return true;
	let found = false;
	mapExprChildren(expr, (child: Node): Node => {
		if (!found && containsImpureArrayOp(child)) found = true;
		return child;
	});
	return found;
}

function forHeaderHasImpureOp(d: ForStmtData): boolean {
	let init: Node | null = d.forInit;
	if (init != null && init.kind == NodeKind.VariableDecl) init = (init.data as VariableDeclData).initializer;
	else if (init != null && init.kind == NodeKind.ExprStmt) init = (init.data as ExprStmtData).expr;
	return containsImpureArrayOp(init) || containsImpureArrayOp(d.forCondition) || containsImpureArrayOp(d.forUpdate);
}

function expandStmt(stmt: Node, ctx: TransformContext): Node[] {
	if (stmt.kind == NodeKind.IfStmt) {
		const pre: Node[] = [];
		const d = stmt.data as IfStmtData;
		wrapElseIfWhen(d, (alt: Node): boolean => containsImpureArrayOp((alt.data as IfStmtData).condition));
		d.condition = hoistArrayOperands(d.condition, pre, ctx);
		pre.push(stmt);
		return pre;
	}
	if (stmt.kind == NodeKind.WhileStmt) {
		const pre: Node[] = [];
		const d = stmt.data as WhileStmtData;
		if (!containsImpureArrayOp(d.whileCondition)) return [stmt];
		const cond = hoistArrayOperands(d.whileCondition, pre, ctx);
		moveWhileTestIntoBody(stmt, pre, cond);
		return [stmt];
	}
	if (stmt.kind == NodeKind.DoWhileStmt) {
		const pre: Node[] = [];
		const d = stmt.data as DoWhileStmtData;
		if (!containsImpureArrayOp(d.doCondition)) return [stmt];
		const cond = hoistArrayOperands(d.doCondition, pre, ctx);
		moveDoWhileTestIntoBody(stmt, pre, cond, ctx);
		return [stmt];
	}
	if (stmt.kind == NodeKind.ForStmt) return forHeaderHasImpureOp(stmt.data as ForStmtData) ? [lowerForStmt(stmt, ctx)] : [stmt];
	return hoistStmtValue(stmt, hoistArrayOperands, ctx);
}

function normalizeImpureArrowBodies(program: Node, ctx: TransformContext): Node {
	return walkNode(program, (node: Node): Node => {
		if (node.kind != NodeKind.ArrowFunction) return node;
		const d = node.data as ArrowFunctionData;
		if (d.arrowBody == null || d.arrowBody.kind == NodeKind.BlockStmt
				|| !containsImpureArrayOp(d.arrowBody)) return node;
		const pre: Node[] = [];
		const result = hoistArrayOperands(d.arrowBody, pre, ctx);
		pre.push(makeReturn(result, d.arrowBody.location));
		d.arrowBody = makeBlock(pre, d.arrowBody.location);
		return node;
	});
}

export function lowerBitSet(program: Node, ctx: TransformContext): Node {
	program = normalizeImpureArrowBodies(program, ctx);
	walkExpandBlocks(program, expandStmt, ctx);
	return walkNode(program, (n: Node): Node => { return lowerNode(n, ctx); });
}

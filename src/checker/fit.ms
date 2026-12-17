// Fit / coercion / branch-join layer of the expression checker.
// Split out of checkExprPass.ms — depends on the expression dispatcher only
// through the checkerCallbacks door.

import { ArrayAccessData, BinaryExprData, CallingConvention, HiddenDerefData, IdentifierData, MemberExprData, Node, NodeData, NodeFlag, NodeKind, NumberLiteralData, SourceLocation, Symbol, Type, TypeAssertionData, TypeKind, TypeFlag, UnaryExprData, VariableDeclData, createNode, createNodeAt, CallExprData, StringLiteralData, YieldExprData, ArrayLiteralData, ConditionalExprData, HiddenStdConvData, ObjectLiteralData, SymbolKind, SymbolFlag, SizeofExprData, UpdateExprData, BuiltinKind, MethodDeclData, DecoratedDeclData, ReturnStmtData } from "../ast/node";
import { refusePrivateField, hiddenPrivateField, declaringSymOf } from "./visibility";
import { TokenKind, createToken } from "../lexer/token";
import { variantIndexInUnion, TypeRelation, maybePayloadWidenSlot, structuralMemberIndex, keyDroppedIntoUnion, sameNominal, typeRelation, convertsImplicitly, numericConvRefuses, numericRefusalReason, refusesIntConv, isUnsignedIntegerType, dropsReadonlyView, explainStructuralPrefix, isAnonStructAdoption, isAssignable, isValueStructDecl, valueStructBaseDepth, isNominalMismatch, isReinterpretUnsafe, isStructIntoPtr, needsStdConv, nonNullMemberOfNullable, sameType, unionOrderHint, isStructIntoRef, isRefIntoValue, isAnonLiteralName, crossesCharBoundary, returnReprRefusal, unownedElementsRefusal, arityAdapts, runtimeParams, fixedTupleRest, referenceIntoValue, functionRefusalReason, jsKeptRefusalReason, sameGenericBase } from "./compat";
import { CheckerContext, isEngineCheckMode, Severity, ExtensionMethod, isGenericFn, addError, addWarning, sgRecordSym, findAllExtensionsByName, findFirstMatchingExt, resolveOperatorCall, resolveUserOperator, extDeclaresReceiver, newSym, markUsedIn, stripReceiverParam, extractGenericNames, routineFlags, stdSymbol } from "./context";
import { unionOfTypes, canonicalizeBranchJoin, isPointerKindJoinPair, joinedPointerMember } from "./flow";
import { typeAsReadName, declaredFieldOfRead, heldProperty, heldOfMember, isReadonlyArray, isVarargs, createOwned, ownedClosureIn, peelTransparentInstance, isNullableShape, errorType, createUnionInOrder, heldKindNames, createUnifyBindings, unifyType, closureStorageType, isTagCarriedUnion, inlineVariantStruct, BITSET_MAX_MEMBERS, bitSetElemType, createBitSet, isOrdinalEnum, booleanType, createMaybeType, createPrimitive, createUnion, float64Type, hasGenericParams, inferredType, int32Type, integerRank, isAtomicRef, isFloatType, isIntegerType, isMaybeType, isNarrowingIntConv, isNumeric, unknownRefusal, unknownRefusalText, UnknownRefusal, isWideningInt64Conv, isPrimitiveUnionMember, jsValueKind, isStringLike, withoutNullMember, isUnknownType, isUnresolvedType, nullType, numberType, peelToStructOrUnion, skipModifier, stringType, typeDisplayName, unwrapRef, unwrapRefNullUnion, voidType, withoutReadonlyView, isReadonlyView, distinctWidenBody, brandBase, distinctBody, PEEL_MAX_DEPTH, PEEL_ALIAS, peelThrough, isAwaitable, awaitedType, isResult, runtimeClassSym, objectConversion, ObjConv, enumOrdinalBounds, literalBase, classAncestorInstance, createIterator, maybePayloadWidenSlot, anonStructName, createRef, createStruct, createArray, isDiscriminatedUnion, jsMemberKind, findSharedUnitDiscriminant, findSharedEnumDiscriminant, createStringLiteral, primitiveMemberHits, typeofResultType, isTypeofResultType, isPrimitiveKindName, holdsNoExactKind, variantIndexInUnion, typeofTagOf, primitiveKindName, classParentOf, unionMemberDisplay, isArrayShaped, holdsFalsyValue, unwrapMaybeType, literalUnionBase, isLiteralSet, holdsNumberLiteral, widenNumberLiteralType, numberLiteralSet, functionSlotOf, isSendableFunction, createSendable, isNoThrowFunction, createNoThrow, instantiatedUnionBehind, isOwnedRef, withoutOwned, createOwned, withoutUnowned, createReadonlyView, UnifyBindings, bindParam, substituteBound, symGenericParams } from "./types";
import { cloneNodeKeepSem } from "../monomorphize/clone";
import { callCheckExpr, callInstantiateGeneric } from "./checkerCallbacks";
import { BlockStmtData } from "../ast/node";
import { routineKindFlag, scratchOf } from "./context";
import { asyncIteratorYield, sendingAsyncIteratorSent, typeDisplayName, iteratorSlotView, isIterator, asyncGeneratorReturnType } from "./types";
import { ensureShaped, genericInstanceOf } from "./resolvePass";
import { constBindingInitializer, constantLiteralOf, enumMemberLiteral, isUntypedConstant, isUntypedIntegerConstant, exactUntypedInteger, integerValueOf, integerValueFits, typedIntegerLiteral, constHoldsFloat, constFloatValue, floatTruncatesInto } from "./constFold";
import { int64ToDecimal, uint64ToDecimal } from "../utils/string";
import { int64Bits } from "../utils/stdBackport";
import { viewRefusal } from "./assignable";
import { checkSendableSource, checkNoThrowSource } from "./sendable";
import { forEachChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { isFunctionLike } from "./freestanding";
import { hasFlag, isFrameValue } from "./symbol";
import { sgTypeToString } from "./suggest";

// ===== Operator Inference =====

// Integer widening: promote to the wider of two integer types (C-style integer promotion).
function widenIntegers(a: Type, b: Type): Type {
	if (a.kind == b.kind) return a;
	return integerRank(a) >= integerRank(b) ? a : b;
}

// Mixed numeric promotion: number stays number, otherwise float64.
function promoteNumeric(a: Type, b: Type): Type {
	if (a.kind == TypeKind.Number || b.kind == TypeKind.Number) return numberType();
	if (a.kind == TypeKind.Float32 && b.kind == TypeKind.Float32) return createPrimitive(TypeKind.Float32);
	return float64Type();
}

function widenBranchLiteral(t: Type): Type {
	if (t.kind == TypeKind.StringLiteral) return stringType();
	if (t.kind == TypeKind.BooleanLiteral) return booleanType();
	return closureStorageType(widenNumberLiteralType(t));
}

export function branchContributesToJoin(t: Type | null): boolean {
	return t != null && !isUnresolvedType(t)
		&& t.kind != TypeKind.Never && t.kind != TypeKind.Void
		&& t.kind != TypeKind.Error;
}

function enumSubsumes(base: Type, lit: Type): boolean {
	return base.kind == TypeKind.Enum && lit.kind == TypeKind.EnumLiteral && lit.typeReturn != null && sameNominal(base, lit.typeReturn);
}

function enumLiteralArms(t: Type): Type[] {
	if (t.kind != TypeKind.Union) return [t];
	for (const m of t.typeChildren) {
		if (m == null || m.kind != TypeKind.EnumLiteral) return [t];
	}
	return t.typeChildren as Type[];
}

function dropSubsumedEnumLiterals(members: Type[]): void {
	let kept = 0;
	for (let i = 0; i < members.length; i++) {
		let absorbed = false;
		for (const base of members) {
			if (enumSubsumes(base, members[i])) { absorbed = true; break; }
		}
		if (!absorbed) {
			members[kept] = members[i];
			kept += 1;
		}
	}
	members.shrink(kept);
}

export function joinBranchTypes(types: readonly Unowned<Type>[]): Type {
	const prepared: Type[] = [];
	for (const t of types) {
		if (!branchContributesToJoin(t)) continue;
		for (const arm of enumLiteralArms(t)) {
			const w = widenBranchLiteral(arm);
			let dup = false;
			for (let pi = 0; pi < prepared.length; pi++) {
				const p = prepared[pi];
				if (p == w || sameType(p, w)) { dup = true; break; }
				if (isPointerKindJoinPair(p, w)) {
					prepared[pi] = joinedPointerMember(p, w);
					dup = true;
					break;
				}
			}
			if (!dup) prepared.push(w);
		}
	}
	dropSubsumedEnumLiterals(prepared);
	if (prepared.length == 0) return inferredType();
	dropSubclassMembers(prepared);
	if (prepared.length == 1) return prepared[0];
	const anonJoined = joinAnonLiteralStructs(prepared);
	if (anonJoined != null) return anonJoined;
	const arrayJoined = joinLiteralArrays(prepared);
	if (arrayJoined != null) return arrayJoined;
	let allStrings = true;
	for (const p of prepared) {
		if (!isStringLike(p)) { allStrings = false; break; }
	}
	if (allStrings) return stringType();
	let allNumeric = true;
	for (const p of prepared) {
		if (!isNumeric(p) && p.kind != TypeKind.Enum) { allNumeric = false; break; }
	}
	if (allNumeric) {
		let acc = prepared[0].kind == TypeKind.Enum ? int32Type() : prepared[0];
		let ni = 1;
		while (ni < prepared.length) {
			let b = prepared[ni];
			if (b.kind == TypeKind.Enum) b = int32Type();
			acc = (isIntegerType(acc) && isIntegerType(b)) ? widenIntegers(acc, b) : promoteNumeric(acc, b);
			ni = ni + 1;
		}
		return acc;
	}
	const numericJoined = joinNumericMembers(prepared);
	if (numericJoined != null) return numericJoined;
	return canonicalizeBranchJoin(unionOfTypes(prepared));
}

function joinArmMembers(arm: Type, out: Type[]): void {
	if (isMaybeType(arm)) {
		joinArmMembers(unwrapMaybeType(arm), out);
		out.push(nullType());
		return;
	}
	if (arm.kind == TypeKind.Union) {
		for (const m of arm.typeChildren) { if (m != null) out.push(m); }
		return;
	}
	out.push(arm);
}

function joinNumericMembers(prepared: Type[]): Type | null {
	const numerics: Type[] = [];
	const others: Type[] = [];
	let nullable = false;
	for (const p of prepared) {
		const members: Type[] = [];
		joinArmMembers(p, members);
		let armNumerics = 0;
		for (const m of members) {
			if (m.kind == TypeKind.Null) { nullable = true; continue; }
			if (isNumeric(m) || m.kind == TypeKind.Enum) { armNumerics++; numerics.push(m); continue; }
			others.push(m);
		}
		if (armNumerics > 1) return null;
	}
	if (numerics.length < 2) return null;
	const parts: Type[] = [joinBranchTypes(numerics)];
	for (const o of others) parts.push(o);
	if (nullable) parts.push(nullType());
	return canonicalizeBranchJoin(unionOfTypes(parts));
}

function dropSubclassMembers(members: Type[]): void {
	let kept = 0;
	for (let i = 0; i < members.length; i++) {
		let absorbed = false;
		for (let j = 0; j < members.length; j++) {
			if (j != i && derivesFrom(members[i], members[j])) { absorbed = true; break; }
		}
		if (!absorbed) {
			members[kept] = members[i];
			kept += 1;
		}
	}
	members.shrink(kept);
}

function derivesFrom(sub: Type, sup: Type): boolean {
	const ancestor = classAncestorInstance(sub, sup);
	if (ancestor == null) return false;
	const supBody = sup.kind == TypeKind.Ref && sup.typeReturn != null ? sup.typeReturn : sup;
	return ancestor.kind != TypeKind.GenericInstance || sameType(ancestor, supBody);
}

function anonLiteralStruct(t: Type | null): Type | null {
	if (t == null) return null;
	const s = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	return s.kind == TypeKind.Struct && isAnonLiteralName(s.typeName) ? s : null;
}

function fieldJoinHolds(fields: Type[], joined: Type): boolean {
	if (isUnresolvedType(joined)) return false;
	if (joined.kind != TypeKind.Union && !isMaybeType(joined)) return true;
	for (const f of fields) {
		if (!sameType(f, joined)) return false;
	}
	return true;
}

function joinAnonLiteralStructs(members: Type[]): Type | null {
	const first = anonLiteralStruct(members[0]);
	if (first == null) return null;
	const boxed = members[0].kind == TypeKind.Ref;
	const width = first.typeNames.length;
	for (const m of members) {
		const s = anonLiteralStruct(m);
		if (s == null || (m.kind == TypeKind.Ref) != boxed) return null;
		if (s.typeNames.length != width || s.typeChildren.length != width) return null;
		for (let i = 0; i < width; i++) {
			if (s.typeNames[i] != first.typeNames[i]) return null;
		}
	}
	const joinedFields: Unowned<Type>[] = [];
	for (let i = 0; i < width; i++) {
		const fields: Type[] = [];
		for (const m of members) fields.push((anonLiteralStruct(m) as Type).typeChildren[i]);
		const fj = joinBranchTypes(fields);
		if (!fieldJoinHolds(fields, fj)) return null;
		joinedFields.push(fj);
	}
	for (const m of members) {
		const s = anonLiteralStruct(m) as Type;
		let same = true;
		for (let i = 0; i < width; i++) {
			if (!sameType(s.typeChildren[i], joinedFields[i])) { same = false; break; }
		}
		if (same) return m;
	}
	const joinedStruct = createStruct(anonStructName(first.typeNames, joinedFields), first.typeNames, joinedFields, false);
	return boxed ? createRef(joinedStruct) : joinedStruct;
}

function arrayShape(t: Type | null): Type | null {
	if (t == null) return null;
	const a = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	return a.kind == TypeKind.Array && a.typeReturn != null ? a : null;
}

function widensAsLiteral(elems: Type[], joined: Type): boolean {
	if (isUnresolvedType(joined) || joined.kind == TypeKind.Union || isMaybeType(joined)) return false;
	for (const e of elems) {
		if (isUnresolvedType(e) || sameType(e, joined)) continue;
		if (isNumeric(e) && isNumeric(joined)) continue;
		if (anonLiteralStruct(e) != null && anonLiteralStruct(joined) != null) continue;
		if (arrayShape(e) != null && arrayShape(joined) != null) continue;
		return false;
	}
	return true;
}

function joinLiteralArrays(members: Type[]): Type | null {
	if (arrayShape(members[0]) == null) return null;
	const boxed = members[0].kind == TypeKind.Ref;
	const elems: Type[] = [];
	for (const m of members) {
		const a = arrayShape(m);
		if (a == null || (m.kind == TypeKind.Ref) != boxed) return null;
		elems.push(a.typeReturn as Type);
	}
	const joined = joinBranchTypes(elems);
	if (!widensAsLiteral(elems, joined)) return null;
	for (const m of members) {
		if (sameType((arrayShape(m) as Type).typeReturn, joined)) return m;
	}
	const arr = createArray(joined);
	return boxed ? createRef(arr) : arr;
}

function rearmLiteral(lit: Node): void {
	lit.flags = lit.flags.excl(NodeFlag.Sem);
	lit.nodeType = null;
	const parts = lit.kind == NodeKind.ObjectLiteral ? (lit.data as ObjectLiteralData).properties : (lit.data as ArrayLiteralData).elements;
	for (const p of parts) {
		if (p == null) continue;
		if (p.kind == NodeKind.ObjectLiteral && anonLiteralStruct(p.nodeType) != null) rearmLiteral(p);
		else if (p.kind == NodeKind.ArrayLiteral && arrayShape(p.nodeType) != null) rearmLiteral(p);
	}
}

export function literalArmJoinsInto(literal: Node, other: Type | null): boolean {
	if (literal == null || literal.kind != NodeKind.ObjectLiteral || other == null) return false;
	const lit = anonLiteralStruct(literal.nodeType);
	if (lit == null || anonLiteralStruct(other) != null || hasGenericParams(other)) return false;
	const named = peelToStructOrUnion(other);
	if (named == null || named.kind != TypeKind.Struct || named.typeName == "" || isMaybeType(other)) return false;
	if (named.typeNames.length != lit.typeNames.length) return false;
	for (let i = 0; i < lit.typeNames.length; i++) {
		const at = named.typeNames.indexOf(lit.typeNames[i]);
		if (at < 0 || at >= named.typeChildren.length || slotRefuses(lit.typeChildren[i], named.typeChildren[at])) return false;
	}
	return true;
}

export function fitLiteralArmInto(ctx: CheckerContext, literal: Node, named: Type): void {
	rearmLiteral(literal);
	callCheckExpr(ctx, literal, named);
}

export function fitJoinedBranch(ctx: CheckerContext, expr: Node, joined: Type | null): Node {
	if (expr == null || joined == null || isUnresolvedType(joined)) return expr;
	const bt = expr.nodeType;
	if (bt == null || bt.kind == TypeKind.Never || bt.kind == TypeKind.Void || isUnresolvedType(bt)) return expr;
	if (bt == joined || (sameType(bt, joined) && bt.callConv == joined.callConv)) return expr;
	if ((expr.kind == NodeKind.ObjectLiteral && anonLiteralStruct(bt) != null && anonLiteralStruct(joined) != null)
			|| (expr.kind == NodeKind.ArrayLiteral && arrayShape(bt) != null && arrayShape(joined) != null)) {
		rearmLiteral(expr);
		callCheckExpr(ctx, expr, joined);
		return expr;
	}
	return fitNode(ctx, expr, joined, bt);
}

export function nullishPayloadType(t: Type | null): Type | null {
	if (t == null) return null;
	if (isMaybeType(t)) return t.typeReturn;
	return t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
}

function valueShape(t: Type): Type {
	const aliased = peelThrough(skipModifier(t) ?? t, PEEL_ALIAS);
	return peelTransparentInstance(aliased ?? t);
}

function isValueStructShape(s: Type): boolean {
	if (s.kind == TypeKind.GenericInstance) {
		if (s.typeName == "" || isAwaitable(s)) return false;
		const nominal = peelToStructOrUnion(s.typeExtra);
		return nominal != null && nominal.kind == TypeKind.Struct;
	}
	if (s.kind != TypeKind.Struct || isMaybeType(s)) return false;
	return s.typeName != "";
}

function comparedByFields(s: Type): boolean {
	return isValueStructShape(s) || s.kind == TypeKind.Tuple || s.kind == TypeKind.SizedArray;
}

function equalityEntry(ctx: CheckerContext, left: Type, right: Type): string {
	const a = valueShape(left);
	const b = valueShape(right);
	if (a.kind == TypeKind.Null || b.kind == TypeKind.Null || a.kind == TypeKind.Void || b.kind == TypeKind.Void) return "";
	if (hasGenericParams(a) || hasGenericParams(b)) return "";
	if (isMaybeType(a) || isMaybeType(b)) {
		const carrier = isMaybeType(a) ? a : b;
		const other = isMaybeType(a) ? b : a;
		if (isMaybeType(other)) return sameType(a, b) || payloadsCompareByHeldMember(a, b) ? "nullableEquals" : "";
		if (isUnknownType(other) || carrier.typeReturn == null) return "";
		return equalityOperandsOk(carrier.typeReturn, other) ? "nullableEquals" : "";
	}
	if (isResult(a) && isResult(b)) return sameType(a, b) ? "resultEquals" : "";
	if (a.kind == TypeKind.Array && b.kind == TypeKind.Array) return sameType(a, b) ? "vecEquals" : "";
	if (comparedByFields(a) && comparedByFields(b)) {
		if (sameType(a, b)) return "valueEquals";
		if (a.kind == TypeKind.Struct && b.kind == TypeKind.Struct && (isAssignable(a, b) || isAssignable(b, a))) return "valueEquals";
	}
	return "";
}

// A value of one member of a union, taken into the union as a call argument is, so a comparison
// reads both sides as the union and compares the member each holds.
export function widenToSlotUnion(ctx: CheckerContext, member: Node, union: Type): Node {
	const held = member.nodeType;
	if (held == null || held.kind == TypeKind.Null || isUnresolvedType(held)) return member;
	const peeled = peelTransparentInstance(held);
	if (isSlotUnion(peeled) || !slotTakesValue(held, union)) return member;
	return fitNode(ctx, member, union, held);
}

export function comparedUnion(t: Type | null): Type | null {
	if (t == null) return null;
	const peeled = peelTransparentInstance(t);
	return isSlotUnion(peeled) && !hasGenericParams(peeled) ? peeled : null;
}

export function widenEqualityOperand(ctx: CheckerContext, d: BinaryExprData): void {
	const op = d.operator;
	if (op != "==" && op != "===" && op != "!=" && op != "!==") return;
	const left = comparedUnion(d.left.nodeType);
	const right = comparedUnion(d.right.nodeType);
	if ((left == null) == (right == null)) return;
	if (ctx.extensionRegistry != null && resolveUserOperator(ctx, "==", [d.left.nodeType!, d.right.nodeType!]) != null) return;
	if (left != null) d.right = widenToSlotUnion(ctx, d.right, readInStoredLayout(d.left, left));
	else d.left = widenToSlotUnion(ctx, d.left, readInStoredLayout(d.right, right!));
}

// A narrowed read is held in the layout of its declared union, so a comparison reads it as that union
// and the value on the other side is widened into the same layout.
export function readInStoredLayout(read: Node, narrowed: Type): Type {
	const declared = declaredTagUnionOf(read) ?? declaredPayloadUnionOf(read);
	if (declared == null || sameType(declared, narrowed) || !convertsBetweenUnions(declared, narrowed)) return narrowed;
	read.nodeType = declared;
	return declared;
}

export function boundCallOf(sym: Symbol, args: Node[], loc: SourceLocation): Node {
	const callee = createNodeAt(NodeKind.Identifier, { name: sym.name }, loc);
	callee.resolvedSym = sym;
	callee.flags = callee.flags.incl(NodeFlag.BoundSym);
	return createNodeAt(NodeKind.CallExpr, { callee: callee, arguments: args, isDirectCall: true, resolvedOverloadIdx: -1 }, loc);
}

export function attachAsyncGeneratorDriver(ctx: CheckerContext, body: Node, returned: Type | null, flags: string, at: SourceLocation): void {
	if (routineKindFlag(flags) != "async_generator") return;
	const yielded = returned == null ? null : asyncIteratorYield(returned);
	if (returned != null && yielded == null && !isUnresolvedType(returned)) {
		addError(ctx, "an async generator returns an AsyncIterator<T>, which is not assignable to its declared return type '" + typeDisplayName(returned) + "'", at.line, at.column);
		return;
	}
	const sent = returned == null ? null : sendingAsyncIteratorSent(returned);
	const finished = asyncGeneratorReturnType(returned);
	const entry = finished == null ? (sent == null ? "asyncGeneratorDriver" : "asyncSendingGeneratorDriver")
		: sent == null ? "asyncReturningGeneratorDriver" : "asyncSendingReturningGeneratorDriver";
	const driver = ctx.compilerFuncs.get(entry);
	if (driver == null) return;
	if (yielded == null || body.kind != NodeKind.BlockStmt) throw new Error("internal: an async generator settled to '" + (returned == null ? "no type" : typeDisplayName(returned)) + "', which is not an async iterator over a block body");
	const call = boundCallOf(driver, [], at);
	call.typeExprs = [typeOperand(yielded, at)];
	if (finished != null) call.typeExprs.push(typeOperand(finished, at));
	if (sent != null) call.typeExprs.push(typeOperand(sent, at));
	callCheckExpr(ctx, call, null);
	const block = body.data as BlockStmtData;
	block.statements = [createNodeAt(NodeKind.ExprStmt, { expr: call }, at), ...block.statements];
}

function typeOperand(t: Type, at: SourceLocation): Node {
	const operand = createNodeAt(NodeKind.Identifier, { name: typeDisplayName(t) }, at);
	operand.nodeType = t;
	return operand;
}

export function attachAsyncGeneratorDriverTo(ctx: CheckerContext, body: Node, fnType: Type, flags: string, at: SourceLocation): void {
	attachAsyncGeneratorDriver(ctx, body, fnType.typeReturn, flags, at);
}

function boundCall(ctx: CheckerContext, entry: string, args: Node[], loc: SourceLocation): Node {
	const sym = ctx.compilerFuncs.get(entry);
	if (sym == null) throw new Error(`internal: the value routine '${entry}' is not declared by the prelude`);
	return boundCallOf(sym, args, loc);
}

export function replaceWithCall(node: Node, call: Node, negated: boolean): void {
	if (negated) {
		node.kind = NodeKind.UnaryExpr;
		node.data = { unaryOp: "!", operand: call } as NodeData;
		node.nodeType = booleanType();
		return;
	}
	node.kind = NodeKind.CallExpr;
	node.data = call.data;
	node.nodeType = call.nodeType;
	node.flags = call.flags;
	node.variantSlot = call.variantSlot;
	node.resolvedSym = call.resolvedSym;
}

// `==` / `!=` over two values of one value type calls the operator the program declares for the
// pair, else the std routine for that type; both are bound by symbol like any synthesized call.
export function synthValueEquality(ctx: CheckerContext, node: Node, d: BinaryExprData, leftType: Type, rightType: Type): boolean {
	const op = d.operator;
	const negated = op == "!=" || op == "!==";
	if (!negated && op != "==" && op != "===") return false;
	if (d.left.kind == NodeKind.NullLiteral || d.right.kind == NodeKind.NullLiteral) return false;
	const held = comparedByHeldMember(leftType, rightType);
	if (held != null && !declaresEquality(ctx, [leftType, rightType])) {
		const call = unionEqualityCall(ctx, d.left, d.right, held, node.location);
		replaceWithCall(node, call, negated);
		return true;
	}
	const entry = equalityEntry(ctx, leftType, rightType);
	if (entry == "") return false;
	const loc = node.location;
	if (ctx.extensionRegistry != null) {
		const pair = [leftType, rightType];
		const declaredNe = negated ? resolveUserOperator(ctx, "!=", pair) : null as unknown as ExtensionMethod;
		const declaredEq = resolveUserOperator(ctx, "==", pair);
		const declared = declaredNe != null ? declaredNe : declaredEq;
		if (declared != null && declared.sym != null) {
			const direct = boundCallOf(declared.sym, [d.left, d.right], loc);
			callCheckExpr(ctx, direct, null);
			replaceWithCall(node, direct, negated && declaredNe == null);
			return true;
		}
		if (refuseEqualityThroughView(ctx, node, negated ? ["!=", "=="] : ["=="], pair)) return true;
	}
	let left = d.left;
	let right = d.right;
	if (entry == "nullableEquals") {
		const a = valueShape(leftType);
		const b = valueShape(rightType);
		if (!isMaybeType(a)) left = wrapIntoCarrier(ctx, left, b, leftType);
		if (!isMaybeType(b)) right = wrapIntoCarrier(ctx, right, a, rightType);
	}
	const call = boundCall(ctx, entry, [left, right], loc);
	callCheckExpr(ctx, call, null);
	replaceWithCall(node, call, negated);
	return true;
}

function refuseEqualityThroughView(ctx: CheckerContext, node: Node, ops: string[], pair: Type[]): boolean {
	const view = isReadonlyView(pair[0]) ? pair[0] : isReadonlyView(pair[1]) ? pair[1] : null;
	if (view == null) return false;
	const bare = [withoutReadonlyView(pair[0]), withoutReadonlyView(pair[1])];
	for (const op of ops) {
		if (resolveUserOperator(ctx, op, bare) == null) continue;
		const name = typeDisplayName(withoutReadonlyView(view));
		addError(ctx, "cannot call '" + op + "' on " + typeDisplayName(view) + " — a read-only view; an operator callable through the view declares its operands read-only: 'function `" + op + "`(a: Readonly<" + name + ">, b: Readonly<" + name + ">)' (PARALOCK E24)", node.location.line, node.location.column);
		return true;
	}
	return false;
}

function wrapIntoCarrier(ctx: CheckerContext, operand: Node, carrier: Type, operandType: Type): Node {
	const payload = carrier.typeReturn;
	const constant = numericConstantForCarrier(operand, operand.nodeType, carrier);
	const taken = constant != null ? constant : payload != null ? widenToSlotUnion(ctx, operand, payload) : operand;
	return synthMaybeWrap(taken, carrier, taken.nodeType ?? operandType, ctx);
}

function declaresEquality(ctx: CheckerContext, pair: Type[]): boolean {
	return ctx.extensionRegistry != null && resolveUserOperator(ctx, "==", pair) != null;
}

function comparedSlotUnion(t: Type): Type | null {
	const shape = valueShape(t);
	return shape.kind == TypeKind.Union && isSlotUnion(shape) && !isResult(shape) && !hasGenericParams(shape) ? shape : null;
}

function holdsValueMember(u: Type): boolean {
	for (const m of u.typeChildren) {
		if (!isPrimitiveUnionMember(m) && m.kind != TypeKind.Ref && m.kind != TypeKind.Ptr) return true;
	}
	return false;
}

function comparedByHeldMember(leftType: Type, rightType: Type): Type[] | null {
	const a = comparedSlotUnion(leftType);
	const b = comparedSlotUnion(rightType);
	if (a == null || b == null) return null;
	if (sameType(a, b)) return holdsValueMember(a) ? [a, b] : null;
	for (const m of a.typeChildren) {
		for (const n of b.typeChildren) {
			if (membersCompare(m, n)) return [a, b];
		}
	}
	return null;
}

function payloadsCompareByHeldMember(a: Type, b: Type): boolean {
	return a.typeReturn != null && b.typeReturn != null && comparedByHeldMember(a.typeReturn, b.typeReturn) != null;
}

function isLiteralMember(t: Type): boolean {
	return t.kind == TypeKind.NumberLiteral || t.kind == TypeKind.StringLiteral || t.kind == TypeKind.BooleanLiteral;
}

function membersCompare(m: Type, n: Type): boolean {
	if (sameType(m, n)) return true;
	if (!isPrimitiveUnionMember(m) || !isPrimitiveUnionMember(n) || jsMemberKind(m) != jsMemberKind(n)) return false;
	return !isLiteralMember(m) || !isLiteralMember(n);
}

function unionEqualityCall(ctx: CheckerContext, left: Node, right: Node, unions: Type[], loc: SourceLocation): Node {
	const ul = unions[0];
	const ur = unions[1];
	const holderL = newSym(ctx, SymbolKind.Parameter, "l", ul);
	const holderR = newSym(ctx, SymbolKind.Parameter, "r", ur);
	const args: Node[] = [left, right, holderRead(holderL, ul, loc), holderRead(holderR, ur, loc)];
	for (const m of ul.typeChildren) {
		for (const n of ur.typeChildren) {
			if (!membersCompare(m, n)) {
				args.push(createNodeAt(NodeKind.BooleanLiteral, { boolValue: false }, loc));
				continue;
			}
			const same = createNodeAt(NodeKind.BinaryExpr, {
				operator: "==",
				left: projectTagUnionMember(holderRead(holderL, ul, loc), ul, m),
				right: projectTagUnionMember(holderRead(holderR, ur, loc), ur, n),
			}, loc);
			callCheckExpr(ctx, same, null);
			args.push(same);
		}
	}
	const call = boundCall(ctx, "unionMemberEq", args, loc);
	callCheckExpr(ctx, call, null);
	return call;
}

function isMatchStruct(t: Type): boolean {
	if (!isDiscriminatedUnion(t)) return false;
	for (const arm of t.typeChildren) {
		if (inlineVariantStruct(arm) != null) return true;
	}
	return false;
}

function declaresComparison(ctx: CheckerContext, ops: string[], pair: Type[]): boolean {
	if (ctx.extensionRegistry == null) return false;
	for (const op of ops) {
		if (resolveUserOperator(ctx, op, pair) != null) return true;
	}
	return false;
}

function unequalMatchStruct(ctx: CheckerContext, t: Type, seen: Type[]): Type | null {
	const s = valueShape(t);
	const body = s.kind == TypeKind.GenericInstance && s.typeReturn != null ? s.typeReturn : s;
	const matched = !isResult(s) && isMatchStruct(body);
	if ((!matched && !comparedByFields(s)) || hasGenericParams(s) || seen.indexOf(s) >= 0) return null;
	seen.push(s);
	if (resolveUserOperator(ctx, "==", [t, t]) != null) return null;
	if (matched) return t;
	if (body.kind == TypeKind.SizedArray) return body.typeReturn != null ? unequalMatchStruct(ctx, body.typeReturn, seen) : null;
	for (const part of body.typeChildren) {
		if (part == null) continue;
		const found = unequalMatchStruct(ctx, part, seen);
		if (found != null) return found;
	}
	return null;
}

function declaredName(t: Type): string {
	return t.sym != null && t.sym.name != "" ? t.sym.name : typeDisplayName(t);
}

export function refuseMatchStructEquality(ctx: CheckerContext, node: Node, d: BinaryExprData, left: Type, right: Type): boolean {
	if (left.kind == TypeKind.Null || right.kind == TypeKind.Null || d.left.kind == NodeKind.NullLiteral || d.right.kind == NodeKind.NullLiteral) return false;
	const pair = [left, right];
	if (resolveUserOperator(ctx, "==", pair) != null || resolveUserOperator(ctx, d.operator, pair) != null) return false;
	const fromLeft = unequalMatchStruct(ctx, left, []);
	const side = fromLeft != null ? left : right;
	const found = fromLeft ?? unequalMatchStruct(ctx, right, []);
	if (found == null) return false;
	const named = declaredName(found);
	const shown = declaredName(side);
	const held = shown == named ? "" : "it holds '" + named + "', ";
	addError(ctx, "cannot compare '" + shown + "' with '" + d.operator + "': " + held + "a match struct has no built-in equality; declare `==`(this a: "
		+ named + ", b: " + named + "): boolean for it", node.location.line, node.location.column);
	return true;
}

function distinctBase(t: Type): Type | null {
	let base = distinctBody(skipModifier(t));
	for (let depth = 0; base != null && depth < PEEL_MAX_DEPTH; depth += 1) {
		const inner = distinctBody(skipModifier(base));
		if (inner == null) return base;
		base = inner;
	}
	return base;
}

function namedFunction(t: Type): boolean {
	const s = skipModifier(t) ?? t;
	return s.kind == TypeKind.Function && s.callConv != CallingConvention.CcClosure;
}

function asClosure(expr: Node, t: Type): Node {
	const s = skipModifier(t) ?? t;
	const thunk = synthClosureThunk(expr, closureStorageType(s), s);
	return thunk != null ? thunk : expr;
}

export function fitComparedOperands(ctx: CheckerContext, d: BinaryExprData, leftType: Type, rightType: Type): boolean {
	const equality = binaryOperandClass(d.operator) == "eq";
	const leftBase = distinctBase(leftType);
	const rightBase = distinctBase(rightType);
	const left = leftBase ?? leftType;
	const right = rightBase ?? rightType;
	const bothFn = equality && (skipModifier(left) ?? left).kind == TypeKind.Function && (skipModifier(right) ?? right).kind == TypeKind.Function;
	const leftNamed = bothFn && namedFunction(left) && !namedFunction(right);
	const rightNamed = bothFn && namedFunction(right) && !namedFunction(left);
	if (leftBase == null && rightBase == null && !leftNamed && !rightNamed) return false;
	const ops = equality ? ["==", "!=", "===", "!=="] : ["<", "<=", ">", ">="];
	if (hasGenericParams(leftType) || hasGenericParams(rightType) || declaresComparison(ctx, ops, [leftType, rightType])) return false;
	if (relationalOperandsFail(ctx, d.operator, left, right) || binaryOperandsFail(ctx, d.operator, left, right)) return false;
	if (leftBase != null) d.left = wrapInConv(d.left, leftBase);
	if (rightBase != null) d.right = wrapInConv(d.right, rightBase);
	if (leftNamed) d.left = asClosure(d.left, left);
	if (rightNamed) d.right = asClosure(d.right, right);
	return true;
}

export function builtinComparisonHolds(ctx: CheckerContext, op: string, left: Type, right: Type): boolean {
	if (ownDistinct(left) || ownDistinct(right)) return false;
	if (op == "==") return unequalMatchStruct(ctx, left, []) == null && unequalMatchStruct(ctx, right, []) == null && !binaryOperandsFail(ctx, op, left, right);
	return (op == "<" || op == "<=") && !relationalOperandsFail(ctx, op, left, right);
}

function delegateBases(sym: Symbol): Type[] | null {
	const fnType = sym.symbolType;
	if (fnType == null || fnType.kind != TypeKind.Function || fnType.typeChildren.length != 2) return null;
	const bases: Type[] = [];
	let hasDistinct = false;
	for (const param of fnType.typeChildren) {
		const base = distinctBody(param);
		if (base != null) hasDistinct = true;
		bases.push(base ?? param);
	}
	return hasDistinct ? bases : null;
}

export function comparesAtBase(ctx: CheckerContext, sym: Symbol | null): boolean {
	if (sym == null || !hasFlag(sym, SymbolFlag.Borrow)) return false;
	if (sym.name != "==" && sym.name != "<" && sym.name != "<=") return false;
	const bases = delegateBases(sym);
	if (bases == null) return false;
	const chained = ctx.extensionRegistry != null ? resolveUserOperator(ctx, sym.name, bases) : null as unknown as ExtensionMethod;
	if (chained == null || chained.sym == null) return builtinComparisonHolds(ctx, sym.name, bases[0], bases[1]);
	if (!hasFlag(chained.sym, SymbolFlag.Borrow)) return true;
	return chained.sym != sym && comparesAtBase(ctx, chained.sym);
}

function primaryComparison(op: string): string {
	if (op == "!=" || op == "===" || op == "!==") return "==";
	if (op == ">") return "<";
	if (op == ">=") return "<=";
	return op;
}

function declaredComparison(ctx: CheckerContext, op: string, pair: Type[]): ExtensionMethod | null {
	if (ctx.extensionRegistry == null) return null;
	const ext = resolveUserOperator(ctx, op, pair);
	return ext != null ? ext : null;
}

export enum DistinctComparison { None, AtBase, Bound, Refused }

export function fitDistinctComparison(ctx: CheckerContext, node: Node, d: BinaryExprData, leftType: Type, rightType: Type): DistinctComparison {
	if (!ownDistinct(leftType) && !ownDistinct(rightType)) return DistinctComparison.None;
	if (hasGenericParams(leftType) || hasGenericParams(rightType)) return DistinctComparison.None;
	const op = d.operator;
	if (primaryComparison(op) == "==" && (leftType.kind == TypeKind.Null || rightType.kind == TypeKind.Null || d.left.kind == NodeKind.NullLiteral || d.right.kind == NodeKind.NullLiteral)) return DistinctComparison.None;
	const own = declaredComparison(ctx, op, [leftType, rightType]);
	if (own != null && !comparesAtBase(ctx, own.sym)) return DistinctComparison.None;
	const primary = primaryComparison(op);
	const swapped = op == ">" || op == ">=";
	const pair = swapped ? [rightType, leftType] : [leftType, rightType];
	const found = own != null ? own : declaredComparison(ctx, primary, pair);
	if (found == null) {
		refuseDistinctComparison(ctx, node, op, primary, leftType, rightType);
		return DistinctComparison.Refused;
	}
	if (comparesAtBase(ctx, found.sym)) {
		const leftBase = distinctBase(leftType);
		const rightBase = distinctBase(rightType);
		if (leftBase != null) d.left = wrapInConv(d.left, leftBase);
		if (rightBase != null) d.right = wrapInConv(d.right, rightBase);
		return DistinctComparison.AtBase;
	}
	if (op == "==" || op == "===") return DistinctComparison.None;
	if (swapped) {
		const first = d.left;
		d.left = d.right;
		d.right = first;
		d.operator = primary;
		return DistinctComparison.Bound;
	}
	const direct = boundCallOf(found.sym!, [d.left, d.right], node.location);
	callCheckExpr(ctx, direct, null);
	replaceWithCall(node, direct, true);
	return DistinctComparison.Bound;
}

function refuseUncomparable(ctx: CheckerContext, op: string, primary: string, leftType: Type, rightType: Type, node: Node): boolean {
	if (primary == "==") return checkBinaryOperands(ctx, op, leftType, rightType, node);
	if (!relationalOperandsFail(ctx, op, leftType, rightType)) return false;
	checkRelationalOperands(ctx, op, leftType, rightType, node);
	return true;
}

function refuseDistinctComparison(ctx: CheckerContext, node: Node, op: string, primary: string, leftType: Type, rightType: Type): void {
	const at = node.location;
	const left = typeDisplayName(leftType);
	const right = typeDisplayName(rightType);
	if (!sameType(skipModifier(leftType), skipModifier(rightType))) {
		const basesCompare = builtinComparisonHolds(ctx, primary, distinctBase(leftType) ?? leftType, distinctBase(rightType) ?? rightType);
		if (!basesCompare && refuseUncomparable(ctx, op, primary, leftType, rightType, node)) return;
		addError(ctx, `operator '${op}' cannot compare '${left}' with '${right}': a distinct type compares only with itself — convert one side with \`as\``, at.line, at.column);
		return;
	}
	const base = distinctBody(skipModifier(leftType));
	const follows = primary != op && op != "===" ? ` (\`${op}\` follows from \`${primary}\`)` : "";
	const fix = base != null && builtinComparisonHolds(ctx, primary, base, base)
		? `add \`@delegate function \`${primary}\`(this a: ${left}, b: ${left}): boolean;\` to compare as '${typeDisplayName(base)}'`
		: `declare \`function \`${primary}\`(this a: ${left}, b: ${left}): boolean { … }\``;
	addError(ctx, `operator '${op}' cannot be applied to type '${left}': a distinct type does not inherit the comparisons of its base; ${fix}${follows}`, at.line, at.column);
}

export function brandArrayBase(t: Type | null): Type | null {
	const base = brandBase(t);
	return base != null && isArrayShaped(skipModifier(base)!) ? base : null;
}

export function widenArrayBrand(expr: Node): Node {
	const base = brandArrayBase(expr.nodeType);
	return base != null ? wrapInConv(expr, base) : expr;
}

function textOperandOrBase(op: string, t: Type, other: Type): Type | null {
	const base = brandBase(t);
	if (base == null || op != "+" || isStringLike(base)) return base;
	return isStringLike(brandBase(other) ?? other) ? null : base;
}

export function widenBrandOperands(ctx: CheckerContext, d: BinaryExprData, leftType: Type | null, rightType: Type | null): boolean {
	if (binaryOperandClass(d.operator) != "arith" && !isBitwiseBinaryOp(d.operator)) return false;
	if (leftType == null || rightType == null) return false;
	const leftBase = textOperandOrBase(d.operator, leftType, rightType);
	const rightBase = textOperandOrBase(d.operator, rightType, leftType);
	if (leftBase == null && rightBase == null) return false;
	if (declaresComparison(ctx, [d.operator], [leftType, rightType])) return false;
	if (leftBase != null) d.left = wrapInConv(d.left, leftBase);
	if (rightBase != null) d.right = wrapInConv(d.right, rightBase);
	return true;
}

function ownDistinct(t: Type | null): boolean {
	if (t == null) return false;
	const s = skipModifier(t);
	return distinctBody(s) != null && brandBase(s) == null;
}

export function refuseNamespaceText(ctx: CheckerContext, expr: Node): boolean {
	if (expr.nodeType == null || expr.nodeType.kind != TypeKind.Module) return false;
	addError(ctx, `a module namespace (${typeDisplayName(expr.nodeType)}) has no text form here; read one of its exports instead`, expr.location.line, expr.location.column);
	return true;
}

// Reference parity (sigmatch.nim:2596 `localConvMatch`, :2179 `implicitConv`): a
// stringification the call site needs is planted DURING checking, so it is bound
// by the same overload resolution a hand-written `x.toString()` gets and reaches
// codegen carrying its symbol. A value type without a user `toString` takes the std
// dump. Returns null when nothing real binds - primitives and enums have no
// declaration and stay on the builtin-lowering path.
export function synthStringify(ctx: CheckerContext, expr: Node, debug: boolean = false): Node | null {
	const t = expr.nodeType;
	if (t == null || refuseNamespaceText(ctx, expr)) return null;
	if (distinctBody(t) != null) {
		const inspected = debug ? declaredInspect(ctx, expr) : null;
		return inspected != null ? inspected : distinctText(ctx, expr, t);
	}
	if (bitSetElemType(skipModifier(t) ?? t) != null) return declaredToString(ctx, expr);
	const peeled = peelToStructOrUnion(t);
	const dumped = dumpedShape(t, valueShape(t));
	if (!dumped && !isArrayShaped(t) && (peeled == null || (peeled.kind != TypeKind.Struct && peeled.kind != TypeKind.Union && peeled.kind != TypeKind.Enum))) return null;
	const loc = expr.location;
	const slotUnion = textedSlotUnion(t);
	if (debug && slotUnion == null) {
		const inspected = declaredInspect(ctx, expr);
		if (inspected != null) return inspected;
	}
	const declared = declaredToString(ctx, expr);
	if (declared != null && (slotUnion == null || receivesUnion(declared.resolvedSym!))) return declared;
	if (slotUnion != null) return unionTextCall(ctx, expr, slotUnion, debug, loc);
	if (!dumped) return null;
	const dump = debug
		? boundCall(ctx, "valueDebug", [expr], loc)
		: boundCall(ctx, "valueDump", [expr, createNodeAt(NodeKind.BooleanLiteral, { boolValue: false }, loc)], loc);
	callCheckExpr(ctx, dump, null);
	return dump;
}

export function distinctTextRefusal(t: Type): string {
	const shown = typeDisplayName(t);
	return "cannot turn " + shown + " into text: a distinct type has none of its base's operations — convert it first (x as "
		+ typeDisplayName(distinctBody(t)) + "), or declare function toString(this x: " + shown + "): string with a body or with @delegate";
}

function textsAsItsBase(t: Type): boolean {
	const base = distinctWidenBody(t);
	return base != null && base.kind != TypeKind.Function;
}

export function distinctText(ctx: CheckerContext, expr: Node, t: Type): Node | null {
	const text = declaredToString(ctx, expr);
	if (text == null && !textsAsItsBase(t)) addError(ctx, distinctTextRefusal(t), expr.location.line, expr.location.column);
	return text;
}

// A debug representation hook for the console: `inspect(): string`, read before `toString`, for the value itself
// and, through `valueDump`, for each field and element; an array whose elements declare it joins their texts.
function declaredInspect(ctx: CheckerContext, expr: Node): Node | null {
	const own = declaredCall(ctx, expr, "inspect");
	if (own != null && own.nodeType != null && isStringLike(own.nodeType)) return own;
	const arrayType = expr.nodeType!;
	const elem = isArrayShaped(arrayType) ? getElementType(arrayType.kind == TypeKind.Ref ? arrayType.typeReturn! : arrayType) : null;
	if (elem == null) return null;
	const elemText = declaredCallResultType(ctx, elem, "inspect", expr.location);
	if (elemText == null || !isStringLike(elemText)) return null;
	const join = boundCall(ctx, "inspectJoin", [expr], expr.location);
	callCheckExpr(ctx, join, null);
	return join;
}

function declaredToString(ctx: CheckerContext, expr: Node): Node | null {
	const call = declaredCall(ctx, expr, "toString");
	return call != null && call.nodeType != null && isStringLike(call.nodeType) ? call : null;
}

// The trial is silent: a member that cannot serve a zero-argument call is not a
// user error, it just leaves the operand on the builtin path. The receiver's own
// diagnostics were already recorded when the caller checked it, so the trial's
// output is dropped either way.
function declaredCall(ctx: CheckerContext, expr: Node, name: string): Node | null {
	const loc = expr.location;
	const memberNode = createNodeAt(NodeKind.MemberExpr,
		{ object: expr, property: name, isOptional: false }, loc);
	const synthCall = createNodeAt(NodeKind.CallExpr,
		{ callee: memberNode, arguments: [], isDirectCall: true, resolvedOverloadIdx: -1 }, loc);
	const errMark = ctx.errors.length;
	const scratch = scratchOf(ctx);
	scratch.probedToString = synthCall;
	callCheckExpr(ctx, synthCall, null);
	scratch.probedToString = null;
	const fits = ctx.errors.length == errMark;
	while (ctx.errors.length > errMark) { ctx.errors.pop(); }
	const userBound = fits && synthCall.nodeType != null
		&& synthCall.resolvedSym != null && synthCall.resolvedSym.declNode != null;
	return userBound ? synthCall : null;
}

// The result type of a user-declared zero-argument `name` member or extension of `t`, or null.
export function declaredCallResultType(ctx: CheckerContext, t: Type, name: string, loc: SourceLocation): Type | null {
	const holder = newSym(ctx, SymbolKind.Parameter, "u", t);
	const call = declaredCall(ctx, holderRead(holder, t, loc), name);
	return call == null ? null : call.nodeType;
}

// `x.toString()` on a value type with no user `toString` is the std dump, like the implicit forms.
export function synthExplicitDump(ctx: CheckerContext, node: Node): void {
	if (node == scratchOf(ctx).probedToString || node.kind != NodeKind.CallExpr) return;
	const d = node.data as CallExprData;
	if (d.arguments.length != 0 || d.callee.kind != NodeKind.MemberExpr) return;
	const me = d.callee.data as MemberExprData;
	if (me.property != "toString") return;
	const sym = node.resolvedSym != null ? node.resolvedSym : d.callee.resolvedSym;
	if (sym == null || sym.builtinKind != BuiltinKind.ToStringMethod || sym.declNode != null) return;
	const receiver = me.object;
	const t = receiver.nodeType;
	if (t == null) return;
	let call: Node;
	if (heldInSlotUnion(t)) {
		call = unionTextCall(ctx, receiver, valueShape(t), false, node.location);
	} else if (dumpedShape(t, valueShape(t))) {
		call = boundCall(ctx, "valueDump", [receiver, createNodeAt(NodeKind.BooleanLiteral, { boolValue: false }, node.location)], node.location);
		callCheckExpr(ctx, call, null);
	} else {
		return;
	}
	node.data = call.data;
	node.nodeType = call.nodeType;
	node.flags = call.flags;
	node.variantSlot = call.variantSlot;
	node.resolvedSym = call.resolvedSym;
}

function receivesUnion(sym: Symbol): boolean {
	const fn = sym.symbolType;
	if (fn == null || fn.kind != TypeKind.Function || fn.typeChildren.length == 0) return false;
	return valueShape(fn.typeChildren[0]).kind == TypeKind.Union;
}

function heldInSlotUnion(t: Type): boolean {
	const shape = valueShape(t);
	return shape.kind == TypeKind.Union && isSlotUnion(shape) && !isResult(shape) && !taggedByLiteral(shape);
}

function textedSlotUnion(t: Type): Type | null {
	const shape = valueShape(t);
	if (heldInSlotUnion(shape)) return shape;
	return isMaybeType(shape) && heldInSlotUnion(unwrapMaybeType(shape)) ? valueShape(unwrapMaybeType(shape)) : null;
}

function unionTextCall(ctx: CheckerContext, expr: Node, ut: Type, debug: boolean, loc: SourceLocation): Node {
	const holder = newSym(ctx, SymbolKind.Parameter, "u", ut);
	const args: Node[] = [expr.nodeType != null ? convertStoredUnionRead(expr, expr.nodeType, ut) ?? expr : expr, holderRead(holder, ut, loc)];
	for (const member of ut.typeChildren) {
		const value = projectTagUnionMember(holderRead(holder, ut, loc), ut, member);
		const bound = synthStringify(ctx, value, debug);
		args.push(bound != null ? bound : builtinText(ctx, value));
	}
	const call = boundCall(ctx, debug ? "unionMemberDebug" : "unionMemberText", args, loc);
	callCheckExpr(ctx, call, null);
	return call;
}

function holderRead(holder: Symbol, ut: Type, loc: SourceLocation): Node {
	const read = createNodeAt(NodeKind.Identifier, { name: holder.name }, loc);
	read.resolvedSym = holder;
	read.nodeType = ut;
	read.flags = read.flags.incl(NodeFlag.Sem).incl(NodeFlag.BoundSym);
	return read;
}

function builtinText(ctx: CheckerContext, value: Node): Node {
	const loc = value.location;
	const call = createNodeAt(NodeKind.CallExpr, {
		callee: createNodeAt(NodeKind.MemberExpr, { object: value, property: "toString", isOptional: false }, loc),
		arguments: [], isDirectCall: true, resolvedOverloadIdx: -1 }, loc);
	callCheckExpr(ctx, call, null);
	return call;
}

// A union the std dump can read: one whose variants lead with a string-literal field, or one holding only primitives.
function foldableUnion(u: Type): boolean {
	if (isStringLike(u) || literalUnionBase(u) != null || unwrapRefNullUnion(u) != null || u.typeChildren.length == 0) return false;
	let primitive = true;
	for (const m of u.typeChildren) {
		if (m == null || m.kind == TypeKind.Null) return false;
		if (!isPrimitiveUnionMember(m)) primitive = false;
	}
	return primitive || taggedByLiteral(u);
}

function taggedByLiteral(u: Type): boolean {
	if (u.typeChildren.length == 0) return false;
	for (const m of u.typeChildren) {
		const body = m == null ? null : unwrapRef(m);
		if (body == null || body.kind != TypeKind.Struct || body.typeChildren.length == 0 || body.typeChildren[0] == null || body.typeChildren[0].kind != TypeKind.StringLiteral) return false;
	}
	return true;
}

function dumpedShape(t: Type, shape: Type): boolean {
	if (shape.kind == TypeKind.Tuple || shape.kind == TypeKind.SizedArray || isResult(shape)) return true;
	if (shape.kind == TypeKind.Union && foldableUnion(shape)) return true;
	if (shape.kind == TypeKind.Union) {
		const held = unwrapRefNullUnion(shape);
		if (held != null) return dumpedShape(held, valueShape(held));
	}
	if (isValueStructShape(shape)) return true;
	if (isMaybeType(shape) && shape.typeReturn != null && isValueStructShape(valueShape(shape.typeReturn))) return true;
	const bare = skipModifier(t) ?? t;
	if (bare.kind == TypeKind.Ref && bare.typeReturn != null && bare.typeReturn.kind == TypeKind.GenericInstance) return false;
	const inner = peelToStructOrUnion(t);
	return inner != null && inner.kind == TypeKind.Struct && inner.typeName != "" && !isMaybeType(inner);
}

// `Flag.A | Flag.B` is a set of enum members, not the numeric OR of their
// ordinals — the values are ordinals, so the numeric result is meaningless.
// Mirrors the reference's `set[T]`: membership is by ordinal bit position.
function inferBitSetOp(op: string, leftType: Type, rightType: Type): Type | null {
	if (leftType == null || rightType == null) return null;
	if (op != "|" && op != "&" && op != "^") return null;
	const leftElem = bitSetElemType(leftType);
	if (leftElem != null) {
		if (rightType.kind == TypeKind.Enum && sameType(rightType, leftElem)) return leftType;
		const rightElem = bitSetElemType(rightType);
		if (rightElem != null && sameType(rightElem, leftElem)) return leftType;
		return null;
	}
	const rightElem = bitSetElemType(rightType);
	if (rightElem != null) {
		if (leftType.kind == TypeKind.Enum && sameType(leftType, rightElem)) return rightType;
		return null;
	}
	if (leftType.kind == TypeKind.Enum && rightType.kind == TypeKind.Enum
		&& sameNominal(leftType, rightType)
		&& isOrdinalEnum(leftType)) {
		return createBitSet(leftType);
	}
	return null;
}

function truthMembers(t: Type, out: Type[]): void {
	const held = peelTransparentInstance(t);
	if (held.kind == TypeKind.Alias && held.typeReturn != null) { truthMembers(held.typeReturn, out); return; }
	if (isMaybeType(held)) {
		truthMembers(unwrapMaybeType(held), out);
		out.push(nullType());
		return;
	}
	if (held.kind == TypeKind.Union) {
		for (const m of held.typeChildren) { if (m != null) truthMembers(m, out); }
		return;
	}
	out.push(held);
}

function memberCanBeFalsy(m: Type): boolean {
	if (m.kind == TypeKind.Null || m.kind == TypeKind.Void) return true;
	if (m.kind == TypeKind.Never) return false;
	if (m.kind == TypeKind.BooleanLiteral) return m.typeName == "false";
	if (m.kind == TypeKind.StringLiteral) return m.typeName == "";
	return holdsFalsyValue(m);
}

function memberCanBeTruthy(m: Type): boolean {
	if (m.kind == TypeKind.Null || m.kind == TypeKind.Void || m.kind == TypeKind.Never) return false;
	if (m.kind == TypeKind.BooleanLiteral) return m.typeName == "true";
	if (m.kind == TypeKind.StringLiteral) return m.typeName != "";
	return true;
}

export function shortCircuitRightRuns(op: string, left: Type): boolean {
	const members: Type[] = [];
	truthMembers(left, members);
	for (const m of members) {
		if (op == "&&" ? memberCanBeTruthy(m) : memberCanBeFalsy(m)) return true;
	}
	return false;
}

export function shortCircuitLeftShare(op: string, left: Type): Type | null {
	const members: Type[] = [];
	truthMembers(left, members);
	const kept: Type[] = [];
	let nonNull = 0;
	for (const m of members) {
		if (m.kind != TypeKind.Null) nonNull++;
		if (op == "&&" ? memberCanBeFalsy(m) : memberCanBeTruthy(m)) kept.push(m);
	}
	if (kept.length == 0) return null;
	if (kept.length == members.length) return left;
	if (op == "||" && kept.length == nonNull) {
		const held = peelTransparentInstance(left);
		if (isMaybeType(held)) return unwrapMaybeType(held);
		const pointer = unwrapRefNullUnion(held);
		if (pointer != null) return pointer;
		const payload = nonNullMemberOfNullable(held);
		if (payload != null) return payload;
	}
	return kept.length == 1 ? kept[0] : unionOfTypes(kept);
}

function isEnumOperand(t: Type | null): boolean {
	return t != null && (t.kind == TypeKind.Enum || t.kind == TypeKind.EnumLiteral);
}

export function inferBinaryOp(op: string, leftType: Type, rightType: Type): Type {
	const bitSetResult = inferBitSetOp(op, leftType, rightType);
	if (bitSetResult != null) return bitSetResult;
	if (leftType != null && rightType != null
		&& leftType.kind == TypeKind.BigInt && rightType.kind == TypeKind.BigInt
		&& (op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "**"
			|| op == "&" || op == "|" || op == "^" || op == "<<" || op == ">>")) {
		return leftType;
	}
	return match (op) {
		"===" | "!==" | "==" | "!=" | "<" | ">" | "<=" | ">=" | "instanceof" | "in" => booleanType(),
		"&&" | "||" => leftType,
		"+" => {
			if (isStringLike(leftType) || isStringLike(rightType)) return stringType();
			if (leftType != null && leftType.kind == TypeKind.Ptr) return leftType;
			if (rightType != null && rightType.kind == TypeKind.Ptr) return rightType;
			if (isIntegerType(leftType) && isIntegerType(rightType)) return widenIntegers(leftType, rightType);
			if (isNumeric(leftType) && isNumeric(rightType)) return promoteNumeric(leftType, rightType);
			if (isEnumOperand(leftType) || isEnumOperand(rightType)) return float64Type();
			return inferredType();
		},
		"-" => {
			if (leftType != null && leftType.kind == TypeKind.Ptr && rightType != null && rightType.kind == TypeKind.Ptr) return int32Type();
			if (leftType != null && leftType.kind == TypeKind.Ptr) return leftType;
			if (isIntegerType(leftType) && isIntegerType(rightType)) return widenIntegers(leftType, rightType);
			if (isNumeric(leftType) && isNumeric(rightType)) return promoteNumeric(leftType, rightType);
			if (isEnumOperand(leftType) || isEnumOperand(rightType)) return float64Type();
			return inferredType();
		},
		"*" | "/" | "%" | "**" => {
			if (isIntegerType(leftType) && isIntegerType(rightType)) return widenIntegers(leftType, rightType);
			if (isNumeric(leftType) && isNumeric(rightType)) return promoteNumeric(leftType, rightType);
			return float64Type();
		},
		"&" | "|" | "^" | "<<" | ">>" | ">>>" => {
			const bitwise = inferBitwiseOp(leftType, rightType);
			return op == ">>>" ? unsignedOfWidth(bitwise) : bitwise;
		},
		"=" | "+=" | "-=" | "*=" | "/=" | "%=" | "**=" | "&&=" | "||=" | "??="
			| "&=" | "|=" | "^=" | "<<=" | ">>=" | ">>>=" => voidType(),
		"??" => {
			if (leftType != null && leftType.kind == TypeKind.Null) return rightType;
			if (isMaybeType(leftType) && leftType.typeReturn != null) {
				const joined = joinBranchTypes([leftType.typeReturn, rightType]);
				return isUnresolvedType(joined) ? leftType.typeReturn : joined;
			}
			if (leftType != null && leftType.kind == TypeKind.Union) {
				const ptrMember = unwrapRefNullUnion(leftType);
				if (ptrMember != null) {
					const joined = joinBranchTypes([ptrMember, rightType]);
					return isUnresolvedType(joined) ? leftType : joined;
				}
			}
			return leftType;
		},
		_ => inferredType(),
	};
}

function unsignedOfWidth(t: Type): Type {
	return match (t.kind) {
		TypeKind.Int8 => createPrimitive(TypeKind.Uint8),
		TypeKind.Int16 => createPrimitive(TypeKind.Uint16),
		TypeKind.Int32 => createPrimitive(TypeKind.Uint32),
		TypeKind.Int64 => createPrimitive(TypeKind.Uint64),
		_ => t,
	};
}

function inferBitwiseOp(leftType: Type, rightType: Type): Type {
	if (isIntegerType(leftType) && isIntegerType(rightType)) return widenIntegers(leftType, rightType);
	if (isIntegerType(leftType)) return leftType;
	return int32Type();
}

export function inferUnaryOp(op: string, operandType: Type): Type {
	return match (op) {
		"!" => booleanType(),
		"-" | "+" => {
			// Reference parity: -int32 → int32, +int32 → int32
			if (isIntegerType(operandType)) return operandType;
			if (isFloatType(operandType)) return operandType;
			if (operandType != null && operandType.kind == TypeKind.BigInt) return operandType;
			return numberType();
		},
		"~" => {
			// Reference parity: ~int32 → int32
			if (isIntegerType(operandType)) return operandType;
			if (operandType != null && operandType.kind == TypeKind.BigInt) return operandType;
			return int32Type();
		},
		"typeof" => typeofResultType(),
		"void" => voidType(),
		_ => inferredType(),
	};
}

// Wrap an expression in HiddenStdConv to a target type. Used for implicit numeric casts.
export function wrapInConv(expr: Node, targetType: Type): Node {
	const convTok = createToken(TokenKind.Ident, "", expr.location.line);
	const convNode = createNode(NodeKind.HiddenStdConv, { convExpr: expr, convType: targetType }, convTok);
	convNode.nodeType = targetType;
	convNode.flags = convNode.flags.incl(NodeFlag.Sem);
	return convNode;
}


// Synthesize T → Maybe<T> coercion at the checker layer. Used by both fitNode
// (var-decl/return/assign/object-field) and checkCallExpr (call args). Mirrors
// optionalCoercion.ms / nullableLower.ms's transform-layer wrap; kept separate
// per checker/transform layering. Two cases:
//   - null literal: retype as the Maybe wrapper so codegen emits `{0}` zero-init.
//     Wrapping null into `{value: null, present: true}` would be wrong.
//   - non-null:    `{ value: expr, present: true }` ObjectLiteral typed as wrapper.
//     Direct struct construction (Nim parity), no runtime helper.
// Caller is responsible for the gating check (`isMaybeType(formal) && !isMaybeType(exprType)`).
// Wrap a string arg passed to a cstring param in a HiddenStdConv so the FFI
// boundary conversion (msStringToCString on C; none on JS, cstring ≡ string)
// is inserted — mirrors an explicit `as cstring` cast, for implicit call args.
export function refuseDanglingCString(ctx: CheckerContext, expr: Node, callArgs: Node[] | null): void {
	const source = stringBehindAssertions(expr);
	if (!outlastsItsCString(ctx, source, callArgs)) reportDanglingCString(ctx, expr, source);
}

function outlastsItsCString(ctx: CheckerContext, source: Node, callArgs: Node[] | null): boolean {
	if (source.kind == NodeKind.ConditionalExpr) {
		const arms = source.data as ConditionalExprData;
		return outlastsItsCString(ctx, stringBehindAssertions(arms.ternaryConsequent), callArgs)
			&& outlastsItsCString(ctx, stringBehindAssertions(arms.ternaryAlternate), callArgs);
	}
	return outlivesItsCString(source) || (callArgs != null && livesThroughCall(ctx, source, callArgs));
}

function stringBehindAssertions(expr: Node): Node {
	let at = expr;
	while (at.kind == NodeKind.TypeAssertion) {
		const inner = (at.data as TypeAssertionData).asExpr;
		if (inner.nodeType == null || !isStringLike(withoutNullMember(inner.nodeType))) return at;
		at = inner;
	}
	return at;
}

function livesThroughCall(ctx: CheckerContext, expr: Node, callArgs: Node[]): boolean {
	match (expr.kind) {
		NodeKind.CallExpr | NodeKind.NewExpr | NodeKind.MemberExpr | NodeKind.ArrayAccess => { return true; },
		NodeKind.BinaryExpr => { return (expr.data as BinaryExprData).operator == "+"; },
		NodeKind.Identifier => { return unchangedDuringCall(ctx, expr.resolvedSym, callArgs); },
		_ => { return false; },
	};
}

function unchangedDuringCall(ctx: CheckerContext, sym: Symbol | null, callArgs: Node[]): boolean {
	if (sym == null) return false;
	if (!isFrameValue(sym)) return true;
	if (sym.symbolKind != SymbolKind.Parameter && !hasFlag(sym, SymbolFlag.Mutable)) return true;
	const body = ctx.currentFunction != null ? ctx.currentFunction.declNode : null;
	if (body == null) return false;
	if (sym.symbolKind == SymbolKind.Parameter) return !assignsName(body, sym.name);
	if (!contains(body, sym.declNode)) return false;
	return !assignsInNestedFunction(body, sym.name, true) && !callArgs.some((a: Node): boolean => assignsName(a, sym.name));
}

function assignsInNestedFunction(n: Node, name: string, isRoot: boolean): boolean {
	if (!isRoot && isFunctionLike(n)) return assignsName(n, name);
	let found = false;
	forEachChild(n, (c: Node): void => { if (!found && assignsInNestedFunction(c, name, false)) found = true; });
	return found;
}

function contains(n: Node, target: Node | null): boolean {
	if (target == null) return false;
	if (n === target) return true;
	let found = false;
	forEachChild(n, (c: Node): void => { if (!found && contains(c, target)) found = true; });
	return found;
}

function outlivesItsCString(expr: Node): boolean {
	if (expr.kind == NodeKind.StringLiteral) return true;
	if (expr.nodeType != null && expr.nodeType.kind == TypeKind.StringLiteral) return true;
	if (expr.kind != NodeKind.Identifier) return false;
	const init = constBindingInitializer(expr.resolvedSym);
	return init != null && outlivesItsCString(init);
}

function assignsName(n: Node, name: string): boolean {
	const target: Node | null = n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator) ? (n.data as BinaryExprData).left
		: n.kind == NodeKind.UpdateExpr ? (n.data as UpdateExprData).updateArg : null;
	if (target != null && target.kind == NodeKind.Identifier && (target.data as IdentifierData).name == name) return true;
	let found = false;
	forEachChild(n, (c: Node): void => { if (!found && assignsName(c, name)) found = true; });
	return found;
}

function reportDanglingCString(ctx: CheckerContext, expr: Node, source: Node): void {
	const what = source.kind == NodeKind.Identifier ? "'" + (source.data as IdentifierData).name + "'" : "this expression";
	addError(ctx, "cannot take a cstring from " + what + ": a cstring keeps no string alive, so it can only be taken from a string literal, a const bound to one, or a call argument, which the call keeps alive unless it is a parameter the function assigns, or a local that a nested function or the call's own arguments assign; this string can be freed or replaced while the cstring is in use. Copy it into a const first, or write 'as cstring' to take the address on your own responsibility",
		expr.location.line, expr.location.column);
}

export function synthCStringConv(expr: Node, cstr: Type): Node {
	const tok = createToken(TokenKind.Ident, "", expr.location.line);
	const conv = createNode(NodeKind.HiddenStdConv, { convExpr: expr, convType: cstr }, tok);
	conv.nodeType = cstr;
	conv.flags = conv.flags.incl(NodeFlag.Sem);
	return conv;
}

// The read under a method value whose method has type parameters of its own, before it is instantiated.
function genericMethodRead(expr: Node): Node | null {
	if (expr.kind != NodeKind.HiddenStdConv && expr.kind != NodeKind.MemberExpr) return null;
	const read = expr.kind == NodeKind.HiddenStdConv ? (expr.data as HiddenStdConvData).convExpr : expr;
	if (read.kind != NodeKind.MemberExpr || read.resolvedSym == null || read.resolvedSym.instantiatedFrom != null) return null;
	const method = methodDeclOfRead(read);
	return method != null && isGenericFn(method.methodFlags) ? read : null;
}

function methodDeclOfRead(read: Node): MethodDeclData | null {
	let decl = read.resolvedSym.declNode;
	while (decl != null && decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
	return decl != null && decl.kind == NodeKind.MethodDecl ? decl.data as MethodDeclData : null;
}

// What the read's receiver and the slot it flows into bind: the class parameters from the object, the
// method's own from the slot's parameter and return types.
function methodReadBindings(read: Node, slot: Type | null): UnifyBindings {
	const fn = read.resolvedSym.symbolType!;
	const raw = createUnifyBindings();
	const offset = fn.typeNames.length > 0 && fn.typeNames[0] == "this" ? 1 : 0;
	const object = (read.data as MemberExprData).object.nodeType;
	if (offset == 1 && object != null && hasGenericParams(fn.typeChildren[0])) unifyType(fn.typeChildren[0], peelTransparentInstance(object), raw);
	if (slot != null) {
		for (let i = offset; i < fn.typeChildren.length && i - offset < slot.typeChildren.length; i += 1) unifyType(fn.typeChildren[i], slot.typeChildren[i - offset], raw);
		unifyType(fn.typeReturn, slot.typeReturn, raw);
	}
	const bound = createUnifyBindings();
	for (let i = 0; i < raw.names.length; i += 1) {
		if (!hasGenericParams(raw.types[i])) bindParam(bound, raw.params[i], raw.types[i]);
	}
	return bound;
}

function unboundMethodParam(read: Node, bound: UnifyBindings): string {
	for (const name of extractGenericNames(methodDeclOfRead(read)!.methodFlags)) {
		if (bound.names.indexOf(name) < 0) return name;
	}
	return "";
}

// A generic method read off an instance with no destination to give its type parameters has nothing to
// instantiate with; a generic function or static method read so is refused by refuseGenericRoutineBinding.
export function refuseUninstantiatedGenericValue(ctx: CheckerContext, expr: Node): void {
	if (expr.kind == NodeKind.ArrayLiteral) {
		for (const element of (expr.data as ArrayLiteralData).elements) refuseUninstantiatedGenericValue(ctx, element);
		return;
	}
	const read = genericMethodRead(expr);
	if (read == null) return;
	const names = read.resolvedSym.symbolType != null ? read.resolvedSym.symbolType!.typeNames : [];
	if (names.length == 0 || names[0] != "this") return;
	const missing = unboundMethodParam(read, methodReadBindings(read, null));
	if (missing != "") addError(ctx, "cannot instantiate: '" + missing + "' — annotate the destination type", expr.location.line, expr.location.column);
}

function instantiateGenericMethodValue(ctx: CheckerContext, expr: Node, formal: Type): boolean {
	const read = genericMethodRead(expr);
	if (read == null) return false;
	const target = skipModifier(formal) ?? formal;
	if (target.kind != TypeKind.Function || hasGenericParams(target)) return false;
	const sym = read.resolvedSym;
	const bound = methodReadBindings(read, target);
	const missing = unboundMethodParam(read, bound);
	if (missing != "") {
		addError(ctx, "cannot instantiate: '" + missing + "' — the destination type does not bind it", expr.location.line, expr.location.column);
		return false;
	}
	const inst = callInstantiateGeneric(sym!, bound.params, bound.types, ctx, expr.location);
	if (inst == null || inst.symbolType == null) return false;
	const fn = sym.symbolType!.typeNames.length > 0 && sym.symbolType!.typeNames[0] == "this" ? stripReceiverParam(inst.symbolType) : inst.symbolType;
	read.resolvedSym = inst;
	read.nodeType = fn;
	if (expr.kind == NodeKind.MemberExpr) return true;
	const conv = expr.data as HiddenStdConvData;
	conv.convType = closureStorageType(fn);
	expr.nodeType = conv.convType;
	return true;
}

// A generic function or static method read as a value, by name or through its class or namespace: it has no
// concrete type until a function-typed slot instantiates it.
export function genericRoutineRead(expr: Node): Symbol | null {
	if (expr.kind != NodeKind.Identifier && expr.kind != NodeKind.MemberExpr) return null;
	const sym = expr.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.Function || sym.symbolType == null || expr.nodeType == null || !hasGenericParams(expr.nodeType)) return null;
	const names = sym.symbolType.typeNames;
	if (names != null && names.length > 0 && names[0] == "this") return null;
	return isGenericFn(routineFlags(sym.declNode)) ? sym : null;
}

export function openGenericRoutine(expr: Node): Node | null {
	if (expr.kind == NodeKind.ConditionalExpr) {
		const d = expr.data as ConditionalExprData;
		const consequent = openGenericRoutine(d.ternaryConsequent);
		return consequent != null ? consequent : openGenericRoutine(d.ternaryAlternate);
	}
	return genericRoutineRead(expr) != null ? expr : null;
}

export function refuseGenericRoutineBinding(ctx: CheckerContext, value: Node, slotToType: string): boolean {
	const expr = openGenericRoutine(value);
	if (expr == null) return false;
	const text = expr.kind == NodeKind.Identifier ? (expr.data as IdentifierData).name
		: (expr.data as MemberExprData).object.kind == NodeKind.Identifier ? ((expr.data as MemberExprData).object.data as IdentifierData).name + "." + (expr.data as MemberExprData).property
		: (expr.data as MemberExprData).property;
	addError(ctx, `'${text}' is generic, so as a value it has no concrete type until its type parameters are known: give ${slotToType} a function type with them written out (its signature is '${sgTypeToString(expr.nodeType)}'), or call '${text}' inside an arrow`,
		expr.location.line, expr.location.column);
	return true;
}

export function instantiateGenericFnValue(ctx: CheckerContext, expr: Node, formal: Type): boolean {
	if (expr.kind == NodeKind.HiddenStdConv || (expr.kind == NodeKind.MemberExpr && genericMethodRead(expr) != null)) return instantiateGenericMethodValue(ctx, expr, formal);
	const sym = genericRoutineRead(expr);
	if (sym == null) return false;
	const target = skipModifier(formal) ?? formal;
	const fnType = sym.symbolType;
	if (target.kind != TypeKind.Function || hasGenericParams(target) || fnType.kind != TypeKind.Function) return false;
	const raw = createUnifyBindings();
	for (let i = 0; i < fnType.typeChildren.length && i < target.typeChildren.length; i += 1) unifyType(fnType.typeChildren[i], target.typeChildren[i], raw);
	unifyType(fnType.typeReturn, target.typeReturn, raw);
	const params: Type[] = [];
	const types: Type[] = [];
	for (let bi = 0; bi < raw.params.length; bi += 1) {
		if (hasGenericParams(raw.types[bi])) continue;
		params.push(raw.params[bi]);
		types.push(raw.types[bi]);
	}
	if (params.length == 0) return false;
	const inst = callInstantiateGeneric(sym, params, types, ctx, expr.location);
	if (inst == null || inst.symbolType == null) return false;
	expr.resolvedSym = inst;
	expr.nodeType = inst.symbolType;
	return true;
}

export function pickOverloadAsValue(ctx: CheckerContext, node: Node, name: string, cands: Symbol[], expectedType: Type | null): Symbol | null {
	const at = node.location;
	const slot = functionSlotOf(expectedType);
	if (slot == null) {
		addError(ctx, `'${name}' is overloaded, so using it as a value needs a function type to pick one: give the slot a type, as in 'const g: ${sgTypeToString(cands[0].symbolType)} = ${name}'`, at.line, at.column);
		return null;
	}
	let best: Symbol | null = null;
	let bestFit: OverloadValueFit | null = null;
	let tie: Symbol | null = null;
	for (const cand of cands) {
		ensureShaped(cand, ctx);
		const fit = overloadValueFit(slot, cand.symbolType);
		if (fit == null) continue;
		const order = bestFit == null ? 1 : cmpOverloadValueFits(fit, bestFit);
		if (order > 0) { best = cand; bestFit = fit; tie = null; }
		else if (order == 0) tie = cand;
	}
	const shown = sgTypeToString(slot);
	if (best == null) {
		addError(ctx, `no overload of '${name}' fits '${shown}'`, at.line, at.column);
		return null;
	}
	if (tie != null) {
		addError(ctx, `'${name}' is ambiguous here: both '${sgTypeToString(best.symbolType)}' and '${sgTypeToString(tie.symbolType)}' fit '${shown}'; wrap the call you mean in an arrow`, at.line, at.column);
		return null;
	}
	if (hasFlag(best, SymbolFlag.OverloadSig)) {
		addError(ctx, `'${name}' is declared by overload signatures, whose implementation takes other parameter types, so it cannot be used as a value: wrap the call in an arrow of type '${shown}'`, at.line, at.column);
		return null;
	}
	markUsedIn(ctx, best);
	return best;
}

interface OverloadValueFit {
	exactArity: boolean;
	relation: TypeRelation;
}

function cmpOverloadValueFits(a: OverloadValueFit, b: OverloadValueFit): int32 {
	if (a.exactArity != b.exactArity) return a.exactArity ? 1 : -1;
	return (a.relation as int32) - (b.relation as int32);
}

function overloadValueFit(slot: Type, cand: Type | null): OverloadValueFit | null {
	if (cand == null || cand.kind != TypeKind.Function) return null;
	let target = slot;
	if (hasGenericParams(slot)) {
		const b = createUnifyBindings();
		unifyType(slot, cand, b);
		target = substituteBound(slot, b);
	}
	const source = hasGenericParams(cand) && !hasGenericParams(target) ? inferredFromSlot(cand, target) : cand;
	if (source == null) return null;
	const adapted = arityAdapts(source, target);
	if (!adapted && !isAssignable(source, target)) return null;
	const relation = typeRelation(target, source);
	return { exactArity: !adapted, relation: source != cand && relation > TypeRelation.Generic ? TypeRelation.Generic : relation };
}

function inferredFromSlot(cand: Type, target: Type): Type | null {
	const b = createUnifyBindings();
	for (let i = 0; i < cand.typeChildren.length && i < target.typeChildren.length; i += 1) unifyType(cand.typeChildren[i], target.typeChildren[i], b);
	unifyType(cand.typeReturn, target.typeReturn, b);
	const inferred = substituteBound(cand, b);
	return hasGenericParams(inferred) ? null : inferred;
}

// Direct function → closure auto-wrap: a named function (CcDefault) flowing into a
// closure-typed slot (CcClosure) is a hidden conversion; the transform entry
// materializes it as the `{fn, env}` closure pair.
export function synthClosureThunk(expr: Node, formal: Type, exprType: Type, ctx: CheckerContext | null = null): Node {
	if (arityAdapts(exprType, formal)) return arityAdapterConv(ctx, expr, formal, exprType);
	if (formal.kind != TypeKind.Function || exprType.kind != TypeKind.Function
		|| formal.callConv != CallingConvention.CcClosure
		|| exprType.callConv == CallingConvention.CcClosure
		|| !isAssignable(exprType, formal)) {
		return null as unknown as Node;
	}
	return hiddenFnConv(expr, formal);
}

function arityAdapterConv(ctx: CheckerContext | null, expr: Node, formal: Type, exprType: Type): Node {
	if (ctx == null) {
		throw new Error(`internal: a function value adapted to a slot of another arity at ${expr.location.line}:${expr.location.column} reached a fit without a checker context`);
	}
	const slotParams = runtimeParams(formal);
	const sourceParams = runtimeParams(exprType);
	const takesRest = sourceParams.length > 0 && isVarargs(sourceParams[sourceParams.length - 1]);
	const sourceCount = takesRest ? sourceParams.length - 1 : sourceParams.length;
	const slotTuple = fixedTupleRest(formal);
	const params: Symbol[] = [];
	const args: Node[] = [];
	for (let i = 0; i < slotParams.length; i += 1) {
		if (slotTuple != null && i == slotParams.length - 1) {
			const packed = newSym(ctx, SymbolKind.Parameter, "a" + String(i), slotTuple);
			params.push(packed);
			for (let e = 0; e < slotTuple.typeChildren.length && args.length < sourceCount; e += 1) args.push(tupleElementRead(packed, e, expr.location));
			continue;
		}
		const sym = newSym(ctx, SymbolKind.Parameter, "a" + String(i), slotParams[i]);
		params.push(sym);
		if (i < sourceCount || takesRest) args.push(boundParamRead(sym, expr.location));
	}
	const byDeclaration = expr.resolvedSym != null && expr.resolvedSym.symbolKind == SymbolKind.Function;
	const leftOut = byDeclaration ? [] as string[] : defaultedParamsLeftOut(exprType, slotParams.length, sourceCount);
	const call = createNodeAt(NodeKind.CallExpr, { callee: cloneNodeKeepSem(expr), arguments: args } as NodeData, expr.location);
	const mark = ctx.errors.length;
	callCheckExpr(ctx, call, null);
	(call.data as CallExprData).callee = expr;
	const filled = (call.data as CallExprData).arguments.length;
	if (leftOut.length > 0) {
		ctx.errors.shrink(mark);
		addError(ctx, "this function value fills a slot of " + String(slotParams.length) + " parameter(s) and leaves out " + leftOut.join(", ")
			+ (leftOut.length > 1 ? ", which have defaults" : ", which has a default") + ": a function value's default is not filled through a slot with fewer parameters; " + wrapAdvice(expr, exprType, slotParams.length), expr.location.line, expr.location.column);
	} else if (filled < sourceCount) {
		ctx.errors.shrink(mark);
		addError(ctx, "parameter '" + runtimeParamName(exprType, filled) + "' of this function value has no value in a slot of " + String(slotParams.length)
			+ " parameter(s): a default does not travel with this function value, so only an optional parameter can be left out", expr.location.line, expr.location.column);
	}
	const conv = hiddenFnConv(call, formal);
	conv.paramSyms = params;
	return conv;
}

// The function value an arity adapter wraps, which is what the author wrote: a re-check or a macro reads
// the adapter as this value, because the thunk's call is the checker's, not the source's.
export function adaptedValueOf(n: Node): Node | null {
	if (n.kind != NodeKind.HiddenStdConv || n.paramSyms == null) return null;
	const inner = (n.data as HiddenStdConvData).convExpr;
	return inner != null && inner.kind == NodeKind.CallExpr ? (inner.data as CallExprData).callee : null;
}

// A value's defaulted parameters a shorter slot leaves out, quoted: the adapter refuses them (NIM-REF CK-38).
function defaultedParamsLeftOut(source: Type, from: int32, to: int32): string[] {
	const names: string[] = [];
	const routine = source.defaultsFrom;
	if (routine == null) return names;
	const defaults = routine.defaultParams;
	for (let i = from; i < to && i < defaults.length; i += 1) {
		const def = defaults[i];
		if (def != null && def.kind != NodeKind.NullLiteral) names.push("'" + runtimeParamName(source, i) + "'");
	}
	return names;
}

function wrapAdvice(expr: Node, source: Type, count: int32): string {
	if (expr.kind != NodeKind.Identifier) return "pass a function of the slot's parameters that calls it";
	const params: string[] = [];
	for (let i = 0; i < count; i += 1) params.push(runtimeParamName(source, i));
	const list = params.join(", ");
	const name = (expr.data as IdentifierData).name;
	return `write '(${list}) => ${name}(${list})' so the call fills it`;
}

function runtimeParamName(fn: Type, index: int32): string {
	let ri = 0;
	for (let i = 0; i < fn.typeChildren.length; i += 1) {
		const param = fn.typeChildren[i];
		if (param != null && param.kind == TypeKind.Void) continue;
		if (ri == index) return i < fn.typeNames.length ? fn.typeNames[i] : String(index);
		ri += 1;
	}
	return String(index);
}

function boundParamRead(sym: Symbol, loc: SourceLocation): Node {
	const id = createNodeAt(NodeKind.Identifier, { name: sym.name } as IdentifierData, loc);
	id.resolvedSym = sym;
	id.nodeType = sym.symbolType;
	id.flags = id.flags.incl(NodeFlag.Sem).incl(NodeFlag.BoundSym);
	return id;
}

function tupleElementRead(tuple: Symbol, index: int32, loc: SourceLocation): Node {
	const at = createNodeAt(NodeKind.NumberLiteral,
		{ value: index, isFloat: false, intVal: index as int64, outOfRangeText: "", isBitPattern: false }, loc);
	return createNodeAt(NodeKind.ArrayAccess, { array: boundParamRead(tuple, loc), index: at }, loc);
}

function hiddenFnConv(expr: Node, formal: Type): Node {
	const wrapTok = createToken(TokenKind.Ident, "", expr.location.line);
	const wrapped = createNode(NodeKind.HiddenStdConv, { convExpr: expr, convType: formal } as NodeData, wrapTok);
	wrapped.nodeType = formal;
	wrapped.flags = wrapped.flags.incl(NodeFlag.Sem);
	return wrapped;
}

export function synthMaybeWrap(expr: Node, formal: Type, exprType: Type, ctx: CheckerContext | null = null): Node {
	if (expr.kind == NodeKind.NullLiteral || (exprType.kind == TypeKind.Null && isNullAssertion(expr))) {
		expr.nodeType = formal;
		return expr;
	}
	let payload = expr;
	if (exprType.kind != TypeKind.Null && formal.typeReturn != null) {
		const thunk = synthClosureThunk(expr, formal.typeReturn, exprType, ctx);
		if (thunk != null as unknown as Node) payload = thunk;
		const payloadUnion = instantiatedUnionBehind(formal.typeReturn);
		if (payloadUnion.kind == TypeKind.Union && (exprType.kind != TypeKind.Union || isLiteralSet(exprType)) && isTagCarriedUnion(payloadUnion)) {
			const injected = widenVariantToUnion(payload, formal.typeReturn, exprType, ctx);
			if (injected != null as unknown as Node) payload = injected;
			else if (ctx != null) {
				const numeric = fitNumericIntoUnion(ctx, payload, exprType, formal.typeReturn);
				if (numeric != null) payload = numeric;
			}
		}
		const upcast = tryStructUpcast(payload, formal.typeReturn, exprType);
		if (upcast != null as unknown as Node) payload = upcast;
	}
	const wrapTok = createToken(TokenKind.Ident, "", expr.location.line);
	const wrapped = createNode(NodeKind.HiddenStdConv, { convExpr: payload, convType: formal } as NodeData, wrapTok);
	wrapped.nodeType = formal;
	wrapped.flags = wrapped.flags.incl(NodeFlag.Sem);
	return wrapped;
}

// ===== Bitwise Operator Validation =====
// Reference parity: bitwise ops only have integer overloads. No float/double variants.
// Enums are integer-backed → allowed (Standard reference parity: enums can use bitwise ops).
// number (float64) → warning + implicit int32 cast (TypeScript ergonomics).

export function isBitwiseBinaryOp(op: string): boolean {
	return op == "&" || op == "|" || op == "^" || op == "<<" || op == ">>" || op == ">>>";
}

export function isBitwiseCompoundOp(op: string): boolean {
	const base = compoundBase(op);
	return base != op && isBitwiseBinaryOp(base);
}

export function isBitwiseAllowed(t: Type | null): boolean {
	if (t == null) return false;
	if (bitSetElemType(t) != null) return true;
	return isIntegerType(t) || t.kind == TypeKind.Enum || t.kind == TypeKind.BigInt;
}


function reportOrdinalEnumMix(ctx: CheckerContext, op: string, leftType: Type, rightType: Type, node: Node): boolean {
	if (op != "|" && op != "&" && op != "^") return false;
	if (leftType == null || rightType == null) return false;
	if (leftType.kind != TypeKind.Enum || rightType.kind != TypeKind.Enum) return false;
	if (!isOrdinalEnum(leftType) && !isOrdinalEnum(rightType)) return false;
	if (sameNominal(leftType, rightType)) return false;
	addError(ctx, "bitwise operator '" + op + "' on '" + typeDisplayName(leftType) + "' and '" + typeDisplayName(rightType) + "' mixes different enum sets", node.location.line, node.location.column);
	return true;
}

// A BitSet combines only with its own element enum or an identical BitSet;
// anything else is a silently wrong mask, so it is rejected here rather than
// falling through to the integer rule.
function reportBitSetMismatch(ctx: CheckerContext, op: string, leftType: Type, rightType: Type, node: Node): boolean {
	const leftElem = bitSetElemType(leftType);
	const rightElem = bitSetElemType(rightType);
	if (leftElem == null && rightElem == null) return reportOrdinalEnumMix(ctx, op, leftType, rightType, node);
	const sizedElem = leftElem != null ? leftElem : rightElem;
	if (sizedElem != null && sizedElem.typeNames.length > BITSET_MAX_MEMBERS) {
		addError(ctx, "BitSet holds at most " + BITSET_MAX_MEMBERS.toString() + " members; enum '" + sizedElem.typeName + "' has " + sizedElem.typeNames.length.toString(), node.location.line, node.location.column);
		return true;
	}
	const leftEnum = leftElem != null ? leftElem : (leftType != null && leftType.kind == TypeKind.Enum ? leftType : null);
	const rightEnum = rightElem != null ? rightElem : (rightType != null && rightType.kind == TypeKind.Enum ? rightType : null);
	if (leftEnum != null && rightEnum != null && sameNominal(leftEnum, rightEnum)) return false;
	addError(ctx, "bitwise operator '" + op + "' on '" + typeDisplayName(leftType) + "' and '" + typeDisplayName(rightType) + "' mixes different enum sets", node.location.line, node.location.column);
	return true;
}

// TS parity: bigint never coerces to or from another numeric type, so a mixed
// arithmetic/bitwise operand pair is a compile error rather than a conversion.
// Returns true when the caller must abandon the node as an error.
export function rejectBigIntMix(ctx: CheckerContext, op: string, leftType: Type | null, rightType: Type | null, node: Node): boolean {
	const leftBig = leftType != null && leftType.kind == TypeKind.BigInt;
	const rightBig = rightType != null && rightType.kind == TypeKind.BigInt;
	if (!leftBig && !rightBig) return false;
	if (compoundBase(op) == ">>>") {
		addError(ctx, "operator '" + op + "' is not allowed on bigint — use '" + op.slice(1, op.length) + "'", node.location.line, node.location.column);
		return true;
	}
	if (leftBig == rightBig) return false;
	const isArith = op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "**"
		|| op == "+=" || op == "-=" || op == "*=" || op == "/=" || op == "%=" || op == "**=";
	if (!isArith && !isBitwiseBinaryOp(op) && !isBitwiseCompoundOp(op)) return false;
	const other = leftBig ? rightType : leftType;
	if ((op == "+" || op == "+=") && other != null && isStringLike(other)) return false;
	const otherName = other != null ? typeDisplayName(other) : "unknown";
	addError(ctx, "cannot mix bigint and '" + otherName + "' in '" + op + "' — convert explicitly with BigInt(x) or Number(b)", node.location.line, node.location.column);
	return true;
}

export function rejectCharArith(ctx: CheckerContext, op: string, leftType: Type | null, rightType: Type | null, node: Node): boolean {
	if (leftType == null || rightType == null || binaryOperandClass(compoundBase(op)) != "arith") return false;
	const leftChar = leftType.kind == TypeKind.Char;
	const rightChar = rightType.kind == TypeKind.Char;
	if ((!leftChar && !rightChar) || !isNumeric(leftType) || !isNumeric(rightType)) return false;
	const target = leftChar && rightChar ? "int32" : typeDisplayName(leftChar ? rightType : leftType);
	addError(ctx, "operator '" + op + "' cannot be applied to '" + typeDisplayName(leftType) + "' and '" + typeDisplayName(rightType)
		+ "': a char is not a number — convert it with an explicit 'as " + target + "'", node.location.line, node.location.column);
	return true;
}

export function rejectCharUnary(ctx: CheckerContext, op: string, t: Type | null, node: Node): boolean {
	if (t == null || t.kind != TypeKind.Char || (op != "-" && op != "+")) return false;
	if (ctx.extensionRegistry != null && resolveOperatorCall(ctx.table, ctx.extensionRegistry, op, [t]) != null) return false;
	addError(ctx, "unary '" + op + "' cannot be applied to 'char': a char is not a number — convert it with an explicit 'as int32'",
		node.location.line, node.location.column);
	return true;
}

export function textlessValue(t: Type | null): string {
	if (t == null) return "";
	if (t.kind == TypeKind.Void) return "a 'void' value has no text — a void call produces no value; call it on its own line";
	return "";
}

function mixesNumericOperands(op: string): boolean {
	return op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "**"
		|| op == "+=" || op == "-=" || op == "*=" || op == "/=" || op == "%=" || op == "**="
		|| op == "<" || op == ">" || op == "<=" || op == ">=" || op == "==" || op == "!=" || op == "===" || op == "!==";
}

function isFloatOperand(t: Type | null): boolean {
	return t != null && (isFloatType(t) || t.kind == TypeKind.Number);
}

export function rejectLossyIntFloatMix(ctx: CheckerContext, op: string, left: Node, right: Node, leftType: Type | null, rightType: Type | null): boolean {
	if (!mixesNumericOperands(op)) return false;
	const intLeft = isIntegerType(leftType) && isFloatOperand(rightType);
	const intRight = isIntegerType(rightType) && isFloatOperand(leftType);
	if (!intLeft && !intRight) return false;
	const intSide = intLeft ? left : right;
	const intType = (intLeft ? leftType : rightType) as Type;
	const floatType = (intLeft ? rightType : leftType) as Type;
	const target = floatType.kind == TypeKind.Number ? numberType() : float64Type();
	if (!numericConvRefuses(intType, target) || isFittingNumericConstant(intSide, target)) return false;
	addError(ctx, "operator '" + op + "' would convert the " + typeDisplayName(intType) + " operand to " + typeDisplayName(target)
		+ " implicitly, which " + numericRefusalReason(intType, target) + " — write an explicit 'as " + typeDisplayName(target) + "' on it",
		intSide.location.line, intSide.location.column);
	return true;
}

export function checkBitwiseOperands(ctx: CheckerContext, op: string, leftType: Type, rightType: Type, node: Node): void {
	if (reportBitSetMismatch(ctx, op, leftType, rightType, node)) return;
	const leftInt = leftType != null && isBitwiseAllowed(leftType);
	const rightInt = rightType != null && isBitwiseAllowed(rightType);
	const leftNum = leftType != null && leftType.kind == TypeKind.Number;
	const rightNum = rightType != null && rightType.kind == TypeKind.Number;
	// number → warn (TypeScript users), allow with implicit int32 cast.
	// Combined into a single emit so `n1 | n2` (both number) doesn't fire twice
	// — the message refers to the operator, not which operand is numeric.
	if (leftNum || rightNum) {
		addWarning(ctx, "bitwise operator '" + op + "' on 'number' implicitly casts to int32; prefer explicit integer type", node.location.line, node.location.column);
	}
	// Reject non-integer, non-number, non-enum types (string, boolean, etc.)
	const operands = node.data as BinaryExprData;
	if (!leftInt && !leftNum) {
		const name = leftType != null ? typeDisplayName(leftType) : "unknown";
		addError(ctx, "bitwise operator '" + op + "' requires integer type, got '" + name + "'", operands.left.location.line, operands.left.location.column);
	}
	if (!rightInt && !rightNum) {
		const name = rightType != null ? typeDisplayName(rightType) : "unknown";
		addError(ctx, "bitwise operator '" + op + "' requires integer type, got '" + name + "'", operands.right.location.line, operands.right.location.column);
	}
	// Reference parity: both operands must be the same integer size (skip if either is number/enum)
	if (leftInt && rightInt && isIntegerType(leftType) && isIntegerType(rightType) && leftType.kind != rightType.kind) {
		addError(ctx, "bitwise operator '" + op + "' requires same integer size, got '" + typeDisplayName(leftType) + "' and '" + typeDisplayName(rightType) + "'", node.location.line, node.location.column);
	}
}

function operandShape(t: Type | null): Type | null {
	if (t == null) return null;
	let s = skipModifier(t);
	for (let depth = 0; depth < PEEL_MAX_DEPTH; depth += 1) {
		const body = distinctBody(s);
		if (body != null) {
			s = skipModifier(body);
			continue;
		}
		if (s.kind == TypeKind.GenericInstance) {
			const base = s.typeReturn != null ? s.typeReturn : s.typeExtra;
			if (base == null) return s;
			s = skipModifier(base);
			continue;
		}
		return s;
	}
	return s;
}

function relationalOrdered(t: Type): boolean {
	return isNumeric(t) || isStringLike(t) || t.kind == TypeKind.Enum || t.kind == TypeKind.EnumLiteral
		|| t.kind == TypeKind.Boolean || t.kind == TypeKind.BooleanLiteral || t.kind == TypeKind.BigInt
		|| t.kind == TypeKind.Ptr;
}

function tupleFieldsOrdered(a: Type, b: Type): boolean {
	if (a.kind != TypeKind.Tuple || b.kind != TypeKind.Tuple || a.typeChildren.length != b.typeChildren.length) return false;
	for (let i = 0; i < a.typeChildren.length; i += 1) {
		const x = operandShape(a.typeChildren[i]);
		const y = operandShape(b.typeChildren[i]);
		if (x == null || y == null || !relationalOperandsOk(x, y)) return false;
	}
	return true;
}

function relationalOperandsOk(a: Type, b: Type): boolean {
	if (a.kind == TypeKind.Tuple || b.kind == TypeKind.Tuple) return tupleFieldsOrdered(a, b);
	if (!relationalOrdered(a) || !relationalOrdered(b)) return false;
	if (isStringLike(a) != isStringLike(b)) return false;
	if ((a.kind == TypeKind.Ptr) != (b.kind == TypeKind.Ptr)) return false;
	if (a.kind == TypeKind.Boolean || a.kind == TypeKind.BooleanLiteral || b.kind == TypeKind.Boolean || b.kind == TypeKind.BooleanLiteral) {
		return (a.kind == TypeKind.Boolean || a.kind == TypeKind.BooleanLiteral) && (b.kind == TypeKind.Boolean || b.kind == TypeKind.BooleanLiteral);
	}
	return true;
}

export function relationalOperandsFail(ctx: CheckerContext, op: string, leftType: Type, rightType: Type): boolean {
	if (op != "<" && op != ">" && op != "<=" && op != ">=") return false;
	if (leftType == null || rightType == null) return false;
	const a = operandShape(leftType);
	const b = operandShape(rightType);
	if (a == null || b == null) return false;
	const holdsResult = isResult(leftType) || isResult(rightType);
	if (!holdsResult && (relationalSkip(a) || relationalSkip(b))) return false;
	if (!holdsResult && relationalOperandsOk(a, b)) return false;
	return ctx.extensionRegistry == null
		|| resolveOperatorCall(ctx.table, ctx.extensionRegistry, op, [leftType, rightType]) == null;
}

function holdsNullMember(t: Type): boolean {
	const s = skipModifier(t);
	if (s.kind != TypeKind.Union || s.typeChildren == null) return false;
	for (const m of s.typeChildren) {
		if (m != null && m.kind == TypeKind.Null) return true;
	}
	return false;
}

export function checkRelationalOperands(ctx: CheckerContext, op: string, leftType: Type, rightType: Type, node: Node): void {
	if (!relationalOperandsFail(ctx, op, leftType, rightType)) return;
	const nullable = holdsNullMember(leftType) ? leftType : (holdsNullMember(rightType) ? rightType : null);
	if (nullable != null) {
		addError(ctx, "operand of '" + op + "' is possibly null (" + typeDisplayName(nullable) + ") — unwrap with '!', '??', or a null check first", node.location.line, node.location.column);
		return;
	}
	addError(ctx, "operator '" + op + "' cannot be applied to types '" + typeDisplayName(leftType)
		+ "' and '" + typeDisplayName(rightType) + "' — declare `function `" + op + "`(a: "
		+ typeDisplayName(leftType) + ", b: " + typeDisplayName(rightType) + "): boolean`",
		node.location.line, node.location.column);
}

export function refuseMixedSignedOperands(ctx: CheckerContext, op: string, leftType: Type | null, rightType: Type | null, node: Node): void {
	if (leftType == null || rightType == null) return;
	if (!isIntegerType(leftType) || !isIntegerType(rightType)) return;
	if (isUnsignedIntegerType(leftType) == isUnsignedIntegerType(rightType)) return;
	if (!refusesIntConv(leftType, rightType) || !refusesIntConv(rightType, leftType)) return;
	const what = binaryOperandClass(op) == "arith" ? "cannot be applied to" : "cannot compare";
	addError(ctx, "operator '" + op + "' " + what + " '" + typeDisplayName(leftType) + "' and '" + typeDisplayName(rightType)
		+ "': neither type holds every value of the other — convert one side with `as`", node.location.line, node.location.column);
}

function binaryOperandClass(op: string): string {
	if (op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "**") return "arith";
	if (op == "==" || op == "!=" || op == "===" || op == "!==") return "eq";
	return "";
}

function binaryOperandSkip(t: Type): boolean {
	if (t == null) return true;
	const s = skipModifier(t);
	if (hasGenericParams(s) || isUnknownType(s) || isUnresolvedType(s) || isMaybeType(s)) return true;
	const k = s.kind;
	return k == TypeKind.Error || k == TypeKind.Null
		|| k == TypeKind.GenericParam || k == TypeKind.GenericInstance
		|| k == TypeKind.TypeReference || k == TypeKind.Inferred || k == TypeKind.None
		|| k == TypeKind.Varargs || k == TypeKind.Alias || k == TypeKind.Conditional || k == TypeKind.IndexedAccess || k == TypeKind.KeyOf || k == TypeKind.Mapped || k == TypeKind.Intersection
		|| k == TypeKind.Result || k == TypeKind.BigInt;
}

function relationalSkip(t: Type): boolean {
	return t.kind != TypeKind.Result && t.kind != TypeKind.BigInt && binaryOperandSkip(t);
}

function eqComparableOperand(orig: Type, shaped: Type): Type | null {
	if (isMaybeType(orig) && orig.typeReturn != null) {
		if (hasGenericParams(orig.typeReturn)) return null;
		const payload = operandShape(orig.typeReturn);
		return payload == null || binaryOperandSkip(payload) ? null : orig.typeReturn;
	}
	if (shaped.kind == TypeKind.BigInt) return orig;
	if (shaped.kind == TypeKind.Union && !hasGenericParams(orig)) return orig;
	return null;
}

function holdsBigInt(t: Type | null): boolean {
	const s = operandShape(t);
	if (s == null || s.kind != TypeKind.Union || s.typeChildren == null) return s != null && s.kind == TypeKind.BigInt;
	for (const m of s.typeChildren) {
		if (m != null && holdsBigInt(m)) return true;
	}
	return false;
}

function bigIntEqualityHint(a: Type | null, b: Type | null): string {
	if (holdsBigInt(a) == holdsBigInt(b)) return "";
	return " — convert one side first: `b == BigInt(x)` or `Number(b) == x`";
}

function charStringEqualityHint(a: Type | null, b: Type | null): string {
	const sa = a == null ? null : operandShape(a);
	const sb = b == null ? null : operandShape(b);
	if (sa == null || sb == null) return "";
	const charAgainstText = (sa.kind == TypeKind.Char && isStringLike(sb)) || (sb.kind == TypeKind.Char && isStringLike(sa));
	return charAgainstText ? " — a char is a byte, not a one-character string: compare with its code, `c == \"a\".code`" : "";
}

function binaryPointerish(k: TypeKind): boolean {
	return k == TypeKind.Ref || k == TypeKind.Ptr || k == TypeKind.Cursor
		|| k == TypeKind.Borrow || k == TypeKind.Function || k == TypeKind.Array
		|| k == TypeKind.Span || k == TypeKind.SizedArray || k == TypeKind.CString;
}

function arithOperandsOk(op: string, a: Type, b: Type): boolean {
	if (isNumeric(a) && isNumeric(b)) return true;
	if (a.kind == TypeKind.Char || b.kind == TypeKind.Char) return true;
	if (op == "+" && (isStringLike(a) || isStringLike(b))) return true;
	if (a.kind == TypeKind.Ptr || b.kind == TypeKind.Ptr) return true;
	if (a.kind == TypeKind.Enum || b.kind == TypeKind.Enum) return true;
	return false;
}

function sameSetElement(a: Type, b: Type): boolean {
	const ea = bitSetElemType(a);
	const eb = bitSetElemType(b);
	return ea != null && eb != null && sameType(ea, eb);
}

function sameStructOperand(ao: Type, a: Type, bo: Type, b: Type): boolean {
	const ia = skipModifier(ao);
	const ib = skipModifier(bo);
	if (ia.kind == TypeKind.GenericInstance && ib.kind == TypeKind.GenericInstance) return isAssignable(ia, ib) || isAssignable(ib, ia);
	return isAssignable(a, b) || isAssignable(b, a);
}

function equalityOperandsOk(ao: Type, bo: Type): boolean {
	const a = operandShape(ao);
	const b = operandShape(bo);
	if (a == null || b == null) return false;
	if (a.kind == TypeKind.Union && b.kind == TypeKind.Union) {
		for (const ma of a.typeChildren) {
			if (ma == null) continue;
			for (const mb of b.typeChildren) {
				if (mb != null && equalityOperandsOk(ma, mb)) return true;
			}
		}
		return false;
	}
	if (a.kind == TypeKind.Union || b.kind == TypeKind.Union) {
		const u = a.kind == TypeKind.Union ? a : b;
		const other = a.kind == TypeKind.Union ? bo : ao;
		if (u.typeChildren == null) return false;
		for (const m of u.typeChildren) {
			if (m != null && m.kind != TypeKind.Null && equalityOperandsOk(m, other)) return true;
		}
		return false;
	}
	if (a.kind == TypeKind.Set || b.kind == TypeKind.Set) return sameSetElement(a, b);
	if (a.kind == TypeKind.BigInt || b.kind == TypeKind.BigInt) return a.kind == b.kind || a.kind == TypeKind.Void || b.kind == TypeKind.Void;
	if (isNumeric(widenNumberLiteralType(a)) && isNumeric(widenNumberLiteralType(b))) return true;
	if (a.kind == TypeKind.StringLiteral && b.kind == TypeKind.StringLiteral) return a.typeName == b.typeName;
	if (isStringLike(a) && isStringLike(b)) return true;
	if (a.kind == TypeKind.Char || b.kind == TypeKind.Char) {
		const other = a.kind == TypeKind.Char ? b : a;
		return other.kind == TypeKind.Char || isNumeric(widenNumberLiteralType(other));
	}
	if (a.kind == TypeKind.Boolean && b.kind == TypeKind.Boolean) return true;
	if (a.kind == TypeKind.BooleanLiteral || b.kind == TypeKind.BooleanLiteral) return true;
	const aEnum = a.kind == TypeKind.Enum || a.kind == TypeKind.EnumLiteral;
	const bEnum = b.kind == TypeKind.Enum || b.kind == TypeKind.EnumLiteral;
	if (aEnum && bEnum) {
		const ea = a.kind == TypeKind.EnumLiteral ? a.typeReturn : a;
		const eb = b.kind == TypeKind.EnumLiteral ? b.typeReturn : b;
		return ea != null && eb != null && sameNominal(ea, eb);
	}
	if (aEnum || bEnum) return (aEnum ? b : a).kind == TypeKind.Void;
	if (a.kind == TypeKind.Void || b.kind == TypeKind.Void) return true;
	if (a.kind == TypeKind.Tuple && b.kind == TypeKind.Tuple) return true;
	if (a.kind == TypeKind.Struct && b.kind == TypeKind.Struct) return sameStructOperand(ao, a, bo, b);
	if (a.kind == TypeKind.SizedArray || b.kind == TypeKind.SizedArray) return sameType(a, b);
	if (binaryPointerish(a.kind) && binaryPointerish(b.kind)) return true;
	return false;
}

export function isPayloadCarrier(t: Type | null): boolean {
	if (t == null) return false;
	if (isResult(t)) return true;
	const s = operandShape(t);
	if (s == null) return false;
	if (isMaybeType(s)) return isPayloadCarrier(s.typeReturn);
	if (s.kind == TypeKind.Struct) return true;
	if (s.kind != TypeKind.Union || isStringLike(s) || s.typeChildren == null) return false;
	let sawMember = false;
	for (const m of s.typeChildren) {
		if (m == null || m.kind == TypeKind.Null) continue;
		sawMember = true;
		if (!isPayloadCarrier(m)) return false;
	}
	return sawMember;
}

export function narrowsToMember(src: Type, target: Type): boolean {
	if (src.kind != TypeKind.Union && !isMaybeType(src)) return false;
	if (isMaybeType(src)) return src.typeReturn != null && isAssignable(src.typeReturn, target);
	if (src.typeChildren == null) return false;
	for (const m of src.typeChildren) {
		if (m == null || m.kind == TypeKind.Null) continue;
		if (isAssignable(m, target)) return true;
	}
	return false;
}

function isTextlessScalar(t: Type): boolean {
	const k = t.kind;
	return isNumeric(t) || k == TypeKind.Boolean || k == TypeKind.BooleanLiteral || k == TypeKind.Char || k == TypeKind.BigInt;
}

export function scalarConversionRefusal(src: Type, target: Type): string {
	const reason = scalarConversionReason(src, target);
	return reason == "" ? "" : "cannot convert " + typeDisplayName(src) + " to " + typeDisplayName(target) + " — " + reason;
}

export function scalarConversionReason(src: Type, target: Type): string {
	const toBoolean = target.kind == TypeKind.Boolean || target.kind == TypeKind.BooleanLiteral;
	if (isStringLike(src) && isTextlessScalar(target) && target.kind != TypeKind.BigInt) {
		if (toBoolean) return "a string is not a boolean; compare it instead (s != \"\")";
		return "a string is not a number; read a character code with s.charCodeAt(i), a byte with s.byteAt(i), or parse the text";
	}
	if (isTextlessScalar(src) && isStringLike(target)) return "format it with String(x) or x.toString()";
	if ((src.kind == TypeKind.Boolean || src.kind == TypeKind.BooleanLiteral) && isNumeric(target)) return "a boolean is not a number; pick one with a conditional (b ? 1 : 0)";
	if (isNumeric(widenNumberLiteralType(src)) && toBoolean) return "a number is not a boolean; compare it instead (x != 0)";
	return pointerScalarReason(skipModifier(widenNumberLiteralType(src))!, skipModifier(target)!);
}

function pointerScalarReason(src: Type, target: Type): string {
	const fromBool = src.kind == TypeKind.Boolean || src.kind == TypeKind.BooleanLiteral;
	if (target.kind == TypeKind.Ptr && (isFloatType(src) || fromBool)) {
		return "only an integer holds an address; convert the value to int64 or uint64 first if it is one";
	}
	if (target.kind == TypeKind.Ptr && isIntegerType(src) && src.kind != TypeKind.Int64 && src.kind != TypeKind.Uint64) {
		return "an address does not fit in " + typeDisplayName(src) + "; widen an integer that holds one first (`x as uint64 as "
			+ typeDisplayName(target) + "`), or pass a `let` variable to a `ref` parameter to give its address";
	}
	if (src.kind != TypeKind.Ptr) return "";
	if (isFloatType(target) || target.kind == TypeKind.Boolean || target.kind == TypeKind.BooleanLiteral) {
		return "a pointer is not a number; read its address with `as int64` or `as uint64`";
	}
	if (isIntegerType(target) && target.kind != TypeKind.Int64 && target.kind != TypeKind.Uint64) {
		return "an address does not fit in " + typeDisplayName(target) + "; read it with `as int64` or `as uint64`";
	}
	return "";
}

export function isScalarPrimitive(t: Type | null): boolean {
	if (t == null) return false;
	const k = t.kind;
	return isNumeric(t) || k == TypeKind.Boolean || k == TypeKind.BooleanLiteral
		|| k == TypeKind.Char || k == TypeKind.String || k == TypeKind.StringLiteral
		|| k == TypeKind.Enum || k == TypeKind.EnumLiteral || k == TypeKind.BigInt
		|| k == TypeKind.CString;
}

export function compoundBase(op: string): string {
	if (op.length < 2 || !op.endsWith("=") || op == "==" || op == "!=" || op == "<=" || op == ">="
		|| op == "===" || op == "!==") return op;
	return op.slice(0, op.length - 1);
}

function handleAgainstValue(a: Type, b: Type): boolean {
	return isAtomicRef(a) != isAtomicRef(b);
}

export function binaryOperandsFail(ctx: CheckerContext, op: string, leftType: Type, rightType: Type): boolean {
	const bop = compoundBase(op);
	const cls = binaryOperandClass(bop);
	if (cls == "") return false;
	if (leftType == null || rightType == null) return false;
	const a = operandShape(leftType);
	const b = operandShape(rightType);
	if (a == null || b == null) return false;
	const sa = binaryOperandSkip(a);
	const sb = binaryOperandSkip(b);
	if (!sa && !sb && handleAgainstValue(a, b)) {
		return ctx.extensionRegistry == null
			|| resolveOperatorCall(ctx.table, ctx.extensionRegistry, bop, [leftType, rightType]) == null;
	}
	if (sa || sb) {
		if (cls != "eq") return false;
		const ea = sa ? eqComparableOperand(leftType, a) : leftType;
		const eb = sb ? eqComparableOperand(rightType, b) : rightType;
		if (ea == null || eb == null) return false;
		if (equalityOperandsOk(ea, eb)) return false;
		return ctx.extensionRegistry == null
			|| resolveOperatorCall(ctx.table, ctx.extensionRegistry, bop, [leftType, rightType]) == null;
	}
	const ownArith = cls == "arith" && (ownDistinct(leftType) || ownDistinct(rightType)) && !isStringLike(a) && !isStringLike(b);
	const ok = cls == "arith" ? !ownArith && arithOperandsOk(bop, a, b) : equalityOperandsOk(leftType, rightType);
	if (ok) return false;
	return ctx.extensionRegistry == null
		|| resolveOperatorCall(ctx.table, ctx.extensionRegistry, bop, [leftType, rightType]) == null;
}

export function isFunctionShaped(t: Type | null): boolean {
	if (t == null) return false;
	const s = operandShape(t);
	return s != null && s.kind == TypeKind.Function;
}

function numericLikeOperand(s: Type): boolean {
	return isNumeric(s) || s.kind == TypeKind.Enum || s.kind == TypeKind.EnumLiteral || s.kind == TypeKind.Char;
}

export function unaryArithFails(ctx: CheckerContext, op: string, t: Type | null): boolean {
	if (t == null) return false;
	const s = operandShape(t);
	if (s == null || binaryOperandSkip(s) || (numericLikeOperand(s) && !ownDistinct(t))) return false;
	return ctx.extensionRegistry == null || resolveOperatorCall(ctx.table, ctx.extensionRegistry, op, [t]) == null;
}

export function arrayIndexFails(arrType: Type | null, index: Node): boolean {
	if (arrType == null || index == null as unknown as Node || index.nodeType == null) return false;
	const k = arrType.kind;
	if (k != TypeKind.Array && k != TypeKind.SizedArray && k != TypeKind.Span && !isStringLike(arrType)) return false;
	if (index.kind == NodeKind.BinaryExpr) {
		const rop = (index.data as BinaryExprData).operator;
		if (rop == ".." || rop == "...") return false;
	}
	const s = operandShape(index.nodeType);
	return s != null && !binaryOperandSkip(s) && !numericLikeOperand(s);
}

export function refuseFunctionTruthiness(ctx: CheckerContext, expr: Node): void {
	if (expr == null as unknown as Node || !isFunctionShaped(expr.nodeType) || valueOfInPlace(ctx, expr)) return;
	addError(ctx, "a function is always truthy — call it to test its result", expr.location.line, expr.location.column);
}

export function checkSwitchCase(ctx: CheckerContext, disc: Node, test: Node): void {
	recordComparedLiteral(ctx, test, disc);
	if (disc.nodeType == null || test.nodeType == null) return;
	if (acceptsKindTest(ctx, disc, test, test)) return;
	if (refusesStoredKindTest(ctx, disc, test, test)) return;
	const testType = comparedOperandType(test);
	if (!binaryOperandsFail(ctx, "===", disc.nodeType, testType)) return;
	if (valueOfInPlace(ctx, disc) && disc.nodeType != null && !binaryOperandsFail(ctx, "===", disc.nodeType, testType)) return;
	addError(ctx, "case of type '" + typeDisplayName(testType) + "' is not comparable to the switch value of type '"
		+ typeDisplayName(disc.nodeType!) + "'" + typeofComparisonHint(disc.nodeType, testType) + bigIntEqualityHint(disc.nodeType, testType),
		test.location.line, test.location.column);
}

function comparedOperandType(operand: Node): Type {
	const t = operand.nodeType!;
	if (operand.kind != NodeKind.StringLiteral || t.kind != TypeKind.String) return t;
	return createStringLiteral((operand.data as StringLiteralData).value);
}

export function typeofComparisonHint(a: Type | null, b: Type | null): string {
	if (!isTypeofResultType(a) && !isTypeofResultType(b)) return "";
	return " — typeof yields only these eight names; to test an exact kind, compare 'typeof x' in place with a primitive name such as \"uint64\"";
}

export function stringLiteralValues(t: Type | null, out: string[]): void {
	const v = skipModifier(t);
	if (v == null) return;
	const inner = peelTransparentInstance(v);
	if (inner.kind == TypeKind.StringLiteral) {
		if (!out.includes(inner.typeName)) out.push(inner.typeName);
	} else if (inner.kind == TypeKind.Union && inner.typeChildren != null) {
		for (const m of inner.typeChildren) stringLiteralValues(m, out);
	} else if (isMaybeType(inner)) {
		stringLiteralValues(inner.typeReturn, out);
	}
}

export function recordLiteralContext(ctx: CheckerContext, lit: Node, t: Type | null): void {
	if (ctx.symRecords == null || t == null || lit.kind != NodeKind.StringLiteral) return;
	sgRecordSym(ctx, lit.location.line, lit.location.column, lit.location.column + 1, null, t, SymbolKind.Temp, "", "", false);
}

// A literal compared with `other` (`===`, `case`) is completed from the type of `other`;
// `typeof x` completes with the kinds `x` holds before the eight tags.
function recordComparedLiteral(ctx: CheckerContext, lit: Node, other: Node): void {
	if (ctx.symRecords == null || lit.kind != NodeKind.StringLiteral || other.nodeType == null) return;
	if (!isTypeofExpr(other)) { recordLiteralContext(ctx, lit, other.nodeType); return; }
	const operand = (other.data as UnaryExprData).operand;
	const names: string[] = operand.nodeType != null ? heldKindNames(operand.nodeType!) : [];
	stringLiteralValues(other.nodeType, names);
	const members: Type[] = [];
	for (const n of names) members.push(createStringLiteral(n));
	recordLiteralContext(ctx, lit, createUnionInOrder(members));
}

export function recordOverloadArgContexts(ctx: CheckerContext, args: Node[], candidates: Type[]): void {
	if (ctx.symRecords == null) return;
	for (let i = 0; i < args.length; i += 1) {
		if (args[i].kind != NodeKind.StringLiteral) continue;
		const values: string[] = [];
		for (const c of candidates) {
			if (c == null || c.kind != TypeKind.Function || c.typeChildren == null || i >= c.typeChildren.length) continue;
			stringLiteralValues(c.typeChildren[i], values);
		}
		const members: Type[] = [];
		for (const v of values) members.push(createStringLiteral(v));
		if (members.length > 0) recordLiteralContext(ctx, args[i], createUnionInOrder(members));
	}
}

export function isTypeofExpr(n: Node | null): boolean {
	return n != null && n.kind == NodeKind.UnaryExpr && (n.data as UnaryExprData).unaryOp == "typeof";
}

export function primitiveNameLiteral(n: Node | null): string {
	if (n == null || n.kind != NodeKind.StringLiteral) return "";
	const name = (n.data as StringLiteralData).value;
	return isPrimitiveKindName(name) ? name : "";
}

export function isKindTestOperand(typeofSide: Node, nameSide: Node): boolean {
	return isTypeofExpr(typeofSide) && primitiveNameLiteral(nameSide) != "";
}

function acceptsKindTest(ctx: CheckerContext, typeofSide: Node, nameSide: Node, at: Node): boolean {
	if (!isKindTestOperand(typeofSide, nameSide)) return false;
	const operand = (typeofSide.data as UnaryExprData).operand;
	if (operand.nodeType != null && holdsNoExactKind(operand.nodeType!)) {
		addError(ctx, `typeof of a '${typeDisplayName(operand.nodeType!)}' value carries no exact kind to compare with '${primitiveNameLiteral(nameSide)}'; narrow it to a concrete type or a union of them first`, at.location.line, at.location.column);
	}
	return true;
}

function refusesStoredKindTest(ctx: CheckerContext, tagSide: Node, nameSide: Node, at: Node): boolean {
	const name = primitiveNameLiteral(nameSide);
	if (name == "" || isTypeofExpr(tagSide) || !isTypeofResultType(tagSide.nodeType)) return false;
	addError(ctx, `'${name}' names an exact kind, which only 'typeof x' written in the comparison can test; a stored typeof result holds one of the eight TS tags, so compare it with one of them or write 'typeof x === "${name}"'`, at.location.line, at.location.column);
	return true;
}

export function kindArmHandled(ctx: CheckerContext, disc: Node, arm: Node): boolean {
	if (primitiveNameLiteral(arm) == "") return false;
	if (isTypeofExpr(disc)) return acceptsKindTest(ctx, disc, arm, arm);
	return refusesStoredKindTest(ctx, disc, arm, arm);
}

export function refuseDisjointStrings(ctx: CheckerContext, op: string, left: Node, right: Node, node: Node): boolean {
	if (binaryOperandClass(op) != "eq" || left.nodeType == null || right.nodeType == null) return false;
	recordComparedLiteral(ctx, right, left);
	recordComparedLiteral(ctx, left, right);
	if (acceptsKindTest(ctx, left, right, node) || acceptsKindTest(ctx, right, left, node)) return false;
	if (refusesStoredKindTest(ctx, left, right, node) || refusesStoredKindTest(ctx, right, left, node)) return true;
	const a = comparedOperandType(left);
	const b = comparedOperandType(right);
	const sa = operandShape(a);
	const sb = operandShape(b);
	if (sa == null || sb == null || !isStringLike(sa) || !isStringLike(sb) || equalityOperandsOk(a, b)) return false;
	addError(ctx, "This comparison appears to be unintentional because the types '" + typeDisplayName(a) + "' and '"
		+ typeDisplayName(b) + "' have no overlap" + typeofComparisonHint(a, b), node.location.line, node.location.column);
	return true;
}

export function checkBinaryOperands(ctx: CheckerContext, op: string, leftType: Type, rightType: Type, node: Node): boolean {
	if (!binaryOperandsFail(ctx, op, leftType, rightType)) return false;
	const eqClass = binaryOperandClass(op) == "eq";
	const bigIntHint = eqClass ? bigIntEqualityHint(leftType, rightType) + charStringEqualityHint(leftType, rightType) : "";
	if (bigIntHint != "") {
		addError(ctx, "This comparison appears to be unintentional because the types '" + typeDisplayName(leftType) + "' and '"
			+ typeDisplayName(rightType) + "' have no overlap" + bigIntHint, node.location.line, node.location.column);
		return true;
	}
	addError(ctx, "operator '" + op + "' cannot be applied to types '" + typeDisplayName(leftType)
		+ "' and '" + typeDisplayName(rightType) + "' — declare `function `" + op + "`(a: "
		+ typeDisplayName(leftType) + ", b: " + typeDisplayName(rightType) + ")`"
		+ (isAtomicRef(operandShape(leftType)) || isAtomicRef(operandShape(rightType)) ? "; an Arc<T> or Locked<T> is a shared handle, not its value: read the Arc payload with `a[]`" : ""),
		node.location.line, node.location.column);
	return true;
}

// ===== Integer Literal Coercion =====
// Reference parity: standard reference's integer literal and range handling. When a number literal appears
// where an integer type is expected and fits in range, coerce it automatically.

export function isNodeIntLit(node: Node): boolean {
	if (node.kind != NodeKind.NumberLiteral) return false;
	const d = node.data as NumberLiteralData;
	if (d.isFloat) return false;  // 0.0, 1e5 etc. — developer wrote float syntax
	return d.value % 1 == 0;
}

// INT64_MIN is the one int64 that is its own negation.
function isInt64Min(v: int64): boolean {
	return v < 0 && int64Bits(0 - (v as uint64)) == v;
}

export function integerLiteralText(d: NumberLiteralData): string {
	const magnitudePast2p63 = d.intVal < 0 && d.value > 0;
	return magnitudePast2p63 ? uint64ToDecimal(d.intVal as uint64) : int64ToDecimal(d.intVal);
}

function int64LiteralFits(d: NumberLiteralData, negated: boolean): boolean {
	const negatesToMin = negated && isInt64Min(d.intVal);
	if (d.value < 0) return !negatesToMin;
	const magnitudeReached2p63 = d.intVal < 0;
	return !magnitudeReached2p63 || negatesToMin;
}

// Nim splits this in two. A BIT-PATTERN literal may fill the whole UNSIGNED
// width of its target and still be legal — `0x80` as int8 is -128, deliberately
// (lexer.nim:494-509). A DECIMAL literal is held to the target's SIGNED range
// (lexer.nim:536-548). `negated` is the unary minus the caller folded in: a
// parsed token is a magnitude, because the lexer never eats the sign, while a
// literal built by compile-time evaluation or a macro carries its sign in `value`.
export function literalFitsInType(node: Node, target: Type, negated: boolean): boolean {
	let t = target;
	while ((t.kind == TypeKind.Sink || t.kind == TypeKind.Lent) && t.typeReturn != null) t = t.typeReturn;
	if (!isNodeIntLit(node)) return false;
	const d = node.data as NumberLiteralData;
	const mag = d.value;
	if (d.isBitPattern) {
		return match (t.kind) {
			TypeKind.Int8   => mag <= 255,
			TypeKind.Int16  => mag <= 65535,
			TypeKind.Int32  => mag <= 4294967295,
			TypeKind.Int64  => true,
			TypeKind.Uint8  => mag <= 255,
			TypeKind.Uint16 => mag <= 65535,
			TypeKind.Uint32 => mag <= 4294967295,
			TypeKind.Uint64 => true,
			_ => false,
		};
	}
	const v = negated ? 0 - mag : mag;
	return match (t.kind) {
		TypeKind.Int8   => v >= -128 && v <= 127,
		TypeKind.Int16  => v >= -32768 && v <= 32767,
		TypeKind.Int32  => v >= -2147483648 && v <= 2147483647,
		TypeKind.Int64  => int64LiteralFits(d, negated),
		TypeKind.Uint8  => v >= 0 && v <= 255,
		TypeKind.Uint16 => v >= 0 && v <= 65535,
		TypeKind.Uint32 => v >= 0 && v <= 4294967295,
		TypeKind.Uint64 => v >= 0,
		_ => false,
	};
}

export function wideOperandLiteralSlot(operand: Node): Type | null {
	if (!isNodeIntLit(operand) || literalFitsInType(operand, createPrimitive(TypeKind.Int64), false)) return null;
	const wide = createPrimitive(TypeKind.Uint64);
	return literalFitsInType(operand, wide, false) ? wide : null;
}

export function intLiteralExactInFloat(lit: Node, target: Type): boolean {
	return intExactInMantissa(constIntMagnitude(lit), mantissaBitsOf(target));
}

export function literalAdoptsFloat32(lit: Node): boolean {
	if (lit.kind != NodeKind.NumberLiteral) return false;
	return (lit.data as NumberLiteralData).isFloat || (isNodeIntLit(lit) && intLiteralExactInFloat(lit, createPrimitive(TypeKind.Float32)));
}

// CK-135 at a join (ternary, match, array elements, try/catch value): a literal
// arm takes the numeric type every other arm shares, by the rule a literal
// operand follows beside a typed operand.
export function adoptLiteralArms(ctx: CheckerContext, arms: Node[]): void {
	let shared: Type | null = null;
	let literals = 0;
	for (const arm of arms) {
		if (arm == null) continue;
		if (arm.kind == NodeKind.NumberLiteral) { literals += 1; continue; }
		const t = arm.nodeType;
		if (t == null || !isNumeric(t)) return;
		if (shared == null) shared = t;
		else if (!sameType(shared, t)) return;
	}
	if (shared == null || literals == 0) return;
	for (const arm of arms) {
		if (arm != null && arm.kind == NodeKind.NumberLiteral) adoptLiteralTo(ctx, arm, shared);
	}
}

export function adoptLiteralTo(ctx: CheckerContext, lit: Node, t: Type): void {
	if (lit.kind != NodeKind.NumberLiteral) return;
	if (isIntegerType(t) && isNodeIntLit(lit) && literalFitsInType(lit, t, false)) {
		lit.nodeType = t;
	} else if (t.kind == TypeKind.Float32 && literalAdoptsFloat32(lit)) {
		reportFloat32LiteralRange(ctx, lit);
		lit.nodeType = t;
	}
}

export function constantAdoptsFloat32(expr: Node): Node {
	const none = null as unknown as Node;
	if (expr.kind == NodeKind.NumberLiteral || !isUntypedConstant(expr, 0)) return none;
	const folded = foldedNumber(expr);
	if (folded == null || !literalAdoptsFloat32(folded)) return none;
	folded.nodeType = createPrimitive(TypeKind.Float32);
	return folded;
}

export function compoundOperandRefuses(op: string, target: Type | null, operand: Type | null): boolean {
	if (target == null || operand == null || !isNumeric(target) || !isNumeric(operand)) return false;
	if (op == "<<=" || op == ">>=" || op == ">>>=" || op == "&&=" || op == "||=" || op == "??=" || op == "=" || compoundBase(op) == op) return false;
	return numericConvRefuses(operand, target);
}

export function reportCompoundOperand(ctx: CheckerContext, op: string, target: Node, operand: Node, from: Type, to: Type): void {
	const inferred = inferredFromInteger(target);
	if (inferred == "") {
		reportNumericConvConstAware(ctx, operand, from, to, " in '" + op + "'");
		return;
	}
	addError(ctx, "implicit " + typeDisplayName(from) + " → " + typeDisplayName(to) + " conversion in '" + op + "' " + numericRefusalReason(from, to)
		+ " — '" + inferred + "' is " + typeDisplayName(to) + ", inferred from its integer initializer; declare it '" + inferred + ": " + typeDisplayName(from)
		+ "', or write an explicit 'as " + typeDisplayName(to) + "'", operand.location.line, operand.location.column);
}

function inferredFromInteger(target: Node): string {
	if (target.kind != NodeKind.Identifier || target.resolvedSym == null || target.resolvedSym.declNode == null) return "";
	const decl = target.resolvedSym.declNode;
	if (decl.kind != NodeKind.VariableDecl) return "";
	const vd = decl.data as VariableDeclData;
	if (vd.declType != "" || vd.initializer == null || !isUntypedIntegerConstant(vd.initializer, 0)) return "";
	return target.resolvedSym.name;
}

export function isFittingIntLiteral(expr: Node, target: Type): boolean {
	if (isNodeIntLit(expr)) return literalFitsInType(expr, target, false);
	if (expr.kind == NodeKind.UnaryExpr) {
		const u = expr.data as UnaryExprData;
		if (u.unaryOp == "-" && isNodeIntLit(u.operand)) return literalFitsInType(u.operand, target, true);
	}
	if (!isUntypedIntegerConstant(expr, 0)) return false;
	const folded = constantLiteralOf(expr, 0);
	if (folded == null || !isNodeIntLit(folded)) return false;
	const value = (folded.data as NumberLiteralData).intVal;
	if (value < 0 && folded.nodeType != null && isUnsignedIntegerType(folded.nodeType)) return false;
	return foldedIntFits(value, target);
}

function isFoldedIntegerConstant(expr: Node): boolean {
	if (isNodeIntLit(expr)) return false;
	if (expr.kind == NodeKind.UnaryExpr && isNodeIntLit((expr.data as UnaryExprData).operand)) return false;
	return isUntypedIntegerConstant(expr, 0);
}

export function untypedIntegerLiteralType(ctx: CheckerContext, node: Node, negated: boolean): Type {
	const wide = createPrimitive(TypeKind.Int64);
	if (literalFitsInType(node, int32Type(), negated)) return int32Type();
	if (literalFitsInType(node, wide, negated)) return wide;
	const d = node.data as NumberLiteralData;
	if (d.outOfRangeText == "") {
		const text = uint64ToDecimal(d.intVal as uint64);
		addError(ctx, negated
			? "number out of range: '-" + text + "' is below the int64 minimum -9223372036854775808"
			: "number out of range: '" + text + "' — an integer literal without a declared type is at most int64; declare the type that holds it (e.g. 'const x: uint64 = " + text + "')",
			node.location.line, node.location.column);
	}
	return wide;
}

export function exactConstantType(ctx: CheckerContext, expr: Node, t: Type | null): Type | null {
	if (t == null || !isIntegerType(t) || !isFoldedIntegerConstant(expr)) return t;
	const exact = exactUntypedInteger(expr, 0);
	if (exact == null) {
		if (overflowsInt64Here(expr)) addError(ctx, "over- or underflow: this constant expression does not fit int64", expr.location.line, expr.location.column);
		return t;
	}
	if (integerValueFits(integerValueOf(exact), t)) return t;
	return createPrimitive(TypeKind.Int64);
}

function overflowsInt64Here(expr: Node): boolean {
	if (expr.kind != NodeKind.BinaryExpr) return false;
	const d = expr.data as BinaryExprData;
	if (d.operator != "+" && d.operator != "-" && d.operator != "*") return false;
	return exactUntypedInteger(d.left, 0) != null && exactUntypedInteger(d.right, 0) != null;
}

export function fitIntegerConstant(ctx: CheckerContext, expr: Node, exprType: Type | null, formal: Type | null): Node {
	const none = null as unknown as Node;
	if (formal == null || exprType == null) return none;
	const slot = isMaybeType(formal) && formal.typeReturn != null ? formal.typeReturn : formal;
	if (slot.kind == TypeKind.Char) return fitCharConstant(ctx, expr, exprType, slot);
	if (!isIntegerType(exprType) || !isIntegerType(slot) || !isFoldedIntegerConstant(expr)) return none;
	const exact = exactUntypedInteger(expr, 0);
	if (exact == null) return none;
	const value = integerValueOf(exact);
	if (integerValueFits(value, slot)) return typedIntegerLiteral(value, slot, expr.location);
	addError(ctx, "cannot convert " + int64ToDecimal(value) + " to " + typeDisplayName(convertedTo(ctx, expr, slot)), expr.location.line, expr.location.column);
	return wrapInConv(expr, slot);
}

function fitCharConstant(ctx: CheckerContext, expr: Node, exprType: Type, slot: Type): Node {
	const folded = foldedNumber(expr);
	if (folded == null || exprType.kind == TypeKind.Char) return null as unknown as Node;
	const value = (folded.data as NumberLiteralData).intVal;
	if (constHoldsFloat(folded)) {
		addError(ctx, "implicit " + typeDisplayName(exprType) + " → char conversion takes the float " + floatValueText(constFloatValue(folded))
			+ ", and a float never becomes an integer implicitly — write an explicit 'as char'", expr.location.line, expr.location.column);
	} else if (constIsUnsignedHigh(folded)) {
		addError(ctx, "cannot convert " + uint64ToDecimal(value as uint64) + " to char", expr.location.line, expr.location.column);
	} else if (!foldedIntFits(value, slot)) {
		addError(ctx, "cannot convert " + int64ToDecimal(value) + " to char", expr.location.line, expr.location.column);
	} else {
		return null as unknown as Node;
	}
	return wrapInConv(expr, slot);
}

export function constantOperandAs(expr: Node, other: Node, target: Type | null): Node {
	const none = null as unknown as Node;
	if (target == null || !isIntegerType(target) || !isFoldedIntegerConstant(expr) || isUntypedIntegerConstant(other, 0)) return none;
	const exact = exactUntypedInteger(expr, 0);
	if (exact == null || !integerValueFits(integerValueOf(exact), target)) return none;
	return typedIntegerLiteral(integerValueOf(exact), target, expr.location);
}

function foldedIntFits(value: int64, target: Type): boolean {
	if ((target.kind == TypeKind.Sink || target.kind == TypeKind.Lent) && target.typeReturn != null) {
		return foldedIntFits(value, target.typeReturn);
	}
	return match (target.kind) {
		TypeKind.Int8   => value >= -128 && value <= 127,
		TypeKind.Int16  => value >= -32768 && value <= 32767,
		TypeKind.Int32  => value >= -2147483648 && value <= 2147483647,
		TypeKind.Int64  => true,
		TypeKind.Uint8  => value >= 0 && value <= 255,
		TypeKind.Uint16 => value >= 0 && value <= 65535,
		TypeKind.Uint32 => value >= 0 && value <= 4294967295,
		TypeKind.Uint64 => value >= 0,
		TypeKind.Char   => value >= 0 && value <= 255,
		_ => false,
	};
}

export function reportNumericConv(ctx: CheckerContext, expr: Node, from: Type, to: Type, site: string): void {
	addError(ctx, "implicit " + typeDisplayName(from) + " → " + typeDisplayName(to) + " conversion" + site + " "
		+ numericRefusalReason(from, to) + " — write an explicit 'as " + typeDisplayName(to) + "'",
		expr.location.line, expr.location.column);
}

export function reportNumericConvConstAware(ctx: CheckerContext, expr: Node, from: Type, to: Type, site: string): void {
	const what = constantRefusal(expr, from, ownedValueSlot(to));
	if (what == "") {
		reportNumericConv(ctx, expr, from, to, site);
		return;
	}
	addError(ctx, "implicit " + typeDisplayName(from) + " → " + typeDisplayName(to) + " conversion" + site + " " + what,
		expr.location.line, expr.location.column);
}

// The parser decides this on the digits: at the boundary the double in `value`
// cannot separate 2^64-1 from 2^64, and the position the diagnostic needs only
// exists here (parse errors carry line 0).
export function reportLiteralRange(ctx: CheckerContext, node: Node): void {
	const text = (node.data as NumberLiteralData).outOfRangeText;
	if (text != "") {
		addError(ctx, "number out of range: '" + text + "'", node.location.line, node.location.column);
	}
}

// A minus directly in front of a number literal belongs to that literal's range
// rule — Nim folds it onto the token in the lexer (lexer.nim:333). Checked here
// because the operand on its own is a magnitude and cannot tell the legal
// -9223372036854775808 from an int64 overflow.
export function checkNegatedIntLiteral(ctx: CheckerContext, lit: Node, target: Type, shown: Type): void {
	reportLiteralRange(ctx, lit);
	if (!literalFitsInType(lit, target, true)) {
		const mag = (lit.data as NumberLiteralData).value;
		addError(ctx, "cannot convert -" + mag + " to " + typeDisplayName(shown), lit.location.line, lit.location.column);
	}
	lit.nodeType = target;
}

function constIntegerOf(expr: Node): Node {
	const none = null as unknown as Node;
	const folded = constantLiteralOf(expr, 0);
	if (folded == null || !isNodeIntLit(folded)) return none;
	const value = (folded.data as NumberLiteralData).intVal;
	if (value < 0 && folded.nodeType != null && isUnsignedIntegerType(folded.nodeType)) return none;
	return folded;
}

export function reportConstIndexBound(ctx: CheckerContext, arrType: Type, index: Node, node: Node): void {
	if (arrType.kind != TypeKind.SizedArray) return;
	const folded = constIntegerOf(index);
	if (folded == null) return;
	const v = (folded.data as NumberLiteralData).intVal;
	if (v >= 0 && v < (arrType.typeValue as int64)) return;
	const spelled = typeDisplayName(arrType.typeReturn) + "[" + arrType.typeValue + "]";
	addError(ctx, "index " + int64ToDecimal(v) + " out of bounds for '" + spelled + "' (0.." + (arrType.typeValue - 1) + ")", node.location.line, node.location.column);
}

export function tupleIndexType(ctx: CheckerContext, tupleType: Type, d: ArrayAccessData, node: Node): Type {
	const folded = constIntegerOf(d.index);
	if (folded == null) {
		addError(ctx, "a tuple index must be a constant", node.location.line, node.location.column);
		return errorType();
	}
	const idx = (folded.data as NumberLiteralData).intVal;
	const count = tupleType.typeChildren.length;
	if (idx < 0 || idx >= (count as int64)) {
		addError(ctx, "index " + int64ToDecimal(idx) + " out of bounds for a tuple of length " + count, node.location.line, node.location.column);
		return errorType();
	}
	d.index = folded;
	return tupleType.typeChildren[idx as int32];
}

export function convertedTo(ctx: CheckerContext, operand: Node, slot: Type): Type {
	return operand == ctx.conversionOperand && ctx.conversionTarget != null ? ctx.conversionTarget : slot;
}

export function wrapsIntoUnsignedTarget(ctx: CheckerContext, operand: Node): boolean {
	return operand == ctx.conversionOperand && ctx.conversionTarget != null && isUnsignedIntegerType(ctx.conversionTarget);
}

export function reportConstCast(ctx: CheckerContext, expr: Node, target: Type, shown: Type): void {
	if (target.kind == TypeKind.Enum) {
		reportConstEnumCast(ctx, expr, target);
		return;
	}
	if (!isIntegerType(target) && target.kind != TypeKind.Char) return;
	const literal = constantLiteralOf(expr, 0);
	const folded = literal != null ? literal : enumMemberLiteral(expr);
	if (folded == null || folded.kind != NodeKind.NumberLiteral) return;
	if (constHoldsFloat(folded)) {
		const v = constFloatValue(folded);
		if (!floatTruncatesInto(v, target)) addError(ctx, "cannot convert " + floatValueText(v) + " to " + typeDisplayName(shown), expr.location.line, expr.location.column);
		return;
	}
	if (isUnsignedIntegerType(target) || !isNodeIntLit(folded)) return;
	const value = (folded.data as NumberLiteralData).intVal;
	if (value < 0 && folded.nodeType != null && isUnsignedIntegerType(folded.nodeType)) {
		addError(ctx, "cannot convert " + uint64ToDecimal(value as uint64) + " to " + typeDisplayName(shown), expr.location.line, expr.location.column);
		return;
	}
	if (foldedIntFits(value, target)) return;
	addError(ctx, "cannot convert " + int64ToDecimal(value) + " to " + typeDisplayName(shown), expr.location.line, expr.location.column);
}

function reportConstEnumCast(ctx: CheckerContext, expr: Node, target: Type): void {
	if (target.typeNames.length == 0) return;
	const folded = constIntegerOf(expr);
	if (folded == null) return;
	const value = (folded.data as NumberLiteralData).intVal;
	const bounds = enumOrdinalBounds(target);
	if (value >= (bounds[0] as int64) && value <= (bounds[1] as int64)) return;
	addError(ctx, "cannot convert " + int64ToDecimal(value) + " to " + typeDisplayName(target), expr.location.line, expr.location.column);
}

// ===== Runtime Converters =====

function refusedInsideOwnBody(ctx: CheckerContext, routine: Symbol | null, site: Node | null): boolean {
	if (routine == null || routine != ctx.currentFunction) return false;
	if (site != null) {
		addError(ctx, "'" + routine.name + "' does not apply inside its own body — write the conversion explicitly", site.location.line, site.location.column);
	}
	return true;
}

function converterEnd(t: Type): Type {
	let cur = withoutReadonlyView(t);
	let depth = 0;
	while (cur.kind == TypeKind.Alias && cur.typeReturn != null && depth < PEEL_MAX_DEPTH) {
		cur = cur.typeReturn;
		depth = depth + 1;
	}
	return cur;
}

function sameConverterEnd(a: Type, b: Type): boolean {
	const x = converterEnd(a);
	const y = converterEnd(b);
	if (x == y) return true;
	if (x.kind != y.kind) return false;
	if ((x.kind == TypeKind.Ref || x.kind == TypeKind.Ptr) && x.typeReturn != null && y.typeReturn != null) {
		return sameConverterEnd(x.typeReturn, y.typeReturn);
	}
	if (x.sym != null || y.sym != null) return sameDeclaration(x.sym, y.sym);
	return sameType(x, y);
}

function sameDeclaration(a: Symbol | null, b: Symbol | null): boolean {
	if (a == null || b == null) return false;
	return a == b || (a.modulePath != "" && a.modulePath == b.modulePath && a.name == b.name);
}

function converterReaches(produced: Type, target: Type): boolean {
	if (sameConverterEnd(produced, target)) return true;
	if (isMaybeType(target) && target.typeReturn != null) return sameConverterEnd(produced, target.typeReturn);
	const nonNull = nonNullMemberOfNullable(target);
	return nonNull != null && sameConverterEnd(produced, nonNull);
}

function runtimeConverterFor(ctx: CheckerContext, valueType: Type, targetType: Type, site: Node | null): Symbol | null {
	const srcType = literalBase(valueType);
	const matches: Symbol[] = [];
	for (const conv of ctx.runtimeConverters) {
		ensureShaped(conv, ctx);
		const fnType = conv.symbolType;
		if (fnType == null || fnType.kind != TypeKind.Function || fnType.typeChildren.length != 1 || fnType.typeReturn == null) continue;
		if (sameConverterEnd(fnType.typeChildren[0], srcType) && converterReaches(fnType.typeReturn, targetType)) matches.push(conv);
	}
	if (matches.length == 0) return null;
	if (matches.length > 1) {
		if (site != null) {
			addError(ctx, "'" + matches[0].name + "' and '" + matches[1].name + "' both convert '" + typeDisplayName(srcType) + "' to '" + typeDisplayName(targetType)
				+ "' — the compiler never chooses; call one explicitly", site.location.line, site.location.column);
		}
		return null;
	}
	return matches[0];
}

export function convertsWithoutRoutine(srcType: Type, targetType: Type): boolean {
	if (slotTakesValue(srcType, targetType)) return true;
	const src = representation(srcType);
	const target = representation(targetType);
	if (isNumeric(src) && isNumeric(target)) return true;
	return sameType(src, target);
}

function representation(t: Type): Type {
	let cur = converterEnd(t);
	let depth = 0;
	while (depth < PEEL_MAX_DEPTH) {
		const body = distinctBody(cur);
		if (body == null) return cur;
		cur = converterEnd(body);
		depth = depth + 1;
	}
	return cur;
}

export function tryApplyConverter(ctx: CheckerContext, expr: Node, srcType: Type, targetType: Type): Node | null {
	if (ctx.runtimeConverters.length == 0 || hasGenericParams(targetType)) return null;
	const conv = runtimeConverterFor(ctx, srcType, targetType, expr);
	if (conv == null || refusedInsideOwnBody(ctx, conv, expr)) return null;
	const callee = createNodeAt(NodeKind.Identifier, { name: conv.name }, expr.location);
	callee.resolvedSym = conv;
	callee.flags = callee.flags.incl(NodeFlag.BoundSym);
	const call = createNodeAt(NodeKind.CallExpr,
		{ callee: callee, arguments: [expr], isDirectCall: true, resolvedOverloadIdx: -1 }, expr.location);
	call.flags = call.flags.incl(NodeFlag.ProtocolCall);
	callCheckExpr(ctx, call, null);
	if (call.nodeType == null || call.nodeType.kind == TypeKind.Error || isUnresolvedType(call.nodeType)) return null;
	return call;
}

export function propagatedErrorConverter(ctx: CheckerContext, site: Node, srcType: Type, targetType: Type): Symbol | null {
	if (ctx.runtimeConverters.length == 0) return null;
	const conv = runtimeConverterFor(ctx, srcType, targetType, site);
	if (conv == null || refusedInsideOwnBody(ctx, conv, site)) return null;
	markUsedIn(ctx, conv);
	return conv;
}

function convertsBetween(ctx: CheckerContext, src: Type, target: Type): boolean {
	for (const conv of ctx.runtimeConverters) {
		ensureShaped(conv, ctx);
		const fnType = conv.symbolType;
		if (fnType == null || fnType.kind != TypeKind.Function || fnType.typeChildren.length != 1 || fnType.typeReturn == null) continue;
		if (sameConverterEnd(fnType.typeChildren[0], src) && converterReaches(fnType.typeReturn, target)) return true;
	}
	return false;
}

function operandTarget(t: Type): Type {
	if (t.kind == TypeKind.StringLiteral) return stringType();
	if (t.kind == TypeKind.BooleanLiteral) return booleanType();
	return t;
}

export function operandConverter(ctx: CheckerContext, op: string, operand: Node, leftType: Type | null, rightType: Type | null, selfIsLeft: boolean): Node | null {
	if (leftType == null || rightType == null || ctx.runtimeConverters.length == 0) return null;
	const bop = compoundBase(op);
	if (binaryOperandClass(bop) == "" && bop != "<" && bop != ">" && bop != "<=" && bop != ">=") return null;
	const self = selfIsLeft ? leftType : rightType;
	const other = selfIsLeft ? rightType : leftType;
	if (isUnresolvedType(other) || isUnknownType(other) || hasGenericParams(other) || other.kind == TypeKind.Null) return null;
	const target = operandTarget(other);
	if (sameConverterEnd(self, target) || convertsBetween(ctx, target, self)) return null;
	if (bop == "+" && isStringLike(target) && hasValueOfProtocol(ctx, self)) return null;
	if (ctx.extensionRegistry != null && resolveOperatorCall(ctx.table, ctx.extensionRegistry, bop, [leftType, rightType]) != null) return null;
	return tryApplyConverter(ctx, operand, self, target);
}

function valueOfProtocolOf(ctx: CheckerContext, t: Type | null): ExtensionMethod {
	const none = null as unknown as ExtensionMethod;
	if (t == null || ctx.extensionRegistry == null) return none;
	let src = withoutReadonlyView(t);
	if (isUnresolvedType(src) || src.kind == TypeKind.Error || isUnknownType(src) || isMaybeType(src)) return none;
	if ((src.kind == TypeKind.Ref || src.kind == TypeKind.Ptr) && src.typeReturn != null) src = src.typeReturn;
	if (src.kind != TypeKind.Distinct && src.kind != TypeKind.GenericInstance && src.kind != TypeKind.Struct) return none;
	const exts = findAllExtensionsByName(ctx.extensionRegistry, "valueOf");
	if (exts.length == 0) return none;
	const ext = findFirstMatchingExt(exts, src);
	if (ext == null) return none;
	return extDeclaresReceiver(ext, src) ? ext : none;
}

export function hasValueOfProtocol(ctx: CheckerContext, t: Type | null): boolean {
	return valueOfProtocolOf(ctx, t) != null;
}

export function slotTakesValue(exprType: Type, formal: Type): boolean {
	if (isAssignable(exprType, formal) && !isNominalMismatch(exprType, formal)) return true;
	if (isMaybeType(formal) && formal.typeReturn != null) return slotTakesValue(exprType, formal.typeReturn);
	if (formal.kind == TypeKind.Union) {
		for (const member of formal.typeChildren) {
			if (member.kind != TypeKind.Null && slotTakesValue(exprType, member)) return true;
		}
	}
	return false;
}

export function operandReadsValue(ctx: CheckerContext, op: string, leftType: Type | null, rightType: Type | null, selfIsLeft: boolean): boolean {
	if (leftType == null || rightType == null) return false;
	const self = selfIsLeft ? leftType : rightType;
	const other = selfIsLeft ? rightType : leftType;
	if (!hasValueOfProtocol(ctx, self)) return false;
	if (compoundBase(op) == "+" && isStringLike(other) && !isStringLike(self)) return true;
	return relationalOperandsFail(ctx, op, leftType, rightType) || binaryOperandsFail(ctx, op, leftType, rightType);
}

export enum ReadNeed { Value, Items, Text, Slot }

function protocolReceiver(t: Type): Type {
	const src = withoutReadonlyView(t);
	return (src.kind == TypeKind.Ref || src.kind == TypeKind.Ptr) && src.typeReturn != null ? src.typeReturn : src;
}

export function offersProtocol(ctx: CheckerContext, t: Type, name: string): boolean {
	if (ctx.extensionRegistry == null) return false;
	const exts = findAllExtensionsByName(ctx.extensionRegistry, name);
	return findFirstMatchingExt(exts, withoutReadonlyView(t)) != null || findFirstMatchingExt(exts, protocolReceiver(t)) != null;
}

function declaresOwnProtocol(ctx: CheckerContext, t: Type, name: string): boolean {
	if (ctx.extensionRegistry == null) return false;
	const src = protocolReceiver(t);
	const ext = findFirstMatchingExt(findAllExtensionsByName(ctx.extensionRegistry, name), src);
	return ext != null && extDeclaresReceiver(ext, src);
}

function needServedByOwnProtocol(ctx: CheckerContext, t: Type, need: ReadNeed, formal: Type | null): boolean {
	return match (need) {
		ReadNeed.Items => declaresOwnProtocol(ctx, t, "toItems"),
		ReadNeed.Text => declaresOwnProtocol(ctx, t, "toString"),
		ReadNeed.Slot => formal != null && runtimeConverterFor(ctx, t, formal, null) != null,
		_ => false,
	};
}

export function valueOfInPlace(ctx: CheckerContext, node: Node, need: ReadNeed = ReadNeed.Value, formal: Type | null = null): boolean {
	if (node == null as unknown as Node || node.flags.has(NodeFlag.ProtocolCall)) return false;
	const valueOfExt = valueOfProtocolOf(ctx, node.nodeType);
	if (valueOfExt == null) return false;
	if (needServedByOwnProtocol(ctx, node.nodeType!, need, formal)) return false;
	if (refusedInsideOwnBody(ctx, valueOfExt.sym, node)) return false;
	const inner = createNodeAt(node.kind, node.data, node.location);
	inner.nodeType = node.nodeType;
	inner.resolvedSym = node.resolvedSym;
	inner.typeExpr = node.typeExpr;
	inner.flowNode = node.flowNode;
	inner.variantSlot = node.variantSlot;
	inner.flags = node.flags.incl(NodeFlag.Sem);
	const member = createNodeAt(NodeKind.MemberExpr, { object: inner, property: "valueOf", isOptional: false }, node.location);
	node.kind = NodeKind.CallExpr;
	node.data = { callee: member, arguments: [], isDirectCall: true, resolvedOverloadIdx: -1 };
	node.flags = node.flags.excl(NodeFlag.Sem);
	node.nodeType = null;
	node.resolvedSym = null;
	node.flowNode = null;
	callCheckExpr(ctx, node, null);
	node.flags = node.flags.incl(NodeFlag.Sem).incl(NodeFlag.ProtocolCall);
	return true;
}

export enum UnionRead { Untouched, Read, Refused }

function unionReadArm(ctx: CheckerContext, source: Node, member: Type): Node | null {
	const arm = cloneNodeKeepSem(source);
	arm.nodeType = member;
	const shape = operandShape(member);
	if (shape != null && relationalOrdered(shape)) return arm;
	const mark = ctx.errors.length;
	const read = hasValueOfProtocol(ctx, member) && valueOfInPlace(ctx, arm);
	return read && arm.nodeType != null && !reportedErrorSince(ctx, mark) ? arm : null;
}

function joinUnionReadArm(ctx: CheckerContext, arm: Node, joined: Type): Node {
	if (arm.nodeType!.kind != TypeKind.Enum) return fitJoinedBranch(ctx, arm, joined);
	const projected = narrowUnionToVariant(arm, arm.nodeType!);
	return projected != null as unknown as Node ? projected : arm;
}

function unionReadTypes(ctx: CheckerContext, operand: Node): Type[] {
	const t = peelTransparentInstance(operand.nodeType!);
	if (!isSlotUnion(t) || hasGenericParams(t)) return [operand.nodeType!];
	const types: Type[] = [];
	for (const m of t.typeChildren) {
		const arm = unionReadArm(ctx, operand, m);
		if (arm != null) types.push(arm.nodeType!);
	}
	return types;
}

function heldTestName(members: readonly Unowned<Type>[], m: Type): string {
	const kind = primitiveKindName(m);
	if (kind != "") return kind;
	const tag = typeofTagOf(m);
	if (tag != "number" && tag != "string" && tag != "boolean" && tag != "bigint") return "";
	let sharing = 0;
	for (const o of members) {
		if (typeofTagOf(o) == tag) sharing += 1;
	}
	return sharing == 1 ? tag : "";
}

function classDepthOf(m: Type): int32 {
	let depth: int32 = 0;
	let parent = classParentOf(m);
	while (parent != null) {
		depth += 1;
		parent = classParentOf(parent);
	}
	return depth;
}

function heldTest(operand: Node, declared: Type, member: Type, kindName: string): Node {
	const read = cloneNodeKeepSem(operand);
	read.nodeType = declared;
	const loc = operand.location;
	let test: Node;
	if (jsMemberKind(member) == "class") {
		const cls = runtimeClassSym(member.typeReturn);
		if (cls == null) throw new Error(`internal: the class member '${typeDisplayName(member)}' of '${typeDisplayName(declared)}' has no runtime class`);
		const ref = createNodeAt(NodeKind.Identifier, { name: cls.name }, loc);
		ref.resolvedSym = cls;
		ref.nodeType = cls.symbolType;
		ref.flags = ref.flags.incl(NodeFlag.Sem);
		test = createNodeAt(NodeKind.BinaryExpr, { operator: "instanceof", left: read, right: ref }, loc);
	} else {
		const tag = createNodeAt(NodeKind.UnaryExpr, { unaryOp: "typeof", operand: read }, loc);
		tag.nodeType = typeofResultType();
		tag.flags = tag.flags.incl(NodeFlag.Sem);
		const want = createNodeAt(NodeKind.StringLiteral, { value: kindName }, loc);
		want.nodeType = stringType();
		want.flags = want.flags.incl(NodeFlag.Sem);
		test = createNodeAt(NodeKind.BinaryExpr, { operator: "===", left: tag, right: want }, loc);
	}
	test.nodeType = booleanType();
	test.flags = test.flags.incl(NodeFlag.Sem);
	return test;
}

function readsOnlyNames(n: Node): boolean {
	if (n.kind == NodeKind.Identifier) return true;
	if (n.kind == NodeKind.HiddenDeref) return readsOnlyNames((n.data as { expr: Node }).expr);
	return n.kind == NodeKind.MemberExpr && readsOnlyNames((n.data as MemberExprData).object);
}

function unionReadRefusal(ctx: CheckerContext, node: Node, message: string): UnionRead {
	addError(ctx, message, node.location.line, node.location.column);
	return UnionRead.Refused;
}

export function readUnionOperand(ctx: CheckerContext, op: string, node: Node, operand: Node, other: Node, selfIsLeft: boolean): UnionRead {
	if (op != "<" && op != ">" && op != "<=" && op != ">=") return UnionRead.Untouched;
	if (operand.nodeType == null || other.nodeType == null) return UnionRead.Untouched;
	const ut = peelTransparentInstance(operand.nodeType);
	if (!isSlotUnion(ut) || hasGenericParams(ut)) return UnionRead.Untouched;
	if (!(selfIsLeft ? relationalOperandsFail(ctx, op, operand.nodeType, other.nodeType) : relationalOperandsFail(ctx, op, other.nodeType, operand.nodeType))) return UnionRead.Untouched;
	const unionName = typeDisplayName(ut);
	const declared = readsOnlyNames(operand) ? declaredTagUnionOf(operand) : null;
	if (declared == null) {
		return unionReadRefusal(ctx, node, "operator '" + op + "' reads each member of '" + unionName + "' in turn, so the operand must be a name or a field path: store it in a local first");
	}
	const members = ut.typeChildren;
	const arms: Node[] = [];
	for (const m of members) {
		const arm = unionReadArm(ctx, operand, m);
		if (arm == null) {
			return unionReadRefusal(ctx, node, "operator '" + op + "' cannot order the member '" + unionMemberDisplay(m) + "' of '" + unionName + "': give it a valueOf, or declare `function `" + op + "`` for the union");
		}
		arms.push(arm);
	}
	const others = unionReadTypes(ctx, other);
	for (let i = 0; i < arms.length; i += 1) {
		for (const o of others) {
			const fails = selfIsLeft ? relationalOperandsFail(ctx, op, arms[i].nodeType!, o) : relationalOperandsFail(ctx, op, o, arms[i].nodeType!);
			if (fails) {
				const readAs = sameType(members[i], arms[i].nodeType!) ? "" : " (read as '" + typeDisplayName(arms[i].nodeType!) + "')";
				return unionReadRefusal(ctx, node, "operator '" + op + "' cannot compare the member '" + unionMemberDisplay(members[i]) + "'" + readAs + " of '" + unionName + "' with '" + typeDisplayName(o) + "'");
			}
		}
	}
	let joined: Type = arms[0].nodeType!;
	let sameRead = true;
	let numericReads = true;
	let textReads = true;
	for (const arm of arms) {
		if (!sameType(arm.nodeType!, joined)) sameRead = false;
		if (!isNumeric(arm.nodeType!) && arm.nodeType!.kind != TypeKind.Enum) numericReads = false;
		if (!isStringLike(arm.nodeType!)) textReads = false;
	}
	if (!sameRead) {
		if (!numericReads && !textReads) {
			return unionReadRefusal(ctx, node, "operator '" + op + "' reads the members of '" + unionName + "' as '" + typeDisplayName(arms[0].nodeType!) + "' and '" + typeDisplayName(arms[1].nodeType!) + "', which have no common type to order");
		}
		const types: Type[] = [];
		for (const arm of arms) types.push(arm.nodeType!);
		joined = textReads ? stringType() : joinBranchTypes(types);
		for (let i = 0; i < arms.length; i += 1) arms[i] = joinUnionReadArm(ctx, arms[i], joined);
	}
	const classes: int32[] = [];
	const kinds: int32[] = [];
	const blind: int32[] = [];
	for (let i: int32 = 0; i < members.length; i += 1) {
		if (jsMemberKind(members[i]) == "class") classes.push(i);
		else if (heldTestName(members, members[i]) != "") kinds.push(i);
		else blind.push(i);
	}
	if (blind.length > 1) {
		return unionReadRefusal(ctx, node, "operator '" + op + "' cannot tell the members '" + unionMemberDisplay(members[blind[0]]) + "' and '" + unionMemberDisplay(members[blind[1]]) + "' of '" + unionName + "' apart at run time; read each on its own");
	}
	const order: int32[] = [];
	let deepest: int32 = 0;
	for (const i of classes) {
		if (classDepthOf(members[i]) > deepest) deepest = classDepthOf(members[i]);
	}
	for (let depth = deepest; depth >= 0; depth -= 1) {
		for (const i of classes) {
			if (classDepthOf(members[i]) == depth) order.push(i);
		}
	}
	for (const i of kinds) order.push(i);
	for (const i of blind) order.push(i);
	let chain = arms[order[order.length - 1]];
	for (let k = order.length - 2; k >= 0; k -= 1) {
		const i = order[k];
		const test = heldTest(operand, declared, members[i], heldTestName(members, members[i]));
		const pick = createNodeAt(NodeKind.ConditionalExpr, { ternaryCondition: test, ternaryConsequent: arms[i], ternaryAlternate: chain } as ConditionalExprData, node.location);
		pick.nodeType = joined;
		pick.flags = pick.flags.incl(NodeFlag.Sem);
		chain = pick;
	}
	operand.kind = chain.kind;
	operand.data = chain.data;
	operand.nodeType = joined;
	operand.resolvedSym = null;
	operand.flowNode = null;
	operand.flags = operand.flags.incl(NodeFlag.Sem);
	return UnionRead.Read;
}


// ===== fitNode — Central Implicit Conversion Insertion =====
// Parity: standard reference's node fitting, conversion matching, and implicit conversion patterns
// Called at every "value flows into typed slot" point:
//   - Variable declaration initializer → declType
//   - Assignment RHS → LHS type
//   - Return argument → function return type
//   - Call arguments (handled separately in checkCallExpr via needsStdConv)
// Wraps expr in HiddenStdConv when narrowing integer conversion is needed.
// Transform phase (rangeCheckInject.ms) later converts HiddenStdConv → range check call.

function heldLayoutHint(source: Type): string {
	const obj = unwrapRefBase(source);
	if (obj.kind != TypeKind.Struct || obj.heldFields == null) return "";
	const copied: string[] = [];
	let stored = "";
	for (let i = 0; i < obj.typeNames.length; i += 1) {
		copied.push(obj.typeNames[i] + ": value." + obj.typeNames[i]);
		const child = i < obj.typeChildren.length ? obj.typeChildren[i] : null;
		if (stored == "" && child != null && heldProperty(obj, obj.typeNames[i]) != null) stored = "the field '" + obj.typeNames[i] + "' is stored as '" + typeDisplayName(child) + "'";
	}
	if (stored == "") return "";
	return "; " + stored + ", so the value is not laid out as the target: build the target from its fields, '{ " + copied.join(", ") + " }'";
}

// Render array-like types as `elem[]` for diagnostics — typeDisplayName otherwise
// shows the bare "Array". Peels a Ref wrapper (owned heap arrays are Ref<Array<T>>)
// at each level so `number[][]` reads back as `number[][]`.
function arrayDisplay(t: Type | null): string {
	let inner = skipModifier(t);
	let peeledRef = false;
	if (inner != null && inner.kind == TypeKind.Ref) { inner = inner.typeReturn; peeledRef = true; }
	if (inner != null && (inner.kind == TypeKind.Array || inner.kind == TypeKind.Span
			|| inner.kind == TypeKind.Ptr || inner.kind == TypeKind.SizedArray)) {
		if (inner.kind == TypeKind.Array && peeledRef) return typeDisplayName(t);
		if (inner.kind == TypeKind.Array) return "Vec<" + arrayDisplay(inner.typeReturn) + ">";
		const elem = skipModifier(inner.typeReturn);
		const elemText = elem != null && elem.kind == TypeKind.Function ? signatureText(elem) : arrayDisplay(inner.typeReturn);
		return (spellsTopLevelOperator(elemText) ? "(" + elemText + ")" : elemText) + "[]";
	}
	return typeDisplayName(t);
}

// A variant value meeting a union formal needs a real conversion: the C layouts
// differ (variant = plain struct, union = tag + variant slots), and codegen
// picks a temp's type from the STATIC type — so without this node it passes a
// bare variant struct where the union is expected and clang only warns.
// Reference: sigmatch.nim implicitConv(nkHiddenSubConv, ...).
export function unionSlotOf(formal: Type, exprType: Type): int32 {
	const vi = variantIndexInUnion(formal, unwrapRef(exprType));
	return vi >= 0 ? vi : structuralMemberIndex(formal, exprType);
}

function classUpcast(expr: Node, base: Type): Node {
	const upcast = createNode(NodeKind.HiddenSubConv, { convExpr: expr, convType: base }, createToken(TokenKind.Ident, "", expr.location.line));
	upcast.nodeType = base;
	upcast.flags = upcast.flags.incl(NodeFlag.Sem);
	return upcast;
}

function slotHoldsStructByValue(member: Type): boolean {
	return inlineVariantStruct(member) != null;
}

function sameCarrier(a: Type | null, b: Type): boolean {
	return a != null && sameType(a, b) && a.typeName == b.typeName;
}

export function widenVariantToUnion(expr: Node, formalSlot: Type, exprType: Type, ctx: CheckerContext | null = null): Node {
	const behind = instantiatedUnionBehind(formalSlot);
	const formal = behind != formalSlot && isReadonlyView(formalSlot) ? createReadonlyView(behind) : behind;
	if (instantiatedUnionBehind(exprType) != exprType || unwrapRefNullUnion(formal) != null) return null as unknown as Node;
	// A flow-narrowed reference types as the variant, but its storage is the
	// declared union struct — wrapping it would deref that struct as a variant
	// pointer. Into the declared union itself the fit is an identity pass;
	// stamping the position's type as the union keeps every downstream repr
	// decision (address-of at the call, return/NRVO shape) identical to an
	// un-narrowed reference. Any other slot union numbers its members differently,
	// so the member is projected out and tagged again. A slotless target (a
	// string-literal union) takes the member through the narrowed read's projection.
	const declared = declaredTagUnionOf(expr);
	if (declared != null) {
		if (!isSlotUnion(formal)) return null as unknown as Node;
		if (sameCarrier(declared, formal) || sameCarrier(declaredInstanceOf(expr), formalSlot)) {
			expr.nodeType = formalSlot;
			return expr;
		}
		if (sameType(declared, formal)) return convertUnionToUnion(expr, declared, formalSlot);
		const projected = projectTagUnionMember(expr, declared, exprType);
		if (projected == null as unknown as Node) return null as unknown as Node;
		return widenVariantToUnion(projected, formalSlot, exprType, ctx);
	}
	const valueType = unwrapRef(exprType);
	const exactSlot = unionSlotOf(formal, exprType);
	const vi = exactSlot >= 0 || formal.kind != TypeKind.Union || exprType.kind != TypeKind.Ref ? exactSlot : exactMemberSlot(formal, exprType);
	if (vi < 0) {
		const base = brandBase(exprType);
		if (base == null) return null as unknown as Node;
		return widenVariantToUnion(wrapInConv(expr, base), formalSlot, base, ctx);
	}
	if (vi != exactSlot) {
		if (keyDroppedIntoUnion(exprType, skipModifier(formal)) != "") return null as unknown as Node;
		expr = classUpcast(expr, formal.typeChildren[vi]);
	} else if (formal.kind == TypeKind.Union && isClassRef(exprType)) {
		const upcast = tryStructUpcast(expr, formal.typeChildren[vi], exprType);
		if (upcast != null as unknown as Node) expr = upcast;
	}
	if (valueType == exprType && formal.typeChildren[vi].kind == TypeKind.Ref) return null as unknown as Node;
	const convTok = createToken(TokenKind.Ident, "", expr.location.line);
	// A by-value slot READS a ref operand and copies it, never consumes it:
	// handing the pointer to the conversion makes the analyzer sink it
	// (wasMoved) and the heap cell is then destroyed by nobody.
	let operand = expr;
	const thunk = synthClosureThunk(expr, formal.typeChildren[vi], exprType, ctx);
	if (thunk != null as unknown as Node) operand = thunk;
	if (valueType != exprType && slotHoldsStructByValue(formal.typeChildren[vi])) {
		const drefNode = createNode(NodeKind.HiddenDeref, { expr: expr }, convTok);
		drefNode.nodeType = valueType;
		operand = drefNode;
	}
	const convNode = createNode(NodeKind.HiddenSubConv, { convExpr: operand, convType: formalSlot }, convTok);
	convNode.nodeType = formalSlot;
	// Same stamp convention as the object-literal path: codegen reads the slot,
	// it never re-derives one (+1 so 0 keeps meaning "not set").
	convNode.flags = convNode.flags.incl(NodeFlag.Sem);
	convNode.variantSlot = vi + 1;
	return convNode;
}

// The nullable twin of widenVariantToUnion: `string | null` meeting
// `number | string | null` is the same subtyping one level down, under the
// Maybe carrier. It cannot be a reinterpret — the narrow carrier holds its
// payload bare where the wide one holds a tagged union — so it takes the same
// conversion node, stamped with the same slot, and codegen rebuilds the
// carrier around an injected payload.
export function widenMaybePayload(expr: Node, formal: Type, exprType: Type): Node {
	const vi = maybePayloadWidenSlot(exprType, formal);
	if (vi < 0) return null as unknown as Node;
	const convTok = createToken(TokenKind.Ident, "", expr.location.line);
	const convNode = createNode(NodeKind.HiddenSubConv, { convExpr: expr, convType: formal }, convTok);
	convNode.nodeType = formal;
	convNode.flags = convNode.flags.incl(NodeFlag.Sem);
	convNode.variantSlot = vi + 1;
	return convNode;
}

export function viewNullablePayload(ctx: CheckerContext, expr: Node, exprType: Type, formal: Type): Node | null {
	if (!isMaybeType(formal) || formal.typeReturn == null || formal.typeReturn.kind != TypeKind.Span) return null;
	const payload = isMaybeType(exprType) ? exprType.typeReturn : unwrapRefNullUnion(exprType);
	if (payload == null || !needsStdConv(unwrapRef(payload), formal.typeReturn)) return null;
	const loc = expr.location;
	const probe = readsOnlyNames(expr) ? cloneNodeKeepSem(expr) : expr;
	const absent = createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, loc);
	absent.nodeType = nullType();
	const test = createNodeAt(NodeKind.BinaryExpr, { operator: "!==", left: probe, right: absent }, loc);
	test.nodeType = booleanType();
	test.flags = test.flags.incl(NodeFlag.Sem);
	const present = createNodeAt(NodeKind.TypeAssertion, { asExpr: expr, asType: "!" }, loc);
	present.nodeType = isReadonlyView(exprType) ? createReadonlyView(payload) : payload;
	present.flags = present.flags.incl(NodeFlag.Sem);
	const none = createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, loc);
	none.nodeType = formal;
	const pick = createNodeAt(NodeKind.ConditionalExpr, { ternaryCondition: test, ternaryConsequent: fitNode(ctx, present, formal, present.nodeType), ternaryAlternate: none } as ConditionalExprData, loc);
	pick.nodeType = formal;
	pick.flags = pick.flags.incl(NodeFlag.Sem);
	return pick;
}

// Declared (pre-narrowing) tagged union of a reference — the checker-side twin
// of codegen's duDeclaredUnionOfObject. Null-member and all-strlit unions are
// excluded for the same repr reasons as primitiveMemberIndexInUnion.
export function nullConstantOfRead(expr: Node, exprType: Type, formal: Type): Node {
	if (exprType.kind != TypeKind.Null || !readsFieldPath(expr) || !isNullableShape([formal])) return expr;
	const stored = declaredTypeOfLocation(expr);
	if (stored == null || stored.kind != TypeKind.Null) return expr;
	const literal = createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, expr.location);
	literal.nodeType = exprType;
	return literal;
}

function readsFieldPath(n: Node): boolean {
	if (n.kind == NodeKind.Identifier) return n.resolvedSym != null;
	if (n.kind == NodeKind.HiddenDeref) return readsFieldPath((n.data as HiddenDerefData).expr);
	if (n.kind != NodeKind.MemberExpr) return false;
	const d = n.data as MemberExprData;
	return d.object != null && declaredTypeOfLocation(n) != null && readsFieldPath(d.object);
}

export function storedTypeOfNullRead(expr: Node, exprType: Type, formal: Type): Type {
	if (exprType.kind != TypeKind.Null || expr.kind == NodeKind.NullLiteral || !isNullableShape([formal])) return exprType;
	const stored = declaredTypeOfLocation(expr);
	if (stored == null || stored.kind == TypeKind.Null) return exprType;
	expr.nodeType = stored;
	return stored;
}

export function heldOfPlace(place: Node): Type | null {
	if (place.kind != NodeKind.MemberExpr) return null;
	const md = place.data as MemberExprData;
	return md.object != null ? heldOfMember(md.object.nodeType, md.property) : null;
}

export function declaredTypeOfLocation(loc: Node): Type | null {
	if (loc.kind == NodeKind.Identifier) return loc.resolvedSym != null && loc.resolvedSym.symbolType != null ? peelTransparentInstance(loc.resolvedSym.symbolType) : null;
	if (loc.kind != NodeKind.MemberExpr) return null;
	const md = loc.data as MemberExprData;
	const owner = md.object != null ? peelToStructOrUnion(md.object.nodeType) : null;
	if (owner == null) return null;
	if (owner.kind == TypeKind.Struct) return storedFieldOf(owner, md.property);
	if (owner.kind != TypeKind.Union) return null;
	const pinnedSlot = loc.resolvedSym != null ? loc.resolvedSym.duVariantSlot : 0;
	if (pinnedSlot > 0) return peelTransparentInstance(declaredFieldOfRead(owner, md.property, pinnedSlot));
	let shared: Type | null = null;
	for (const member of owner.typeChildren) {
		const body = peelToStructOrUnion(member);
		const stored = body != null && body.kind == TypeKind.Struct ? storedFieldOf(body, md.property) : null;
		if (stored == null || (shared != null && !sameType(shared, stored))) return null;
		shared = stored;
	}
	return shared;
}

function storedFieldOf(owner: Type, property: string): Type | null {
	for (let i = 0; i < owner.typeNames.length && i < owner.typeChildren.length; i += 1) {
		if (owner.typeNames[i] == property) return peelTransparentInstance(owner.typeChildren[i]);
	}
	return null;
}

function declaredInstanceOf(expr: Node): Type | null {
	let walk: Node = expr;
	while (walk != null && walk.kind == NodeKind.TypeAssertion) {
		walk = (walk.data as TypeAssertionData).asExpr;
	}
	return walk == null ? null : declaredTypeOfLocation(walk);
}

function keepInstance(expr: Node, body: Type): Type {
	const held = declaredInstanceOf(expr);
	return held != null && instantiatedUnionBehind(held) == body ? held : body;
}

// A nullable union is stored as a carrier around its payload union; a read narrowed past null is that payload.
function declaredPayloadUnionOf(expr: Node): Type | null {
	const t = declaredInstanceOf(expr);
	if (t == null || !isMaybeType(t)) return null;
	const body = instantiatedUnionBehind(unwrapMaybeType(t));
	return isSlotUnion(body) ? body : null;
}

export function declaredTagUnionOf(expr: Node): Type | null {
	const t = declaredInstanceOf(expr);
	if (t == null) return null;
	const body = instantiatedUnionBehind(t);
	return isSlotUnion(body) ? body : null;
}

export function isSlotUnion(t: Readonly<Type>): boolean {
	if (t.kind != TypeKind.Union || t.typeChildren == null) return false;
	if (unwrapRefNullUnion(t) != null) return false;
	for (const child of t.typeChildren) {
		if (child == null || child.kind == TypeKind.Null) return false;
	}
	return literalUnionBase(t) == null;
}

export function convertsBetweenUnions(source: Type | null, target: Type | null): boolean {
	if (source == null || target == null || source.kind != TypeKind.Union || target.kind != TypeKind.Union) return false;
	if (hasGenericParams(source) || hasGenericParams(target)) return false;
	return isSlotUnion(source) && isSlotUnion(target) && (!sameType(source, target) || source.typeName != target.typeName);
}

function unionMembers(t: Type): readonly Unowned<Type>[] {
	return t.kind == TypeKind.Union && t.typeChildren != null ? t.typeChildren : [t];
}

function isClassRef(t: Type): boolean {
	return t.kind == TypeKind.Ref && runtimeClassSym(t.typeReturn) != null;
}

function exactMemberSlot(target: Type, member: Type): int32 {
	let found: int32 = -1;
	let widened: int32 = -1;
	const members = unionMembers(target);
	for (let ti: int32 = 0; ti < members.length; ti += 1) {
		const child = members[ti];
		if (sameType(child, member)) {
			if (found >= 0) return -1;
			found = ti;
		} else if ((member.kind == TypeKind.StringLiteral && child.kind == TypeKind.String)
			|| sameType(brandArrayBase(member), child)
			|| refUpcasts(member, child, target.kind == TypeKind.Union)) {
			widened = widened == -1 ? ti : nearerBaseSlot(members, widened, ti);
		}
	}
	if (found >= 0) return found;
	if (widened >= 0) return widened;
	return numericWideningSlot(target, member);
}

function nearerBaseSlot(members: readonly Unowned<Type>[], held: int32, next: int32): int32 {
	if (held < 0) return -2;
	if (isClassRef(members[held]) && isClassRef(members[next])) {
		if (derivesFrom(members[next], members[held])) return next;
		return derivesFrom(members[held], members[next]) ? held : -2;
	}
	if (!isConcreteObjectRef(members[held]) || !isConcreteObjectRef(members[next])) return -2;
	return fieldCountOf(members[next]) > fieldCountOf(members[held]) ? next : held;
}

function refUpcasts(from: Type, to: Type, amongUnionMembers: boolean): boolean {
	if (isClassRef(from) && isClassRef(to)) return derivesFrom(from, to);
	return amongUnionMembers && isConcreteObjectRef(from) && isConcreteObjectRef(to) && isAssignable(from, to);
}

function isConcreteObjectRef(t: Type): boolean {
	if (t.kind != TypeKind.Ref || hasGenericParams(t)) return false;
	const body = nominalBodyOf(t.typeReturn);
	return body != null && body.kind == TypeKind.Struct;
}

function fieldCountOf(objectRef: Type): int32 {
	return nominalBodyOf(objectRef.typeReturn)!.typeNames.length;
}

function numericWideningSlot(target: Type, member: Type): int32 {
	if (!isNumeric(member)) return -1;
	const members = unionMembers(target);
	const reached = numericMembersReached(member, members);
	if (reached.length != 1) return -1;
	for (let ti: int32 = 0; ti < members.length; ti += 1) {
		if (members[ti] == reached[0]) return ti;
	}
	return -1;
}

export function booleanLiteralSlots(target: Type, member: Type): int32[] {
	const slots: int32[] = [];
	if (peelTransparentInstance(member).kind != TypeKind.Boolean) return slots;
	const members = unionMembers(target);
	for (let ti: int32 = 0; ti < members.length; ti += 1) {
		if (members[ti].kind == TypeKind.BooleanLiteral) slots.push(ti);
	}
	return slots;
}

function numericMemberRefusal(member: Type, target: Type): string {
	if (!isNumeric(member)) return "";
	const reached = numericMembersReached(member, unionMembers(target));
	if (reached.length > 1) return `'${typeDisplayName(member)}' widens to both '${typeDisplayName(reached[0])}' and '${typeDisplayName(reached[1])}'; convert it on its own before the union`;
	for (const t of unionMembers(target)) {
		if (isNumeric(t) && numericConvRefuses(member, t)) return `'${typeDisplayName(member)}' to '${typeDisplayName(t)}' ${numericRefusalReason(member, t)}; convert it on its own before the union`;
	}
	return "";
}

export function unionMemberSlots(source: Type, target: Type): int32[] {
	const slots: int32[] = [];
	for (const member of source.typeChildren) slots.push(exactMemberSlot(target, member));
	return slots;
}

function membersComparable(a: Type, b: Type): boolean {
	return sameType(a, b) || sameType(literalBase(a), b) || sameType(a, literalBase(b)) || isAssignable(a, b) || isAssignable(b, a);
}

export function unionsOverlap(source: Type, target: Type): boolean {
	for (const a of unionMembers(source)) {
		for (const b of unionMembers(target)) {
			if (membersComparable(a, b)) return true;
		}
	}
	return false;
}

export function heldInTarget(source: Type, target: Type): boolean {
	const slots = unionMemberSlots(source, target);
	for (let i = 0; i < slots.length; i += 1) {
		if (slots[i] >= 0 || booleanLiteralSlots(target, source.typeChildren[i]).length > 0) return true;
	}
	return false;
}

export function numericUnionRefusal(source: Type | null, target: Type | null): string {
	if (!convertsBetweenUnions(source, target)) return "";
	const slots = unionMemberSlots(source!, target!);
	for (let i = 0; i < slots.length; i += 1) {
		if (slots[i] >= 0) continue;
		const refusal = numericMemberRefusal(source!.typeChildren[i], target!);
		if (refusal != "") return " — " + refusal;
	}
	return "";
}

export function unionConversionRefusal(source: Type, target: Type, implicit: boolean): string {
	const bodies = instanceUnionBodies(source, target) ?? (implicit ? null : sameDeclarationUnionBodies(source, target));
	if (bodies != null) return unionConversionRefusal(bodies[0], bodies[1], implicit);
	const slots = unionMemberSlots(source, target);
	let held = 0;
	for (let i = 0; i < slots.length; i += 1) {
		if (slots[i] >= 0) { held += 1; continue; }
		const member = source.typeChildren[i];
		if (!implicit && booleanLiteralSlots(target, member).length > 0) { held += 1; continue; }
		const numeric = numericMemberRefusal(member, target);
		if (numeric != "") return numeric;
		for (const t of unionMembers(target)) {
			if (isAssignable(member, t)) return `'${typeDisplayName(member)}' converts to '${typeDisplayName(t)}', not as a member of the same type; convert it on its own before the union`;
		}
		if (implicit) return `'${typeDisplayName(member)}' is not a member of '${typeDisplayName(target)}'`;
	}
	return held == 0 ? `no member of '${typeDisplayName(source)}' is a member of '${typeDisplayName(target)}'` : "";
}

export function nullableUnionPayloads(source: Type | null, target: Type | null): Type[] | null {
	if (!isMaybeType(source) || !isMaybeType(target)) return null;
	const from = source!.typeReturn;
	const to = target!.typeReturn;
	return convertsBetweenUnions(from, to) || instanceUnionBodies(from, to) != null ? [from!, to!] : null;
}

export function convertsUnionImplicitly(source: Type | null, target: Type | null): boolean {
	const payloads = nullableUnionPayloads(source, target);
	if (payloads != null) return unionConversionRefusal(payloads[0], payloads[1], true) == "";
	return convertsBetweenUnions(source, target) && unionConversionRefusal(source!, target!, true) == "";
}

export function fitUnionIntoUnion(expr: Node, exprType: Type, formal: Type): Node | null {
	const storedRead = convertStoredUnionRead(expr, exprType, formal);
	if (storedRead != null) return storedRead;
	if (convertsUnionImplicitly(exprType, formal)) return convertUnionToUnion(expr, exprType, formal);
	if (instanceUnionBodies(exprType, formal) != null && unionConversionRefusal(exprType, formal, true) == "") return unionConvNode(expr, formal, false);
	const number = fitUnionIntoNumber(expr, exprType, formal);
	if (number != null) return number;
	if (!isMaybeType(formal) || formal.typeReturn == null || exprType.kind != TypeKind.Union) return null;
	const payload = formal.typeReturn;
	const converted = convertStoredUnionRead(expr, exprType, payload) ?? (convertsUnionImplicitly(exprType, payload) ? convertUnionToUnion(expr, exprType, payload) : null);
	return converted != null ? synthMaybeWrap(converted, formal, payload) : null;
}

function fitUnionIntoNumber(expr: Node, exprType: Type, formal: Type): Node | null {
	if (!isNumeric(formal) || !isSlotUnion(exprType) || hasGenericParams(exprType)) return null;
	for (const member of exprType.typeChildren) {
		if (!isNumeric(member) || numericConvRefuses(member, formal)) return null;
	}
	return convertUnionToUnion(expr, exprType, formal);
}

export function convertStoredUnionRead(expr: Node, exprType: Type, formal: Type): Node | null {
	if (exprType.kind != TypeKind.Union || !isSlotUnion(exprType)) return null;
	const declared = declaredTagUnionOf(expr);
	if (declared == null || sameType(declared, exprType) || !convertsBetweenUnions(declared, formal)) return null;
	if (!sameType(exprType, formal) && unionConversionRefusal(exprType, formal, true) != "") return null;
	return convertUnionToUnion(expr, exprType, formal);
}

export function convertUnionToUnion(expr: Node, source: Type, target: Type): Node {
	const stored = declaredTagUnionOf(expr);
	const declared = stored != null && !isOwnedRef(owningEdge(source)) ? withoutOwned(stored) : stored;
	if (declared != null && sameCarrier(declared, target)) {
		expr.nodeType = target;
		return expr;
	}
	if (declared != null) expr.nodeType = keepInstance(expr, declared);
	return unionConvNode(expr, target, target.kind != TypeKind.Union && convertedUnionBodies(expr.nodeType, target) == null);
}

function unionConvNode(expr: Node, target: Type, checked: boolean): Node {
	const convNode = createNode(NodeKind.HiddenSubConv, { convExpr: expr, convType: target }, createToken(TokenKind.Ident, "", expr.location.line));
	convNode.nodeType = target;
	convNode.flags = convNode.flags.incl(NodeFlag.Sem);
	if (checked) convNode.flags = convNode.flags.incl(NodeFlag.ConvCheck);
	return convNode;
}

// A discriminated generic instance stays the nominal carrier of its body union, so a value moving
// between it and another carrier is re-tagged by their unions' members while each carrier names its storage.
// Two instantiations of one declaration differ by a type argument, which the container rule judges implicitly.
export function instanceUnionBodies(source: Type | null, target: Type | null): Type[] | null {
	if (source == null || target == null || (source.kind != TypeKind.GenericInstance && target.kind != TypeKind.GenericInstance)) return null;
	if (source.kind == TypeKind.GenericInstance && target.kind == TypeKind.GenericInstance && sameGenericBase(source, target)) return null;
	return carriedUnionBodies(source, target);
}

// Only `as` re-tags between two instantiations of one union declaration, as between two unions; Result keeps the container rule.
export function sameDeclarationUnionBodies(source: Type | null, target: Type | null): Type[] | null {
	if (source == null || target == null || source.kind != TypeKind.GenericInstance || target.kind != TypeKind.GenericInstance) return null;
	if (!sameGenericBase(source, target) || isResult(source)) return null;
	return carriedUnionBodies(source, target);
}

export function convertedUnionBodies(source: Type | null, target: Type | null): Type[] | null {
	return instanceUnionBodies(source, target) ?? sameDeclarationUnionBodies(source, target);
}

function carriedUnionBodies(source: Type, target: Type): Type[] | null {
	if (sameCarrier(source, target)) return null;
	const from = carriedSlotUnion(source);
	const to = carriedSlotUnion(target);
	if (from == null || to == null || from == to || hasGenericParams(from) || hasGenericParams(to)) return null;
	return [from, to];
}

function carriedSlotUnion(carrier: Type): Type | null {
	if (carrier.kind == TypeKind.Union) return hasTypeIdentity(carrier) && isSlotUnion(carrier) ? carrier : null;
	if (carrier.kind != TypeKind.GenericInstance) return null;
	const body = instantiatedUnionBehind(carrier);
	return body != carrier && isSlotUnion(body) ? body : null;
}

function hasSharedDiscriminant(t: Readonly<Type>): boolean {
	return findSharedUnitDiscriminant(t) != "" || findSharedEnumDiscriminant(t) != "";
}

function structMemberUnionWithHook(t: Readonly<Type>): boolean {
	const owner = t.sym != null ? t.sym.symbolType : t;
	let hooked = false;
	for (const op of owner.attachedOps) {
		if (op != null) hooked = true;
	}
	if (!hooked) return false;
	for (const m of t.typeChildren) {
		if (m.kind != TypeKind.Struct) return false;
	}
	return true;
}

export function storesUnionTag(t: Readonly<Type>): boolean {
	if (isSlotUnion(t) && structMemberUnionWithHook(t)) return true;
	if (!isSlotUnion(t) || isDiscriminatedUnion(t) || hasSharedDiscriminant(t)) return false;
	const seen: string[] = [];
	const seenValue: string[] = [];
	for (const m of t.typeChildren) {
		const kind = jsMemberKind(m);
		if (kind == "class" || kind == "string") continue;
		if (seen.indexOf(kind) >= 0) return true;
		seen.push(kind);
		const valueKind = jsValueKind(m);
		if (seenValue.indexOf(valueKind) >= 0) return true;
		seenValue.push(valueKind);
	}
	return false;
}

export function nullTakesSlot(expr: Node, exprType: Type, formal: Type): boolean {
	if (exprType.kind != TypeKind.Null || formal.kind != TypeKind.Union || !flatUnionTakesNull(formal)) return false;
	expr.nodeType = formal;
	return true;
}

function flatUnionTakesNull(t: Type): boolean {
	if (t.typeChildren == null) return false;
	for (const m of t.typeChildren) {
		if (m != null && m.kind == TypeKind.Null) return true;
	}
	return false;
}

// The projection twin of widenVariantToUnion: a flow-narrowed reference whose
// DECLARED type is a tagged union types as the member, but its C storage is
// still the union struct — codegen needs a node selecting the active slot.
// Same stamp convention (+1 so 0 means "not set"); the emitter tells the two
// directions apart by convType: union = inject, member = project.
export function narrowUnionToVariant(expr: Node, exprTypeRaw: Type): Node {
	const exprType = instantiatedUnionBehind(peelTransparentInstance(exprTypeRaw));
	if (exprType.kind == TypeKind.Union && !isLiteralSet(exprType)) return null as unknown as Node;
	const declared = declaredTagUnionOf(expr);
	if (declared == null) return null as unknown as Node;
	const projected = projectTagUnionMember(expr, declared, exprType);
	if (projected != null as unknown as Node && expr.kind == NodeKind.Identifier) expr.nodeType = keepInstance(expr, declared);
	return projected;
}

export function widenNumberLiteral(node: Node): Node {
	const held = node.nodeType;
	if (held == null) return node;
	const widened = widenNumberLiteralType(held);
	if (widened == held) return node;
	if (node.flags.has(NodeFlag.ConvCheck)) {
		const read = createNodeAt(NodeKind.TypeAssertion, { asExpr: node, asType: "" } as TypeAssertionData, node.location);
		read.nodeType = widened;
		read.flags = read.flags.incl(NodeFlag.Sem);
		return read;
	}
	const read = projectNarrowedRead(node);
	read.nodeType = widened;
	return read;
}

export function projectNarrowedRead(node: Node): Node {
	const held = node.nodeType;
	if (held == null || widenNumberLiteralType(held) == held || declaredTagUnionOf(node) == null) return node;
	const projected = narrowUnionToVariant(node, held);
	if (projected == null as unknown as Node) return node;
	projected.nodeType = held;
	return projected;
}

export function tagUnionMemberSlot(declared: Type, exprType: Type): int32 {
	if (exprType.kind == TypeKind.Union && literalUnionBase(exprType) == null) return -1;
	if (isStringLike(exprType) || isLiteralSet(exprType)) return unionSlotOf(declared, exprType);
	let ci: int32 = 0;
	for (const child of declared.typeChildren) {
		if (child == exprType) return ci;
		ci += 1;
	}
	return unionSlotOf(declared, exprType);
}

export function projectTagUnionMember(expr: Node, declared: Type, exprType: Type, convert: boolean = false): Node {
	const vi = tagUnionMemberSlot(declared, exprType);
	const holders = objectPathHolders(declared, exprType);
	if (holders.length > 0) {
		const k = vi >= 0 && holders.indexOf(vi) >= 0 ? vi : holders[0];
		expr.nodeType = keepInstance(expr, declared);
		return objectMemberConversion(hiddenSlotConv(expr, declared.typeChildren[k], k), declared, exprType, holders, convert);
	}
	if (vi < 0) return null as unknown as Node;
	expr.nodeType = keepInstance(expr, declared);
	return hiddenSlotConv(expr, isStringLike(exprType) || isLiteralSet(exprType) ? exprType : declared.typeChildren[vi], vi);
}

export function narrowMaybePayload(expr: Node, carrier: Type, narrowed: Type, convert: boolean = false): Node {
	const payload = isMaybeType(narrowed) ? narrowed.typeReturn : unwrapRefNullUnion(narrowed);
	if (carrier.typeReturn == null || payload == null) return null as unknown as Node;
	const vi = tagUnionMemberSlot(carrier.typeReturn, payload);
	if (vi < 0) return null as unknown as Node;
	const holders = isMaybeType(narrowed) ? [] as int32[] : objectPathHolders(carrier.typeReturn, payload);
	if (holders.length > 0 && holders.indexOf(vi) >= 0) {
		return objectMemberConversion(hiddenSlotConv(expr, narrowed, vi), carrier.typeReturn, narrowed, holders, convert);
	}
	return hiddenSlotConv(expr, narrowed, vi);
}

function isObjectRef(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null
		&& (t.typeReturn.kind == TypeKind.Struct || t.typeReturn.kind == TypeKind.GenericInstance);
}

export function objectHolderSlots(declared: Type, target: Type): int32[] {
	const holders: int32[] = [];
	if (!isObjectRef(target) || runtimeClassSym(target.typeReturn) == null || declared.kind != TypeKind.Union || declared.typeChildren == null) return holders;
	for (let i: int32 = 0; i < declared.typeChildren.length; i += 1) {
		if (isObjectRef(declared.typeChildren[i])) holders.push(i);
	}
	return holders;
}

function holdersNeedObjectCheck(declared: Type, target: Type, holders: int32[]): boolean {
	for (const h of holders) {
		if (objectConversion(declared.typeChildren[h], target) == ObjConv.Checked) return true;
	}
	return false;
}

export function objectPathHolders(declared: Type, target: Type): int32[] {
	const payload = target.kind == TypeKind.Union ? unwrapRefNullUnion(target) : target;
	if (payload == null) return [] as int32[];
	const own = tagUnionMemberSlot(declared, payload);
	const holders = objectHolderSlots(declared, payload);
	if (holders.length == 1 && holders[0] == own && !holdersNeedObjectCheck(declared, payload, holders)) return [] as int32[];
	return holders;
}

function objectMemberConversion(read: Node, declared: Type, target: Type, holders: int32[], convert: boolean): Node {
	read.flags = read.flags.incl(NodeFlag.ObjectSlot);
	const conv = createNode(NodeKind.TypeAssertion, { asExpr: read, asType: "" } as NodeData, createToken(TokenKind.Ident, "", read.location.line));
	conv.nodeType = target;
	conv.flags = conv.flags.incl(NodeFlag.Sem);
	const payload = target.kind == TypeKind.Union ? unwrapRefNullUnion(target) : target;
	if (convert && payload != null && holdersNeedObjectCheck(declared, payload, holders)) conv.flags = conv.flags.incl(NodeFlag.ObjCheck);
	return conv;
}

function assertionPayload(t: Type): Type {
	if (isMaybeType(t) && t.typeReturn != null) return t.typeReturn;
	const held = unwrapRefNullUnion(t);
	return held != null ? held : t;
}

export function assertionNarrows(srcType: Type, target: Type): boolean {
	const from = assertionPayload(srcType);
	const to = assertionPayload(target);
	if (isSlotUnion(from) && tagUnionMemberSlot(from, to) >= 0) return true;
	if (!isLiteralSet(to)) return false;
	if (isStringLike(to)) return from.kind == TypeKind.String || (isStringLike(from) && !literalSetHolds(to, from));
	return numberLiteralSet(to) != null && (isNumeric(from) || numberLiteralSet(from) != null) && !literalSetHolds(to, from);
}

function literalMembers(t: Type): readonly Unowned<Type>[] {
	if (t.kind == TypeKind.StringLiteral || t.kind == TypeKind.NumberLiteral) return [t];
	return literalUnionBase(t) != null ? t.typeChildren : [];
}

function literalSetHolds(to: Type, from: Type): boolean {
	const held = literalMembers(to);
	const members = literalMembers(from);
	if (members.length == 0) return false;
	for (const m of members) {
		let found = false;
		for (const h of held) if (h.kind == m.kind && h.typeName == m.typeName) found = true;
		if (!found) return false;
	}
	return true;
}

export function checkedAssertion(expr: Node, target: Type): Node {
	const convTok = createToken(TokenKind.Ident, "", expr.location.line);
	const conv = createNode(NodeKind.TypeAssertion, { asExpr: expr, asType: "" } as NodeData, convTok);
	conv.nodeType = target;
	conv.flags = conv.flags.incl(NodeFlag.Sem).incl(NodeFlag.ConvCheck);
	return conv;
}

export function checkedProjection(expr: Node, declared: Type, member: Type): Node {
	const projected = projectTagUnionMember(expr, declared, member, true);
	if (projected != null as unknown as Node) projected.flags = projected.flags.incl(NodeFlag.ConvCheck);
	return projected;
}

export function assertIntoNullable(ctx: CheckerContext, expr: Node, srcType: Type, target: Type): Node {
	if (!isMaybeType(target) || target.typeReturn == null || srcType.kind == TypeKind.Null) return null as unknown as Node;
	const payload = target.typeReturn;
	if (isMaybeType(srcType) || (unwrapRefNullUnion(srcType) != null && isTagCarriedUnion(payload))) return widenMaybePayload(expr, target, srcType);
	if (isSlotUnion(srcType) && tagUnionMemberSlot(srcType, payload) >= 0) {
		return synthMaybeWrap(checkedAssertion(checkedProjection(expr, srcType, payload), payload), target, payload, ctx);
	}
	if (srcType.kind == TypeKind.String && isLiteralSet(payload)) {
		return synthMaybeWrap(checkedAssertion(expr, payload), target, payload, ctx);
	}
	if (slotRefuses(srcType, payload)) return null as unknown as Node;
	return synthMaybeWrap(expr, target, srcType, ctx);
}

function hiddenSlotConv(expr: Node, target: Type, vi: int32): Node {
	const convTok = createToken(TokenKind.Ident, "", expr.location.line);
	const convNode = createNode(NodeKind.HiddenSubConv, { convExpr: expr, convType: target }, convTok);
	convNode.nodeType = target;
	convNode.flags = convNode.flags.incl(NodeFlag.Sem);
	convNode.variantSlot = vi + 1;
	return convNode;
}

// Adoption action for isAnonStructAdoption pairs: re-construct the frozen
// anonymous value member-wise as the named struct. Identifier sources only —
// anything else would need single-eval temp machinery. Returns null when the
// pair does not adopt; callers fall through to their existing reject path.
export function tryAdoptAnonStruct(ctx: CheckerContext, expr: Node, formalIn: Type | null, exprTypeIn: Type | null): Node {
	const formal = skipModifier(formalIn);
	const exprType = skipModifier(exprTypeIn);
	if (formal == null || exprType == null) return null as unknown as Node;
	if (expr.kind != NodeKind.Identifier) return null as unknown as Node;
	if (!isAnonStructAdoption(exprType, formal)) return null as unknown as Node;
	const owner = declaringSymOf(formalIn);
	const hidden = hiddenPrivateField(ctx, owner, formal.typeNames);
	if (hidden != "") {
		refusePrivateField(ctx, owner, hidden, expr.location.line, expr.location.column);
		return null as unknown as Node;
	}
	const tok = createToken(TokenKind.Ident, "", expr.location.line);
	const props: Node[] = [];
	const keys: string[] = [];
	const keyLocs: SourceLocation[] = [];
	const identD = expr.data as IdentifierData;
	for (let i = 0; i < formal.typeNames.length; i += 1) {
		const objNode = createNode(NodeKind.Identifier, { name: identD.name } as NodeData, tok);
		objNode.resolvedSym = expr.resolvedSym;
		objNode.nodeType = exprType;
		objNode.flags = objNode.flags.incl(NodeFlag.Sem);
		objNode.location = expr.location;
		const mem = createNode(NodeKind.MemberExpr, { object: objNode, property: formal.typeNames[i], isOptional: false } as NodeData, tok);
		mem.nodeType = formal.typeChildren[i];
		mem.flags = mem.flags.incl(NodeFlag.Sem);
		mem.location = expr.location;
		props.push(mem);
		keys.push(formal.typeNames[i]);
		keyLocs.push(expr.location);
	}
	const lit = createNode(NodeKind.ObjectLiteral, { properties: props, keys: keys, keyLocations: keyLocs } as NodeData, tok);
	lit.nodeType = formal;
	lit.flags = lit.flags.incl(NodeFlag.Sem);
	lit.location = expr.location;
	return lit;
}

export function tryStructUpcast(expr: Node, formalIn: Type | null, exprTypeIn: Type | null): Node {
	const formal = skipModifier(formalIn);
	const exprType = skipModifier(exprTypeIn);
	if (formal == null || exprType == null || formal == exprType) return null as unknown as Node;
	const refUpcast = refStructUpcast(expr, formal, exprType);
	if (refUpcast != null) return refUpcast;
	const neverPromise = neverPromiseUpcast(expr, formal, exprType);
	if (neverPromise != null) return neverPromise;
	if (formal.kind == TypeKind.GenericInstance || exprType.kind == TypeKind.GenericInstance) {
		if (hasGenericParams(exprType) || hasGenericParams(formal) || classBodyOf(exprType) != null || referenceIntoValue(exprType, formal) || !derivesByValue(exprType, formal)) return null as unknown as Node;
	} else {
		if (formal.kind != TypeKind.Struct || exprType.kind != TypeKind.Struct) return null as unknown as Node;
		if (!isValueStructDecl(formal) || !isValueStructDecl(exprType)) return null as unknown as Node;
		if (valueStructBaseDepth(exprType, formal) == 0) return null as unknown as Node;
	}
	const conv = createNode(NodeKind.TypeAssertion, { asExpr: expr, asType: formal.typeName } as NodeData, createToken(TokenKind.Ident, "", expr.location.line));
	conv.nodeType = formal;
	conv.flags = conv.flags.incl(NodeFlag.Sem);
	conv.location = expr.location;
	return conv;
}

// A Promise<never> is the void future in C, so it meets a promise of any payload through a pointer cast.
function neverPromiseUpcast(expr: Node, formal: Type, exprType: Type): Node | null {
	if (!isAwaitable(formal) || !isAwaitable(exprType) || hasGenericParams(formal)) return null;
	const from = awaitedType(exprType);
	const to = awaitedType(formal);
	if (from == null || to == null || from.kind != TypeKind.Never || to.kind == TypeKind.Never || to.kind == TypeKind.Void) return null;
	return classUpcast(expr, formal);
}

function derivesByValue(from: Type, to: Type): boolean {
	let level = declaredBasesOf(from);
	for (let depth = 0; level.length > 0 && depth < PEEL_MAX_DEPTH; depth += 1) {
		const next: Type[] = [];
		for (const base of level) {
			if (sameType(base, to)) return true;
			for (const parent of declaredBasesOf(base)) next.push(parent);
		}
		level = next;
	}
	return false;
}

function nominalBodyOf(t: Type | null): Type | null {
	return t != null && t.kind == TypeKind.GenericInstance && t.typeReturn != null ? unwrapRefBase(t.typeReturn) : t;
}

function refStructUpcast(expr: Node, formal: Type, exprType: Type): Node | null {
	const target = formal.kind == TypeKind.Union ? nonNullMemberOfNullable(formal) : formal;
	const source = exprType.kind == TypeKind.Union ? nonNullMemberOfNullable(exprType) : exprType;
	if (target == null || source == null || target.kind != TypeKind.Ref || source.kind != TypeKind.Ref) return null;
	if (hasGenericParams(target) || hasGenericParams(source)) return null;
	const to = nominalBodyOf(target.typeReturn);
	const from = nominalBodyOf(source.typeReturn);
	if (to == null || from == null || to.kind != TypeKind.Struct || from.kind != TypeKind.Struct || sameType(target.typeReturn, source.typeReturn)) return null;
	if (!isAssignable(exprType, formal)) return null;
	return classUpcast(expr, source == exprType ? target : formal);
}

function owningEdge(t: Type): Type | null {
	if (isMaybeType(t)) return t.typeReturn != null ? owningEdge(t.typeReturn) : null;
	if (t.kind != TypeKind.Union) return t.kind == TypeKind.Ref ? t : null;
	const owned = t.typeChildren.find((m) => isOwnedRef(m));
	return owned ?? t.typeChildren.find((m) => m.kind == TypeKind.Ref) ?? null;
}

export function fitOwnership(ctx: CheckerContext, expr: Node, formal: Type, exprType: Type): Type | null {
	return releaseOwnedRead(expr, formal, exprType);
}

export function releaseOwnedRead(expr: Node, slot: Type, exprType: Type): Type {
	const released = releasedOwnedEdge(slot, exprType);
	if (released != exprType) releaseOwned(expr);
	return released;
}

function releaseOwned(expr: Node): void {
	if (expr.nodeType != null) expr.nodeType = withoutOwned(expr.nodeType);
	match (expr.kind) {
		NodeKind.TypeAssertion => { releaseOwned((expr.data as TypeAssertionData).asExpr); },
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { releaseOwned((expr.data as HiddenStdConvData).convExpr); },
		NodeKind.ConditionalExpr => {
			releaseOwned((expr.data as ConditionalExprData).ternaryConsequent);
			releaseOwned((expr.data as ConditionalExprData).ternaryAlternate);
		},
		_ => {},
	};
}

function releasedOwnedEdge(formal: Type, exprType: Type): Type {
	const slot = owningEdge(formal);
	const held = owningEdge(exprType);
	return slot != null && !isOwnedRef(slot) && held != null && isOwnedRef(held) ? withoutOwned(exprType) : exprType;
}

export function reportReadonlyDrop(ctx: CheckerContext, source: Type | null, target: Type | null, line: int32, column: int32): void {
	const fromArray = source != null && isReadonlyArray(nonNullMemberOfNullable(source) ?? source);
	addError(ctx, notAssignableText(typeAsReadName(source), typeDisplayName(target))
		+ (fromArray ? " — a readonly array never converts back to the mutable type" : " — a read-only view never converts back to the mutable type (PARALOCK E24)"), line, column);
}

export function fitSendable(ctx: CheckerContext, expr: Node, formal: Type, exprType: Type): Type | null {
	const slot = functionSlotOf(formal);
	if (!isSendableFunction(slot) || exprType.kind != TypeKind.Function || isSendableFunction(exprType)) return exprType;
	if (!checkSendableSource(ctx, expr)) return null;
	expr.nodeType = createSendable(exprType);
	return expr.nodeType;
}

export function fitNoThrow(ctx: CheckerContext, expr: Node, formal: Type, exprType: Type): Type | null {
	const slot = functionSlotOf(formal);
	if (!isNoThrowFunction(slot) || exprType.kind != TypeKind.Function || isNoThrowFunction(exprType)) return exprType;
	if (!checkNoThrowSource(ctx, expr, slot!)) return null;
	expr.nodeType = createNoThrow(exprType);
	return expr.nodeType;
}

// A refused value is retyped to its slot, so the checks after the slot do not report the same mismatch again.
export function fitNode(ctx: CheckerContext, expr: Node, slot: Type | null, exprType: Type | null): Node {
	const formal = slot != null ? withoutUnowned(slot) : slot;
	if (!formsOwnedClosure(ctx, expr, formal, exprType)) return expr;
	const mark = ctx.errors.length;
	const fitted = fitSlot(ctx, expr, formal, exprType);
	if (formal == null || fitted != expr || !reportedErrorSince(ctx, mark)) return fitted;
	return wrapInConv(expr, formal);
}

// An owned closure is formed from a function expression where it is stored, which marks the expression so
// lambda lifting checks its environment; a closure formed elsewhere was never checked and is refused.
export function formsOwnedClosure(ctx: CheckerContext, expr: Node, formal: Type | null, exprType: Type | null): boolean {
	const owned = ownedClosureIn(formal);
	if (owned == null || ownedClosureIn(exprType) != null) return true;
	if (expr.kind == NodeKind.ArrowFunction || expr.kind == NodeKind.FunctionExpr) {
		expr.nodeType = createOwned(expr.nodeType != null && expr.nodeType.kind == TypeKind.Function ? expr.nodeType : owned);
		return true;
	}
	if (expr.kind == NodeKind.NullLiteral || (exprType != null && exprType.kind == TypeKind.Null)) return true;
	addError(ctx, "a closure formed elsewhere is not assignable to an Owned<" + typeDisplayName(withoutOwned(owned)) + "> slot — an Owned closure is formed from a function expression where it is stored, so its captures can be checked; write the function expression here, or have the function that forms it return Owned<" + typeDisplayName(withoutOwned(owned)) + ">", expr.location.line, expr.location.column);
	return false;
}

function isPathRootedInVariable(node: Node): boolean {
	let n = node;
	while (n.kind != NodeKind.Identifier) {
		if (n.kind == NodeKind.MemberExpr) n = (n.data as MemberExprData).object;
		else if (n.kind == NodeKind.ArrayAccess) n = (n.data as ArrayAccessData).array;
		else if (n.kind == NodeKind.HiddenDeref) n = (n.data as { expr: Node }).expr;
		else return false;
	}
	return n.resolvedSym != null;
}

// A Borrow<T> local holds the address of its initializer, so the initializer must be a
// variable, or a field or element reached from one.
export function fitViewLocal(ctx: CheckerContext, init: Node, declType: Type): Node {
	const view = peelTransparentInstance(declType);
	if (view.kind != TypeKind.Borrow || init.nodeType == null || init.nodeType.kind == TypeKind.Error) return init;
	if (!isPathRootedInVariable(init)) {
		addError(ctx, "cannot borrow from this expression: a " + typeDisplayName(declType)
			+ " local holds the address of a variable, or of a field or element reached from one; bind the value to a local first",
			init.location.line, init.location.column);
		return init;
	}
	return wrapInConv(init, declType);
}

export function convertIntoUnknown(expr: Node, exprType: Type | null, formal: Type): Node {
	const slot = skipModifier(formal) ?? formal;
	const slotHeld = slot.kind == TypeKind.Union ? unwrapRefNullUnion(slot) : slot;
	if (!isUnknownType(slotHeld) || exprType == null) return expr;
	const bare = skipModifier(exprType);
	const held = bare != null && bare.kind == TypeKind.Union ? unwrapRefNullUnion(bare) : bare;
	if (held == null || held.kind != TypeKind.Ref) return expr;
	return wrapInConv(expr, slot);
}

export function reportedErrorSince(ctx: CheckerContext, mark: int32): boolean {
	for (let i = mark; i < ctx.errors.length; i += 1) {
		if (ctx.errors[i].severity == Severity.Error) return true;
	}
	return false;
}

// A returning iterator in an Iterator<T> slot is read through std `yields`, the Iterator<T> of its yields.
// The argument an Iterator<T> formal, generic or not, takes for a returning iterator: its yields, so a call infers
// T from them as it does from an Iterator<T>.
export function iteratorSlotArgument(ctx: CheckerContext, arg: Node, formal: Type | null): Node | null {
	return arg.nodeType != null && iteratorSlotView(formal, arg.nodeType) != null ? yieldsOf(ctx, arg) : null;
}

function yieldsOf(ctx: CheckerContext, source: Node): Node | null {
	const loc = source.location;
	const callee = createNodeAt(NodeKind.MemberExpr, { object: source, property: "yields", isOptional: false }, loc);
	const call = createNodeAt(NodeKind.CallExpr, { callee, arguments: [], isDirectCall: true, resolvedOverloadIdx: -1 }, loc);
	callCheckExpr(ctx, call, null);
	return call.nodeType != null && isIterator(call.nodeType) ? call : null;
}

function fitSlot(ctx: CheckerContext, expr: Node, formal: Type | null, exprType: Type | null): Node {
	if (formal == null || exprType == null) return expr;
	const peeledFormal = peelTransparentInstance(formal);
	const peeledExpr = peelTransparentInstance(exprType);
	if (peeledFormal != formal || peeledExpr != exprType) return fitSlot(ctx, expr, peeledFormal, peeledExpr);
	if (iteratorSlotView(formal, exprType) != null) {
		const adapted = yieldsOf(ctx, expr);
		if (adapted != null) return fitSlot(ctx, adapted, formal, adapted.nodeType);
	}
	if (isEngineCheckMode() && isOwnedElementArray(formal)) return fitSlot(ctx, expr, createArray(withoutOwned(formal.typeReturn!)), exprType);
	if (isEngineCheckMode() && formal.kind == TypeKind.Array && exprType.kind == TypeKind.Ref && exprType.typeReturn != null && exprType.typeReturn.kind == TypeKind.Array) return fitSlot(ctx, expr, formal, exprType.typeReturn);
	if (isEngineCheckMode() && isOwnedElementArray(exprType)) return fitSlot(ctx, expr, formal, createArray(withoutOwned(exprType.typeReturn!)));
	if (isEngineCheckMode() && exprType.kind == TypeKind.Array && formal.kind == TypeKind.Ref && formal.typeReturn != null && formal.typeReturn.kind == TypeKind.Array) return fitSlot(ctx, expr, formal.typeReturn, exprType);
	const nullRead = nullConstantOfRead(expr, exprType, formal);
	if (nullRead != expr) return fitSlot(ctx, nullRead, formal, nullRead.nodeType);
	const stored = storedTypeOfNullRead(expr, exprType, formal);
	if (stored != exprType) return fitSlot(ctx, expr, formal, stored);
	if (!holdsNumberLiteral(formal) && widenNumberLiteralType(exprType) != exprType) {
		const read = widenNumberLiteral(expr);
		return fitSlot(ctx, read, formal, read.nodeType);
	}
	if (dropsReadonlyView(exprType, formal)) { reportReadonlyDrop(ctx, exprType, formal, expr.location.line, expr.location.column); return expr; }
	const owned = fitOwnership(ctx, expr, formal, exprType);
	if (owned == null) return expr;
	if (owned != exprType) return fitSlot(ctx, expr, formal, owned);
	const sendable = fitSendable(ctx, expr, formal, exprType);
	if (sendable == null) return expr;
	if (sendable != exprType) return fitSlot(ctx, expr, formal, sendable);
	const noThrow = fitNoThrow(ctx, expr, formal, exprType);
	if (noThrow == null) return expr;
	if (noThrow != exprType) return fitSlot(ctx, expr, formal, noThrow);
	const viewed = viewRefusal(expr, formal);
	if (viewed != null) { addError(ctx, viewed, expr.location.line, expr.location.column); return expr; }
	if (isUnresolvedType(formal)) return expr;
	const formalHeld = formal.kind == TypeKind.Union ? unwrapRefNullUnion(formal) : formal;
	if (isUnknownType(formalHeld)) {
		const refusal = unknownRefusal(exprType);
		if (refusal != UnknownRefusal.None) {
			addError(ctx, unknownRefusalText(exprType, refusal), expr.location.line, expr.location.column);
			return expr;
		}
		const converted = convertIntoUnknown(expr, exprType, formal);
		if (converted != expr || isUnknownType(formal)) return converted;
	}
	if (exprType.kind == TypeKind.Unknown || isUnresolvedType(exprType)) {
		const collapsed = formal.kind == TypeKind.Union ? unwrapRefNullUnion(formal) : null;
		const unknownFamilyFormal = formal.kind == TypeKind.GenericParam
			|| (collapsed != null && (collapsed.kind == TypeKind.Unknown || isUnresolvedType(collapsed)));
		if (isUnknownType(exprType) && !unknownFamilyFormal) {
			addError(ctx, "unknown is not assignable to " + typeDisplayName(formal) + " — narrow with an explicit cast", expr.location.line, expr.location.column);
		}
		return expr;
	}
	if (exprType.kind == TypeKind.Never) return expr;
	if (exprType.kind == TypeKind.Void && formal.kind != TypeKind.Void
		&& formal.kind != TypeKind.GenericParam) {
		addError(ctx, "type 'void' is not assignable to type '" + typeDisplayName(formal)
			+ "' — a void call produces no value", expr.location.line, expr.location.column);
		return expr;
	}
	const constantFit = fitIntegerConstant(ctx, expr, exprType, formal);
	if (constantFit != null) return constantFit.nodeType == formal ? constantFit : fitNode(ctx, constantFit, formal, constantFit.nodeType);
	const carriedConstant = numericConstantForCarrier(expr, exprType, formal);
	if (carriedConstant != null) return fitNode(ctx, carriedConstant, formal, carriedConstant.nodeType);
	const payloadSlot = isMaybeType(formal) && formal.typeReturn != null && !isMaybeType(exprType) ? formal.typeReturn : formal;
	if (!hasGenericParams(formal) && !slotTakesValue(exprType, payloadSlot)) {
		const converted = tryApplyConverter(ctx, expr, exprType, formal);
		if (converted != null) return fitNode(ctx, converted, formal, converted.nodeType);
	}
	if (!hasGenericParams(formal) && !slotTakesValue(exprType, formal) && valueOfInPlace(ctx, expr, ReadNeed.Slot, formal)) {
		return fitNode(ctx, expr, formal, expr.nodeType);
	}
	const adopted = tryAdoptAnonStruct(ctx, expr, formal, exprType);
	if (adopted != null as unknown as Node) return adopted;
	const upcast = tryStructUpcast(expr, formal, exprType);
	if (upcast != null as unknown as Node) return upcast;
	if (instantiateGenericFnValue(ctx, expr, formal)) return fitNode(ctx, expr, formal, expr.nodeType);
	const thunk = synthClosureThunk(expr, formal, exprType, ctx);
	if (thunk != null as unknown as Node) return thunk;
	if (isMaybeType(formal)) {
		const widenedMaybe = widenMaybePayload(expr, formal, exprType);
		if (widenedMaybe != null as unknown as Node) return widenedMaybe;
		const payloadView = viewNullablePayload(ctx, expr, exprType, formal);
		if (payloadView != null) return payloadView;
	}
	// Implicit T → Maybe<T> coercion (Nim-parity `some(val)` / `none(T)`).
	// MUST run BEFORE the same-kind early return below — both Token and
	// Maybe<Token> have kind=Struct, so kind-equality alone wouldn't distinguish
	// them. Skip when expr is already Maybe-typed (passthrough like
	// `return otherMaybeFn()`).
	if (isMaybeType(formal) && formal.typeReturn != null && !isMaybeType(exprType)) {
		const unionFit = fitUnionIntoUnion(expr, exprType, formal);
		if (unionFit != null) return unionFit;
		if (isNominalMismatch(exprType, formal)) {
			addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal.typeReturn) + " | null"), expr.location.line, expr.location.column);
			return expr;
		}
		if (exprType.kind != TypeKind.Null && slotRefuses(exprType, formal.typeReturn)) {
			const kept = jsKeptRefusalReason(exprType, formal.typeReturn);
			if (kept != "") {
				addError(ctx, "Type '" + typeAsReadName(exprType) + "' is not assignable to " + kept, expr.location.line, expr.location.column);
				return expr;
			}
			addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal.typeReturn) + " | null") + explainStructuralPrefix(exprType, formal.typeReturn), expr.location.line, expr.location.column);
			return expr;
		}
		return synthMaybeWrap(expr, formal, exprType, ctx);
	}
	if (nullTakesSlot(expr, exprType, formal)) return expr;
	if (exprType.kind != TypeKind.GenericInstance && exprType.kind != TypeKind.Union && instantiatedUnionBehind(formal) != formal) {
		const widened = widenVariantToUnion(expr, formal, exprType, ctx);
		if (widened != null as unknown as Node) return widened;
	}
	// A variant value meeting a union formal converts HERE so every fit
	// position (var init, assign, return, ternary, call arg) shares the one
	// wrap — no position can forget it. Nilable pointer unions collapse to a
	// bare pointer and take no tag.
	if (formal.kind == TypeKind.Union && (exprType.kind != TypeKind.Union || isLiteralSet(exprType))
		&& unwrapRefNullUnion(formal) == null) {
		const widened = widenVariantToUnion(expr, formal, exprType, ctx);
		if (widened != null as unknown as Node) return widened;
		const numeric = fitNumericIntoUnion(ctx, expr, exprType, formal);
		if (numeric != null) return numeric;
		const hits = primitiveMemberHits(formal, unwrapRef(exprType));
		if (hits.length > 1) {
			addError(ctx, "a value of type '" + typeDisplayName(exprType) + "' matches more than one member of '" + typeDisplayName(formal) + "' ("
				+ typeDisplayName(formal.typeChildren[hits[0]]) + " and " + typeDisplayName(formal.typeChildren[hits[1]]) + ") — the member it is stored in is ambiguous",
				expr.location.line, expr.location.column);
			return expr;
		}
	}
	const variantRefusal = variantIntoObjectRefusal(expr, exprType, formal);
	if (variantRefusal != "") {
		addError(ctx, variantRefusal, expr.location.line, expr.location.column);
		return expr;
	}
	if ((formal.kind != TypeKind.Union || isLiteralSet(formal)) && (exprType.kind != TypeKind.Union || isLiteralSet(exprType))) {
		const projected = narrowUnionToVariant(expr, exprType);
		if (projected != null as unknown as Node) return fitNode(ctx, projected, formal, projected.nodeType);
	}
	const unionFit = fitUnionIntoUnion(expr, exprType, formal);
	if (unionFit != null) return unionFit;
	const numericRefusal = numericUnionRefusal(exprType, formal);
	if (numericRefusal != "") {
		addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal)) + numericRefusal, expr.location.line, expr.location.column);
		return expr;
	}
	if (isNominalMismatch(exprType, formal)) {
		addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal)), expr.location.line, expr.location.column);
		return expr;
	}
	if (formal.kind == exprType.kind && !isReinterpretUnsafe(exprType, formal)) {
		if (slotRefuses(exprType, formal)) reportNotAssignable(ctx, expr, exprType, formal);
		return expr;
	}
	if ((exprType.kind == TypeKind.String || exprType.kind == TypeKind.StringLiteral)
		&& formal.kind == TypeKind.CString) {
		refuseDanglingCString(ctx, expr, null);
		const convTok = createToken(TokenKind.Ident, "", expr.location.line);
		const convNode = createNode(NodeKind.HiddenStdConv, { convExpr: expr, convType: formal }, convTok);
		convNode.nodeType = formal;
		convNode.flags = convNode.flags.incl(NodeFlag.Sem);
		return convNode;
	}
	if (numericConvRefuses(exprType, formal)) {
		if (!isFittingNumericConstant(expr, formal)) {
			reportNumericConvConstAware(ctx, expr, exprType, formal, "");
			return expr;
		}
		const rounded = float32ConstantLiteral(expr, formal);
		return rounded != null ? rounded : wrapInConv(expr, formal);
	}
	// Narrowing integer conversion: wrap in HiddenStdConv
	if (isNarrowingIntConv(exprType, formal) || refusesIntConv(exprType, formal)) {
		const convTok = createToken(TokenKind.Ident, "", expr.location.line);
		const convNode = createNode(NodeKind.HiddenStdConv, { convExpr: expr, convType: formal }, convTok);
		convNode.nodeType = formal;
		convNode.flags = convNode.flags.incl(NodeFlag.Sem);
		return convNode;
	}
	if (isWideningInt64Conv(exprType, formal)) {
		const convTok = createToken(TokenKind.Ident, "", expr.location.line);
		const convNode = createNode(NodeKind.HiddenStdConv, { convExpr: expr, convType: formal }, convTok);
		convNode.nodeType = formal;
		convNode.flags = convNode.flags.incl(NodeFlag.Sem);
		return convNode;
	}
	if (formal.kind == TypeKind.Span && needsStdConv(exprType.kind == TypeKind.Ref && exprType.typeReturn != null ? exprType.typeReturn : exprType, formal)) return wrapInConv(expr, formal);
	if (isStructIntoPtr(exprType, formal)) {
		addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal)) + " — a struct value is not a pointer, and its address is never taken implicitly", expr.location.line, expr.location.column);
		return expr;
	}
	if (isStructIntoRef(exprType, formal) && slotRefuses(exprType, formal)) {
		addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal)) + " — a struct value is never copied into a new Ref implicitly; build one from a literal: '{ ...value }'", expr.location.line, expr.location.column);
		return expr;
	}
	if (!isEngineCheckMode() && isReinterpretUnsafe(exprType, formal)) {
		const order = unionOrderHint(exprType, formal);
		if (order != "") {
			addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal)) + order, expr.location.line, expr.location.column);
			return expr;
		}
		const wrap = returnReprRefusal(exprType, formal, wrappedFnText(expr)) + unownedElementsRefusal(exprType, formal);
		if (wrap != "") {
			addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal)) + wrap, expr.location.line, expr.location.column);
			return expr;
		}
		const shownSource = arrayDisplay(exprType);
		addError(ctx, notAssignableText(shownSource == typeDisplayName(exprType) ? typeAsReadName(exprType) : shownSource, arrayDisplay(formal)) + LAYOUT_DIFFERS_REASON + "; a raw cast would reinterpret, not convert (convert explicitly or declare a converter to '" + typeDisplayName(formal) + "')" + heldLayoutHint(exprType), expr.location.line, expr.location.column);
		return expr;
	}
	if (slotRefuses(exprType, formal)) {
		const numericMember = refusingNumericMember(exprType, formal);
		if (numericMember != null) {
			reportNumericConvConstAware(ctx, expr, exprType, numericMember, " into '" + typeDisplayName(formal) + "'");
		} else {
			reportNotAssignable(ctx, expr, exprType, formal);
		}
	}
	return expr;
}

function refusingNumericMember(exprType: Type, formal: Type): Type | null {
	if (!isNumeric(exprType) || formal.kind != TypeKind.Union || formal.typeChildren == null) return null;
	for (const member of formal.typeChildren) {
		if (member != null && isNumeric(member) && numericConvRefuses(exprType, member)) return member;
	}
	return null;
}

export function slotRefuses(exprType: Type, formal: Type): boolean {
	if (hasGenericParams(formal) || hasGenericParams(exprType)) return false;
	return !isAssignable(exprType, formal) && !convertsImplicitly(exprType, formal) && !arityAdapts(exprType, formal);
}

export function branchFitsSlot(ctx: CheckerContext, exprType: Type | null, formal: Type | null): boolean {
	if (exprType == null || formal == null) return true;
	if (isUnresolvedType(formal) || isUnknownType(formal) || formal.kind == TypeKind.GenericParam
		|| hasGenericParams(formal) || isMaybeType(formal)) return true;
	if (isUnresolvedType(exprType) || isUnknownType(exprType) || exprType.kind == TypeKind.Never) return true;
	return !slotRefuses(exprType, formal) || convertsBetween(ctx, exprType, formal) || hasValueOfProtocol(ctx, exprType);
}

export function variantIntoObjectRefusal(expr: Node, exprType: Type | null, formalIn: Type | null): string {
	const formal = skipModifier(formalIn);
	if (formal == null || exprType == null || formal.kind != TypeKind.Ref || isAtomicRef(formal) || formal.typeReturn == null) return "";
	const object = formal.typeReturn;
	if (object.kind != TypeKind.Struct || (object.sym != null && object.sym.symbolKind != SymbolKind.Interface)) return "";
	if (exprType.kind != TypeKind.Struct || declaredTagUnionOf(expr) == null) return "";
	const union = declaredInstanceOf(expr)!;
	const named = expr.kind == NodeKind.Identifier;
	const name = named ? (expr.data as IdentifierData).name : "value";
	const unionName = union.kind == TypeKind.Union && union.typeName != "" ? union.typeName : typeDisplayName(union);
	let tag = "";
	if (exprType.typeNames.length > 0) tag = " (" + exprType.typeNames[0] + ": " + typeDisplayName(exprType.typeChildren[0]) + ")";
	let shape = typeDisplayName(formal);
	if (shape.endsWith("; }")) shape = shape.slice(0, shape.length - 3) + " }";
	const share = isResult(union) || !union.typeFlags.has(TypeFlag.ValueUnion) ? "" : ", or declare '" + unionName + "' with 'type' to share it";
	return (named ? "'" + name + "'" : "the value") + " is a value of '" + unionName + "'" + tag + "; '" + shape + "' takes an object (a reference). Copy it with '{ ..."
		+ name + " }', take the parameter as '" + unionName + "'" + share + ".";
}

export const LAYOUT_DIFFERS_REASON = " — memory layout differs (pointer vs scalar, array element, shared field, or function signature repr)";

function notAssignableText(source: string, target: string): string {
	return "Type '" + source + "' is not assignable to type '" + target + "'";
}

function reportNotAssignable(ctx: CheckerContext, expr: Node, exprType: Type, formal: Type): void {
	const pointer = functionRefusalReason(exprType, formal);
	if (pointer != "") {
		addError(ctx, "Type '" + typeAsReadName(exprType) + "' is not assignable to " + pointer, expr.location.line, expr.location.column);
		return;
	}
	addError(ctx, notAssignableText(typeAsReadName(exprType), typeDisplayName(formal)) + returnReprRefusal(exprType, formal, wrappedFnText(expr)) + unownedElementsRefusal(exprType, formal) + explainStructuralPrefix(exprType, formal) + refDerefHint(expr, exprType, formal) + cstringIntoStringHint(exprType, formal), expr.location.line, expr.location.column);
}

export function cstringIntoStringHint(exprType: Type | null, formal: Type | null): string {
	if (exprType == null || formal == null || exprType.kind != TypeKind.CString || formal.kind != TypeKind.String) return "";
	return " — a cstring is a pointer the C side may overwrite or free, so it becomes a string only where you copy it: write 'as string'";
}

export function wrappedFnText(fn: Node): string {
	if (fn.kind == NodeKind.ArrowFunction || fn.kind == NodeKind.FunctionExpr) return "=>";
	return fn.kind == NodeKind.Identifier ? (fn.data as IdentifierData).name : "";
}

export function refDerefHint(expr: Node, exprType: Type | null, formal: Type | null): string {
	if (!isRefIntoValue(exprType, formal)) return "";
	if (expr.kind == NodeKind.Identifier) return " — a Ref is never dereferenced implicitly: write '" + (expr.data as IdentifierData).name + "[]'";
	return " — a Ref is never dereferenced implicitly: dereference it with '[]'";
}

function doubleFitsIntTarget(v: number, target: Type): boolean {
	return match (target.kind) {
		TypeKind.Int8   => v >= -128 && v < 128,
		TypeKind.Int16  => v >= -32768 && v < 32768,
		TypeKind.Int32  => v >= -2147483648 && v < 2147483648,
		TypeKind.Int64  => v >= -9223372036854775808.0 && v < 9223372036854775808.0,
		TypeKind.Uint8  => v >= 0 && v < 256,
		TypeKind.Uint16 => v >= 0 && v < 65536,
		TypeKind.Uint32 => v >= 0 && v < 4294967296,
		TypeKind.Uint64 => v >= 0 && v < 18446744073709551616.0,
		_ => false,
	};
}

const DOUBLES_ALL_INTEGRAL_FROM: number = 4503599627370496.0;
const FLOAT32_MAX: number = 3.4028234663852886e38;
const FLOAT32_ROUNDS_TO_INFINITY: number = 3.4028235677973366e38;

function isFloatSlot(t: Type): boolean {
	return t.kind == TypeKind.Float32 || t.kind == TypeKind.Float64 || t.kind == TypeKind.Number;
}

function ownedValueSlot(t: Type): Type {
	if ((t.kind == TypeKind.Sink || t.kind == TypeKind.Lent) && t.typeReturn != null) return ownedValueSlot(t.typeReturn);
	return t;
}

function doubleFitsInt(v: number, target: Type): boolean {
	if (!doubleFitsIntTarget(v, target)) return false;
	if (v >= DOUBLES_ALL_INTEGRAL_FROM || v <= -DOUBLES_ALL_INTEGRAL_FROM) return true;
	const truncated = v as int64;
	const back = truncated as float64;
	return back == v;
}

function float32Overflows(v: number): boolean {
	return (v >= FLOAT32_ROUNDS_TO_INFINITY || v <= -FLOAT32_ROUNDS_TO_INFINITY) && v != Infinity && v != -Infinity;
}

export function reportFloat32LiteralRange(ctx: CheckerContext, lit: Node): void {
	const v = (lit.data as NumberLiteralData).value;
	if (!float32Overflows(v)) return;
	addError(ctx, "number out of range: '" + floatValueText(v) + "' is outside the float32 range (±3.4028235e38) — float32 would hold Infinity; keep the value in a 'number'",
		lit.location.line, lit.location.column);
}

function intExactInMantissa(magnitude: uint64, mantissaBits: int32): boolean {
	let rest = magnitude;
	if (rest == 0) return true;
	while ((rest & 1) == 0) rest = rest >> 1;
	return (rest >> (mantissaBits as uint64)) == 0;
}

function constIsUnsignedHigh(folded: Node): boolean {
	return (folded.data as NumberLiteralData).intVal < 0 && folded.nodeType != null && isUnsignedIntegerType(folded.nodeType);
}

function constIntMagnitude(folded: Node): uint64 {
	const v = (folded.data as NumberLiteralData).intVal;
	return v >= 0 || constIsUnsignedHigh(folded) ? v as uint64 : 0 - (v as uint64);
}

function mantissaBitsOf(target: Type): int32 {
	return target.kind == TypeKind.Float32 ? 24 : 53;
}

function mantissaText(target: Type): string {
	return target.kind == TypeKind.Float32 ? "float32 has a 24-bit mantissa" : "a double has a 53-bit mantissa";
}

function foldedNumber(expr: Node): Node {
	const folded = constantLiteralOf(expr, 0);
	if (folded == null || folded.kind != NodeKind.NumberLiteral) return null as unknown as Node;
	return folded;
}

export function isFittingNumericConstant(expr: Node, target: Type): boolean {
	if (expr.nodeType != null && crossesCharBoundary(expr.nodeType, ownedValueSlot(target))) return false;
	if (isFittingIntLiteral(expr, target)) return true;
	const slot = ownedValueSlot(target);
	return isFloatSlot(slot) && isUntypedConstant(expr, 0) && constantFitsFloat(expr, slot);
}

export function float32ConstantLiteral(expr: Node, target: Type): Node {
	const none = null as unknown as Node;
	const slot = ownedValueSlot(target);
	if (slot.kind != TypeKind.Float32 || !isUntypedConstant(expr, 0)) return none;
	const folded = foldedNumber(expr);
	if (folded == null || !constHoldsFloat(folded)) return none;
	folded.nodeType = slot;
	return folded;
}

export function fitNumericIntoUnion(ctx: CheckerContext, expr: Node, exprType: Type, formal: Type): Node {
	const none = null as unknown as Node;
	const union = instantiatedUnionBehind(formal);
	if (union.kind != TypeKind.Union || exprType.kind == TypeKind.Union || hasGenericParams(union) || unwrapRefNullUnion(union) != null) return none;
	if (variantIndexInUnion(union, exprType) >= 0) return none;
	const members = implicitNumericMembers(exprType, union);
	if (members.length == 0) return none;
	if (members.length > 1) {
		addError(ctx, "implicit " + typeDisplayName(exprType) + " conversion into '" + typeDisplayName(formal) + "' fits both " + typeDisplayName(members[0])
			+ " and " + typeDisplayName(members[1]) + " — write an explicit 'as " + typeDisplayName(members[0]) + "' or 'as " + typeDisplayName(members[1]) + "'",
			expr.location.line, expr.location.column);
		return expr;
	}
	const widened = widenVariantToUnion(wrapInConv(expr, members[0]), formal, members[0], ctx);
	return widened != null ? widened : none;
}

function implicitNumericMembers(exprType: Type, formal: Type): Type[] {
	return formal.typeChildren == null ? [] as Type[] : numericMembersReached(exprType, formal.typeChildren);
}

function numericMembersReached(exprType: Type, candidates: readonly Unowned<Type>[]): Type[] {
	const members: Type[] = [];
	if (!isNumeric(exprType)) return members;
	let best = TypeRelation.None;
	for (const member of candidates) {
		if (member == null || !isNumeric(member) || numericConvRefuses(exprType, member)) continue;
		const rel = typeRelation(member, exprType);
		if (rel == TypeRelation.None || (rel as number) < (best as number)) continue;
		if ((rel as number) > (best as number)) {
			members.length = 0;
			best = rel;
		}
		members.push(member);
	}
	return members;
}

export function numericConstantForCarrier(expr: Node, exprType: Type | null, formal: Type | null): Node {
	const none = null as unknown as Node;
	if (formal == null || exprType == null || !isNumeric(exprType) || !slotRefuses(exprType, formal)) return none;
	const carrier = isMaybeType(formal) && formal.typeReturn != null ? formal.typeReturn : formal;
	if (carrier.kind != TypeKind.Union || carrier.typeChildren == null) return carrier == formal ? none : numericConstantForMember(expr, exprType, carrier);
	for (const member of carrier.typeChildren) {
		const fitted = numericConstantForMember(expr, exprType, member);
		if (fitted != null) return fitted;
	}
	return none;
}

function numericConstantForMember(expr: Node, exprType: Type, member: Type | null): Node {
	const none = null as unknown as Node;
	if (member == null || !isNumeric(member) || !numericConvRefuses(exprType, member) || !isFittingNumericConstant(expr, member)) return none;
	const folded = foldedNumber(expr);
	if (folded == null) return none;
	if (isIntegerType(member)) return typedIntegerLiteral((folded.data as NumberLiteralData).intVal, member, expr.location);
	folded.nodeType = member;
	return folded;
}

function constantFitsFloat(expr: Node, target: Type): boolean {
	const folded = foldedNumber(expr);
	if (folded == null) return false;
	if (constHoldsFloat(folded)) return target.kind != TypeKind.Float32 || !float32Overflows(constFloatValue(folded));
	return intExactInMantissa(constIntMagnitude(folded), mantissaBitsOf(target));
}

function intConstFitsInt(folded: Node, target: Type): boolean {
	if (constIsUnsignedHigh(folded)) return target.kind == TypeKind.Uint64;
	return foldedIntFits((folded.data as NumberLiteralData).intVal, target);
}

function intTargetRangeText(target: Type): string {
	return match (target.kind) {
		TypeKind.Int8   => "[-128, 127]",
		TypeKind.Int16  => "[-32768, 32767]",
		TypeKind.Int32  => "[-2147483648, 2147483647]",
		TypeKind.Int64  => "[-9223372036854775808, 9223372036854775807]",
		TypeKind.Uint8  => "[0, 255]",
		TypeKind.Uint16 => "[0, 65535]",
		TypeKind.Uint32 => "[0, 4294967295]",
		_ => "[0, 18446744073709551615]",
	};
}

function floatValueText(v: number): string {
	const text = "" + v;
	return text.indexOf(".") < 0 && text.indexOf("e") < 0 && text.indexOf("N") < 0 && text.indexOf("I") < 0 ? text + ".0" : text;
}

function declaredConstantName(expr: Node): string {
	if ((expr.kind == NodeKind.Identifier || expr.kind == NodeKind.MemberExpr) && expr.resolvedSym != null) return expr.resolvedSym.name;
	return "";
}

function constantRefusal(expr: Node, from: Type, target: Type): string {
	const asTarget = "an explicit 'as " + typeDisplayName(target) + "'";
	const folded = foldedNumber(expr);
	if (folded == null) return cLayoutSizeofRefusal(expr, asTarget);
	if (constHoldsFloat(folded)) {
		const v = constFloatValue(folded);
		const text = floatValueText(v);
		if (isIntegerType(target)) {
			if (v != v) return "cannot represent NaN — write " + asTarget;
			if (!doubleFitsIntTarget(v, target)) return text + " is outside " + intTargetRangeText(target) + " — write " + asTarget;
			if (!doubleFitsInt(v, target)) return "drops the fractional part of " + text + " — write " + asTarget;
			const spelled = expr.kind == NodeKind.NumberLiteral ? "write " + int64ToDecimal(v as int64) + ", or " : "write ";
			return "takes the float " + text + ", and a float never becomes an integer implicitly — " + spelled + asTarget;
		}
		if (target.kind != TypeKind.Float32) return "";
		if (float32Overflows(v)) return text + " is outside the float32 range (±3.4028235e38) — write " + asTarget;
		return typedConstantRefusal(expr, from, target, text);
	}
	const d = folded.data as NumberLiteralData;
	const text = constIsUnsignedHigh(folded) ? uint64ToDecimal(d.intVal as uint64) : int64ToDecimal(d.intVal);
	if (isIntegerType(target)) {
		if (!intConstFitsInt(folded, target)) return text + " is outside " + intTargetRangeText(target) + " — write " + asTarget;
		return typedConstantRefusal(expr, from, target, text);
	}
	if (!isFloatSlot(target)) return "";
	if (!intExactInMantissa(constIntMagnitude(folded), mantissaBitsOf(target))) {
		return "cannot hold " + text + " exactly (" + mantissaText(target) + ") — write " + asTarget;
	}
	return typedConstantRefusal(expr, from, target, text);
}

function cLayoutSizeofRefusal(expr: Node, asTarget: string): string {
	if (expr.kind != NodeKind.SizeofExpr) return "";
	const d = expr.data as SizeofExprData;
	if (d.sizeofResolved == null || !layoutFromC(d.sizeofResolved)) return "";
	return "takes 'sizeof " + d.sizeofType + "', which is not a constant: '" + d.sizeofType + "' has C's layout, which msc folds only on the C backend "
		+ "for a header struct whose every field translates exactly (no bitfield, anonymous, packed or aligned member), so only the C compiler knows its size — write " + asTarget;
}

function typedConstantRefusal(expr: Node, from: Type, target: Type, text: string): string {
	if (isUntypedConstant(expr, 0)) return "";
	const name = declaredConstantName(expr);
	const subject = name != "" ? "'" + name + "' is declared " + typeDisplayName(from) : "the constant is typed " + typeDisplayName(from);
	return numericRefusalReason(from, target) + " — " + subject + ", so its type decides, not its value " + text
		+ "; write an explicit 'as " + typeDisplayName(target) + "'" + (name != "" ? ", or declare '" + name + "' without a type" : "");
}

// Walk through TypeAssertion chain to check if core expression is NullLiteral.
// Matches: null, null as unknown, null as unknown as T, etc.
function isNullAssertion(node: Node): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.NullLiteral) return true;
	if (node.kind == NodeKind.TypeAssertion) {
		return isNullAssertion((node.data as TypeAssertionData).asExpr);
	}
	return false;
}

export function isGeneratorRoutine(flags: string): boolean {
	return routineFlagSet(flags).has(RoutineFlag.Generator);
}

function asyncIteratorOf(ctx: CheckerContext, elem: Type, at: SourceLocation): Type {
	const sym = stdSymbol(ctx, "AsyncIterator");
	if (sym == null) throw new Error("internal: the prelude declares no AsyncIterator for an async generator");
	ensureShaped(sym, ctx);
	return genericInstanceOf(ctx, sym, symGenericParams(sym), [elem], at.line, at.column);
}

export function settleYields(ctx: CheckerContext, name: string, at: SourceLocation, flags: string): Type {
	const isAsync = routineFlagSet(flags).has(RoutineFlag.Async);
	if (ctx.inferredReturn.kind == TypeKind.Inferred) {
		addError(ctx, "cannot infer what generator '" + name + "' yields: it has no 'yield' with a value; annotate its return type as " + (isAsync ? "AsyncIterator<T>" : "Iterator<T>"), at.line, at.column);
		return errorType();
	}
	const elem = closureStorageType(ctx.inferredReturn);
	const returns: Node[] = [];
	for (const y of ctx.inferredReturnStmts) {
		if (y.kind == NodeKind.ReturnStmt) {
			returns.push(y);
			continue;
		}
		const yd = y.data as YieldExprData;
		yd.yieldArg = fitJoinedBranch(ctx, yd.yieldArg, elem);
	}
	ctx.inferredReturnStmts = [];
	const returned = joinedReturnValue(ctx, returns);
	if (returned != null) return stdIteratorOf(ctx, isAsync ? "ReturningAsyncIterator" : "ReturningIterator", [elem, returned], at);
	return isAsync ? asyncIteratorOf(ctx, elem, at) : createIterator(elem);
}

// The R an unannotated generator's returns give its result, as an unannotated function joins its return values:
// a bare `return;` among valued ones adds null, and none with a value leaves it a plain Iterator<T>.
function joinedReturnValue(ctx: CheckerContext, returns: Node[]): Type | null {
	const valued: Type[] = [];
	let bare = false;
	for (const rs of returns) {
		const arg = (rs.data as ReturnStmtData).argument;
		if (arg == null) bare = true;
		else if (arg.nodeType != null && !isUnresolvedType(arg.nodeType)) valued.push(arg.nodeType);
	}
	if (valued.length == 0) return null;
	if (bare) valued.push(nullType());
	const joined = closureStorageType(valued.length == 1 ? valued[0] : joinBranchTypes(valued));
	if (isUnresolvedType(joined)) return null;
	for (const rs of returns) {
		const rsd = rs.data as ReturnStmtData;
		let arg = rsd.argument;
		if (arg == null) {
			arg = createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, rs.location);
			arg.nodeType = nullType();
		}
		rsd.argument = fitJoinedBranch(ctx, arg, joined);
	}
	return joined;
}

function stdIteratorOf(ctx: CheckerContext, name: string, args: Unowned<Type>[], at: SourceLocation): Type {
	const sym = stdSymbol(ctx, name);
	if (sym == null) throw new Error("internal: the prelude declares no " + name + " for a generator that returns a value");
	ensureShaped(sym, ctx);
	return genericInstanceOf(ctx, sym, symGenericParams(sym), args, at.line, at.column);
}

import { makeSymbol, hasFlag, RoutineFlag, routineFlagSet } from "./symbol";

function declaredStruct(name: string, names: string[], types: Unowned<Type>[], isValue: boolean): Type {
	const t = createStruct(name, names, types, isValue);
	t.sym = makeSymbol(name, SymbolKind.Struct, t, false);
	return t;
}

test "a union of two structs stores its tag" {
	const p = declaredStruct("P", ["a"], [int32Type()], false);
	const q = declaredStruct("Q", ["b"], [int32Type()], false);
	assert storesUnionTag(createUnion([p, q]));
}

test "the assignability diagnostic parenthesises the element of an array of a union or a function" {
	const optional = createUnion([stringType(), nullType()]);
	assert arrayDisplay(createRef(createArray(optional))) == "(string | null)[]", arrayDisplay(createRef(createArray(optional)));
	assert arrayDisplay(createReadonlyArray(createRef(createArray(optional)))) == "readonly (string | null)[]", arrayDisplay(createReadonlyArray(createRef(createArray(optional))));
	const fn = createRef(createArray(createFunction([int32Type()], ["x"], int32Type())));
	assert arrayDisplay(fn) == "((x: int32) => int32)[]", arrayDisplay(fn);
	assert arrayDisplay(createRef(createArray(stringType()))) == "string[]";
}

test "a union of two numbers stores its tag" {
	assert storesUnionTag(createUnion([int32Type(), float64Type()]));
}

test "a union with a shared literal discriminant keeps no tag" {
	const a = declaredStruct("A", ["kind"], [createStringLiteral("a")], false);
	const b = declaredStruct("B", ["kind"], [createStringLiteral("b")], false);
	assert !storesUnionTag(createUnion([a, b]));
}

test "a union whose members the value names keeps no tag" {
	assert !storesUnionTag(createUnion([numberType(), stringType()]));
	const p = declaredStruct("P", ["a"], [int32Type()], false);
	assert !storesUnionTag(createUnion([p, stringType()]));
}

import { spellsTopLevelOperator, signatureText, createFunction, createReadonlyArray, getElementType, createNumberLiteral, layoutFromC, unwrapRefBase, classBodyOf, declaredBasesOf, hasTypeIdentity } from "./types";

test "an as into a literal union is checked only when the source can hold a value outside it" {
	const narrow = createUnion([createStringLiteral("a"), createStringLiteral("b")]);
	const wide = createUnion([createStringLiteral("a"), createStringLiteral("b"), createStringLiteral("c")]);
	assert assertionNarrows(wide, narrow);
	assert assertionNarrows(stringType(), narrow);
	assert !assertionNarrows(narrow, wide);
	assert !assertionNarrows(createStringLiteral("a"), narrow);
	const narrowN = createUnion([createNumberLiteral("1", int32Type()), createNumberLiteral("2", int32Type())]);
	const wideN = createUnion([createNumberLiteral("1", int32Type()), createNumberLiteral("2", int32Type()), createNumberLiteral("3", int32Type())]);
	assert assertionNarrows(wideN, narrowN);
	assert assertionNarrows(int32Type(), narrowN);
	assert !assertionNarrows(narrowN, wideN);
	assert !assertionNarrows(createNumberLiteral("2", int32Type()), narrowN);
	assert !assertionNarrows(createMaybeType(narrow), createMaybeType(wide));
	assert assertionNarrows(createMaybeType(wide), createMaybeType(narrow));
}

function isOwnedElementArray(t: Type): boolean {
	return t.kind == TypeKind.Array && isOwnedRef(t.typeReturn);
}

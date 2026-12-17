// Type Compatibility - table-driven assignability checking

import { membersOf } from "./unitsInCheck";
import { Type, TypeKind, TypeFlag, SymbolKind, CallingConvention, Node, NodeKind, NodeFlag, MethodDeclData, DecoratedDeclData } from "../ast/node";
import { makeSymbol, classDeclNodeOf } from "./symbol";
import { iteratorSlotView, cConventionReturnDiffers, isJsKeptFunction, isNoThrowFunction, withoutNullMember, isLiteralKind, positionalFieldsOf, signatureText, paramModeWord, isReadonlyArray, createReadonlyArray, noteHeldBeyond, classDistance, isNumeric, createPromise, neverType, isIntegerType, isFloatType, integerRank, skipModifier, numberType, stringType, booleanType, voidType, nullType, inferredType, createPrimitive, createArray, createFunction, createStruct, createUnion, createEnum, createResult, createRef, createPtr, createCursor, createDistinct, createGenericParam, createSizedArray, createSpan, createEnumLiteral, getMinArity, isAtomicRef, isReadonlyView, createReadonlyView, propagateReadonlyView, isAllStringLiteralUnion, isBrandDistinct, distinctWidenBody, unwrapRefBase, isMaybeType, unwrapRef, isTagCarriedUnion, isPrimitiveUnionMember, primitiveMemberIndexInUnion, peelToStruct, peelTransparentInstance, hasGenericParams, unwrapRefNullUnion, createBitSet, isUnresolvedType, isUnknownType, unknownType, isNonPrimitiveType, unknownRefusal, UnknownRefusal, substituteParams, typeDisplayName, isValuePointee, classAncestorInstance, isAwaitable, variantKeyMember, literalUnionBase, numberLiteralBase, storesNothing, createBooleanLiteral, int32Type, classBodyOf, derivesFromClass, peelToStructOrUnion, isVarargs, unwrapVarargs, UnifyBindings, instantiatedUnionBehind, createUnifyBindings, sameDeclaredSym, isOwnedRef, isUnownedSlot, withoutUnowned, isOutParam, isStringLike, isArrayType, typedArrayElement, nullableUnionOf, heldAt, functionSlotOf } from "./types";
import { resolveRuntimeDir } from "../utils/path";
import { join } from "std/fs/path";


function isOpenElement(t: Type): boolean {
	return match (t.kind) {
		TypeKind.Unknown | TypeKind.None | TypeKind.Inferred | TypeKind.Never | TypeKind.Null
			| TypeKind.GenericParam | TypeKind.TypeReference => true,
		_ => hasGenericParams(t),
	};
}

function isUntypedPointer(t: Type): boolean {
	return t.kind == TypeKind.Ptr && t.typeReturn != null && t.typeReturn.kind == TypeKind.Void;
}

function sameElement(rc: RelationClosure, a: Type | null, b: Type | null): boolean {
	if (a == null || b == null) return true;
	if (!sameElementCounting(a, b)) return false;
	if (sameType(a, b)) return true;
	if (heldAsUnknown(a, b) || heldAsUnknown(b, a)) return false;
	if (isOpenElement(a) || isOpenElement(b)) return isAssignableIn(rc, a, b);
	const aDouble = a.kind == TypeKind.Number || a.kind == TypeKind.Float64;
	const bDouble = b.kind == TypeKind.Number || b.kind == TypeKind.Float64;
	return aDouble && bDouble;
}

// ===== Assignability =====

// A reference array/span/ptr is assigned by a raw payload cast — no per-element
// conversion runs. So numeric elements of different C width (int32 vs number)
// would be reinterpreted, not converted → OOB/garbage. Require matching repr.
function sameInstanceArg(rc: RelationClosure, a: Type | null, b: Type | null): boolean {
	if (a != null && b != null && (isLiteralKind(a) || isLiteralKind(b))) return sameType(a, b);
	return sameElement(rc, a, b);
}

function holdsOnlyLiterals(t: Type): boolean {
	if (t.kind != TypeKind.Union) return isLiteralKind(t);
	if (t.typeChildren.length == 0) return false;
	for (const member of t.typeChildren) {
		if (member == null || !isLiteralKind(member)) return false;
	}
	return true;
}

function readElementOf(elem: Type | null): Type | null {
	const held = elem != null && elem.kind == TypeKind.Cursor && elem.typeReturn != null ? elem.typeReturn : elem;
	return held != null && isReadonlyView(held) && held.mutableView != null ? held.mutableView : held;
}

// A read-only container is only read, so a Cursor or view element fits by the element it holds, and a strong
// element fits where it is read as Unowned.
function readElementsFit(rc: RelationClosure, source: Type, target: Type): boolean {
	const elem = readElementOf(source.typeReturn);
	const want = readElementOf(target.typeReturn);
	const read = elem != null && want != null && isUnownedSlot(want) && !isUnownedSlot(elem) ? withoutUnowned(want) : want;
	return sameElementRepr(elem, read) && (sameElement(rc, elem, read) || literalValuesRead(rc, elem, read));
}

// A literal element is a value nothing can retag through a read-only view, so the view may read it as its wider type.
function literalValuesRead(rc: RelationClosure, elem: Type | null, want: Type | null): boolean {
	return elem != null && want != null && holdsOnlyLiterals(elem) && isAssignableIn(rc, elem, want) && !fieldReprMismatchIn(rc, elem, want);
}

function sameElementRepr(a: Type | null, b: Type | null): boolean {
	if (a == null || b == null) return true;
	if (!isNumeric(a) || !isNumeric(b)) return true;
	if (a.kind == b.kind) return true;
	const aDouble = a.kind == TypeKind.Number || a.kind == TypeKind.Float64;
	const bDouble = b.kind == TypeKind.Number || b.kind == TypeKind.Float64;
	return aDouble && bDouble;
}

// True only when source→target would raw-cast memory whose repr differs — a
// reinterpret, not a conversion. Two classes, same argument (no per-element /
// per-field conversion runs on a raw cast):
//  - container elements: int32[] → number[] (4B stride read as 8B → OOB)
//  - structurally-assigned object fields SHARED BY NAME: a union field's C tag
//    is the member index and its payload width is the member repr, so
//    union(number|string) → union(float32|string) reinterprets both; numeric
//    fields must share C width. Fields present on only one side are ignored —
//    this must not become a general assignability gate (terminal fitNode scope).
export function isNominalType(t: Type | null): boolean {
	const s = skipModifier(t);
	if (s == null) return false;
	if (s.kind == TypeKind.Enum || s.kind == TypeKind.EnumLiteral || s.kind == TypeKind.Distinct || s.kind == TypeKind.Set) return true;
	return s.kind == TypeKind.GenericInstance && s.typeExtra != null && s.typeExtra.kind == TypeKind.Distinct;
}

export function isNominalMismatch(source: Type | null, target: Type | null): boolean {
	if (source == null || target == null) return false;
	if (source.kind == TypeKind.Null) return false;
	if (isMaybeType(target) && !isMaybeType(source)) return isNominalMismatch(source, target.typeChildren[0]);
	if (!isNominalType(source) && !isNominalType(target)) return false;
	return !isAssignable(source, target);
}

export function isReinterpretUnsafe(source: Type | null, target: Type | null): boolean {
	return isReinterpretUnsafeIn(createRelationClosure(), source, target);
}

function isReinterpretUnsafeIn(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	if (source == null || target == null) return false;
	if (pairOnStack(rc.reprSources, rc.reprTargets, source, target)) return false;
	if (rc.reprSources.length >= RELATION_MAX_DEPTH) return true;
	rc.reprSources.push(source);
	rc.reprTargets.push(target);
	const result = isReinterpretUnsafeInner(rc, source, target);
	rc.reprSources.pop();
	rc.reprTargets.pop();
	return result;
}

function isReinterpretUnsafeInner(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	source = skipModifier(source);
	target = skipModifier(target);
	if (source == null || target == null) return false;
	if (source.kind == TypeKind.Ref && target.kind == TypeKind.Ref) {
		return isReinterpretUnsafeIn(rc, source.typeReturn, isReadonlyView(target) ? createReadonlyView(target.typeReturn) : target.typeReturn);
	}
	// Nullable-ref (`X | null`) stores/reads the pointer as X — peel to the
	// non-null member so enforcement reaches through nullable fields/slots.
	if (target.kind == TypeKind.Union && source.kind != TypeKind.Union && source.kind != TypeKind.Null) {
		const tn = nonNullMemberOfNullable(target);
		if (tn != null) return isReinterpretUnsafeIn(rc, source, tn);
	}
	if (source.kind == TypeKind.Union && target.kind != TypeKind.Union) {
		const sn = nonNullMemberOfNullable(source);
		if (sn != null) return isReinterpretUnsafeIn(rc, sn, target);
	}
	if ((isPointerShapedRepr(source) && isScalarRepr(target))
		|| (isScalarRepr(source) && isPointerShapedRepr(target))) return true;
	if (isStructIntoPtr(source, target)) return true;
	if (source.kind == TypeKind.Array && target.kind == TypeKind.Ref
		&& target.typeReturn != null && target.typeReturn.kind == TypeKind.Array) return true;
	if (source.kind == TypeKind.Ref && source.typeReturn != null
		&& source.typeReturn.kind == TypeKind.Array && target.kind == TypeKind.Array) return true;
	if (source.kind != target.kind) return false;
	if (source.kind == TypeKind.Ptr && isUntypedPointer(target)) return false;
	if (source.kind == TypeKind.Array || source.kind == TypeKind.Span
		|| source.kind == TypeKind.Ptr || source.kind == TypeKind.SizedArray) {
		const elem = readElementOf(source.typeReturn);
		const want = readElementOf(target.typeReturn);
		if (!sameElementRepr(elem, want)) return true;
		if (!sameElement(rc, elem, want) && !(isReadonlyView(target) && literalValuesRead(rc, elem, want))) return true;
		return isReinterpretUnsafeIn(rc, elem, want);
	}
	// Closures are raw-copied msClosure structs and the call site casts fn to the
	// DECLARED signature — a numeric-repr mismatch in return/params calls through
	// the wrong ABI (Nim tyProc: params AND return invariant, procParamTypeRel).
	if (source.kind == TypeKind.Function) {
		if (fnSlotReprMismatch(rc, source.typeReturn, target.typeReturn)) return true;
		const tParams = target.typeChildren;
		let fi = 0;
		for (const sp of source.typeChildren) {
			if (fi < tParams.length && fnSlotReprMismatch(rc, sp, tParams[fi])) return true;
			fi += 1;
		}
		return false;
	}
	if (source.kind == TypeKind.Struct) {
		if (source == target) return false;
		if (sameNominal(source, target) && !source.typeFlags.has(TypeFlag.DuVariant)) return false;
		const sNames = source.typeNames;
		const sChildren = source.typeChildren;
		const tChildren = target.typeChildren;
		let ti = 0;
		for (const tProp of target.typeNames) {
			let si = 0;
			for (const sProp of sNames) {
				if (sProp == tProp && si < sChildren.length && ti < tChildren.length) {
					if (storesNothing(source, sChildren[si]) != storesNothing(target, tChildren[ti])) return true;
					if (fieldReprMismatchIn(rc, sChildren[si], tChildren[ti])) return true;
					if (isReinterpretUnsafeIn(rc, sChildren[si], tChildren[ti])) return true;
				}
				si += 1;
			}
			ti += 1;
		}
		return false;
	}
	return false;
}

export function isStructIntoPtr(source: Type | null, target: Type | null): boolean {
	const s = skipModifier(source);
	let t = skipModifier(target);
	if (t != null && t.kind == TypeKind.Union) t = nonNullMemberOfNullable(t);
	return s != null && t != null && s.kind == TypeKind.Struct && t.kind == TypeKind.Ptr;
}

export function isRefIntoValue(source: Type | null, target: Type | null): boolean {
	const s = skipModifier(source);
	let t = skipModifier(target);
	if (t != null && t.kind == TypeKind.Union) t = nonNullMemberOfNullable(t);
	return s != null && t != null && s.kind == TypeKind.Ref && !isAtomicRef(s) && s.typeReturn != null
		&& isValuePointee(s.typeReturn) && t.kind != TypeKind.Ref && t.kind != TypeKind.Ptr;
}

export function isStructIntoRef(source: Type | null, target: Type | null): boolean {
	const s = skipModifier(source);
	let t = skipModifier(target);
	if (t != null && t.kind == TypeKind.Union) t = nonNullMemberOfNullable(t);
	return s != null && t != null && s.kind == TypeKind.Struct && t.kind == TypeKind.Ref
		&& !isAtomicRef(t) && t.typeReturn != null && isValuePointee(t.typeReturn);
}

function isPointerShapedRepr(t: Type | null): boolean {
	if (t == null) return false;
	return t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr
		|| t.kind == TypeKind.Array || t.kind == TypeKind.Span
		|| t.kind == TypeKind.SizedArray || t.kind == TypeKind.Function;
}

function isScalarRepr(t: Type | null): boolean {
	if (t == null) return false;
	if (isNumeric(t)) return true;
	return t.kind == TypeKind.Boolean || t.kind == TypeKind.BooleanLiteral
		|| t.kind == TypeKind.Enum || t.kind == TypeKind.EnumLiteral;
}

// msString-repr family: string, string literals, and pure string-literal unions
// (codegen collapses the latter to msString — genUnionType allStrLit arm).
function isStringRepr(t: Type): boolean {
	return t.kind == TypeKind.String || t.kind == TypeKind.StringLiteral || isAllStringLiteralUnion(t);
}

// The non-null member of a 2-member `X | null` union, or null if not that shape.
export function nonNullMemberOfNullable(t: Type | null): Type | null {
	if (t == null || t.kind != TypeKind.Union) return null;
	if (t.typeChildren.length != 2) return null;
	const a = t.typeChildren[0];
	const b = t.typeChildren[1];
	if (a == null || b == null) return null;
	if (b.kind == TypeKind.Null && a.kind != TypeKind.Null) return a;
	if (a.kind == TypeKind.Null && b.kind != TypeKind.Null) return b;
	return null;
}

// A union slot's repr: tag = member index, payload = member C type. Members must
// pair up kind-for-kind (literal kinds collapse to their runtime kind; number ≡
// float64) or the blit re-tags into a different layout.
function unionSlotReprMismatch(rc: RelationClosure, a: Type | null, b: Type | null): boolean {
	a = skipModifier(a);
	b = skipModifier(b);
	if (a == null || b == null) return false;
	if (a.kind == TypeKind.GenericParam || b.kind == TypeKind.GenericParam) return false;
	if (isStringRepr(a) && isStringRepr(b)) return false;
	if (isNumeric(a) && isNumeric(b)) return !sameElementRepr(a, b);
	const ak = a.kind == TypeKind.StringLiteral ? TypeKind.String
		: (a.kind == TypeKind.BooleanLiteral ? TypeKind.Boolean : (a.kind == TypeKind.NumberLiteral ? numberLiteralBase(a).kind : a.kind));
	const bk = b.kind == TypeKind.StringLiteral ? TypeKind.String
		: (b.kind == TypeKind.BooleanLiteral ? TypeKind.Boolean : (b.kind == TypeKind.NumberLiteral ? numberLiteralBase(b).kind : b.kind));
	if (ak != bk) return true;
	if (a.kind == TypeKind.Union) {
		if (a.typeChildren.length != b.typeChildren.length) return true;
		let i = 0;
		while (i < a.typeChildren.length) {
			if (unionSlotReprMismatch(rc, a.typeChildren[i], b.typeChildren[i])) return true;
			i += 1;
		}
		return false;
	}
	if (a.kind == TypeKind.Struct) return isReinterpretUnsafeIn(rc, a, b);
	return false;
}

function unionTagSlotFits(a: Type | null, b: Type | null): boolean {
	a = skipModifier(a);
	b = skipModifier(b);
	if (a == null || b == null) return false;
	if (a.kind == TypeKind.GenericParam || b.kind == TypeKind.GenericParam) return true;
	if (isStringRepr(a) && isStringRepr(b)) return true;
	if (isNumeric(a) || isNumeric(b)) return isNumeric(a) && isNumeric(b) && sameType(a, b);
	if (unionSlotReprMismatch(createRelationClosure(), a, b)) return false;
	return isAssignable(a, b) && !isReinterpretUnsafe(a, b);
}

function isTaggedUnion(t: Type): boolean {
	return t.kind == TypeKind.Union && literalUnionBase(t) == null && unwrapRefNullUnion(t) == null;
}

export function unionOrderHint(source: Type | null, target: Type | null): string {
	let s = skipModifier(source);
	let t = skipModifier(target);
	if (s != null && t != null && isMaybeType(s) && isMaybeType(t)) {
		s = skipModifier(s.typeReturn);
		t = skipModifier(t.typeReturn);
	}
	if (s == null || t == null || !isTaggedUnion(s) || !isTaggedUnion(t)) return "";
	if (s.typeChildren.length != t.typeChildren.length) return "";
	let reordered = false;
	for (let i = 0; i < s.typeChildren.length; i += 1) {
		let found = false;
		for (const member of t.typeChildren) {
			if (unionTagSlotFits(s.typeChildren[i], member)) { found = true; break; }
		}
		if (!found) return "";
		if (!unionTagSlotFits(s.typeChildren[i], t.typeChildren[i])) reordered = true;
	}
	if (!reordered) return "";
	return " — the same members in another order: a union value's tag is its member's position, so the value would be misread; write the union in one order (a shared type alias)";
}

// Field-level repr gate for structurally-compatible objects. Lenient outside the
// union/numeric classes — everything else is either caught by the recursive
// isReinterpretUnsafe walk or is an intentional divergence (Ref→Ptr cursor).
export function fieldReprMismatch(a: Type | null, b: Type | null): boolean {
	return fieldReprMismatchIn(createRelationClosure(), a, b);
}

function fieldReprMismatchIn(rc: RelationClosure, a: Type | null, b: Type | null): boolean {
	a = skipModifier(a);
	b = skipModifier(b);
	if (a == null || b == null) return false;
	if (a.kind == TypeKind.GenericParam || b.kind == TypeKind.GenericParam) return false;
	if (isStringRepr(a) && isStringRepr(b)) return false;
	if (a.kind == TypeKind.NumberLiteral) return fieldReprMismatchIn(rc, numberLiteralBase(a), b);
	if (b.kind == TypeKind.NumberLiteral) return fieldReprMismatchIn(rc, a, numberLiteralBase(b));
	const openA = openNullableUnionPayload(a, b);
	if (openA != null) return fieldReprMismatchIn(rc, openA, b.typeReturn);
	const openB = openNullableUnionPayload(b, a);
	if (openB != null) return fieldReprMismatchIn(rc, a.typeReturn, openB);
	if (a.kind == TypeKind.Union && b.kind == TypeKind.Union) {
		if (a.typeChildren.length != b.typeChildren.length) return true;
		let i = 0;
		while (i < a.typeChildren.length) {
			if (unionSlotReprMismatch(rc, a.typeChildren[i], b.typeChildren[i])) return true;
			i += 1;
		}
		return false;
	}
	if (a.kind == TypeKind.Union || b.kind == TypeKind.Union) return true;
	if (isNumeric(a) && isNumeric(b)) return !sameElementRepr(a, b);
	return false;
}

// An array layer costs two frames; 256 keeps the 50 nested instantiations the checker admits comparable.
const RELATION_MAX_DEPTH = 256;

interface RelationClosure {
	assignSources: Cursor<Readonly<Type>>[];
	assignTargets: Cursor<Readonly<Type>>[];
	relationFormals: Cursor<Readonly<Type>>[];
	relationActuals: Cursor<Readonly<Type>>[];
	reprSources: Cursor<Readonly<Type>>[];
	reprTargets: Cursor<Readonly<Type>>[];
}

function createRelationClosure(): RelationClosure {
	return { assignSources: [], assignTargets: [], relationFormals: [], relationActuals: [], reprSources: [], reprTargets: [] };
}

function pairOnStack(sources: Readonly<Cursor<Readonly<Type>>[]>, targets: Readonly<Cursor<Readonly<Type>>[]>, source: Readonly<Type | null>, target: Readonly<Type | null>): boolean {
	for (let i = 0; i < sources.length; i += 1) {
		if (sources[i] == source && targets[i] == target) return true;
	}
	return false;
}

let _isaCount: float64 = 0;
export function isAssignableProfile(): float64[] { return [_isaCount]; }
function literalHoldsFields(literal: Type, shape: Type): boolean {
	const s = unwrapRefBase(literal);
	const t = unwrapRefBase(shape);
	if (s.kind != TypeKind.Struct || t.kind != TypeKind.Struct || !isAnonLiteralName(s.typeName)) return false;
	for (let i = 0; i < t.typeNames.length; i += 1) {
		const at = s.typeNames.indexOf(t.typeNames[i]);
		if (at < 0 || at >= s.typeChildren.length || i >= t.typeChildren.length) return false;
		if (!isAssignable(s.typeChildren[at], t.typeChildren[i]) && !literalHoldsFields(s.typeChildren[at], t.typeChildren[i])) return false;
	}
	return true;
}

export function unmetConstraint(param: Type, bound: Type, params: Type[], types: readonly Unowned<Type>[]): Type | null {
	if (bound == null || bound.kind == TypeKind.Error || isUnresolvedType(bound) || isUnknownType(bound) || hasGenericParams(bound)) return null;
	const raw = param.typeExtra;
	if (raw == null) return null;
	const constraint = substituteParams(raw, params, types);
	if (constraint == null || isUnresolvedType(constraint) || hasGenericParams(constraint)) return null;
	return meetsConstraint(bound, constraint) ? null : constraint;
}

function meetsConstraint(bound: Type, constraint: Type): boolean {
	if (isAssignable(bound, constraint) || fitsArrayConstraint(bound, constraint) || literalHoldsFields(bound, constraint) || holdsConstraintMembers(bound, constraint)) return true;
	if (constraint.kind == TypeKind.Union && constraint.typeChildren.some((member: Type): boolean => fitsArrayConstraint(bound, member))) return true;
	if (bound.kind != TypeKind.Union || bound.typeChildren.length == 0) return false;
	for (const member of bound.typeChildren) {
		if (member == null || !meetsConstraint(member, constraint)) return false;
	}
	return true;
}

// The member type a built-in value carries without a declaration, or null.
export function builtinMemberType(objType: Type, property: string): Type | null {
	if (property == "length" && (objType.kind == TypeKind.Array || objType.kind == TypeKind.SizedArray || objType.kind == TypeKind.Span
		|| isStringLike(objType) || objType.kind == TypeKind.CString)) return int32Type();
	return null;
}

// A generic is instantiated per type argument, so a constraint only asks that the argument
// has each member, by name, with a type that fits; no value crosses into a slot of another layout.
// The body may write a declared member through the constraint's type, so that type must fit back
// into the member and the member must hold no narrower value; an actor's fields are no members.
function holdsConstraintMembers(bound: Type, constraint: Type): boolean {
	const shape = peelToStructOrUnion(constraint);
	const source = skipModifier(bound);
	if (shape == null || source == null || shape.kind != TypeKind.Struct || isMaybeType(source)) return false;
	if (classBodyOf(constraint) != null && missingRoutine(source, constraint) != "") return false;
	const body = unwrapRefBase(source);
	if (isActorDecl(body)) return false;
	for (let i = 0; i < shape.typeNames.length && i < shape.typeChildren.length; i += 1) {
		const want = shape.typeChildren[i];
		const builtin = builtinMemberType(body, shape.typeNames[i]);
		if (builtin != null) {
			if (!isAssignable(builtin, want)) return false;
			continue;
		}
		const at = body.kind == TypeKind.Struct ? body.typeNames.indexOf(shape.typeNames[i]) : -1;
		if (at < 0 || at >= body.typeChildren.length) return false;
		const have = body.typeChildren[at];
		if (!isAssignable(have, want) || !isAssignable(want, have)) return false;
		if (heldAt(body, at as int32) != null && heldAt(shape, i as int32) == null) return false;
	}
	return true;
}

function fitsArrayConstraint(bound: Type, array: Type): boolean {
	const held = unwrapRef(array);
	if (held.kind != TypeKind.Array || held.typeReturn == null) return false;
	if (bound.kind != TypeKind.Tuple) return isUnknownType(held.typeReturn) && isArrayType(bound) && (isReadonlyArray(array) || !isReadonlyArray(bound));
	if (isUnknownType(held.typeReturn)) return true;
	for (const element of bound.typeChildren) {
		if (!isAssignable(element, held.typeReturn)) return false;
	}
	return true;
}

export function isAssignable(source: Type | null, target: Type | null): boolean {
	return isAssignableIn(createRelationClosure(), source, target);
}

function isAssignableIn(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	if (source == null || target == null) return isAssignableInner(rc, source, target);
	if (source == target) return true;
	if (pairOnStack(rc.assignSources, rc.assignTargets, source, target)) return true;
	if (rc.assignSources.length >= RELATION_MAX_DEPTH) return false;
	_isaCount = _isaCount + 1;
	rc.assignSources.push(source);
	rc.assignTargets.push(target);
	const result = isAssignableInner(rc, source, target);
	rc.assignSources.pop();
	rc.assignTargets.pop();
	return result;
}

function takesUnknown(target: Type): boolean {
	if (target.kind == TypeKind.Union) {
		for (const member of target.typeChildren) {
			if (member != null && takesUnknown(member)) return true;
		}
		return false;
	}
	return match (target.kind) {
		TypeKind.Unknown | TypeKind.None | TypeKind.Inferred | TypeKind.GenericParam | TypeKind.TypeReference | TypeKind.Error => true,
		_ => false,
	};
}

function unionHoldsMember(union: Type, member: Type): boolean {
	for (const m of union.typeChildren) {
		if (sameType(m, member)) return true;
	}
	return false;
}

function openNullableUnionPayload(union: Type, carrier: Type): Type | null {
	if (union.kind != TypeKind.Union || !isMaybeType(carrier)) return null;
	const payload = nonNullMemberOfNullable(union);
	if (payload == null || !hasGenericParams(payload)) return null;
	return payload;
}

function isOpenSlot(t: Type): boolean {
	return t.kind == TypeKind.None || t.kind == TypeKind.Inferred || t.kind == TypeKind.GenericParam || t.kind == TypeKind.Error;
}

function isDeclaredReference(pointee: Type): boolean {
	const decl = pointee.kind == TypeKind.GenericInstance && pointee.typeExtra != null ? pointee.typeExtra : pointee;
	return decl.sym != null;
}

export function referenceIntoValue(source: Type, target: Type): boolean {
	return source.kind == TypeKind.Ref && !isAtomicRef(source) && source.typeReturn != null && !isValuePointee(source.typeReturn)
		&& isDeclaredReference(source.typeReturn) && !isMaybeType(target) && !sameType(source.typeReturn, target)
		&& (target.kind == TypeKind.Struct || (target.kind == TypeKind.GenericInstance && target.typeFlags.has(TypeFlag.Spelled)));
}

function isAssignableInner(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	if (dropsReadonlyViewIn(rc, source, target)) return false;
	// allowsNil (sigmatch.nim:730): a cursor link is nilable by design — null is
	// the end-of-chain state. Checked BEFORE skipModifier because it peels Cursor.
	// Ref/Ptr stay TS-strict (`T | null` opt-in; see the Null-source arm below).
	if (source != null && target != null
		&& source.kind == TypeKind.Null && target.kind == TypeKind.Cursor) {
		return true;
	}
	// Reference parity: sink and lent modifiers are transparent ownership modifiers — unwrap before comparing
	// Standard reference implementation skips these modifiers during type relationship checks.
	source = skipModifier(source);
	target = skipModifier(target);

	// Null guard: null operands flow through unwrapped types and indicate
	// "no information" — conservatively report compatible to avoid blocking checks
	// that legitimately have no type yet (e.g. unresolved generics).
	if (source == null || target == null) return true;

	// Reference parity: tyVarargs is transparent — peel to inner array type
	// before comparing. Callers may legitimately pass either the wrapped or
	// unwrapped form depending on whether they walked through Function.typeChildren.
	if (source.kind == TypeKind.Varargs && source.typeChildren.length > 0) {
		source = source.typeChildren[0];
	}
	if (target.kind == TypeKind.Varargs && target.typeChildren.length > 0) {
		target = target.typeChildren[0];
	}

	if (source.kind == TypeKind.GenericInstance && target.kind == TypeKind.GenericInstance && sameType(source, target)) return true;
	source = peelTransparentInstance(source);
	target = peelTransparentInstance(target);
	const asIterator = iteratorSlotView(target, source);
	if (asIterator != null) return isAssignableIn(rc, asIterator, target);
	if (isReadonlyView(source) && !isReadonlyView(target)
			&& (target.kind == TypeKind.Ref || target.kind == TypeKind.Array || target.kind == TypeKind.Span
				|| target.kind == TypeKind.Ptr)) return false;

	// Never is the bottom type — assignable TO everything. After exhaustive
	// narrowing (all union variants handled), the residual type is never.
	// `return x` where `x: never` must be valid regardless of the return type.
	if (source.kind == TypeKind.Never) return true;
	if (target.kind == TypeKind.NonPrimitive) return isNonPrimitiveType(source);

	// `A | null` into `A | B | null`. MUST precede the same-kind arm below: both
	// sides are Maybe carriers, so kind equality sends them to the struct
	// comparison, which reads two different payload types and refuses. Exactly
	// as narrow as the conversion that backs it — fit.widenMaybePayload reads
	// the same slot from the same function, so the relation can never accept a
	// widening the emitter has no tag for.
	if (maybePayloadWidenSlot(source, target) >= 0) return true;

	const openNullableSource = openNullableUnionPayload(source, target);
	if (openNullableSource != null) return isAssignableIn(rc, openNullableSource, target.typeReturn);
	const openNullableTarget = openNullableUnionPayload(target, source);
	if (openNullableTarget != null) return isAssignableIn(rc, source.typeReturn, openNullableTarget);

	if (classOutsideLineage(source, target)) return false;
	if (missingRoutine(source, target) != "") return false;

	// Same kind is always compatible
	if (source.kind == target.kind) {
		return match (source.kind) {
			TypeKind.SizedArray => source.typeValue == target.typeValue && sameElement(rc, source.typeReturn, target.typeReturn),
			TypeKind.Set => sameElement(rc, source.typeReturn, target.typeReturn),
			TypeKind.Array | TypeKind.Span => isReadonlyView(target) ? readElementsFit(rc, source, target)
				: sameElementRepr(source.typeReturn, target.typeReturn) && sameElement(rc, source.typeReturn, target.typeReturn),
			TypeKind.Ptr => isUntypedPointer(target)
				|| (sameElementRepr(source.typeReturn, target.typeReturn) && sameElement(rc, source.typeReturn, target.typeReturn)),
			TypeKind.Ref => {
				// Arc<T> and plain Ref<T> share kind=Ref but must not interconvert:
				// mixing atomic + non-atomic rc ops on one object is UB.
				if (isAtomicRef(source) != isAtomicRef(target)) {
					return false;
				}
				if (source.typeReturn != null && target.typeReturn != null
					&& source.typeReturn.kind != TypeKind.GenericInstance
					&& (sameNominal(source.typeReturn, target.typeReturn) || isOwnGenericBase(source.typeReturn, target.typeReturn))) {
					return true;
				}
				if ((isReadonlyView(target) || isReadonlyArray(target)) && source.typeReturn != null && target.typeReturn != null
					&& (target.typeReturn.kind == TypeKind.Array || target.typeReturn.kind == TypeKind.Span)
					&& source.typeReturn.kind == target.typeReturn.kind) return readElementsFit(rc, source.typeReturn, target.typeReturn);
				if (isReadonlyView(target) && source.typeReturn != null && target.typeReturn != null
					&& source.typeReturn.kind == TypeKind.Struct && target.typeReturn.kind == TypeKind.Struct
					&& !isReadonlyView(createReadonlyView(target.typeReturn))) return readOnlyObjectFits(rc, source.typeReturn, target.typeReturn);
				if (isReadonlyView(target) && source.typeReturn != null && target.typeReturn != null && readOnlyInstanceFits(rc, source.typeReturn, target.typeReturn)) return true;
				return isAssignableIn(rc, source.typeReturn, isReadonlyView(target) ? createReadonlyView(target.typeReturn) : target.typeReturn);
			},
			TypeKind.Function => isFunctionAssignable(rc, source, target),
			TypeKind.Struct => isObjectAssignable(rc, source, target),
			TypeKind.Enum => sameNominal(source, target),
			TypeKind.Distinct => sameDistinct(source, target),
			TypeKind.Module => source.typeName == target.typeName,
			TypeKind.EnumLiteral => sameEnumMember(source, target),
			TypeKind.StringLiteral | TypeKind.BooleanLiteral => source.typeName == target.typeName,
			TypeKind.NumberLiteral => source.typeName == target.typeName,
			TypeKind.GenericInstance => {
				if (!sameGenericBase(source, target)) {
					const ancestor = classAncestorInstance(source, target);
					return ancestor != null ? isAssignableIn(rc, ancestor, target) : differentGenericsFit(rc, source, target);
				}
				const limit = source.typeChildren.length < target.typeChildren.length ? source.typeChildren.length : target.typeChildren.length;
				const invariant = isNominalType(source);
				for (let gi = 0; gi < limit; gi += 1) {
					if (invariant ? !sameType(source.typeChildren[gi], target.typeChildren[gi]) : !sameInstanceArg(rc, source.typeChildren[gi], target.typeChildren[gi])) return false;
				}
				return true;
			},
			TypeKind.Union => isUnionAssignable(rc, source, target),
			TypeKind.Tuple => isTupleAssignable(rc, source, target),
			_ => true,
		};
	}

	if ((target.kind == TypeKind.GenericInstance && source.kind == TypeKind.Struct)
			|| (target.kind == TypeKind.Struct && source.kind == TypeKind.GenericInstance)) {
		if (isAwaitable(source) != isAwaitable(target)) return false;
		const ancestor = classAncestorInstance(source, target);
		if (ancestor != null) return isAssignableIn(rc, ancestor, target);
		const sBody = structBodyOf(source);
		const tBody = structBodyOf(target);
		if (sBody != null && tBody != null) return (sBody.kind == TypeKind.Ref) == (tBody.kind == TypeKind.Ref) && objectLayoutFitsNotingBeyond(rc, unwrapRefBase(sBody), unwrapRefBase(tBody), isReadonlyView(target), isReadonlyView(target));
	}

	if (target.kind == TypeKind.GenericInstance && source.kind != TypeKind.GenericInstance && source.kind != TypeKind.Union) {
		const body = instantiatedUnionBehind(target);
		if (body != target) {
			for (const member of body.typeChildren) {
				if (sameType(member, source)) return true;
				if (isObjectRefPair(source, member) && isAssignableIn(rc, source, isReadonlyView(target) ? createReadonlyView(member) : member)) return keyDroppedIntoUnionIn(rc, source, body) == "";
			}
		}
	}

	// Generic-alias instance carries its resolved body in typeReturn
	// (instantiateGenericBody). When the resolved body is a leaf (not a
	// Struct/Union-backed generic like Map/Result), compare against it so
	// `U<Box<string>>` (resolves to string) accepts a string value.
	if (target.kind == TypeKind.GenericInstance && target.typeReturn != null
		&& target.typeReturn.kind != TypeKind.Struct && target.typeReturn.kind != TypeKind.Union && target.typeReturn.kind != TypeKind.Distinct) {
		return isAssignableIn(rc, source, target.typeReturn);
	}
	if (source.kind == TypeKind.GenericInstance && source.typeReturn != null
		&& source.typeReturn.kind != TypeKind.Struct && source.typeReturn.kind != TypeKind.Union && source.typeReturn.kind != TypeKind.Distinct) {
		return isAssignableIn(rc, source.typeReturn, target);
	}

	// Brand widens implicitly to its base (CubeId → string); base → brand needs `as`.
	if (isBrandDistinct(source) && source.typeReturn != null && target.kind != TypeKind.Distinct) {
		if (target.kind == TypeKind.Union && unionHoldsMember(target, source)) return true;
		return isAssignableIn(rc, source.typeReturn, target);
	}
	if (source.kind == TypeKind.GenericInstance && !isNominalType(target)) {
		const widenBody = distinctWidenBody(source);
		if (widenBody != null) return isAssignableIn(rc, widenBody, target);
	}

	// Implicit coercion to Span: T[] -> Span<T> or T[N] -> Span<T> or string -> Span<char>
	if (target.kind == TypeKind.Span) {
		if (source.kind == TypeKind.Array || source.kind == TypeKind.SizedArray) {
			return isReadonlyView(target) ? readElementsFit(rc, source, target) : sameElement(rc, source.typeReturn, target.typeReturn);
		}
		if (source.kind == TypeKind.String && target.typeReturn != null && target.typeReturn.kind == TypeKind.Char) {
			return true;
		}
		const viewed = typedArrayElement(source);
		if (viewed != null) return sameElement(rc, viewed, target.typeReturn);
	}

	// Var (out param) unwrap: T -> Var<T> (caller passes T, callee gets T*)
	if (target.kind == TypeKind.Var && target.typeReturn != null) {
		return isAssignableIn(rc, source, target.typeReturn);
	}

	// Implicit borrow promotion: T -> Borrow<T> (zero-copy const pointer)
	if (target.kind == TypeKind.Borrow && target.typeReturn != null) {
		if (source.kind == TypeKind.Null) return false;
		return isAssignableIn(rc, source, target.typeReturn);
	}

	if (source.kind == TypeKind.Unknown && !takesUnknown(target)) return false;
	if (source.kind == TypeKind.Module || target.kind == TypeKind.Module) return isOpenSlot(source) || isOpenSlot(target);

	// Inference sentinels (Inferred = open signature, None = typeless node) and
	// user unknown stay lenient — shape rules are enforced at fitNode.
	if (source.kind == TypeKind.Unknown || target.kind == TypeKind.Unknown
		|| source.kind == TypeKind.None || target.kind == TypeKind.None
		|| source.kind == TypeKind.Inferred || target.kind == TypeKind.Inferred) {
		return true;
	}

	// GenericParam on either side: unresolved generic, allow
	if (source.kind == TypeKind.GenericParam || target.kind == TypeKind.GenericParam) {
		return true;
	}

	// Error type is compatible with everything (suppress cascading errors)
	if (source.kind == TypeKind.Error || target.kind == TypeKind.Error) {
		return true;
	}

	// TypeReference: unresolved forward/cross-module type — compare by canonical name.


	if (source.kind == TypeKind.NumberLiteral && target.kind != TypeKind.Union) {
		return isAssignableIn(rc, numberLiteralBase(source), target);
	}

	// Target is union: source must be assignable to at least one member.
	// MUST run before:
	//  - Ref→T auto-deref, so `Ref<X>` matches `Union(Ref<X>, Null)` directly
	//    instead of being deref'd to `X` (which wouldn't match Ref<X>).
	//  - Null-source allowance, so `null` matches `Union(T, Null)` via the
	//    Null member instead of falling into the legacy bare-target rule.
	if (target.kind == TypeKind.Union) {
		for (const member of target.typeChildren) {
			if (isAssignableIn(rc, source, member)) return keyDroppedIntoUnionIn(rc, source, target) == "";
		}
		return false;
	}

	// A type written without `| null` holds no null: callers use `T | null`
	// (handled by the Union-target check above) to opt into nullability.
	// Cursor<T> is the deliberate exception (allowsNil arm at function entry).
	// Void target lets callers write `Result.ok(null)` for Result<void, E> (§7.5).
	if (source.kind == TypeKind.Null) {
		if (isMaybeType(target)) return true;
		return match (target.kind) {
			TypeKind.Void => true,
			_ => false,
		};
	}

	if (isNumeric(source) && target.kind == TypeKind.Number) {
		return !numericConvRefuses(source, target);
	}

	if ((isIntegerType(source) || source.kind == TypeKind.Number) && target.kind == TypeKind.Float64) {
		return !numericConvRefuses(source, target);
	}

	// Ref<T> ↔ Ptr<T>: both are pointer types, interchangeable when inner types match.
	// Must check BEFORE Ref→T auto-deref to prevent Ref being unwrapped then compared against Ptr.
	// Arc<T> is excluded — it is not pointer-interchangeable (atomic rc must stay typed).
	// Intentional divergence from Nim's strict ref/ptr split — MS Ptr<T> is the cursor
	// pattern (NIM-REF AN-9).
	if ((source.kind == TypeKind.Ref && target.kind == TypeKind.Ptr)
		|| (source.kind == TypeKind.Ptr && target.kind == TypeKind.Ref)) {
		if (!isAtomicRef(source) && !isAtomicRef(target)
			&& source.typeReturn != null && target.typeReturn != null) {
			if (target.kind == TypeKind.Ptr && target.typeReturn.kind == TypeKind.Ref) return isAssignableIn(rc, source, target.typeReturn);
			if (source.kind == TypeKind.Ptr && source.typeReturn.kind == TypeKind.Ref) return isAssignableIn(rc, source.typeReturn, target);
			return isAssignableIn(rc, source.typeReturn, target.typeReturn);
		}
	}
	// Arc<T> does NOT auto-unwrap — sharing the pointee unguarded defeats the atomic rc.
	if (source.kind == TypeKind.Ref && !isAtomicRef(source) && source.typeReturn != null) {
		if (source.typeReturn.kind == TypeKind.Array && target.kind == TypeKind.Array) return false;
		if (isValuePointee(source.typeReturn)) return false;
		if (referenceIntoValue(source, target)) return false;
		return isAssignableIn(rc, source.typeReturn, target);
	}

	// String → CString implicit coercion (zero-copy pointer extraction)
	if (source.kind == TypeKind.String && target.kind == TypeKind.CString) {
		return true;
	}

	// StringLiteral → String (subtype: "north" assignable to string)
	if (source.kind == TypeKind.StringLiteral && target.kind == TypeKind.String) {
		return true;
	}

	// StringLiteral → CString (string literal can be passed as cstring)
	if (source.kind == TypeKind.StringLiteral && target.kind == TypeKind.CString) {
		return true;
	}

	// BooleanLiteral → Boolean (subtype: `true` assignable to boolean).
	// Boolean → BooleanLiteral falls through to the default `false` (general
	// boolean cannot satisfy a specific true/false constraint).
	if (source.kind == TypeKind.BooleanLiteral && target.kind == TypeKind.Boolean) {
		return true;
	}

	// EnumLiteral → Enum (subtype: NodeKind.BinaryExpr assignable to NodeKind)
	if (source.kind == TypeKind.EnumLiteral && target.kind == TypeKind.Enum) {
		return source.typeReturn != null && sameNominal(source.typeReturn, target);
	}
	// Enum → EnumLiteral is NOT allowed (would lose specificity) — fall through to false
	// Enum/EnumLiteral → Number/Int32 (enums are ints at runtime)
	if ((source.kind == TypeKind.Enum || source.kind == TypeKind.EnumLiteral)
		&& (target.kind == TypeKind.Int32 || target.kind == TypeKind.Number)) {
		return true;
	}

	// Source is union: all members must be assignable to target.
	// NB: `T | null → T` is rejected here (Null not assignable to non-null T) —
	// intentional TS-style divergence (NIM-REF AN-25, "Nullable-ref struct field
	// hooks"), swallowed by the fitNode isReinterpretUnsafe scope (row 72).
	if (source.kind == TypeKind.Union) {
		for (const member of source.typeChildren) {
			if (!isAssignableIn(rc, member, target)) return false;
		}
		return true;
	}

	// (Target-is-union check moved earlier — see above the Ref auto-deref branch.)

	return false;
}

export function structuralMemberIndex(formal: Type, exprType: Type): int32 {
	if (!isTagCarriedUnion(formal) || isPrimitiveUnionMember(exprType)) return -1;
	let found: int32 = -1;
	let ci: int32 = 0;
	for (const child of formal.typeChildren) {
		if (child == null || child.kind == TypeKind.Null) return -1;
		if (sameType(child, exprType)) {
			if (found >= 0) return -1;
			found = ci;
		}
		ci += 1;
	}
	return found;
}

// `A | null` meeting `A | B | null`: the same subtyping one level down, under
// the Maybe carrier. Returns the payload's slot in the wider union, or -1.
export function maybePayloadWidenSlot(source: Type | null, target: Type | null): int32 {
	if (source == null || target == null || !isMaybeType(target)) return -1;
	const narrow = isMaybeType(source) ? source.typeReturn : unwrapRefNullUnion(source);
	const wide = target.typeReturn;
	if (narrow == null || wide == null) return -1;
	if (wide.kind != TypeKind.Union || wide.typeChildren == null) return -1;
	if (narrow.kind == TypeKind.Union && literalUnionBase(narrow) == null) return -1;
	if (unwrapRefNullUnion(wide) != null) return -1;
	const vi = variantIndexInUnion(wide, unwrapRef(narrow));
	return vi >= 0 ? vi : structuralMemberIndex(wide, narrow);
}

function isUnionAssignable(rc: RelationClosure, source: Type, target: Type): boolean {
	for (const member of source.typeChildren) {
		let fits = false;
		for (const slot of target.typeChildren) {
			if (isAssignableIn(rc, member, slot)) { fits = true; break; }
		}
		if (!fits) return false;
	}
	if (unwrapRefNullUnion(source) != null && unwrapRefNullUnion(target) != null) return true;
	if (primitiveMemberIndexInUnion(target, source) >= 0) return true;
	return !fieldReprMismatchIn(rc, source, target);
}

function isTupleAssignable(rc: RelationClosure, source: Type, target: Type): boolean {
	if (source.typeChildren.length != target.typeChildren.length) return false;
	for (let i = 0; i < source.typeChildren.length; i += 1) {
		const s = source.typeChildren[i];
		const t = target.typeChildren[i];
		if (!isAssignableIn(rc, s, t) || !sameElementRepr(s, t) || fieldReprMismatchIn(rc, s, t)) return false;
	}
	return true;
}

// ===== Standard Conversion Check (standard reference implementation parity) =====
// Returns true when source needs an explicit cast to target in C codegen.
// Used by checker to insert HiddenStdConv nodes at call argument positions.
export function promotesToNullablePtr(source: Type | null, target: Type | null): boolean {
	if (source == null || target == null || source.kind != TypeKind.Struct || target.kind != TypeKind.Union) return false;
	const ptr = nonNullMemberOfNullable(target);
	return ptr != null && ptr.kind == TypeKind.Ptr && ptr.typeReturn != null && isAssignable(source, ptr.typeReturn);
}

export function takesAddressAtCArg(source: Type | null, target: Type | null): boolean {
	if (promotesToNullablePtr(source, target)) return true;
	if (source == null || target == null || target.kind != TypeKind.Union) return false;
	const ptr = nonNullMemberOfNullable(target);
	if (ptr == null || ptr.kind != TypeKind.Ptr || ptr.typeReturn == null) return false;
	const isCValue = isNumeric(source) || source.kind == TypeKind.Boolean || source.kind == TypeKind.Enum || source.kind == TypeKind.Struct;
	if (source.kind == TypeKind.Ptr || source.kind == TypeKind.CString) return sameType(source, ptr.typeReturn);
	return isCValue && (ptr.typeReturn.kind == TypeKind.Void || sameType(source, ptr.typeReturn));
}

export function crossesCharBoundary(source: Type, target: Type): boolean {
	return (source.kind == TypeKind.Char) != (target.kind == TypeKind.Char) && isNumeric(source) && isNumeric(target);
}

export function needsStdConv(source: Type, target: Type): boolean {
	if (source == null || target == null) return false;
	// Var (out param): unwrap to inner type for conversion check
	if ((target.kind == TypeKind.Var || target.kind == TypeKind.Sink) && target.typeReturn != null) {
		return needsStdConv(source, target.typeReturn);
	}
	if (source.kind == target.kind) return false;
	// Numeric widening/narrowing: int32→number, float32→number, etc.
	if (isNumeric(source) && isNumeric(target)) return true;
	// Variant struct → discriminated union: different C layouts require
	// proper construction (tag + variant slot), not a raw cast.
	if (target.kind == TypeKind.Union && target.typeChildren != null && source.kind == TypeKind.Struct) {
		const nullablePtr = nonNullMemberOfNullable(target);
		if (nullablePtr != null && nullablePtr.kind == TypeKind.Ptr) return promotesToNullablePtr(source, target);
		return true;
	}
	// Array/SizedArray/String to Span coercion requires struct initializer
	if (target.kind == TypeKind.Span) {
		if (source.kind == TypeKind.Array || source.kind == TypeKind.SizedArray) return isReadonlyView(target) ? readElementsFit(createRelationClosure(), source, target) : sameElement(createRelationClosure(), source.typeReturn, target.typeReturn);
		if ((source.kind == TypeKind.String || source.kind == TypeKind.StringLiteral) && target.typeReturn != null && target.typeReturn.kind == TypeKind.Char) return true;
		const viewed = typedArrayElement(source);
		if (viewed != null) return sameElement(createRelationClosure(), viewed, target.typeReturn);
	}
	// String/StringLiteral → CString requires msStringToCString extraction
	if ((source.kind == TypeKind.String || source.kind == TypeKind.StringLiteral) && target.kind == TypeKind.CString) return true;
	// Borrow promotion: T → Borrow<T> (take address)
	if (target.kind == TypeKind.Borrow && target.typeReturn != null) {
		if (source.kind != TypeKind.Borrow && source.kind != TypeKind.Null) return true;
	}
	return false;
}


export function convertsImplicitly(source: Type, target: Type): boolean {
	if (source.kind == TypeKind.Struct && target.kind == TypeKind.Union) return promotesToNullablePtr(source, target);
	if (numericConvRefuses(source, target)) return false;
	return needsStdConv(source, target);
}

export function isUnsignedIntegerType(t: Type): boolean {
	return t.kind == TypeKind.Uint8 || t.kind == TypeKind.Uint16 || t.kind == TypeKind.Uint32 || t.kind == TypeKind.Uint64;
}

function integerWidth(t: Type): int32 {
	return match (t.kind) {
		TypeKind.Int8 | TypeKind.Uint8 => 8,
		TypeKind.Int16 | TypeKind.Uint16 => 16,
		TypeKind.Int32 | TypeKind.Uint32 => 32,
		_ => 64,
	};
}

export function intRangeContained(source: Type, target: Type): boolean {
	if (isUnsignedIntegerType(source) != isUnsignedIntegerType(target)) {
		return isUnsignedIntegerType(source) && integerWidth(target) > integerWidth(source);
	}
	return integerWidth(source) <= integerWidth(target);
}

export function refusesIntConv(source: Type, target: Type): boolean {
	if (!isIntegerType(source) || !isIntegerType(target) || source.kind == target.kind) return false;
	return !intRangeContained(source, target);
}

export function intExactInFloat(source: Type, target: Type): boolean {
	if (!isIntegerType(source)) return false;
	if (target.kind == TypeKind.Float32) return integerWidth(source) <= 16;
	if (target.kind == TypeKind.Float64 || target.kind == TypeKind.Number) return integerWidth(source) <= 32;
	return false;
}

export function numericConvRefuses(source: Type, target: Type): boolean {
	if ((target.kind == TypeKind.Sink || target.kind == TypeKind.Lent) && target.typeReturn != null) return numericConvRefuses(source, target.typeReturn);
	if (refusesIntConv(source, target) || crossesCharBoundary(source, target)) return true;
	if (isIntegerType(source) && !isIntegerType(target)
		&& (isFloatType(target) || target.kind == TypeKind.Number)) {
		return !intExactInFloat(source, target);
	}
	if (isFloatType(source) || source.kind == TypeKind.Number) {
		if (isIntegerType(target)) return true;
		if (target.kind == TypeKind.Float32
			&& (source.kind == TypeKind.Float64 || source.kind == TypeKind.Number)) return true;
	}
	return false;
}

export function numericRefusalReason(from: Type, to: Type): string {
	if ((to.kind == TypeKind.Sink || to.kind == TypeKind.Lent) && to.typeReturn != null) return numericRefusalReason(from, to.typeReturn);
	if (crossesCharBoundary(from, to)) return "crosses between char and a number";
	if (isIntegerType(from) && isIntegerType(to)) {
		if (isUnsignedIntegerType(from) == isUnsignedIntegerType(to)) return "narrows";
		if (isUnsignedIntegerType(from)) return "may exceed the target's maximum";
		return "changes signedness";
	}
	if (isIntegerType(from)) {
		return "may lose integer precision above 2^" + (to.kind == TypeKind.Float32 ? "24" : "53");
	}
	if (isIntegerType(to)) {
		return "may drop a fractional part or fall outside its range";
	}
	return "may lose precision (float32 has a 24-bit mantissa)";
}

// Repr comparison for ONE slot (param or return) of a function signature.
// Peels `X | null` to X first — a nullable ref is pointer-repr like X itself
// (the TS-nullable DIVERGE-INTENTIONAL model), so RaiserContext vs
// RaiserContext|null is NOT a mismatch; int32 vs number IS.
function fnSlotReprMismatch(rc: RelationClosure, a: Type | null, b: Type | null): boolean {
	a = skipModifier(a);
	b = skipModifier(b);
	if (a == null || b == null) return false;
	if (heldAsUnknown(a, b) || heldAsUnknown(b, a)) return true;
	if ((a.kind == TypeKind.Null && isMaybeType(b)) || (b.kind == TypeKind.Null && isMaybeType(a))) return true;
	if (b.kind == TypeKind.Union && a.kind != TypeKind.Union && a.kind != TypeKind.Null) {
		const bn = nonNullMemberOfNullable(b);
		if (bn != null) return fnSlotReprMismatch(rc, a, bn);
	}
	if (a.kind == TypeKind.Union && b.kind != TypeKind.Union && b.kind != TypeKind.Null) {
		const an = nonNullMemberOfNullable(a);
		if (an != null) return fnSlotReprMismatch(rc, an, b);
	}
	if ((a.kind == TypeKind.Union) != (b.kind == TypeKind.Union)) return true;
	if (fieldReprMismatchIn(rc, a, b)) return true;
	return isReinterpretUnsafeIn(rc, a, b);
}

function heldAsUnknown(held: Type, slot: Type): boolean {
	return isUnknownType(slot) && !isUnknownType(held) && unknownRefusal(held) != UnknownRefusal.None;
}

export function unknownReturnRefusal(source: Type | null, target: Type | null): string {
	if (source == null || target == null || source.kind != TypeKind.Function || target.kind != TypeKind.Function) return "";
	const held = skipModifier(source.typeReturn);
	const slot = skipModifier(target.typeReturn);
	if (held == null || slot == null || !heldAsUnknown(held, slot)) return "";
	return " — a function returning " + typeDisplayName(held) + " cannot stand in for one returning unknown, which holds only class or interface instances";
}

function arrayElementOf(t: Type | null): Type | null {
	const arr = t != null && t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array ? t.typeReturn : t;
	return arr != null && (arr.kind == TypeKind.Array || arr.kind == TypeKind.Span) ? arr.typeReturn : null;
}

// An element held on its Unowned count and one held strongly are released differently, at any depth of arrays.
function sameElementCounting(a: Type, b: Type): boolean {
	if (isUnownedSlot(a) != isUnownedSlot(b)) return false;
	const ea = arrayElementOf(a);
	const eb = arrayElementOf(b);
	return ea == null || eb == null || sameElementCounting(ea, eb);
}

function differentlyCountedElement(from: Type, into: Type): Type | null {
	if (isUnownedSlot(from) != isUnownedSlot(into)) return isUnownedSlot(from) ? from : into;
	const ef = arrayElementOf(from);
	const ei = arrayElementOf(into);
	return ef != null && ei != null ? differentlyCountedElement(ef, ei) : null;
}

// An array is assigned by sharing it, and the two element kinds are released differently when it dies.
export function unownedElementsRefusal(source: Type | null, target: Type | null): string {
	const from = arrayElementOf(source);
	const into = arrayElementOf(target);
	const unowned = from != null && into != null ? differentlyCountedElement(from, into) : null;
	if (unowned == null) return "";
	const plain = typeDisplayName(withoutUnowned(unowned));
	return " — an array of " + plain + " holds its elements strongly and an array of Unowned<" + plain + "> on their Unowned count, so one array cannot stand for the other; copy the elements into the other array one by one";
}

export function returnReprRefusal(source: Type | null, slot: Type | null, fnText: string): string {
	const target = functionSlotOf(slot);
	if (source == null || target == null || source.kind != TypeKind.Function || target.kind != TypeKind.Function) return "";
	if (source.typeChildren.length != target.typeChildren.length || unknownReturnRefusal(source, target) != "") return "";
	for (let i = 0; i < source.typeChildren.length; i += 1) {
		if (fnSlotReprMismatch(createRelationClosure(), source.typeChildren[i], target.typeChildren[i])) return "";
		if (!isAssignable(target.typeChildren[i], source.typeChildren[i])) return "";
	}
	const held = skipModifier(source.typeReturn);
	const slot = skipModifier(target.typeReturn);
	if (held == null || slot == null) return "";
	const reprOnly = fnSlotReprMismatch(createRelationClosure(), held, slot);
	if (isAssignable(held, slot) && !reprOnly) return "";
	const copiesCString = held.kind == TypeKind.CString && slot.kind == TypeKind.String;
	const wraps = slot.kind == TypeKind.Void || copiesCString
		|| (isMaybeType(slot) && slot.typeReturn != null && isAssignable(held, slot.typeReturn))
		|| (reprOnly && isAssignable(held, slot));
	if (!wraps) return "";
	const dropped = slot.kind == TypeKind.Void;
	const why = " — a function returning '" + typeDisplayName(held) + "' cannot fill a slot returning '" + typeDisplayName(slot)
		+ (dropped ? "': its result would have to be dropped. " : copiesCString ? "': the C buffer has to be copied where the call returns. " : "': the result would need a conversion. ");
	if (fnText == "=>") return why + (dropped ? "Declare the lambda's return type as 'void'" : copiesCString ? "Write 'as string' on the lambda's result" : "Leave out the lambda's return type, or declare it as the union");
	if (fnText == "") return why + (copiesCString ? "Pass a lambda that calls it and writes 'as string' on the result" : "Pass a lambda that calls it");
	const names: string[] = [];
	for (let i = 0; i < source.typeChildren.length; i += 1) names.push("a" + String(i));
	const params = names.join(", ");
	const lambda = "Pass a lambda ((" + params + ") => " + fnText + "(" + params + ")" + (copiesCString ? " as string" : "") + ")";
	return why + lambda + (dropped || copiesCString ? "" : " or declare " + fnText + "'s return type as the union");
}

export function closureIntoCPointerReason(source: Type | null, target: Type | null): string {
	if (source == null || target == null || source.kind != TypeKind.Function || target.kind != TypeKind.Function) return "";
	if (source.callConv != CallingConvention.CcClosure || target.callConv == CallingConvention.CcClosure) return "";
	return "a C function pointer, which holds no environment: a closure cannot fill it; pass a module-level function";
}

export function functionRefusalReason(source: Type | null, target: Type | null): string {
	const pointer = closureIntoCPointerReason(source, target);
	if (pointer != "") return pointer;
	const cReturn = cConventionReturnReason(source, target);
	return cReturn != "" ? cReturn : jsKeptRefusalReason(source, target);
}

function cConventionReturnReason(source: Type | null, target: Type | null): string {
	if (source == null || target == null) return "";
	const from = withoutNullMember(source);
	const to = withoutNullMember(target);
	if (from.kind != TypeKind.Function || to.kind != TypeKind.Function || from.callConv != CallingConvention.CcCDecl || !cConventionReturnDiffers(from, to)) return "";
	return "a function value: an @exportName or extern function returns '" + typeDisplayName(from.typeReturn) + "' by value, as C declares it, while a function value returns it through the caller's result slot; pass a lambda that calls it";
}

export function jsKeptRefusalReason(source: Type | null, target: Type | null): string {
	if (source == null || target == null) return "";
	const from = withoutNullMember(source);
	const to = withoutNullMember(target);
	if (from.kind != TypeKind.Function || to.kind != TypeKind.Function || isJsKeptFunction(from) == isJsKeptFunction(to)) return "";
	if (isJsKeptFunction(to)) return "a JsFunction, which JS keeps beyond this call: pass JsFunction.from(…) of it and keep that owner for as long as JS may call it";
	return "a function: a JsFunction is handed to a JS function, not called or passed on as a closure; keep the closure in a variable of its own if the program also calls it";
}

function callConvMismatch(source: Type, target: Type): boolean {
	if (isJsKeptFunction(source) != isJsKeptFunction(target)) return true;
	if (source.callConv == CallingConvention.CcInline) return target.callConv != CallingConvention.CcInline;
	if (cConventionReturnDiffers(source, target)) return true;
	return source.callConv == CallingConvention.CcClosure && target.callConv != CallingConvention.CcClosure;
}

export function runtimeParams(fn: Type): Type[] {
	const params: Type[] = [];
	for (const param of fn.typeChildren) {
		if (param == null || param.kind != TypeKind.Void) params.push(param);
	}
	return params;
}

export function sinkModeDiffers(a: Type, b: Type): boolean {
	return takesOwnership(a) != takesOwnership(b);
}

function takesOwnership(t: Type): boolean {
	if (t.kind == TypeKind.Sink) return true;
	const held = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	return held != null && isOwnedRef(held);
}

function isModalParam(t: Type): boolean {
	return t.kind == TypeKind.Lent || t.kind == TypeKind.Var;
}

function paramModeDiffers(a: Type, b: Type): boolean {
	return sinkModeDiffers(a, b) || (a.kind != b.kind && (isModalParam(a) || isModalParam(b))) || isOutParam(a) != isOutParam(b);
}

// Function assignability: contravariant params, covariant return
function isFunctionAssignable(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	if (source == null || target == null) return false;
	if (callConvMismatch(source, target)) return false;
	const sourceParams = runtimeParams(source);
	const targetParams = runtimeParams(target);
	if (sourceParams.length != targetParams.length) return false;
	// Check params (contravariant: target params assignable to source params)
	let i = 0;
	for (const sourceParam of sourceParams) {
		if (paramModeDiffers(sourceParam, targetParams[i]) || !isAssignableIn(rc, targetParams[i], sourceParam)) return false;
		i += 1;
	}
	// Repr invariance (Nim tyProc: params AND return invariant via
	// procParamTypeRel — conversions never apply inside proc types; the
	// closure is raw-copied and the call site casts fn to the DECLARED
	// signature, so a numeric-width change calls through the wrong ABI).
	// Mirrors the sameElementRepr gate on Array/Span/Ptr elements above.
	let ri = 0;
	for (const sp of sourceParams) {
		if (fnSlotReprMismatch(rc, sp, targetParams[ri])) return false;
		ri += 1;
	}
	if (fnSlotReprMismatch(rc, source.typeReturn, target.typeReturn)) return false;
	// Check return (covariant)
	if (source.typeReturn != null && target.typeReturn != null) {
		return isAssignableIn(rc, source.typeReturn, target.typeReturn);
	}
	return true;
}

// The tuple a function takes as its last rest parameter when every element is required: such a
// function is called with those elements one by one, so a fixed-parameter function can stand in for it.
export function fixedTupleRest(fn: Type): Type | null {
	const params = runtimeParams(fn);
	const at = params.length - 1;
	if (at < 0 || !isVarargs(params[at])) return null;
	const tuple = peelTransparentInstance(unwrapVarargs(params[at]));
	return tuple.kind == TypeKind.Tuple && getMinArity(tuple) >= tuple.typeChildren.length ? tuple : null;
}

function tupleRestExpanded(fn: Type, tuple: Type): Type {
	const params = runtimeParams(fn);
	const flat = params.slice(0, params.length - 1);
	for (const element of tuple.typeChildren) flat.push(element);
	const names: string[] = [];
	for (let i = 0; i < flat.length; i += 1) names.push("p" + String(i));
	const expanded = createFunction(flat, names, fn.typeReturn);
	expanded.callConv = fn.callConv;
	return expanded;
}

export function arityAdapts(source: Type | null, target: Type | null): boolean {
	return arityAdaptsIn(createRelationClosure(), source, target);
}

function arityAdaptsIn(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	if (source == null || target == null || source.kind != TypeKind.Function || target.kind != TypeKind.Function) return false;
	if (target.callConv != CallingConvention.CcClosure || hasGenericParams(source) || hasGenericParams(target)) return false;
	const slotTuple = fixedTupleRest(target);
	if (slotTuple != null) {
		if (isFunctionAssignable(rc, source, target)) return false;
		const expanded = tupleRestExpanded(target, slotTuple);
		return isFunctionAssignable(rc, source, expanded) || arityAdaptsIn(rc, source, expanded);
	}
	const sourceParams = runtimeParams(source);
	const targetParams = runtimeParams(target);
	if (takesVarargs(targetParams) || runtimeMinArity(source) > targetParams.length) return false;
	if (takesVarargs(sourceParams)) return restTakesSlot(rc, source, sourceParams, target, targetParams);
	if (sourceParams.length == targetParams.length) return false;
	const shared = sourceParams.length < targetParams.length ? sourceParams.length : targetParams.length;
	return isFunctionAssignable(rc, leadingParams(source, shared), leadingParams(target, shared));
}

// A callback that takes fewer parameters than a generic slot is assignable to it, as in TS: the
// shared leading parameters and the return decide, and the slot's type parameters bind from them.
function shortensGenericSlot(actual: Type, formal: Type, formalParams: Type[], actualParams: Type[]): boolean {
	if (!hasGenericParams(formal) || hasGenericParams(actual) || formal.callConv != CallingConvention.CcClosure) return false;
	if (takesVarargs(formalParams) || takesVarargs(actualParams) || fixedTupleRest(formal) != null) return false;
	return actualParams.length < formalParams.length && runtimeMinArity(actual) <= actualParams.length;
}

export function fitsByArity(source: Type | null, slot: Type | null): boolean {
	const target = functionSlotOf(slot);
	if (source == null || target == null || source.kind != TypeKind.Function || target.kind != TypeKind.Function) return false;
	return arityAdapts(source, target) || shortensGenericSlot(source, target, runtimeParams(target), runtimeParams(source));
}

function callbackArityDiffers(a: Type | null, b: Type | null): boolean {
	const fnA = functionSlotOf(a);
	const fnB = functionSlotOf(b);
	if (fnA == null || fnB == null || fnA.kind != TypeKind.Function || fnB.kind != TypeKind.Function) return false;
	return runtimeParams(fnA).length != runtimeParams(fnB).length;
}

function adaptedRelation(rc: RelationClosure, formal: Type, actual: Type, formalParams: Type[], actualParams: Type[]): TypeRelation {
	let shared = formalParams.length < actualParams.length ? formalParams.length : actualParams.length;
	if (takesVarargs(actualParams)) shared = actualParams.length - 1 < shared ? actualParams.length - 1 : shared;
	return typeRelationIn(rc, leadingParams(formal, shared), leadingParams(actual, shared));
}

function restTakesSlot(rc: RelationClosure, source: Type, sourceParams: Type[], target: Type, targetParams: Type[]): boolean {
	const fixed = sourceParams.length - 1;
	if (!isVarargs(sourceParams[fixed])) return false;
	const shared = fixed < targetParams.length ? fixed : targetParams.length;
	if (!isFunctionAssignable(rc, leadingParams(source, shared), leadingParams(target, shared))) return false;
	const array = unwrapRef(unwrapVarargs(sourceParams[fixed]));
	const element = array.kind == TypeKind.Array ? array.typeReturn : null;
	if (element == null) return false;
	for (let i = fixed; i < targetParams.length; i += 1) {
		if (paramModeDiffers(targetParams[i], element) || !isAssignableIn(rc, targetParams[i], element)) return false;
	}
	return true;
}

export function runtimeMinArity(fn: Type): int32 {
	const required = getMinArity(fn);
	let n = 0;
	for (let i = 0; i < fn.typeChildren.length && i < required; i += 1) {
		const param = fn.typeChildren[i];
		if (param == null || (param.kind != TypeKind.Void && !isVarargs(param))) n += 1;
	}
	return n;
}

function leadingParams(fn: Type, count: int32): Type {
	const params = runtimeParams(fn);
	const leading: Type[] = [];
	const names: string[] = [];
	for (let i = 0; i < count; i += 1) {
		leading.push(params[i]);
		names.push("p" + String(i));
	}
	const prefix = createFunction(leading, names, fn.typeReturn);
	prefix.callConv = fn.callConv;
	return prefix;
}

function takesVarargs(params: Type[]): boolean {
	for (const param of params) {
		if (isVarargs(param)) return true;
	}
	return false;
}

function restSlotRefusal(sourceParams: Type[], targetParams: Type[]): string {
	const restAt = targetParams.length - 1;
	if (restAt < 0 || !isVarargs(targetParams[restAt]) || takesVarargs(sourceParams) || sourceParams.length <= restAt) return "";
	return " — the expected function passes its arguments from position " + String(restAt + 1)
		+ " on as a rest parameter, which can hold none, so a fixed parameter there has no guaranteed argument; declare it as a rest parameter";
}

function paramRefusal(source: Type | null, target: Type | null): string {
	if (source == null || target == null || source.kind != TypeKind.Function || target.kind != TypeKind.Function) return "";
	const targetParams = runtimeParams(target);
	const rest = restSlotRefusal(runtimeParams(source), targetParams);
	if (rest != "") return rest;
	let ri = 0;
	let ni = 0;
	for (const taken of source.typeChildren) {
		if (taken != null && taken.kind == TypeKind.Void) { ni += 1; continue; }
		if (ri >= targetParams.length) return "";
		const passed = targetParams[ri];
		if (taken == null) return "";
		const name = ni < source.typeNames.length ? source.typeNames[ni] : String(ri);
		if (paramModeDiffers(taken, passed)) {
			return " — '" + signatureText(source) + "' takes '" + name + "' " + paramPassingBeside(taken, passed) + ", but the expected '"
				+ signatureText(target) + "' passes it " + paramPassingBeside(passed, taken) + "; declare '" + name + "' the same way in both";
		}
		if (fnSlotReprMismatch(createRelationClosure(), taken, passed) && isAssignable(passed, taken)) {
			return " — parameter '" + name + "' takes " + signatureText(taken) + ", but the expected function passes it " + signatureText(passed)
				+ ", and a function value's parameters are never converted; declare the parameter " + signatureText(passed) + " or leave it unannotated";
		}
		if (taken.kind == TypeKind.Function && passed.kind == TypeKind.Function) {
			if (!isAssignable(passed, taken)) {
				return " — parameter '" + name + "' is typed '" + signatureText(taken) + "', but the expected function passes it '"
					+ signatureText(passed) + "'; declare the parameter '" + signatureText(passed) + "' or leave it unannotated";
			}
		} else if (!isAssignable(passed, taken)) {
			if (taken.kind == TypeKind.Function || passed.kind == TypeKind.Function) return "";
			return " — parameter '" + name + "' takes " + typeDisplayName(taken) + ", but the expected function passes it "
				+ typeDisplayName(passed) + "; declare the parameter " + typeDisplayName(passed) + " and narrow it inside";
		}
		ri += 1;
		ni += 1;
	}
	const held = skipModifier(source.typeReturn);
	const slot = skipModifier(target.typeReturn);
	if (held == null || slot == null || isAssignable(held, slot)) return "";
	if (unknownReturnRefusal(source, target) != "" || returnReprRefusal(source, target, "") != "") return "";
	return " — the function returns '" + signatureText(held) + "', but the expected function returns '" + signatureText(slot) + "'";
}

function paramPassing(t: Type): string {
	const word = paramModeWord(t);
	return word == "" ? "by value" : word == "ref" ? "by reference" : "as '" + word + "'";
}

function paramPassingBeside(t: Type, other: Type): string {
	if (paramModeWord(t) != "" || paramModeWord(other) != "" || takesOwnership(t) == takesOwnership(other)) return paramPassing(t);
	return takesOwnership(t) ? "as its owner" : "lent";
}

// A literal bound without an annotation freezes as `__anonN__...` (anonStructName).
export function isAnonLiteralName(name: string): boolean {
	return name.length > 6 && name.slice(0, 6) == "__anon";
}

export function isUnnamedShape(t: Type): boolean {
	return t.typeName == "" || isAnonLiteralName(t.typeName);
}

export function isValueStructDecl(t: Type | null): boolean {
	if (t == null) return false;
	return t.sym != null && t.sym.symbolType != null && t.sym.symbolType.kind == TypeKind.Struct && !t.typeFlags.has(TypeFlag.DuVariant);
}

export function valueStructBaseDepth(source: Type, target: Type): int32 {
	let base = source.typeExtra;
	let depth = 1;
	while (isValueStructDecl(base) && depth <= 64) {
		if (sameNominal(base as Type, target)) return depth;
		base = (base as Type).typeExtra;
		depth += 1;
	}
	return 0;
}

// A struct without references has no read-only view of its own, so a read-only reference
// to it carries the promise that nothing writes the fields back.
function readOnlyObjectFits(rc: RelationClosure, source: Type, target: Type): boolean {
	if (classOutsideLineage(source, target) || missingRoutine(source, target) != "") return false;
	if (source == target || sameNominal(source, target)) return true;
	return objectLayoutFitsNotingBeyond(rc, source, target, true, true);
}

function readOnlyInstanceFits(rc: RelationClosure, source: Type, target: Type): boolean {
	if (source.kind != TypeKind.GenericInstance && target.kind != TypeKind.GenericInstance) return false;
	if (classBodyOf(source) != null || classBodyOf(target) != null) {
		if (source.kind == target.kind && sameGenericBase(source, target)) return false;
		if (isReadonlyView(createReadonlyView(target))) return false;
	}
	if (isAwaitable(source) != isAwaitable(target)) return false;
	if (classOutsideLineage(source, target) || missingRoutine(source, target) != "") return false;
	const from = structBodyOf(source);
	const to = structBodyOf(target);
	return from != null && to != null && from.kind == TypeKind.Struct && to.kind == TypeKind.Struct && readOnlyObjectFits(rc, from, to);
}

// Object assignability: nominal first, then structural (source has all target properties)
function isObjectAssignable(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	// Identity: same object → trivially assignable
	if (source == target) return true;
	if (source == null || target == null) return false;
	if (sameNominal(source, target)) return true;
	return objectLayoutFitsNotingBeyond(rc, source, target, isReadonlyView(target) || isMaybeType(target), isReadonlyView(target));
}

// A writable target field aliases the source's slot, so it must hold the same type
// (a field read through the view may be widened only when nothing can write it back).
function invariantFieldFits(sField: Type | null, tField: Type | null, readonlyTarget: boolean): boolean {
	if (readonlyTarget || sField == null || tField == null || isOpenSlot(sField) || isOpenSlot(tField)) return true;
	return slotWritesFit(sField, tField);
}

// A write of any value the target admits fits the source slot: strings, booleans, enum
// members and numbers of one representation (fieldReprMismatch refuses the widths that
// differ), and objects whose every field is such a slot. A literal slot admits only itself.
function slotWritesFit(a: Type, b: Type): boolean {
	if (sameType(a, b)) return true;
	if (holdsOnlyLiterals(a) || holdsOnlyLiterals(b)) return false;
	if (isStringRepr(a) && isStringRepr(b)) return true;
	const aBool = a.kind == TypeKind.Boolean || a.kind == TypeKind.BooleanLiteral;
	const bBool = b.kind == TypeKind.Boolean || b.kind == TypeKind.BooleanLiteral;
	if (aBool && bBool) return true;
	if ((isNumeric(a) || a.kind == TypeKind.NumberLiteral) && (isNumeric(b) || b.kind == TypeKind.NumberLiteral)) return true;
	if ((a.kind == TypeKind.EnumLiteral || a.kind == TypeKind.Enum) && (b.kind == TypeKind.EnumLiteral || b.kind == TypeKind.Enum)) return true;
	const sa = unwrapRefBase(a);
	const sb = unwrapRefBase(b);
	if (sa.kind != TypeKind.Struct || sb.kind != TypeKind.Struct || (a.kind == TypeKind.Ref) != (b.kind == TypeKind.Ref)) return false;
	if (!isUnnamedShape(sa) || !isUnnamedShape(sb)) return false;
	if (sb.typeNames.length > sa.typeNames.length || sa.typeChildren.length < sb.typeChildren.length) return false;
	for (let i = 0; i < sb.typeNames.length; i += 1) {
		if (sa.typeNames[i] != sb.typeNames[i] || !heldFieldFits(sa, sb, i as int32, false) || !slotWritesFit(sa.typeChildren[i], sb.typeChildren[i])) return false;
	}
	return true;
}

function heldFieldFits(source: Type, target: Type, index: int32, readonlyTarget: boolean): boolean {
	const held = heldAt(source, index);
	const wanted = heldAt(target, index);
	if (wanted != null) return held != null && sameType(held, wanted);
	return held == null || readonlyTarget;
}

function writeBackHint(field: string, here: Type, wide: Type, target: Type): string {
	return " — field '" + field + "' is " + typeDisplayName(here) + " here but " + typeDisplayName(wide)
		+ " in the target, and the target can write it back: declare the parameter "
		+ typeDisplayName(createReadonlyView(target)) + " to only read it, or give the field its exact type "
		+ typeDisplayName(here);
}

// The first field a view would widen while it can still write it, or empty. A union target is
// searched member by member, the member the value matched answering for the whole target.
function writableFieldHint(source: Type | null, target: Type | null): string {
	if (source == null || target == null || isReadonlyView(target)) return "";
	const s = unwrapRefBase(skipModifier(source) as Type);
	if (s.kind != TypeKind.Struct) return "";
	const shape = skipModifier(objectShapeTarget(source, target)) as Type;
	if (isReadonlyView(shape)) return "";
	const direct = positionalFieldsOf(shape);
	if (direct != null) return writableFieldHintAt(s, direct, target);
	const behind = instantiatedUnionBehind(shape);
	if (behind.kind != TypeKind.Union) return "";
	for (const member of behind.typeChildren) {
		const body = member == null || isReadonlyView(member) ? null : positionalFieldsOf(member);
		const hint = body == null ? "" : writableFieldHintAt(s, body, target);
		if (hint != "") return hint;
	}
	return "";
}

function writableFieldHintAt(s: Type, t: Type, target: Type): string {
	if (t.typeNames.length > s.typeNames.length) return "";
	for (let i = 0; i < t.typeNames.length; i += 1) {
		if (s.typeNames[i] != t.typeNames[i]) return "";
		if (i >= s.typeChildren.length || i >= t.typeChildren.length) return "";
		const held = heldAt(s, i as int32);
		if (held != null && heldAt(t, i as int32) == null && sameType(s.typeChildren[i], t.typeChildren[i])) return writeBackHint(t.typeNames[i], held, t.typeChildren[i], target);
		if (!sameType(s.typeChildren[i], t.typeChildren[i]) && isAssignable(s.typeChildren[i], createReadonlyView(t.typeChildren[i]))) {
			return writeBackHint(t.typeNames[i], s.typeChildren[i], t.typeChildren[i], target);
		}
	}
	return "";
}

function isActorDecl(t: Type): boolean {
	return t.sym != null && t.sym.symbolKind == SymbolKind.Actor;
}

function objectLayoutFits(rc: RelationClosure, source: Type, target: Type, readonlyTarget: boolean, readThroughView: boolean): boolean {
	if (isActorDecl(source) || isActorDecl(target)) return false;
	// Exact-field anon→named pairs are assignable; fitNode materializes the
	// member-wise re-construction. Every other anon→named pair stays rejected:
	// no lowering exists, so C emits two distinct types (clang error) while js
	// runs the cast silently. Annotating at the literal is the supported path.
	if (isAnonStructAdoption(source, target)) return true;
	if (isAnonLiteralName(source.typeName) && target.typeName != "" && !isAnonLiteralName(target.typeName)) return false;
	if (isValueStructDecl(target)) return valueStructBaseDepth(source, target) > 0;
	// Pin source/target fields to locals — the binder's flow narrowing on the
	// `source: Type | null` parameter doesn't always propagate into nested
	// for-of bodies (each loop iteration walks the narrowing chain anew).
	const sNames = source.typeNames;
	const sChildren = source.typeChildren;
	const tNames = target.typeNames;
	const tChildren = target.typeChildren;
	// Structural assign raw-casts the object, so the target's fields must land
	// on the SAME offsets in the source: same name at the same index, left to
	// right, target's list a prefix of the source's. Matching by name alone
	// would let `A{x,y}` pass as `B{y}` and read A's x. The reference permits
	// object upcasts for this reason and no other — the declared parent embeds
	// as the layout prefix (inheritanceDiff walks that chain; there is no
	// structural path for records). `extends` and `A & B` both flatten
	// parent-first (appendStructFields), so they satisfy this by construction.
	if (tNames.length > sNames.length) return false;
	let idx = 0;
	for (const targetProp of tNames) {
		if (sNames[idx] != targetProp) return false;
		if (idx < sChildren.length && idx < tChildren.length) {
			if (!heldFieldFits(source, target, idx as int32, readonlyTarget)) return false;
			if (!isAssignableIn(rc, sChildren[idx], readThroughView ? createReadonlyView(tChildren[idx]) : tChildren[idx])) return false;
			if (!invariantFieldFits(sChildren[idx], tChildren[idx], readonlyTarget)) return false;
			// Shared fields whose union/numeric repr differs would reinterpret
			// (mirror of the sameElementRepr gate on Array/Span/Ptr elements above).
			if (fieldReprMismatchIn(rc, sChildren[idx], tChildren[idx])) return false;
		}
		idx += 1;
	}
	return true;
}

// The property name an instance routine answers to (an accessor `get_x` is `x`);
// empty for a field, a static member or a constructor.
function routineName(raw: Node): string {
	const member = raw.kind == NodeKind.DecoratedDecl ? (raw.data as DecoratedDeclData).decoratedNode : raw;
	if (member == null || member.kind != NodeKind.MethodDecl) return "";
	const md = member.data as MethodDeclData;
	if (md.methodIsStatic) return "";
	return member.flags.has(NodeFlag.Accessor) ? md.methodName.substring(4) : md.methodName;
}

function classMembers(cls: Type): Node[] {
	const decl = classDeclNodeOf(cls.sym!);
	return decl != null && decl.kind == NodeKind.ClassDecl ? membersOf(decl) : [];
}

function answersTo(source: Type, fields: string[], name: string): boolean {
	if (fields.includes(name)) return true;
	let cls = classBodyOf(source);
	for (let depth = 0; cls != null && depth < 64; depth += 1) {
		for (const member of classMembers(cls)) {
			if (routineName(member) == name) return true;
		}
		cls = classBodyOf(cls.typeExtra);
	}
	return false;
}

export function declaresProperty(member: Type, name: string): boolean {
	const shape = peelToStruct(member);
	return answersTo(member, shape != null && shape.typeNames != null ? shape.typeNames : [], name);
}

// A class instance answers to its methods and accessors as well as its fields:
// the first routine of the target class the source has no member for, or empty.
// An instantiated class body has no class of its own; its instance relates it.
function classOutsideLineage(source: Type, target: Type): boolean {
	const targetClass = classBodyOf(target);
	if (targetClass == null) return false;
	if (classBodyOf(source) != null) return !derivesFromClass(source, targetClass.sym!);
	const shape = unwrapRefBase(source);
	return (shape.kind == TypeKind.Struct && !isMaybeType(shape)) || shape.kind == TypeKind.GenericInstance;
}

// What an `implements` clause relates: the class holds every member of the implemented
// type, field by field in the leading slots and routine by name. No conversion into a slot
// follows from it, so the lineage a class slot needs does not enter.
export function holdsMembersOf(classType: Type, implemented: Type): boolean {
	if (classBodyOf(implemented) == null) return isAssignable(classType, implemented);
	const shape = peelToStructOrUnion(implemented);
	return shape != null && missingRoutine(classType, implemented) == ""
		&& isObjectAssignable(createRelationClosure(), unwrapRefBase(classType), shape);
}

function missingRoutine(source: Type, target: Type): string {
	let cls = classBodyOf(target);
	if (cls == null) return "";
	const sourceClass = classBodyOf(source);
	const shape = unwrapRefBase(source);
	if (sourceClass != null && derivesFromClass(source, cls.sym!)) return "";
	if (sourceClass == null && (shape.kind != TypeKind.Struct || isMaybeType(shape)
		|| (shape.sym == null && !isAnonLiteralName(shape.typeName)))) return "";
	const fields = sourceClass != null ? sourceClass.typeNames : shape.typeNames;
	for (let depth = 0; cls != null && depth < 64; depth += 1) {
		for (const member of classMembers(cls)) {
			const name = routineName(member);
			if (name != "" && !answersTo(source, fields, name)) return name;
		}
		cls = classBodyOf(cls.typeExtra);
	}
	return "";
}

export function viewFieldNotHeld(source: Type, view: Type): string {
	const sNames = source.typeNames;
	const sChildren = source.typeChildren;
	const vChildren = view.typeChildren;
	let vi = 0;
	for (const name of view.typeNames) {
		let held = false;
		for (let si = 0; si < sNames.length; si += 1) {
			if (sNames[si] != name) continue;
			held = si < sChildren.length && vi < vChildren.length
				&& isAssignable(sChildren[si], vChildren[vi]) && !fieldReprMismatch(sChildren[si], vChildren[vi]);
			break;
		}
		if (!held) return name;
		vi += 1;
	}
	return "";
}

// A value of one object type reaching a slot of a DIFFERENT object type. This
// is the only class the assignment positions gate on: they historically fit
// their operand without consulting assignability at all, and widening them to
// the full relation would reject 223 deliberate sites in this tree (numeric
// narrowing that fitNode converts, `Ref`→`Ptr` non-owning links, the nullable
// idiom) against 0 sites of this class. Everything here is a raw pointer cast
// whose offsets do not line up — a silent wrong-field read, or a reinterpreted
// pointer when the reprs differ.
function objectShapeTarget(source: Type | null, target: Type | null): Type | null {
	const s = skipModifier(source);
	const t = skipModifier(target);
	if (s != null && t != null && !isMaybeType(s) && isMaybeType(t) && t.typeReturn != null) {
		return t.typeReturn;
	}
	return target;
}

// Error-path only: when a rejected object pair HAS every required field but in
// the wrong slots, "got A, expected B" reads like a compiler bug. Name the field
// that moved. Empty string when the plain message already explains the rejection.
export function explainStructuralPrefix(source: Type | null, target: Type | null): string {
	const reference = skipModifier(source);
	const value = skipModifier(target);
	if (reference != null && value != null && referenceIntoValue(reference, value)) {
		return " — an interface or class value is a reference and '" + typeDisplayName(value)
			+ "' is a value: write the fields you keep into a new '" + typeDisplayName(value) + "'";
	}
	const param = paramRefusal(skipModifier(source), skipModifier(target));
	if (param != "") return param;
	if (dropsReadonlyView(source, target)) {
		const fromArray = source != null && isReadonlyArray(nonNullMemberOfNullable(source) ?? source);
		return fromArray
			? " — a readonly array never converts back to the mutable type: declare the parameter "
				+ typeDisplayName(target != null && target.kind == TypeKind.Ref ? createReadonlyArray(target) : target) + ", or copy it with [...x]"
			: " — a read-only view never converts back to the mutable type: declare the parameter "
				+ typeDisplayName(createReadonlyView(target)) + ", or copy it with [...x]";
	}
	const writable = writableFieldHint(source, target);
	if (writable != "") return writable;
	const order = unionOrderHint(source, target);
	if (order != "") return order;
	const unionTarget = skipModifier(target);
	const dropped = keyDroppedIntoUnion(source, unionTarget != null && isMaybeType(unionTarget) ? unionTarget.typeReturn : unionTarget);
	if (dropped != "") return ` — it would be stored as a member without '${dropped}', which another member declares, so "${dropped}" in the value would answer for the wrong member: convert it to one member first (as)`;
	const lineage = classLineageHint(skipModifier(source), skipModifier(objectShapeTarget(source, target)));
	if (lineage != "") return lineage;
	return explainMemberPrefix(source, target);
}

// The members of `target` that `source` does not hold where a structural match reads them:
// a field in another slot, or a routine of a class `source` has no member for.
export function explainMemberPrefix(source: Type | null, target: Type | null): string {
	const shapeTarget = objectShapeTarget(source, target);
	const s0 = skipModifier(source);
	const t0 = skipModifier(shapeTarget);
	if (s0 == null || t0 == null) return "";
	const s = unwrapRefBase(s0);
	const t = unwrapRefBase(t0);
	if (s.kind != TypeKind.Struct || t.kind != TypeKind.Struct) return routineHint(s0, t0);
	if (s.typeName == "" || t.typeName == "") return "";
	if (sameNominal(s, t)) return "";
	if (isAnonLiteralName(s.typeName) && !isAnonLiteralName(t.typeName)) {
		return " (the literal froze as an anonymous type before reaching '" + t.typeName
			+ "'; annotate at the literal: `const x: " + t.typeName + " = { ... }`)";
	}
	const classOverInterface = classBodyOf(s) != null && t.sym != null && t.sym.symbolKind == SymbolKind.Interface;
	let ti = 0;
	for (const tProp of t.typeNames) {
		let foundAt = 0 - 1;
		let si = 0;
		for (const sProp of s.typeNames) {
			if (sProp == tProp) foundAt = si;
			si += 1;
		}
		if (foundAt < 0) {
			if (!answersTo(s0, [], tProp)) return "";
			return " (a class method is not a function-typed member: '" + t.typeName + "." + tProp
				+ "' is read as a field, so write '" + tProp + "' in " + s.typeName + " as the property `"
				+ tProp + " = () => ...`)";
		}
		if (foundAt != ti) {
			return " ('" + tProp + "' is field " + String(ti) + " of " + t.typeName
				+ " but field " + String(foundAt) + " of " + s.typeName
				+ "; a structural match is a pointer cast, so " + t.typeName
				+ "'s fields must be a leading prefix of " + s.typeName
				+ (classOverInterface ? " — reorder its fields)" : " — declare " + s.typeName + " as `extends " + t.typeName + "`"
					+ " or reorder its fields)");
		}
		ti += 1;
	}
	return routineHint(s, t);
}

function classLineageHint(source: Type | null, targetIn: Type | null): string {
	const target = targetIn != null ? unwrapRefNullUnion(targetIn) ?? targetIn : null;
	if (source == null || target == null || !classOutsideLineage(source, target)) return "";
	const from = typeDisplayName(source);
	const to = typeDisplayName(target);
	const sourceClass = classBodyOf(source);
	if (sourceClass != null && derivesFromClass(target, sourceClass.sym!)) {
		return " (not every " + from + " is a " + to + ": test it with `instanceof " + to
			+ "`, or convert it with `as " + to + "`, which is checked at run time)";
	}
	if (sourceClass == null) {
		const literal = isAnonLiteralName(unwrapRefBase(source).typeName) ? "annotate the literal `const x: " + to + " = { ... }`, or " : "";
		return " (" + from + " is not a " + to + ": classes convert only along `extends`; " + literal + "type the slot with an interface)";
	}
	return " (" + from + " is not a " + to + ": classes convert only along `extends`; make " + from
		+ " extend " + to + ", or type the slot with an interface)";
}

function routineHint(source: Type, target: Type): string {
	const routine = missingRoutine(source, target);
	if (routine == "") return "";
	return " (property '" + routine + "' is missing in type '" + typeDisplayName(source)
		+ "' but required in type '" + typeDisplayName(target) + "')";
}

// Duck-typed adoption boundary: a frozen anonymous-literal value may be
// re-constructed member-wise into a NAMED value struct when the field lists
// match EXACTLY (same names, order, and per-field type identity). Interface
// targets keep reference/aliasing semantics and stay rejected; extra-field
// (prefix) matches stay rejected — the C copy would drop fields the js
// identity keeps, a built-in parity split.
export function isAnonStructAdoption(sourceIn: Type | null, target: Type | null): boolean {
	if (sourceIn == null || target == null) return false;
	const source = sourceIn.kind == TypeKind.Ref && sourceIn.typeReturn != null ? sourceIn.typeReturn : sourceIn;
	if (source.kind != TypeKind.Struct || target.kind != TypeKind.Struct) return false;
	if (!isAnonLiteralName(source.typeName)) return false;
	if (target.typeName == "" || isAnonLiteralName(target.typeName)) return false;
	if (target.sym != null && target.sym.symbolKind == SymbolKind.Interface) return false;
	if (isMaybeType(target)) return false;
	const sNames = source.typeNames;
	const tNames = target.typeNames;
	if (sNames.length != tNames.length) return false;
	for (let i = 0; i < tNames.length; i += 1) {
		if (sNames[i] != tNames[i]) return false;
		if (i >= source.typeChildren.length || i >= target.typeChildren.length) return false;
		if (!sameType(source.typeChildren[i], target.typeChildren[i])) return false;
	}
	return true;
}

// ===== Overload Resolution =====

export enum TypeRelation {
	None,           // 0 - no match
	Convertible,    // 1 - requires conversion
	SignWidening,   // 2 - unsigned into a wider signed integer
	IntConv,        // 3 - int/float conversion
	Subtype,        // 4 - inheritance/structural
	Generic,        // 5 - generic param match / inference pending
	FromLiteral,    // 6 - from literal (proven safe)
	Exact,          // 7 - exact match
}

// ===== Type identity =====
//
// Identity answers "are these the SAME type", which is a different question
// from `typeRelation`/`isAssignable` ("may a value of one be used where the
// other is expected"). Control-flow merges need identity: two narrowed
// branches may only collapse into one when their types are the same, or a
// union variant is silently dropped.
//
interface SameTypeClosure {
	recCheck: int32;
	left: Cursor<Readonly<Type>>[];
	right: Cursor<Readonly<Type>>[];
}

function createSameTypeClosure(): SameTypeClosure {
	return { recCheck: 0, left: [], right: [] };
}

function maybeInnerKeepingView(t: Type): Type {
	if (!isMaybeType(t) || t.typeReturn == null) return t;
	return isReadonlyView(t) ? createReadonlyView(t.typeReturn) : t.typeReturn;
}

export function dropsReadonlyView(source: Type | null, target: Type | null): boolean {
	return dropsReadonlyViewIn(createRelationClosure(), source, target);
}

function dropsReadonlyViewIn(rc: RelationClosure, source: Type | null, target: Type | null): boolean {
	if (source == null || target == null) return false;
	let src: Type = source;
	let dst: Type = target;
	const srcInner = nonNullMemberOfNullable(source);
	if (srcInner != null) src = srcInner;
	const dstInner = nonNullMemberOfNullable(target);
	if (dstInner != null) dst = dstInner;
	src = maybeInnerKeepingView(src);
	dst = maybeInnerKeepingView(dst);
	const roArray = isReadonlyArray(src);
	if (!(isReadonlyView(src) || roArray) || isReadonlyView(dst) || (roArray && isReadonlyArray(dst))) return false;
	if (src.kind == TypeKind.Union && dst.kind != TypeKind.Union) return false;
	if (src.kind != TypeKind.Union && dst.kind == TypeKind.Union) {
		for (const member of dst.typeChildren) {
			if (isAssignableIn(rc, src, member)) return false;
		}
	}
	if (roArray) return dst.kind == TypeKind.Ref || dst.kind == TypeKind.Span || dst.kind == TypeKind.Ptr
		|| dst.kind == TypeKind.Union || dst.kind == TypeKind.Unknown;
	return dst.kind == TypeKind.Ref || dst.kind == TypeKind.Array || dst.kind == TypeKind.Span
		|| dst.kind == TypeKind.Ptr || dst.kind == TypeKind.Struct || dst.kind == TypeKind.Union || dst.kind == TypeKind.GenericInstance
		|| dst.kind == TypeKind.Unknown;
}

function isPrimitiveBrand(t: Readonly<Type>): boolean {
	return isBrandDistinct(t) && t.typeReturn != null && t.typeReturn.kind != TypeKind.Function;
}

function sameDistinct(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure = createSameTypeClosure()): boolean {
	if (isPrimitiveBrand(a) || isPrimitiveBrand(b)) {
		return isPrimitiveBrand(a) && isPrimitiveBrand(b) && a.typeName == b.typeName && sameTypeAux(a.typeReturn, b.typeReturn, c);
	}
	return sameNominalAux(a, b, c);
}

export function sameNominal(a: Readonly<Type>, b: Readonly<Type>): boolean {
	if (a == b) return true;
	return sameNominalAux(a, b, createSameTypeClosure());
}

export function expectsEnumMember(expected: Type, enumType: Type, member: string): boolean {
	if (expected.kind == TypeKind.Union) return expected.typeChildren.some((m: Type): boolean => expectsEnumMember(m, enumType, member));
	return expected.kind == TypeKind.EnumLiteral
		&& expected.typeReturn != null && sameNominal(expected.typeReturn, enumType)
		&& expected.typeNames.length > 0
		&& expected.typeNames[0] == member;
}

function sameNominalAux(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure): boolean {
	if (a == b) return true;
	if (isMaybeType(a) && isMaybeType(b)) return sameTypeAux(a.typeReturn, b.typeReturn, c);
	if (a.sym != null && b.sym != null) {
		return sameDeclaredSym(a.sym, b.sym) && (!a.typeFlags.has(TypeFlag.DuVariant)
			|| sameTypeList(a.typeChildren, b.typeChildren, c));
	}
	return a.sym == null && b.sym == null && a.kind == b.kind
		&& a.typeName != "" && a.typeName == b.typeName
		&& sameNameList(a.typeNames, b.typeNames) && sameTypeList(a.typeChildren, b.typeChildren, c) && sameHeldList(a, b, c);
}

// The variant of an enum-discriminated union whose key names the member `lit`
// denotes; -1 when `lit` is a member of another enum.
export function findVariantByEnumMember(unionType: Type, lit: Type): int32 {
	const enumT = unionType.typeExtra;
	if (enumT == null || enumT.kind != TypeKind.Enum || lit.kind != TypeKind.EnumLiteral
			|| lit.typeReturn == null || !sameNominal(lit.typeReturn, enumT)) return -1;
	const member = enumT.typeNames.indexOf(lit.typeNames[0]);
	if (member < 0) return -1;
	for (let vi = 0; vi + 1 < unionType.typeNames.length && vi < unionType.typeChildren.length; vi += 1) {
		if (variantKeyMember(enumT, unionType.typeNames[vi + 1]) == member) return vi;
	}
	return -1;
}

function isOwnGenericBase(base: Type, inst: Type): boolean {
	return inst.kind == TypeKind.GenericInstance && inst.typeExtra != null && unwrapRefBase(inst.typeExtra) == base;
}

export function sameGenericBase(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure = createSameTypeClosure()): boolean {
	if (a.typeExtra != null && b.typeExtra != null) {
		return sameNominalAux(unwrapRefBase(a.typeExtra), unwrapRefBase(b.typeExtra), c);
	}
	return a.typeName == b.typeName;
}

function plainObjectFields(t: Type | null): readonly string[] | null {
	const bare = skipModifier(t);
	if (bare == null || bare.kind != TypeKind.Ref || bare.typeReturn == null || classBodyOf(bare) != null) return null;
	const body = structBodyOf(bare.typeReturn);
	return body != null ? unwrapRefBase(body).typeNames : null;
}

export function keyDroppedIntoUnion(source: Type | null, union: Type | null): string {
	return keyDroppedIntoUnionIn(createRelationClosure(), source, union);
}

function keyDroppedIntoUnionIn(rc: RelationClosure, source: Type | null, union: Type | null): string {
	const own = plainObjectFields(source);
	if (own == null || union == null || union.kind != TypeKind.Union) return "";
	let stored: readonly string[] | null = null;
	for (const member of union.typeChildren) {
		if (sameType(member, source)) return "";
		const names = plainObjectFields(member);
		if (names == null || !isAssignableIn(rc, source, member)) continue;
		if (stored == null || names.length > stored.length) stored = names;
	}
	if (stored == null) return "";
	for (const key of own) {
		if (stored.includes(key)) continue;
		for (const member of union.typeChildren) {
			const names = plainObjectFields(member);
			if (names != null && names.includes(key)) return key;
		}
	}
	return "";
}

function isObjectRefPair(a: Type, b: Type): boolean {
	return a.kind == TypeKind.Ref && b.kind == TypeKind.Ref && a.typeReturn != null && b.typeReturn != null
		&& structBodyOf(a.typeReturn) != null && structBodyOf(b.typeReturn) != null;
}

function structBodyOf(t: Type): Type | null {
	const body = t.kind == TypeKind.GenericInstance ? t.typeReturn : t;
	if (body == null) return null;
	if (t.kind == TypeKind.GenericInstance && t.typeExtra != null && isValueStructDecl(unwrapRefBase(t.typeExtra))) return null;
	return unwrapRefBase(body).kind == TypeKind.Struct ? body : null;
}

function differentGenericsFit(rc: RelationClosure, source: Type, target: Type): boolean {
	if (source.typeExtra != null && isValueStructDecl(unwrapRefBase(source.typeExtra))) return false;
	if (target.typeExtra != null && isValueStructDecl(unwrapRefBase(target.typeExtra))) return false;
	const sBody = source.typeReturn;
	const tBody = target.typeReturn;
	if (sBody == null || tBody == null) return false;
	const s = unwrapRefBase(sBody);
	const t = unwrapRefBase(tBody);
	if (s.kind != TypeKind.Struct || t.kind != TypeKind.Struct) return isAssignableIn(rc, sBody, tBody);
	return (sBody.kind == TypeKind.Ref) == (tBody.kind == TypeKind.Ref) && objectLayoutFitsNotingBeyond(rc, s, t, isReadonlyView(target), isReadonlyView(target));
}

function objectLayoutFitsNotingBeyond(rc: RelationClosure, source: Type, target: Type, readonlyTarget: boolean, readThroughView: boolean): boolean {
	if (!objectLayoutFits(rc, source, target, readonlyTarget, readThroughView)) return false;
	noteHeldBeyond(target, source);
	return true;
}

function sameEnumMember(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure = createSameTypeClosure()): boolean {
	if (a.typeNames.length == 0 || b.typeNames.length == 0 || a.typeNames[0] != b.typeNames[0]) return false;
	if (a.typeReturn != null && b.typeReturn != null) return sameNominalAux(a.typeReturn, b.typeReturn, c);
	return a.typeName == b.typeName;
}

function skipAliasWrapper(t: Type): Type;
function skipAliasWrapper(t: Readonly<Type>): Readonly<Type>;
function skipAliasWrapper(t: Readonly<Type>): Readonly<Type> {
	if (t.kind == TypeKind.Alias && t.typeReturn != null) return skipAliasWrapper(t.typeReturn);
	return peelTransparentInstance(t) != t ? skipAliasWrapper(peelTransparentInstance(t)) : t;
}

export function sameType(a: Readonly<Type | null>, b: Readonly<Type | null>): boolean {
	if (a == b) return true;
	if (a == null || b == null) return false;
	return sameTypeAux(a, b, createSameTypeClosure());
}

function sameTypeAux(a: Readonly<Type | null>, b: Readonly<Type | null>, c: SameTypeClosure): boolean {
	if (a == b) return true;
	if (a == null || b == null) return false;
	const left = skipAliasWrapper(a);
	const right = skipAliasWrapper(b);
	if (left == right) return true;
	if (c.recCheck < 3) {
		c.recCheck += 1;
	} else {
		if (pairOnStack(c.left, c.right, left, right)) return true;
		c.left.push(left);
		c.right.push(right);
	}
	return sameTypeInner(left, right, c);
}

function sameTypeList(a: Readonly<Unowned<Type>[]>, b: Readonly<Unowned<Type>[]>, c: SameTypeClosure): boolean {
	if (a == null && b == null) return true;
	if (a == null || b == null) return false;
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (!sameTypeAux(a[i], b[i], c)) return false;
	}
	return true;
}

function sameNameList(a: Readonly<string[]>, b: Readonly<string[]>): boolean {
	if (a == null && b == null) return true;
	if (a == null || b == null) return false;
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

function sameHeldList(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure): boolean {
	const count = a.typeChildren.length > b.typeChildren.length ? a.typeChildren.length : b.typeChildren.length;
	for (let i = 0; i < count; i += 1) {
		const left = heldAt(a, i as int32);
		const right = heldAt(b, i as int32);
		if (left == null && right == null) continue;
		if (left == null || right == null || !sameTypeAux(left, right, c)) return false;
	}
	return true;
}

function sameStructType(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure = createSameTypeClosure()): boolean {
	if (isMaybeType(a) && isMaybeType(b)) return sameTypeAux(a.typeReturn, b.typeReturn, c);
	if (a.typeName != "" || b.typeName != "") return sameNominalAux(a, b, c);
	if (a.typeFlags != b.typeFlags) return false;
	if (!sameNameList(a.typeNames, b.typeNames)) return false;
	return sameTypeList(a.typeChildren, b.typeChildren, c) && sameHeldList(a, b, c);
}

function sameInnerType(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure = createSameTypeClosure()): boolean {
	if (a.typeReturn == null && b.typeReturn == null) return true;
	if (a.typeReturn == null || b.typeReturn == null) return false;
	return sameTypeAux(a.typeReturn, b.typeReturn, c);
}

function isDoubleKind(t: Readonly<Type>): boolean {
	return t.kind == TypeKind.Number || t.kind == TypeKind.Float64;
}

function sameTypeInner(a: Readonly<Type>, b: Readonly<Type>, c: SameTypeClosure): boolean {
	if (a.kind != b.kind) return isDoubleKind(a) && isDoubleKind(b);
	return match (a.kind) {
		TypeKind.Struct => sameStructType(a, b, c),
		TypeKind.Enum => sameNominalAux(a, b, c),
		TypeKind.Distinct => sameDistinct(a, b, c),
		TypeKind.GenericParam | TypeKind.StringLiteral | TypeKind.BooleanLiteral | TypeKind.NumberLiteral
			| TypeKind.TypeReference => a.typeName == b.typeName,
		TypeKind.EnumLiteral => sameEnumMember(a, b, c),
		TypeKind.GenericInstance => sameGenericBase(a, b, c) && sameTypeList(a.typeChildren, b.typeChildren, c),
		TypeKind.Union | TypeKind.Tuple | TypeKind.Varargs
			| TypeKind.Conditional | TypeKind.IndexedAccess | TypeKind.KeyOf | TypeKind.Intersection => sameTypeList(a.typeChildren, b.typeChildren, c),
		TypeKind.Mapped => a.typeValue == b.typeValue && sameTypeList(a.typeChildren, b.typeChildren, c),
		TypeKind.Function => isJsKeptFunction(a) == isJsKeptFunction(b) && isNoThrowFunction(a) == isNoThrowFunction(b) && sameTypeList(a.typeChildren, b.typeChildren, c) && sameInnerType(a, b, c),
		TypeKind.SizedArray => a.typeValue == b.typeValue && sameInnerType(a, b, c),
		TypeKind.Set => sameInnerType(a, b, c),
		TypeKind.Array | TypeKind.Span | TypeKind.Ref | TypeKind.Ptr
			| TypeKind.Borrow | TypeKind.Var | TypeKind.Sink
			| TypeKind.Lent => sameInnerType(a, b, c),
		// Primitives and every remaining kind carry no payload — same kind is
		// the whole answer.
		_ => true,
	};
}

function setRelation(rc: RelationClosure, formal: Type, actual: Type): TypeRelation {
	if (formal.typeReturn == null || actual.typeReturn == null) return sameInnerType(formal, actual) ? TypeRelation.Exact : TypeRelation.None;
	const elemRel = typeRelationIn(rc, formal.typeReturn, actual.typeReturn);
	if (elemRel == TypeRelation.Exact || elemRel == TypeRelation.Generic || elemRel == TypeRelation.FromLiteral) return elemRel;
	return TypeRelation.None;
}
function widensIntoMaybe(formal: Type, actual: Type): boolean {
	return isMaybeType(formal) && !isMaybeType(actual) && formal.typeReturn != null;
}

function maybeWideningRelation(rc: RelationClosure, formal: Type, actual: Type): TypeRelation {
	return typeRelationIn(rc, formal.typeReturn, actual) == TypeRelation.None ? TypeRelation.None : TypeRelation.Subtype;
}

export function typeRelation(formal: Type | null, actual: Type | null): TypeRelation {
	return typeRelationIn(createRelationClosure(), formal, actual);
}

function typeRelationIn(rc: RelationClosure, formal: Type | null, actual: Type | null): TypeRelation {
	if (formal == null || actual == null) return typeRelationInner(rc, formal, actual);
	if (formal.kind == TypeKind.Cursor && formal.typeReturn != null) return typeRelationIn(rc, formal.typeReturn, actual);
	if (actual.kind == TypeKind.Cursor && actual.typeReturn != null) return typeRelationIn(rc, formal, actual.typeReturn);
	if (dropsReadonlyViewIn(rc, actual, formal)) return TypeRelation.None;
	if (pairOnStack(rc.relationFormals, rc.relationActuals, formal, actual)) return TypeRelation.Exact;
	if (rc.relationFormals.length >= RELATION_MAX_DEPTH) return TypeRelation.None;
	rc.relationFormals.push(formal);
	rc.relationActuals.push(actual);
	const result = typeRelationInner(rc, formal, actual);
	rc.relationFormals.pop();
	rc.relationActuals.pop();
	return result == TypeRelation.Exact && dropsReadonlyViewIn(rc, formal, actual) ? TypeRelation.Subtype : result;
}

function typeRelationInner(rc: RelationClosure, formal: Type | null, actual: Type | null): TypeRelation {
	if (formal == null || actual == null) return TypeRelation.None;
	// Ownership modifiers (Sink/Lent) are transparent — unwrap before comparison.
	if (formal.kind == TypeKind.Sink || formal.kind == TypeKind.Lent) {
		if (formal.typeReturn != null) formal = formal.typeReturn;
	}
	if (actual.kind == TypeKind.Sink || actual.kind == TypeKind.Lent) {
		if (actual.typeReturn != null) actual = actual.typeReturn;
	}
	formal = peelTransparentInstance(formal);
	actual = peelTransparentInstance(actual);
	const asIterator = iteratorSlotView(formal, actual);
	if (asIterator != null) return typeRelationIn(rc, formal, asIterator) == TypeRelation.None ? TypeRelation.None : TypeRelation.Convertible;
	// Never is the bottom type — relates to everything. After exhaustive
	// narrowing eliminates all union variants, the residual is never.
	if (actual.kind == TypeKind.Never) return TypeRelation.Exact;
	if (classOutsideLineage(actual, formal)) return TypeRelation.None;
	if (formal.kind == TypeKind.Function && actual.kind != TypeKind.Function) {
		const widened = distinctWidenBody(actual);
		if (widened != null && widened.kind == TypeKind.Function) {
			return typeRelationIn(rc, formal, widened) == TypeRelation.None ? TypeRelation.None : TypeRelation.Subtype;
		}
	}
	// Same kind: dispatch on type-specific rules
	if (formal.kind == actual.kind) {
		return match (formal.kind) {
			TypeKind.Struct => {
				if (formal == actual || sameStructType(formal, actual)) return TypeRelation.Exact;
				if (widensIntoMaybe(formal, actual)) return maybeWideningRelation(rc, formal, actual);
				if (isObjectAssignable(rc, actual, formal) && missingRoutine(actual, formal) == "") return TypeRelation.Subtype;
				return TypeRelation.None;
			},
			TypeKind.Enum => sameNominal(formal, actual) ? TypeRelation.Exact : TypeRelation.None,
			TypeKind.Distinct => sameDistinct(formal, actual) ? TypeRelation.Exact : TypeRelation.None,
			// Literal types carry their value in typeName — two different literals
			// are different types (isAssignable :368/:384, sameType :651).
			TypeKind.StringLiteral | TypeKind.BooleanLiteral | TypeKind.NumberLiteral => {
				if (formal.typeName == actual.typeName) return TypeRelation.Exact;
				return TypeRelation.None;
			},
			TypeKind.EnumLiteral => sameEnumMember(formal, actual) ? TypeRelation.Exact : TypeRelation.None,
			TypeKind.Set => setRelation(rc, formal, actual),
			TypeKind.SizedArray => {
				if (formal.typeValue != actual.typeValue) return TypeRelation.None;
				if (formal.typeReturn != null && actual.typeReturn != null) {
					const elemRel = typeRelationIn(rc, formal.typeReturn, actual.typeReturn);
					if (elemRel == TypeRelation.None) return TypeRelation.None;
					return elemRel;
				}
				return TypeRelation.Exact;
			},
			TypeKind.Array | TypeKind.Span | TypeKind.Ref | TypeKind.Ptr => {
				if (formal.kind == TypeKind.Ref && isReadonlyView(formal) && formal.typeReturn != null && actual.typeReturn != null
					&& typeRelationIn(rc, formal.typeReturn, actual.typeReturn) == TypeRelation.None) {
					return isAssignableIn(rc, actual, formal) ? TypeRelation.Subtype : TypeRelation.None;
				}
				if (formal.typeReturn != null && actual.typeReturn != null) {
					const readsElem = isReadonlyView(formal) && formal.kind != TypeKind.Ref && formal.kind != TypeKind.Ptr;
					const elemRel = readsElem ? typeRelationIn(rc, readElementOf(formal.typeReturn), readElementOf(actual.typeReturn)) : typeRelationIn(rc, formal.typeReturn, actual.typeReturn);
					if (elemRel == TypeRelation.None) return TypeRelation.None;
					return elemRel;
				}
				return TypeRelation.Exact;
			},
			TypeKind.GenericInstance => {
				// Structural type arg comparison (Result, Promise, Map, Set, user generics)
				if (!sameGenericBase(formal, actual)) return ancestorRelation(rc, formal, actual);
				const giLimit = formal.typeChildren.length < actual.typeChildren.length ? formal.typeChildren.length : actual.typeChildren.length;
				let instRel = TypeRelation.Exact;
				for (let gi = 0; gi < giLimit; gi += 1) {
					const argRel = typeRelationIn(rc, formal.typeChildren[gi], actual.typeChildren[gi]);
					if (argRel == TypeRelation.Generic) instRel = TypeRelation.Generic;
					else if (argRel != TypeRelation.Exact && !sameInstanceArg(rc, actual.typeChildren[gi], formal.typeChildren[gi])) return TypeRelation.None;
				}
				return instRel;
			},
			TypeKind.Function => {
				// Nim procTypeRel (sigmatch.nim:789): arity, then every param, then
				// the return type, combined with minRel — the weakest component wins.
				// callConv as getProcConvMismatch folds it: an inline routine fits only an
				// inline slot, and a closure never fits a plain function pointer.
				if (callConvMismatch(actual, formal)) return TypeRelation.None;
				const slotTuple = fixedTupleRest(formal);
				if (slotTuple != null && arityAdaptsIn(rc, actual, formal)) return typeRelationIn(rc, tupleRestExpanded(formal, slotTuple), actual);
				const formalParams = runtimeParams(formal);
				const actualParams = runtimeParams(actual);
				if (formalParams.length != actualParams.length) {
					if (arityAdaptsIn(rc, actual, formal) || shortensGenericSlot(actual, formal, formalParams, actualParams)) return adaptedRelation(rc, formal, actual, formalParams, actualParams);
					return TypeRelation.None;
				}
				let worst = TypeRelation.Exact;
				for (let pi = 0; pi < formalParams.length; pi += 1) {
					if (paramModeDiffers(formalParams[pi], actualParams[pi])) return TypeRelation.None;
					if (fnSlotReprMismatch(rc, formalParams[pi], actualParams[pi])) return TypeRelation.None;
					const paramRel = typeRelationIn(rc, formalParams[pi], actualParams[pi]);
					if (paramRel == TypeRelation.None) return TypeRelation.None;
					if (paramRel < worst) worst = paramRel;
				}
				// A null side carries no information (inference pending), so it does
				// not penalise — only two known return types are compared.
				if (formal.typeReturn != null && actual.typeReturn != null) {
					if (fnSlotReprMismatch(rc, formal.typeReturn, actual.typeReturn)) return TypeRelation.None;
					const retRel = typeRelationIn(rc, formal.typeReturn, actual.typeReturn);
					if (retRel == TypeRelation.None) return TypeRelation.None;
					if (retRel < worst) worst = retRel;
				}
				return worst;
			},
			TypeKind.Union | TypeKind.Tuple => {
				if (sameType(formal, actual)) return TypeRelation.Exact;
				return isAssignableIn(rc, actual, formal) ? TypeRelation.Subtype : TypeRelation.None;
			},
			_ => TypeRelation.Exact,
		};
	}
	if ((formal.kind == TypeKind.GenericInstance && actual.kind == TypeKind.Struct)
			|| (formal.kind == TypeKind.Struct && actual.kind == TypeKind.GenericInstance)) {
		return ancestorRelation(rc, formal, actual);
	}
	// Var (out param) unwrap: formal is Var<T>, actual is T → match inner
	if (formal.kind == TypeKind.Var && formal.typeReturn != null) {
		return typeRelationIn(rc, formal.typeReturn, actual);
	}

	if (actual.kind == TypeKind.Unknown && !takesUnknown(formal)) return TypeRelation.None;
	// Inference sentinels + user unknown score as Generic
	if (formal.kind == TypeKind.Unknown || actual.kind == TypeKind.Unknown
		|| formal.kind == TypeKind.None || actual.kind == TypeKind.None
		|| formal.kind == TypeKind.Inferred || actual.kind == TypeKind.Inferred) {
		return TypeRelation.Generic;
	}
	// GenericParam = inference pending
	if (formal.kind == TypeKind.GenericParam || actual.kind == TypeKind.GenericParam) {
		return TypeRelation.Generic;
	}
	// Implicit coercion to Span: T[] -> Span<T> or T[N] -> Span<T>
	if (formal.kind == TypeKind.Span) {
		const seq = actual.kind == TypeKind.Ref && actual.typeReturn != null
			&& actual.typeReturn.kind == TypeKind.Array ? actual.typeReturn : actual;
		if (seq.kind == TypeKind.Array || seq.kind == TypeKind.SizedArray) {
			const elemRel = typeRelationIn(rc, formal.typeReturn, seq.typeReturn);
			if (elemRel >= TypeRelation.Generic) return TypeRelation.Subtype;
		}
		const viewed = typedArrayElement(actual);
		if (viewed != null && typeRelationIn(rc, formal.typeReturn, viewed) >= TypeRelation.Generic) return TypeRelation.Subtype;
	}
	// Error type = suppress cascading
	if (formal.kind == TypeKind.Error || actual.kind == TypeKind.Error) {
		return TypeRelation.Exact;
	}
	if (crossesCharBoundary(actual, formal)) return TypeRelation.None;
	if (isDoubleKind(formal) && isDoubleKind(actual)) return TypeRelation.Exact;
	// FromLiteral: Number/Float64 → sized numeric formal (number and float64 are both IEEE 754 double)
	// Must check before int-to-int widening since Number and Float64 share rank with sized types
	if (isIntegerType(formal) && (actual.kind == TypeKind.Number || actual.kind == TypeKind.Float64)) {
		return TypeRelation.None;
	}
	if (isNumeric(formal) && (actual.kind == TypeKind.Number || actual.kind == TypeKind.Float64)) {
		return TypeRelation.FromLiteral;
	}
	if (isIntegerType(actual) && isNumeric(formal) && !isIntegerType(formal)
		&& !intExactInFloat(actual, formal)) {
		return TypeRelation.None;
	}
	if (isIntegerType(actual) && isNumeric(formal) && !isIntegerType(formal)) {
		return TypeRelation.Convertible;
	}
	// Numeric widening: sized → Number
	if (isNumeric(actual) && formal.kind == TypeKind.Number) {
		return TypeRelation.IntConv;
	}
	if (refusesIntConv(actual, formal)) return TypeRelation.None;
	if (isNumeric(actual) && isNumeric(formal) && actual.kind != formal.kind
		&& integerRank(actual) <= integerRank(formal)) {
		return isUnsignedIntegerType(actual) && isIntegerType(formal) && !isUnsignedIntegerType(formal)
			? TypeRelation.SignWidening
			: TypeRelation.IntConv;
	}
	// Null to nullable (mirrors isAssignableInner's null-source switch).
	if (actual.kind == TypeKind.Null) {
		if (isMaybeType(formal) ||
			formal.kind == TypeKind.Function || formal.kind == TypeKind.Ref || formal.kind == TypeKind.Ptr ||
			formal.kind == TypeKind.Void) {
			return TypeRelation.Subtype;
		}
	}
	// StringLiteral → String (mirrors isAssignable :362).
	if (formal.kind == TypeKind.String && actual.kind == TypeKind.StringLiteral) {
		return TypeRelation.Subtype;
	}
	if (actual.kind == TypeKind.NumberLiteral && formal.kind != TypeKind.Union) {
		const baseRel = typeRelationIn(rc, formal, numberLiteralBase(actual));
		return baseRel == TypeRelation.Exact ? TypeRelation.Subtype : baseRel;
	}
	// BooleanLiteral → Boolean (mirrors isAssignable :381; the reverse stays None).
	if (formal.kind == TypeKind.Boolean && actual.kind == TypeKind.BooleanLiteral) {
		return TypeRelation.Subtype;
	}
	// EnumLiteral cross-kind rules:
	// formal=Enum(K), actual=EnumLiteral(K,A) → Subtype (literal narrows general enum)
	if (formal.kind == TypeKind.Enum && actual.kind == TypeKind.EnumLiteral) {
		if (actual.typeReturn != null && sameNominal(formal, actual.typeReturn)) return TypeRelation.Subtype;
		return TypeRelation.None;
	}
	// formal=EnumLiteral(K,A), actual=Enum(K) → None (would lose specificity)
	if (formal.kind == TypeKind.EnumLiteral && actual.kind == TypeKind.Enum) {
		return TypeRelation.None;
	}
	// EnumLiteral → numeric (enums are ints at runtime)
	if (actual.kind == TypeKind.EnumLiteral && isNumeric(formal)) {
		return TypeRelation.IntConv;
	}
	if (widensIntoMaybe(formal, actual)) return maybeWideningRelation(rc, formal, actual);
	// Union target: best match
	if (formal.kind == TypeKind.Union) {
		let best = TypeRelation.None;
		for (const member of formal.typeChildren) {
			const rel = typeRelationIn(rc, member, actual);
			if ((rel as number) > (best as number)) { best = rel; }
		}
		return best;
	}
	// Union actual: every member must relate — the weakest member relation wins.
	// Dual of isAssignable's union-source arm (:406); without it overload
	// resolution and assignment disagree on the same pair.
	if (actual.kind == TypeKind.Union) {
		let weakest = TypeRelation.Exact;
		for (const member of actual.typeChildren) {
			const rel = typeRelationIn(rc, formal, member);
			if (rel == TypeRelation.None) return TypeRelation.None;
			if ((rel as number) < (weakest as number)) { weakest = rel; }
		}
		return weakest;
	}
	if (formal.kind == TypeKind.CString
			&& (actual.kind == TypeKind.String || actual.kind == TypeKind.StringLiteral)) {
		return TypeRelation.Convertible;
	}
	if (formal.kind == TypeKind.String && actual.kind == TypeKind.CString) {
		return TypeRelation.Convertible;
	}
	return TypeRelation.None;
}

function ancestorRelation(rc: RelationClosure, formal: Type, actual: Type): TypeRelation {
	const ancestor = classAncestorInstance(actual, formal);
	if (ancestor == null) return TypeRelation.None;
	const rel = typeRelationIn(rc, formal, ancestor);
	return rel == TypeRelation.Exact || rel == TypeRelation.Generic ? TypeRelation.Subtype : rel;
}

export interface TypeParamFold {
	names: string[];
	params: Type[];
	types: Type[];
	chosen: int32[];
	misfits: int32[];
}

export function foldTypeParamCandidates(candParams: Type[], candTypes: Type[], skip: boolean[], fixed: UnifyBindings, literal: boolean[] = [], fromMapped: boolean[] = []): TypeParamFold {
	const out: TypeParamFold = { names: [], params: [], types: [], chosen: [], misfits: [] };
	const order: int32[] = [];
	for (let ci = 0; ci < candParams.length; ci += 1) { if (!isLiteralCandidate(literal, ci) && !isLiteralCandidate(fromMapped, ci)) order.push(ci); }
	for (let ci = 0; ci < candParams.length; ci += 1) { if (isLiteralCandidate(literal, ci) && !isLiteralCandidate(fromMapped, ci)) order.push(ci); }
	for (let ci = 0; ci < candParams.length; ci += 1) { if (isLiteralCandidate(fromMapped, ci)) order.push(ci); }
	const firsts: Type[] = [];
	for (let oi = 0; oi < order.length; oi += 1) {
		const ci = order[oi];
		const param = candParams[ci];
		if (firsts.indexOf(param) >= 0) continue;
		firsts.push(param);
		const fixedIdx = fixed.params.indexOf(param);
		let chosen: int32 = -1;
		let bound = fixedIdx >= 0 ? fixed.types[fixedIdx] : candTypes[ci];
		if (fixedIdx < 0) {
			chosen = ci;
			for (let oj = oi + 1; oj < order.length; oj += 1) {
				const cj = order[oj];
				if (candParams[cj] != param || skip[cj] || outranked(fromMapped, cj, ci)) continue;
				if (acceptsAtValueSite(candTypes[cj], bound) && !candidateFits(candTypes[cj], isLiteralCandidate(literal, cj), bound)) { bound = candTypes[cj]; chosen = cj; }
			}
		}
		out.names.push(param.typeName);
		out.params.push(param);
		out.types.push(bound);
		out.chosen.push(chosen);
		for (let oj = oi; oj < order.length; oj += 1) {
			const cj = order[oj];
			if (candParams[cj] != param || cj == chosen || skip[cj] || outranked(fromMapped, cj, ci)) continue;
			if (!candidateFits(candTypes[cj], isLiteralCandidate(literal, cj), bound)) out.misfits.push(cj);
		}
	}
	return out;
}

// Reference: inferWithPriority — a candidate inferred through a homomorphic mapped type is
// dropped when the parameter also has a direct one.
function outranked(fromMapped: boolean[], candidate: int32, first: int32): boolean {
	return isLiteralCandidate(fromMapped, candidate) && !isLiteralCandidate(fromMapped, first);
}

function isLiteralCandidate(literal: boolean[], ci: int32): boolean {
	return ci < literal.length && literal[ci];
}

function candidateFits(candidate: Type, fromLiteral: boolean, bound: Type): boolean {
	return fromLiteral ? literalShapeFits(candidate, bound) : acceptsAtValueSite(bound, candidate);
}

function acceptsAtValueSite(target: Type, source: Type): boolean {
	if (isAssignable(source, target)) return true;
	return source.kind != TypeKind.Null && widensIntoMaybe(target, source) && isAssignable(source, target.typeReturn);
}

// An object literal's own type against a declared type: the literal is retyped by the
// declared type once inference ends, so it fits when every property it writes is a field
// of that type with a fitting value and every required field is written.
function literalShapeFits(literal: Type, target: Type): boolean {
	if (isAssignable(literal, target)) return true;
	const s = peelToStructOrUnion(literal);
	const t = peelToStructOrUnion(target);
	if (s == null || t == null || s.kind != TypeKind.Struct || t.kind != TypeKind.Struct || isMaybeType(t)) return false;
	for (let i = 0; i < s.typeNames.length && i < s.typeChildren.length; i += 1) {
		const j = t.typeNames.indexOf(s.typeNames[i]);
		if (j < 0 || j >= t.typeChildren.length || !literalShapeFits(s.typeChildren[i], t.typeChildren[j])) return false;
	}
	for (const name of t.typeNames) {
		if (s.typeNames.indexOf(name) < 0 && (t.optionalFields == null || t.optionalFields.indexOf(name) < 0)) return false;
	}
	return true;
}

// ===== Standard-Aligned Overload Resolution (Priority-Based) =====

// Candidate scoring with per-category counters (Standard reference pattern).
// All fields included upfront so struct never changes (DRC #32 safe).
export interface CandidateScore {
	exactMatches: number;       // isEqual matches
	genericMatches: number;     // isGeneric / isInferred matches
	subtypeMatches: number;     // isSubtype / isSubrange matches
	intConvMatches: number;     // isIntConv + isFromIntLit (Standard weight: += 256)
	signWideningMatches: number;
	convMatches: number;        // isConvertible (converters — always 0 for now)
	inheritancePenalty: number; // class hierarchy depth (-1 = inactive)
	calleeScope: number;        // scope depth where candidate found (higher = inner)
}

export function emptyCandidateScore(): CandidateScore {
	return {
		exactMatches: 0, genericMatches: 0, subtypeMatches: 0,
		intConvMatches: 0, signWideningMatches: 0, convMatches: 0,
		inheritancePenalty: -1, calleeScope: 0,
	};
}

export function isNoMatch(score: CandidateScore): boolean {
	return score.exactMatches == -1;
}

// Score a candidate function against actual arguments (Standard-aligned priority counters).
// Maps TypeRelation → counter increments matching standard reference implementation.
// minArity: minimum required args (default = paramTypes.length, i.e. all required).
export function scoreCandidatePriority(paramTypes: readonly Unowned<Type>[], argTypes: Type[], minArity: number): CandidateScore {
	return scoreCandidateWithSkip(paramTypes, argTypes, minArity);
}

// Score variant that treats args marked in skipMask as unconditional Subtype
// matches (context-sensitive args in two-pass overload resolution — object
// literals and arrow functions are re-checked with the winner's param types in
// Pass 2, so Pass 1 scoring must not reject them for partial/incomplete typing).
export function scoreCandidateWithSkip(paramTypes: readonly Unowned<Type>[], argTypes: Type[], minArity: number, skipMask: boolean[] = [], literalRels: int32[] | null = null, restFrom: int32 = -1): CandidateScore {
	const score = emptyCandidateScore();
	if (argTypes.length < minArity || argTypes.length > paramTypes.length) {
		score.exactMatches = -1;
		return score;
	}
	// Score only provided args (default-filled params don't contribute)
	for (let i = 0; i < argTypes.length; i += 1) {
		if (i < skipMask.length && skipMask[i]) {
			score.subtypeMatches = score.subtypeMatches + 1;
			continue;
		}
		let rel = literalRels != null && i < literalRels.length && literalRels[i] >= 0
			? literalRels[i] as TypeRelation
			: argRelation(paramTypes[i], argTypes[i]);
		if (rel == TypeRelation.None) {
			score.exactMatches = -1;
			return score;
		}
		if (restFrom >= 0 && i >= restFrom && (rel == TypeRelation.Exact || rel == TypeRelation.Generic)) rel = TypeRelation.Convertible;
		countRelation(score, rel);
		if (rel == TypeRelation.Exact || rel == TypeRelation.Subtype) addInheritancePenalty(score, classDistance(argTypes[i], paramTypes[i]));
	}
	return score;
}

// An argument that lands on one member of a wider union parameter is a subtype
// match, so `f(x: int32)` outranks `f(x: int32 | string)` for an int32, as the
// reference ranks a nullable widening; a literal into a literal set stays exact.
function argRelation(formal: Type, actual: Type): TypeRelation {
	const rel = typeRelation(formal, actual);
	if (rel != TypeRelation.Exact) return rel;
	const slot = skipModifier(formal);
	if (slot == null || slot.kind != TypeKind.Union || literalUnionBase(slot) != null) return rel;
	return sameType(slot, actual) ? rel : TypeRelation.Subtype;
}

function addInheritancePenalty(score: CandidateScore, depth: int32): void {
	if (depth < 0) return;
	score.inheritancePenalty += depth + (score.inheritancePenalty < 0 ? 1 : 0);
}

export function countRelation(score: CandidateScore, rel: TypeRelation): void {
	match (rel) {
		TypeRelation.Exact => { score.exactMatches = score.exactMatches + 1; },
		TypeRelation.FromLiteral => { score.intConvMatches = score.intConvMatches + 256; },
		TypeRelation.Generic => { score.genericMatches = score.genericMatches + 1; },
		TypeRelation.Subtype => { score.subtypeMatches = score.subtypeMatches + 1; },
		TypeRelation.IntConv => { score.intConvMatches = score.intConvMatches + 1; },
		TypeRelation.SignWidening => { score.signWideningMatches = score.signWideningMatches + 1; },
		TypeRelation.Convertible => { score.convMatches = score.convMatches + 1; },
		_ => {},
	};
}

// Compare inheritance penalties. -1 = inactive (sentinel).
// Lower penalty = more specific (better). Returns >0 if a is better.
function cmpInheritancePenalty(a: number, b: number): number {
	if (a == -1 && b == -1) return 0;
	if (a == -1) return -1; // a inactive, b has penalty → b is better
	if (b == -1) return 1;  // b inactive, a has penalty → a is better
	return b - a; // lower penalty is better, so b - a > 0 means a < b means a wins
}

// Standard-aligned priority comparison (9-step chain from reference signature matching).
// Returns >0 if a is better, <0 if b is better, 0 if ambiguous.
// candidateTypeA/B are the Function types for generic specialization (Phase 5).
// Pass null to skip steps 7-8.
export function cmpCandidates(a: CandidateScore, b: CandidateScore,
	candidateTypeA: Type | null, candidateTypeB: Type | null): number {
	// 1. Exact matches (highest priority)
	let result = a.exactMatches - b.exactMatches;
	if (result != 0) return result;
	// 2. Generic matches
	result = a.genericMatches - b.genericMatches;
	if (result != 0) return result;
	// 3. Subtype matches
	result = a.subtypeMatches - b.subtypeMatches;
	if (result != 0) return result;
	// 4. Int conversion matches
	result = (a.intConvMatches + a.signWideningMatches) - (b.intConvMatches + b.signWideningMatches);
	if (result != 0) return result;
	result = b.signWideningMatches - a.signWideningMatches;
	if (result != 0) return result;
	// 5. Conversion matches
	result = a.convMatches - b.convMatches;
	if (result != 0) return result;
	// 6. Inheritance penalty (lower = better)
	result = cmpInheritancePenalty(a.inheritancePenalty, b.inheritancePenalty);
	if (result != 0) return result;
	// 7. checkGeneric — generic specialization (Phase 5, stubbed)
	if (candidateTypeA != null && candidateTypeB != null) {
		result = checkGenericSpecialization(candidateTypeA, candidateTypeB);
		if (result != 0) return result;
		// 8. complexDisambiguation — genericness depth (Phase 5, stubbed)
		result = complexDisambiguation(candidateTypeA, candidateTypeB);
		if (result != 0) return result;
		result = checkUnionSpecialization(candidateTypeA, candidateTypeB);
		if (result != 0) return result;
	}
	// 9. Scope depth (higher = inner scope = preferred)
	result = a.calleeScope - b.calleeScope;
	return result;
}

// The relation of one candidate's formal to the other's with nothing bound: a type parameter
// on the formal side takes anything, a type parameter on the actual side fits only a
// type parameter, and a callback, instance or element type is related part by part.
function specializationRelation(formal: Type, actual: Type): TypeRelation {
	if (formal.kind == TypeKind.GenericParam) return TypeRelation.Generic;
	if (actual.kind == TypeKind.GenericParam) return TypeRelation.None;
	if (formal.kind != actual.kind) return typeRelation(formal, actual);
	if (formal.kind == TypeKind.Function) {
		if (formal.typeChildren.length != actual.typeChildren.length) return typeRelation(formal, actual);
		let worst = TypeRelation.Exact;
		for (let i = 0; i < formal.typeChildren.length; i += 1) {
			const rel = specializationRelation(formal.typeChildren[i], actual.typeChildren[i]);
			if (rel == TypeRelation.None) return TypeRelation.None;
			if (rel < worst) worst = rel;
		}
		if (formal.typeReturn == null || actual.typeReturn == null) return worst;
		const ret = specializationRelation(formal.typeReturn, actual.typeReturn);
		return ret < worst ? ret : worst;
	}
	if (formal.kind == TypeKind.GenericInstance && sameGenericBase(formal, actual) && formal.typeChildren.length == actual.typeChildren.length) {
		let worst = TypeRelation.Exact;
		for (let i = 0; i < formal.typeChildren.length; i += 1) {
			const rel = specializationRelation(formal.typeChildren[i], actual.typeChildren[i]);
			if (rel == TypeRelation.None) return TypeRelation.None;
			if (rel < worst) worst = rel;
		}
		return worst;
	}
	return typeRelation(formal, actual);
}

// Generic specialization: cross-test formal types for specificity.
// Returns >0 if A is more specific, <0 if B, 0 if equal/contradictory.
export function checkGenericSpecialization(typeA: Type, typeB: Type): number {
	if (typeA == null || typeB == null) return 0;
	if (typeA.kind != TypeKind.Function || typeB.kind != TypeKind.Function) return 0;
	const lenA = typeA.typeChildren.length;
	const lenB = typeB.typeChildren.length;
	if (lenA != lenB) return 0;
	let aWins = 0;
	let bWins = 0;
	let i = 0;
	while (i < lenA) {
		const pA = typeA.typeChildren[i];
		const pB = typeB.typeChildren[i];
		const bTakesA = specializationRelation(pB, pA);
		const aTakesB = specializationRelation(pA, pB);
		if (bTakesA == TypeRelation.Generic && aTakesB == TypeRelation.None) {
			aWins = aWins + 1;
		} else if (aTakesB == TypeRelation.Generic && bTakesA == TypeRelation.None) {
			bWins = bWins + 1;
		}
		i = i + 1;
	}
	if (aWins > 0 && bWins == 0) return 1;
	if (bWins > 0 && aWins == 0) return -1;
	return 0; // contradiction or equal
}

// checkGeneric's cross-test for union formals, which the reference types as `A | B`
// typeclasses, and for a lone string literal, a one-member set: a formal that fits inside
// the other candidate's formal, and not the reverse, is the more specific overload
// (`"a" | "b"` and `"a"` over `string`).
export function checkUnionSpecialization(typeA: Type, typeB: Type): number {
	if (typeA.kind != TypeKind.Function || typeB.kind != TypeKind.Function) return 0;
	if (typeA.typeChildren.length != typeB.typeChildren.length) return 0;
	let winner = 0;
	for (let i = 0; i < typeA.typeChildren.length; i += 1) {
		const pA = typeA.typeChildren[i];
		const pB = typeB.typeChildren[i];
		if (pA == null || pB == null || (!isLiteralSetFormal(pA) && !isLiteralSetFormal(pB))) continue;
		const aFitsB = typeRelation(pB, pA) != TypeRelation.None;
		const bFitsA = typeRelation(pA, pB) != TypeRelation.None;
		if (aFitsB && !bFitsA) {
			if (winner < 0) return 0;
			winner = 1;
		} else if (bFitsA && !aFitsB) {
			if (winner > 0) return 0;
			winner = -1;
		}
	}
	return winner;
}

function isLiteralSetFormal(t: Type): boolean {
	return t.kind == TypeKind.Union || t.kind == TypeKind.StringLiteral;
}

// Count generic nesting depth of a type (Standard reference implementation).
// Higher depth = more specific overload.
// GenericParam = 1, Container<T> = 1 + sumGeneric(T)
function sumGeneric(t: Type | null, depth: int32 = 0): int32 {
	if (t == null) return 0;
	if (t.kind == TypeKind.GenericParam || t.kind == TypeKind.Unknown || t.kind == TypeKind.None || t.kind == TypeKind.Inferred) return 1;
	if (t.kind == TypeKind.Struct || depth > 20) return 0;
	let childSum = 0;
	let i = 0;
	while (i < t.typeChildren.length) {
		childSum = childSum + sumGeneric(t.typeChildren[i], depth + 1);
		i = i + 1;
	}
	if (t.typeReturn != null) {
		childSum = childSum + sumGeneric(t.typeReturn, depth + 1);
	}
	if (t.typeExtra != null) {
		childSum = childSum + sumGeneric(t.typeExtra, depth + 1);
	}
	if (childSum > 0) return childSum + 1;
	return 0;
}

// Complex disambiguation: per-parameter generic depth comparison.
// Higher sumGeneric = more specific overload.
// Per-parameter contradiction detection: if param i favors A but param j favors B → return 0.
// Returns >0 if A is more specific, <0 if B, 0 if equal/contradictory.
export function complexDisambiguation(typeA: Type, typeB: Type): number {
	if (typeA == null || typeB == null) return 0;
	if (typeA.kind != TypeKind.Function || typeB.kind != TypeKind.Function) return 0;
	let aWins = 0;
	let bWins = 0;
	let i = 0;
	const len = typeA.typeChildren.length;
	while (i < len && i < typeB.typeChildren.length) {
		if (callbackArityDiffers(typeA.typeChildren[i], typeB.typeChildren[i])) {
			i = i + 1;
			continue;
		}
		const gA = sumGeneric(typeA.typeChildren[i]);
		const gB = sumGeneric(typeB.typeChildren[i]);
		if (gA > gB) {
			aWins = aWins + 1;
		} else if (gB > gA) {
			bWins = bWins + 1;
		}
		i = i + 1;
	}
	// Contradiction: both have params where they're more specific → ambiguous
	if (aWins > 0 && bWins > 0) return 0;
	if (aWins > 0) return 1;
	if (bWins > 0) return -1;
	return 0;
}

// Find first mismatch position between a candidate's params and actual arg types.
// Returns 0-based position, or -1 if all match.
export function findFirstMismatch(paramTypes: readonly Unowned<Type>[], argTypes: Type[], minArity: number): number {
	if (argTypes.length > paramTypes.length) return paramTypes.length; // extra arg
	if (argTypes.length < minArity) return argTypes.length; // missing required param
	for (let i = 0; i < argTypes.length; i += 1) {
		const rel = typeRelation(paramTypes[i], argTypes[i]);
		if (rel == TypeRelation.None) return i;
	}
	return -1;
}

// ===== Tests =====
test "same kind" {
	assert isAssignable(numberType(), numberType());
	assert isAssignable(stringType(), stringType());
	assert isAssignable(booleanType(), booleanType());
}

test "different kind" {
	assert !isAssignable(numberType(), stringType());
	assert !isAssignable(stringType(), booleanType());
}

test "unknown compatible" {
	assert isAssignable(inferredType(), numberType());
	assert isAssignable(numberType(), inferredType());
}

test "unknown flows only into a slot that takes unknown" {
	const cls = createRef(createStruct("Foo", ["n"], [createPrimitive(TypeKind.Int32)], true));
	assert !isAssignable(unknownType(), cls);
	assert isAssignable(unknownType(), unknownType());
	assert isAssignable(unknownType(), createUnion([unknownType(), nullType()]));
	assert isAssignable(cls, unknownType());
}

test "an unknown argument ranks only against a formal that takes unknown" {
	const gp = createGenericParam("E");
	assert typeRelation(createArray(gp), unknownType()) == TypeRelation.None;
	assert typeRelation(createRef(createStruct("Foo", ["n"], [createPrimitive(TypeKind.Int32)], true)), unknownType()) == TypeRelation.None;
	assert typeRelation(gp, unknownType()) == TypeRelation.Generic;
	assert typeRelation(createUnion([unknownType(), nullType()]), unknownType()) == TypeRelation.Generic;
	assert typeRelation(unknownType(), unknownType()) == TypeRelation.Exact;
}

test "a generic container formal is more specific than an unknown one" {
	const arrayFormal = createFunction([createArray(createGenericParam("E"))], ["x"], stringType());
	const unknownFormal = createFunction([unknownType()], ["x"], stringType());
	assert checkGenericSpecialization(arrayFormal, unknownFormal) > 0;
	assert checkGenericSpecialization(unknownFormal, arrayFormal) < 0;
}

test "a callback formal on a concrete parameter is more specific than one on a type parameter" {
	const fd = createRef(createStruct("FD", ["x"], [createPrimitive(TypeKind.Int32)], true));
	const r = createGenericParam("R");
	const concrete = createFunction([createFunction([fd], ["input"], createPromise(r))], ["fn"], stringType());
	const general = createFunction([createFunction([createGenericParam("I")], ["input"], createPromise(r))], ["fn"], stringType());
	assert checkGenericSpecialization(concrete, general) > 0;
	assert checkGenericSpecialization(general, concrete) < 0;
}

test "a function taking a class does not stand in for one taking unknown" {
	const cls = createRef(createStruct("Foo", ["n"], [createPrimitive(TypeKind.Int32)], true));
	const takesClass = createFunction([cls], ["e"], voidType());
	const takesUnknown = createFunction([unknownType()], ["reason"], voidType());
	assert !isAssignable(takesClass, takesUnknown);
	assert isAssignable(takesUnknown, takesClass);
}

test "numeric widening" {
	assert isAssignable(createPrimitive(TypeKind.Int32), numberType());
	assert isAssignable(createPrimitive(TypeKind.Float64), numberType());
}

test "null to nullable" {
	assert !isAssignable(nullType(), createStruct("Foo", [], [], false));
	assert !isAssignable(nullType(), createArray(numberType()));
	assert isAssignable(nullType(), createUnion([createArray(numberType()), nullType()]));
	assert !isAssignable(nullType(), numberType());
}

test "same element" { assert isAssignable(createArray(numberType()), createArray(numberType())); }

test "different element" { assert !isAssignable(createArray(numberType()), createArray(stringType())); }

test "unknown element" { assert isAssignable(createArray(inferredType()), createArray(numberType())); }

test "same signature" {
	const f1 = createFunction([numberType()], ["a"], stringType());
	const f2 = createFunction([numberType()], ["b"], stringType());
	assert isAssignable(f1, f2);
}

test "different param count" {
	const f1 = createFunction([numberType()], ["a"], voidType());
	const f2 = createFunction([], [], voidType());
	assert !isAssignable(f1, f2);
}

test "covariant return" {
	const f1 = createFunction([], [], inferredType());
	const f2 = createFunction([], [], numberType());
	assert isAssignable(f1, f2);
}

test "nominal same name" {
	const o1 = createStruct("Type", ["kind"], [numberType()], false);
	const o2 = createStruct("Type", ["kind"], [inferredType()], false);
	assert isAssignable(o1, o2);
}

test "exact match" {
	const o1 = createStruct("A", ["x"], [numberType()], false);
	const o2 = createStruct("B", ["x"], [numberType()], false);
	assert isAssignable(o1, o2);
}

test "source has extra props" {
	const o1 = createStruct("A", ["x", "y"], [numberType(), stringType()], false);
	const o2 = createStruct("B", ["x"], [numberType()], false);
	assert isAssignable(o1, o2);
}

test "source missing prop" {
	const o1 = createStruct("A", ["x"], [numberType()], false);
	const o2 = createStruct("B", ["x", "y"], [numberType(), stringType()], false);
	assert !isAssignable(o1, o2);
}

test "exact match" {
	assert typeRelation(numberType(), numberType()) == TypeRelation.Exact;
	assert typeRelation(stringType(), stringType()) == TypeRelation.Exact;
}

test "an unsigned integer into a wider signed one ranks below a same-signedness widening" {
	const u8 = createPrimitive(TypeKind.Uint8);
	assert typeRelation(createPrimitive(TypeKind.Int64), u8) == TypeRelation.SignWidening;
	assert typeRelation(createPrimitive(TypeKind.Uint64), u8) == TypeRelation.IntConv;
	assert typeRelation(createPrimitive(TypeKind.Int64), createPrimitive(TypeKind.Int8)) == TypeRelation.IntConv;
	const signed = scoreCandidatePriority([createPrimitive(TypeKind.Int64)], [u8], 1);
	const unsigned = scoreCandidatePriority([createPrimitive(TypeKind.Uint64)], [u8], 1);
	const float = scoreCandidatePriority([createPrimitive(TypeKind.Float64)], [u8], 1);
	assert cmpCandidates(unsigned, signed, null, null) > 0;
	assert cmpCandidates(signed, float, null, null) > 0;
	const i16 = createPrimitive(TypeKind.Int16);
	const bothSigned = scoreCandidatePriority([i16, i16], [u8, u8], 2);
	const unsignedThenFloat = scoreCandidatePriority([createPrimitive(TypeKind.Uint16), createPrimitive(TypeKind.Float32)], [u8, u8], 2);
	assert cmpCandidates(bothSigned, unsignedThenFloat, null, null) > 0;
}

test "no match" { assert typeRelation(numberType(), stringType()) == TypeRelation.None; }

test "unknown = generic" {
	assert typeRelation(numberType(), inferredType()) == TypeRelation.Generic;
	assert typeRelation(inferredType(), numberType()) == TypeRelation.Generic;
}

test "an integer into a float formal is a conversion" { assert typeRelation(numberType(), createPrimitive(TypeKind.Int32)) == TypeRelation.Convertible; }

test "null does not relate to an object that holds no null" { assert typeRelation(createStruct("Foo", [], [], false), nullType()) == TypeRelation.None; }

test "two object types of the same shape relate exactly, a different shape does not" {
	const a = createRef(createStruct("", ["a", "x"], [createPrimitive(TypeKind.Int32), stringType()], true));
	const same = createRef(createStruct("", ["a", "x"], [createPrimitive(TypeKind.Int32), stringType()], true));
	const wider = createRef(createStruct("", ["a", "x", "y"], [createPrimitive(TypeKind.Int32), stringType(), stringType()], true));
	const other = createRef(createStruct("", ["b"], [stringType()], true));
	assert typeRelation(a, same) == TypeRelation.Exact;
	assert typeRelation(a, wider) == TypeRelation.Subtype;
	assert typeRelation(a, other) == TypeRelation.None;
}

test "a mutable argument ranks below an exact match on a view formal, and a view never ranks on a mutable formal" {
	const cart = createRef(createStruct("Cart", [], [], false));
	const view = createReadonlyView(cart);
	assert typeRelation(cart, cart) == TypeRelation.Exact;
	assert typeRelation(view, view) == TypeRelation.Exact;
	assert typeRelation(view, cart) == TypeRelation.Subtype;
	assert typeRelation(cart, view) == TypeRelation.None;
}

test "source union all match" {
	const u = createUnion([numberType(), stringType()]);
	assert !isAssignable(u, numberType());
}

test "target union has match" {
	const u = createUnion([numberType(), stringType()]);
	assert isAssignable(numberType(), u);
	assert isAssignable(stringType(), u);
	assert !isAssignable(booleanType(), u);
}

test "same result types" {
	const r1 = createResult(numberType(), stringType());
	const r2 = createResult(numberType(), stringType());
	assert isAssignable(r1, r2);
}

test "different ok type" {
	const r1 = createResult(numberType(), stringType());
	const r2 = createResult(stringType(), stringType());
	assert !isAssignable(r1, r2);
}

test "different err type" {
	const r1 = createResult(numberType(), stringType());
	const r2 = createResult(numberType(), numberType());
	assert !isAssignable(r1, r2);
}

test "unknown ok compatible" {
	const r1 = createResult(inferredType(), stringType());
	const r2 = createResult(numberType(), stringType());
	assert isAssignable(r1, r2);
}

test "same enum name" {
	const e1 = createEnum("Color", ["Red", "Green"]);
	const e2 = createEnum("Color", ["Red", "Green"]);
	assert isAssignable(e1, e2);
}

test "different enum name" {
	const e1 = createEnum("Color", ["Red"]);
	const e2 = createEnum("Shape", ["Circle"]);
	assert !isAssignable(e1, e2);
}

test "same ref inner" {
	const r1 = createRef(numberType());
	const r2 = createRef(numberType());
	assert isAssignable(r1, r2);
}

test "different ref inner" {
	const r1 = createRef(numberType());
	const r2 = createRef(stringType());
	assert !isAssignable(r1, r2);
}

test "same ptr inner" {
	const p1 = createPtr(numberType());
	const p2 = createPtr(numberType());
	assert isAssignable(p1, p2);
}

// TS-strict: null is NOT assignable to bare Ref<T> — must be Union(Ref<T>, Null).
test "null rejected by bare ref" { assert !isAssignable(nullType(), createRef(numberType())); }

test "null accepted by Ref|Null union" {
	const u = createUnion([createRef(numberType()), nullType()]);
	assert isAssignable(nullType(), u);
}

test "null to sized array" { assert !isAssignable(nullType(), createSizedArray(numberType(), 4)); }

test "null to span" { assert !isAssignable(nullType(), createSpan(numberType())); }

test "null to void" { assert isAssignable(nullType(), voidType()); }

test "array to span" {
	const arr = createArray(numberType());
	const span = createSpan(numberType());
	assert isAssignable(arr, span);
	assert typeRelation(span, arr) == TypeRelation.Subtype;
}

test "sized array to span" {
	const sarr = createSizedArray(numberType(), 4);
	const span = createSpan(numberType());
	assert isAssignable(sarr, span);
	assert typeRelation(span, sarr) == TypeRelation.Subtype;
}

test "mismatched element to span" {
	const arr = createArray(stringType());
	const span = createSpan(numberType());
	assert !isAssignable(arr, span);
	assert typeRelation(span, arr) == TypeRelation.None;
}

// TS-strict: null is NOT assignable to bare Ptr<T> — must be Union(Ptr<T>, Null).
test "null rejected by bare ptr" { assert !isAssignable(nullType(), createPtr(numberType())); }

// allowsNil (sigmatch.nim:730): a cursor link is nilable by design.
test "null accepted by bare cursor" { assert isAssignable(nullType(), createCursor(numberType())); }

test "null still rejected by bare ref" { assert !isAssignable(nullType(), createRef(createStruct("S", [], [], true))); }

test "null accepted by Ptr|Null union" {
	const u = createUnion([createPtr(numberType()), nullType()]);
	assert isAssignable(nullType(), u);
}

test "same distinct name" {
	const d1 = createDistinct(numberType());
	d1.typeName = "UserId";
	const d2 = createDistinct(numberType());
	d2.typeName = "UserId";
	assert isAssignable(d1, d2);
}

test "different distinct name" {
	const d1 = createDistinct(numberType());
	d1.typeName = "UserId";
	const d2 = createDistinct(numberType());
	d2.typeName = "GroupId";
	assert !isAssignable(d1, d2);
}

test "enum exact" {
	const e1 = createEnum("Color", ["Red"]);
	const e2 = createEnum("Color", ["Red"]);
	assert typeRelation(e1, e2) == TypeRelation.Exact;
}

test "enum mismatch" {
	const e1 = createEnum("Color", ["Red"]);
	const e2 = createEnum("Shape", ["Circle"]);
	assert typeRelation(e1, e2) == TypeRelation.None;
}

test "enum literal same member exact" {
	const e = createEnum("K", ["A", "B"]);
	const a1 = createEnumLiteral(e, "A");
	const a2 = createEnumLiteral(e, "A");
	assert typeRelation(a1, a2) == TypeRelation.Exact;
}

test "enum literal different members none" {
	const e = createEnum("K", ["A", "B"]);
	const a = createEnumLiteral(e, "A");
	const b = createEnumLiteral(e, "B");
	assert typeRelation(a, b) == TypeRelation.None;
}

test "enum literal subtype of enum" {
	const e = createEnum("K", ["A", "B"]);
	const a = createEnumLiteral(e, "A");
	assert typeRelation(e, a) == TypeRelation.Subtype;
}

test "enum not assignable to enum literal" {
	const e = createEnum("K", ["A", "B"]);
	const a = createEnumLiteral(e, "A");
	assert typeRelation(a, e) == TypeRelation.None;
}

test "enum literal isAssignable to enum" {
	const e = createEnum("K", ["A", "B"]);
	const a = createEnumLiteral(e, "A");
	assert isAssignable(a, e);
}

test "enum literal cross-enum none" {
	const k = createEnum("K", ["A"]);
	const m = createEnum("M", ["A"]);
	const ka = createEnumLiteral(k, "A");
	const ma = createEnumLiteral(m, "A");
	assert typeRelation(ka, ma) == TypeRelation.None;
}

test "result exact" {
	const r1 = createResult(numberType(), stringType());
	const r2 = createResult(numberType(), stringType());
	assert typeRelation(r1, r2) == TypeRelation.Exact;
}

test "result mismatch" {
	const r1 = createResult(numberType(), stringType());
	const r2 = createResult(stringType(), stringType());
	assert typeRelation(r1, r2) == TypeRelation.None;
}

test "array same element exact" { assert typeRelation(createArray(numberType()), createArray(numberType())) == TypeRelation.Exact; }

test "array different element none" { assert typeRelation(createArray(numberType()), createArray(stringType())) == TypeRelation.None; }

test "ref same inner exact" { assert typeRelation(createRef(numberType()), createRef(numberType())) == TypeRelation.Exact; }

test "ref different inner none" { assert typeRelation(createRef(numberType()), createRef(stringType())) == TypeRelation.None; }

test "ptr same inner exact" { assert typeRelation(createPtr(numberType()), createPtr(numberType())) == TypeRelation.Exact; }

test "ptr different inner none" { assert typeRelation(createPtr(numberType()), createPtr(stringType())) == TypeRelation.None; }

test "a number into an integer formal does not match, into float32 it is from-literal, and into float64 it is exact" {
	assert typeRelation(createPrimitive(TypeKind.Int32), numberType()) == TypeRelation.None;
	assert typeRelation(createPrimitive(TypeKind.Float32), numberType()) == TypeRelation.FromLiteral;
	assert typeRelation(createPrimitive(TypeKind.Float64), numberType()) == TypeRelation.Exact;
	assert typeRelation(numberType(), createPrimitive(TypeKind.Float64)) == TypeRelation.Exact;
}

test "generic param" {
	const gp = createGenericParam("T");
	assert typeRelation(gp, numberType()) == TypeRelation.Generic;
	assert typeRelation(numberType(), gp) == TypeRelation.Generic;
}

test "exact beats subtype-sum" {
	// a: 1 exact + 0 subtype; b: 0 exact + 3 subtype
	// Priority: exact wins regardless of subtype count
	const a = emptyCandidateScore();
	a.exactMatches = 1;
	const b = emptyCandidateScore();
	b.subtypeMatches = 3;
	const nullT = null;
	assert cmpCandidates(a, b, nullT, nullT) > 0;
}

test "FromLiteral weight intConvMatches += 256" {
	// formal=Float32, actual=Number → FromLiteral (number literal to sized param)
	const params = [createPrimitive(TypeKind.Float32)];
	const args = [numberType()];
	const score = scoreCandidatePriority(params, args, params.length);
	assert !isNoMatch(score);
	// FromLiteral maps to intConvMatches += 256
	assert score.intConvMatches == 256;
	assert score.exactMatches == 0;
}

test "ambiguity: equal scores" {
	// Two identical candidates → cmp returns 0
	const a = emptyCandidateScore();
	a.exactMatches = 2;
	const b = emptyCandidateScore();
	b.exactMatches = 2;
	const nullT = null;
	assert cmpCandidates(a, b, nullT, nullT) == 0;
}

test "inheritance penalty: lower wins" {
	const a = emptyCandidateScore();
	a.exactMatches = 1;
	a.inheritancePenalty = 1; // direct parent
	const b = emptyCandidateScore();
	b.exactMatches = 1;
	b.inheritancePenalty = 3; // grandgrandparent
	const nullT = null;
	// a has lower penalty → a is better → result > 0
	assert cmpCandidates(a, b, nullT, nullT) > 0;
}

test "scope depth: inner wins" {
	const a = emptyCandidateScore();
	a.exactMatches = 1;
	a.calleeScope = 2;
	const b = emptyCandidateScore();
	b.exactMatches = 1;
	b.calleeScope = 0;
	const nullT = null;
	// a is inner (higher scope) → a wins → result > 0
	assert cmpCandidates(a, b, nullT, nullT) > 0;
}

test "all match" { assert findFirstMismatch([numberType()], [numberType()], 1) == -1; }

test "first param mismatch" { assert findFirstMismatch([numberType()], [stringType()], 1) == 0; }

test "second param mismatch" { assert findFirstMismatch([numberType(), stringType()], [numberType(), numberType()], 2) == 1; }

test "arity mismatch too many args" { assert findFirstMismatch([numberType()], [numberType(), stringType()], 1) == 1; }

test "arity mismatch too few args" { assert findFirstMismatch([numberType(), stringType()], [numberType()], 2) == 1; }

test "complexDisambiguation deeper type wins" {
	// f(T[]) vs f(T) — array param has deeper generic nesting
	const gp = createGenericParam("T");
	const arrGp = createArray(gp);
	const fnDeep = createFunction([arrGp], ["x"], stringType());
	const fnShallow = createFunction([gp], ["x"], stringType());
	const a = emptyCandidateScore();
	a.genericMatches = 1;
	const b = emptyCandidateScore();
	b.genericMatches = 1;
	const nullT = null;
	// step 7 (checkGenericSpecialization) + step 8 (complexDisambiguation) should
	// prefer deeper nesting. With equal genericMatches, cmpCandidates goes to step 7+8.
	const cmp = cmpCandidates(a, b, fnDeep, fnShallow);
	assert cmp > 0;
}

test "complexDisambiguation set receiver beats bare generic receiver" {
	const gp = createGenericParam("E");
	const fnSet = createFunction([createBitSet(gp)], ["value"], createPrimitive(TypeKind.Int64));
	const fnBare = createFunction([gp], ["value"], createPrimitive(TypeKind.Int64));
	const a = emptyCandidateScore();
	a.genericMatches = 1;
	const b = emptyCandidateScore();
	b.genericMatches = 1;
	assert cmpCandidates(a, b, fnSet, fnBare) > 0;
}

test "complexDisambiguation per-param contradiction returns 0" {
	// f<T,U>(x: T[], y: U) vs f<T,U>(x: T, y: U[])
	// param 0 favors A (deeper), param 1 favors B (deeper) → contradiction → 0
	const gp1 = createGenericParam("T");
	const gp2 = createGenericParam("U");
	const arrGp1 = createArray(gp1);
	const arrGp2 = createArray(gp2);
	const fnA = createFunction([arrGp1, gp2], ["x", "y"], stringType());
	const fnB = createFunction([gp1, arrGp2], ["x", "y"], stringType());
	const a = emptyCandidateScore();
	a.genericMatches = 2;
	const b = emptyCandidateScore();
	b.genericMatches = 2;
	const cmp = cmpCandidates(a, b, fnA, fnB);
	assert cmp == 0;
}

function declaredStruct(name: string, names: string[], types: Unowned<Type>[], isValue: boolean): Type {
	const t = createStruct(name, names, types, isValue);
	t.sym = makeSymbol(name, SymbolKind.Struct, t, false);
	return t;
}

test "narrowing a readonly union to a variant is not dropping the view" {
	const leaf = createRef(declaredStruct("Leaf", ["v"], [numberType()], false));
	const pair = declaredStruct("PairData", ["leaf", "other"], [leaf, leaf], true);
	const name = declaredStruct("NameData", ["label"], [stringType()], true);
	const u = createUnion([pair, name]);
	const view = createReadonlyView(u);
	assert isReadonlyView(view);
	assert !dropsReadonlyView(view, pair);
	assert dropsReadonlyView(view, u);
	assert dropsReadonlyView(createReadonlyView(leaf), leaf);
}

test "a view assigned into a nullable of itself keeps the view" {
	const leaf = createRef(declaredStruct("Leaf", ["v"], [numberType()], false));
	const view = createReadonlyView(leaf);
	const nullableView = createUnion([view, nullType()]);
	const nullableLeaf = createUnion([leaf, nullType()]);
	assert !dropsReadonlyView(view, nullableView);
	assert !dropsReadonlyView(nullableView, nullableView);
	assert dropsReadonlyView(view, nullableLeaf);
	assert dropsReadonlyView(nullableView, leaf);
}

test "a read-only view reaches a union only through a matching read-only member" {
	const writable = createSpan(createPrimitive(TypeKind.Uint8));
	const view = createReadonlyView(writable);
	const allowed = createUnion([stringType(), view]);
	assert isAssignable(view, allowed);
	assert !dropsReadonlyView(view, allowed);
	const mutable = createUnion([stringType(), writable]);
	assert !isAssignable(view, mutable);
	assert dropsReadonlyView(view, mutable);
	const unrelated = createReadonlyView(createSpan(stringType()));
	const wrongBranch = createUnion([unrelated, writable]);
	assert !isAssignable(view, wrongBranch);
	assert dropsReadonlyView(view, wrongBranch);
	const leaf = createRef(declaredStruct("UnionLeaf", ["v"], [numberType()], false));
	const leafView = createReadonlyView(leaf);
	assert isAssignable(leafView, createUnion([leafView, stringType()]));
	assert !isAssignable(leafView, createUnion([leaf, stringType()]));
}


test "readonly propagation reaches the shared type graph like any user class" {
	const graph = createRef(createStruct("Type", [], [], false));
	graph.typeReturn.sym = makeSymbol("Type", SymbolKind.Class, null, false);
	graph.typeReturn.sym!.modulePath = join(resolveRuntimeDir(), "std/meta/node.ms");
	const user = createRef(createStruct("Cart", [], [], false));
	user.typeReturn.sym = makeSymbol("Cart", SymbolKind.Class, null, false);
	const namesake = createRef(createStruct("Type", [], [], false));
	namesake.typeReturn.sym = makeSymbol("Type", SymbolKind.Class, null, false);
	namesake.typeReturn.sym!.modulePath = "/app/lib/std/meta/node.ms";
	assert isReadonlyView(propagateReadonlyView(namesake));
	assert isReadonlyView(propagateReadonlyView(graph));
	assert isReadonlyView(propagateReadonlyView(user));
	assert isReadonlyView(createReadonlyView(graph));
}

test "two sets relate as their element types do, and below a generic match they do not" {
	const color = createEnum("Color", ["Red", "Green"], [0, 1]);
	const shade = createEnum("Shade", ["Dark", "Light"], [0, 1]);
	assert typeRelation(createBitSet(color), createBitSet(color)) == TypeRelation.Exact;
	assert typeRelation(createBitSet(createGenericParam("E")), createBitSet(color)) == TypeRelation.Generic;
	assert typeRelation(createBitSet(shade), createBitSet(color)) == TypeRelation.None;
	assert typeRelation(createBitSet(numberType()), createBitSet(createPrimitive(TypeKind.Int32))) == TypeRelation.None;
}

function oneValueObject(n: Type, arm: boolean): Type {
	const t = createStruct(arm ? "G.true" : "", ["ok", "n"], [createBooleanLiteral(true), n], false);
	if (arm) t.typeFlags = t.typeFlags.incl(TypeFlag.DuVariant);
	return t;
}

test "an arm that stores no discriminator is not read as an object that stores it" {
	const wide = createStruct("", ["ok", "n"], [createPrimitive(TypeKind.Boolean), int32Type()], false);
	assert isReinterpretUnsafe(oneValueObject(int32Type(), true), wide);
	assert isReinterpretUnsafe(wide, oneValueObject(int32Type(), true));
	assert !isReinterpretUnsafe(oneValueObject(int32Type(), false), wide);
}

test "the arms of two instances of one union keep their own layout" {
	assert isReinterpretUnsafe(oneValueObject(int32Type(), true), oneValueObject(numberType(), true));
	assert !isReinterpretUnsafe(oneValueObject(int32Type(), true), oneValueObject(int32Type(), true));
}

test "a rejected promise fits a promise of any payload, as an empty container does" {
	const int32T = createPrimitive(TypeKind.Int32);
	assert isAssignable(createPromise(neverType()), createPromise(int32T));
	assert isAssignable(createPromise(neverType()), createPromise(stringType()));
	assert typeRelation(createPromise(int32T), createPromise(neverType())) == TypeRelation.Exact;
	assert !isAssignable(createPromise(int32T), createPromise(stringType()));
	assert !isAssignable(createPromise(int32T), createPromise(neverType()));
}

export function duVariantIndexOfType(unionType: Readonly<Type | null>, variantType: Readonly<Type | null>): int32 {
	if (unionType == null || unionType.typeChildren == null || variantType == null) return -1;
	for (let i = 0; i < unionType.typeChildren.length; i += 1) {
		if (unionType.typeChildren[i] == variantType) return i;
	}
	const target = peelToStruct(variantType);
	if (target == null) return -1;
	for (let i = 0; i < unionType.typeChildren.length; i += 1) {
		if (sameType(peelToStruct(unionType.typeChildren[i]), target)) return i;
	}
	return -1;
}

export function variantIndexInUnion(formal: Type, exprType: Type): int32 {
	if (formal.kind != TypeKind.Union || formal.typeChildren == null) return -1;
	if (exprType.kind != TypeKind.Struct) return primitiveMemberIndexInUnion(formal, exprType);
	// Identity/name first; a named variant resolves there. Union variants are
	// often ANONYMOUS object types while the value carries a type ALIAS name
	// (`NodeData`'s variants vs `TypeUnionData`), so fall back to the same
	// structural match the object-literal path uses to pick its variant.
	const byIdentity = duVariantIndexOfType(formal, exprType) as int32;
	if (byIdentity >= 0) return byIdentity;
	const names = exprType.typeNames;
	if (names == null || names.length == 0) return -1;
	// Candidates that survive the type comparison are the same structural type;
	// they share a layout only when their storage matches, else refuse.
	const types = exprType.typeChildren;
	let found: int32 = -1;
	let vi: int32 = 0;
	for (const member of formal.typeChildren) {
		const child = peelToStruct(member);
		if (child != null && child.typeNames != null && child.typeNames.length == names.length) {
			let same = true;
			for (let fi = 0; fi < names.length; fi += 1) {
				if (child.typeNames[fi] != names[fi]) { same = false; break; }
			}
			if (same && types != null && child.typeChildren != null
					&& child.typeChildren.length == types.length) {
				for (let fi = 0; fi < types.length; fi += 1) {
					const want = types[fi];
					const have = child.typeChildren[fi];
					if (want == null || have == null) continue;
					if (want.kind != have.kind || want.typeName != have.typeName) { same = false; break; }
					if (want.kind == TypeKind.EnumLiteral && want.typeNames.join(",") != have.typeNames.join(",")) { same = false; break; }
				}
			}
			if (same) {
				if (found < 0) {
					found = vi;
				} else if (formal.typeChildren[found].kind != member.kind) {
					return -1;
				}
			}
		}
		vi += 1;
	}
	return found;
}

test "a candidate inferred through a mapped type yields to a direct one" {
	const t = createGenericParam("T");
	const viaMapped = createRef(createStruct("", ["id"], [int32Type()], true));
	const fold = foldTypeParamCandidates([t, t], [viaMapped, stringType()], [false, false], createUnifyBindings(), [], [true, false]);
	assert fold.types.length == 1 && fold.types[0].kind == TypeKind.String && fold.misfits.length == 0;
	const alone = foldTypeParamCandidates([t], [viaMapped], [false], createUnifyBindings(), [], [true]);
	assert alone.types[0] == viaMapped;
}

function heldCarrier(axis: int32): Type {
	return axis == 0 ? createUnion([stringType(), numberType()]) : nullableUnionOf([stringType(), nullType()]);
}

function heldMember(axis: int32): Type {
	return axis == 0 ? numberType() : stringType();
}

function heldOtherMember(axis: int32): Type {
	return axis == 0 ? stringType() : nullType();
}

function heldRef(axis: int32, held: Type | null): Type {
	const struct = createStruct("", ["id"], [heldCarrier(axis)], true);
	if (held != null) struct.heldFields = [held];
	return createRef(struct);
}

test "a kept struct is assignable into the read-only view of the struct it was declared as" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert isAssignable(heldRef(axis, heldMember(axis)), createReadonlyView(heldRef(axis, null)));
	}
}

test "a kept struct is not assignable into the writable struct it was declared as" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert !isAssignable(heldRef(axis, heldMember(axis)), heldRef(axis, null));
	}
}

test "a kept struct is not assignable into a kept struct holding another member" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert !isAssignable(heldRef(axis, heldMember(axis)), heldRef(axis, heldOtherMember(axis)));
		assert !isAssignable(heldRef(axis, heldMember(axis)), createReadonlyView(heldRef(axis, heldOtherMember(axis))));
	}
}

test "a struct holding nothing narrower is not assignable into a kept struct, read-only or not" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert !isAssignable(heldRef(axis, null), heldRef(axis, heldMember(axis)));
		assert !isAssignable(heldRef(axis, null), createReadonlyView(heldRef(axis, heldMember(axis))));
	}
}

test "a kept struct is assignable into a kept struct holding the same member" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert isAssignable(heldRef(axis, heldMember(axis)), heldRef(axis, heldMember(axis)));
	}
}

test "two kept structs holding different members are not the same type" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert !sameType(heldRef(axis, heldMember(axis)), heldRef(axis, heldOtherMember(axis)));
	}
}

test "a kept struct is not the same type as the struct holding nothing narrower" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert !sameType(heldRef(axis, heldMember(axis)), heldRef(axis, null));
	}
}

test "two kept structs holding the same member are the same type" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		assert sameType(heldRef(axis, heldMember(axis)), heldRef(axis, heldMember(axis)));
	}
}

test "a writable field naming a kept struct's member is refused with the field named" {
	for (let axis: int32 = 0; axis < 2; axis += 1) {
		const hint = explainStructuralPrefix(heldRef(axis, heldMember(axis)), heldRef(axis, null));
		assert hint.includes("field 'id' is " + typeDisplayName(heldMember(axis)) + " here but " + typeDisplayName(heldCarrier(axis)) + " in the target"), hint;
	}
}

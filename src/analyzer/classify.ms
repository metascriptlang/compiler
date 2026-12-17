// Type Classification for DRC — determines RC needs and lifecycle ops
//
// Each type maps to: no-op (primitive), runtime call (string/array/ref/closure),
// or generated lifecycle hook (named Object types from destructorLifting).
//
// The RcInfo result carries enough info to emit the correct AST calls.

import { valueCopyRepr, isUnownedSlot, isReadonlyUnownedSlot, isPlainFunctionPointer, peelTransparentInstance, distinctBody, distinctLayerBody, isPrimitiveKind, hasAsgnFlag, isAwaitable, isAtomicRef, createPrimitive, createStruct, createArray, createFunction, createClosureType, createPtr, createRef, createUnion, createStringLiteral, numberType, stringType, booleanType, voidType, nullType, unknownType, unwrapRefNullUnion, isAllStringLiteralUnion, tupleTypeName, duVariantRegistry, isCountedRef, isForeignPointer, isUncountedElement, createPromise, isMaybeType, unwrapMaybeType, isIteratorResult, isStructType, setRepr, instantiateGenericBody, genericParamsOf, createUnionInOrder, spelled, markDuVariant, isReadonlyArray, isReadonlyView, isSendableFunction, readonlyCountedElement } from "../checker/types";
import { InstantiationState } from "../checker/instantiationState";
import { hasFlag, setFlag, SymbolFlag, makeSymbol } from "../checker/symbol";
import { isSlotUnion, storesUnionTag } from "../checker/fit";
import { TransformContext, NameSet, createNameSet, nameSetAdd, nameSetContains, createTransformContext } from "../transform/context";
import { attachedOpSym, generatedProcSym } from "../transform/util";
import { makeCtx } from "../transform/testUtil";
import { Node, NodeKind, MemberExprData, Type, TypeKind, TypeFlag, Symbol, SymbolKind, AttachedOp, CallingConvention } from "../ast/node";
import { canFormAcycle, isAcyclicRefElement } from "../transform/cycles";
import { monoInstanceName } from "../monomorphize/registry";
import { anonTypeName, isAnonTypeName, arrayCTypeName, anonUnionCName, hashToBase36, typeKey, requireOpByKey, getOpByKey, liftedOp, resetHookSyms } from "../codegen/c/types";

import { declaresUserHook } from "../checker/instantiate";
import {
	hostTargetInfo, sizeOfType, alignOfType, storesNothing, skipModifier,
} from "../checker/types";

const PACKED_MAX_DEPTH = 12;
const PACKED_MAX_BYTES = 65535 * 8;

export function raiserPackedEligible(st: InstantiationState, t: Type | null): boolean {
	return packedEligibleAt(st, t, 0);
}

function packedEligibleAt(st: InstantiationState, t: Type | null, depth: int32): boolean {
	if (t == null || depth > PACKED_MAX_DEPTH || isAwaitable(t)) return false;
	if (hasAsgnFlag(t) || packedHasUserHook(st, t)) return false;
	if (t.kind == TypeKind.GenericInstance && t.typeExtra != null &&
		packedHasUserHook(st, t.typeExtra)) return false;
	const supported = match (t.kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64
			| TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64
			| TypeKind.Char | TypeKind.Enum | TypeKind.EnumLiteral
			| TypeKind.Boolean | TypeKind.BooleanLiteral | TypeKind.NumberLiteral
			| TypeKind.Number | TypeKind.Float32 | TypeKind.Float64 => true,
		TypeKind.Alias | TypeKind.Distinct | TypeKind.GenericInstance =>
			packedEligibleAt(st, t.typeReturn, depth + 1),
		TypeKind.SizedArray => packedArrayEligible(st, t, depth),
		TypeKind.Struct => isStructType(t) && packedFieldsEligible(st, t, depth),
		TypeKind.Tuple => packedFieldsEligible(st, t, depth),
		_ => false,
	};
	if (!supported) return false;
	const target = hostTargetInfo();
	const size = sizeOfType(target, t);
	return size >= 0 && size <= PACKED_MAX_BYTES && alignOfType(target, t) > 0;
}

export function raiserCountedBlockEligible(st: InstantiationState, t: Type | null): boolean {
	if (t == null) return false;
	let body = t;
	while (true) {
		if (packedHasUserHook(st, body) || body.kind == TypeKind.GenericInstance && body.typeExtra != null && packedHasUserHook(st, body.typeExtra)) return false;
		if ((body.kind != TypeKind.Alias && body.kind != TypeKind.Distinct && body.kind != TypeKind.GenericInstance) || body.typeReturn == null) break;
		body = body.typeReturn;
	}
	if (body.kind != TypeKind.Struct || !isStructType(body) || isMaybeType(body) || isAwaitable(body)) return false;
	if (body.typeNames.length != body.typeChildren.length) return false;
	let strings = 0;
	for (const field of body.typeChildren) {
		if (storesNothing(body, field)) continue;
		if (field.kind == TypeKind.String) {
			strings += 1;
			continue;
		}
		if (field.kind == TypeKind.Struct || field.kind == TypeKind.Tuple || field.kind == TypeKind.SizedArray || !packedEligibleAt(st, field, 1)) return false;
	}
	const target = hostTargetInfo();
	const size = sizeOfType(target, body);
	return strings > 0 && size >= 0 && size <= PACKED_MAX_BYTES && alignOfType(target, body) > 0;
}

export function raiserCellFieldCounted(st: InstantiationState, node: Node | null): boolean {
	if (node != null && (node.kind == NodeKind.HiddenDeref || node.kind == NodeKind.ArrayAccess) && raiserCountedBlockEligible(st, skipModifier(node.nodeType))) return true;
	if (node == null || node.kind != NodeKind.MemberExpr || !raiserCountedBlockEligible(st, node.nodeType)) return false;
	const object = (node.data as MemberExprData).object;
	if (object.kind == NodeKind.HiddenDeref) return true;
	const owner = object.nodeType == null ? null : skipModifier(object.nodeType);
	return owner != null && owner.kind == TypeKind.Ref;
}

export function packedHasUserHook(st: InstantiationState, t: Type): boolean {
	if (declaresUserHook(st, t)) return true;
	for (const op of t.attachedOps) {
		if (op != null && !hasFlag(op, SymbolFlag.GeneratedOp)) return true;
	}
	return false;
}

function packedArrayEligible(st: InstantiationState, t: Type, depth: int32): boolean {
	if (t.typeValue < 0 || t.typeValue > 65535 ||
		!packedEligibleAt(st, t.typeReturn, depth + 1)) return false;
	const elementSize = sizeOfType(hostTargetInfo(), t.typeReturn!);
	const count = Math.max(1, t.typeValue) as int64;
	return count * elementSize <= PACKED_MAX_BYTES;
}

function packedFieldsEligible(st: InstantiationState, t: Type, depth: int32): boolean {
	if (t.kind == TypeKind.Struct && t.typeNames.length != t.typeChildren.length) {
		return false;
	}
	let bytes: int64 = 0;
	for (const field of t.typeChildren) {
		if (storesNothing(t, field)) continue;
		if (!packedEligibleAt(st, field, depth + 1)) return false;
		bytes += sizeOfType(hostTargetInfo(), field);
		if (bytes > PACKED_MAX_BYTES) return false;
	}
	return true;
}

// ===== RC Classification Kind =====

export enum RcKind {
	None,       // primitive/enum/void — no RC
	String,     // msStringCopy / msStringDecref
	Array,      // msArray* (variant depends on element type)
	Ref,        // msIncref(Cyclic) / msDecref(Cyclic) per canFormAcycle (pointers, interfaces, classes)
	Closure,    // msClosure*
	Named,      // TypeName_destroy / TypeName_copy (from destructorLifting)
}

// ===== RC Info — complete description of a type's RC operations =====

export interface RcInfo {
	rcKind: RcKind;
	typeName: string;        // "Token", "Node" etc. Empty for builtins.
	needsCleanup: boolean;   // true if scope-exit destroy is needed
	destroyFn: Symbol | null;   // =destroy op (null = none)
	copyFn: Symbol | null;      // =copy op (null = none)
	wasMovedFn: Symbol | null;  // =wasMoved op (null = none)
	sinkFn: Symbol | null;      // =sink op (null = raw assign)
	dupFn: Symbol | null;       // the type's own onClone (null = none: a copy into a sink is =copy)
	seqLike: boolean;        // reference parity: sequence/string destroy by-value, copy src by-value
}

// ===== Sentinel — no RC needed =====

export function noRcInfo(): RcInfo {
	return {
		rcKind: RcKind.None,
		typeName: "",
		needsCleanup: false,
		destroyFn: null,
		copyFn: null,
		wasMovedFn: null,
		sinkFn: null,
		dupFn: null,
		seqLike: false,
	};
}

// ===== RC Info Factory — reduces verbose inline literals =====

export enum HookSymbols {
	Required,
	IfLifted,
	LeftOut,
}

/** The classification of `classifyType` without the hook symbols, for a caller that asks only whether a value needs cleanup and never emits a hook call (the JS view-argument pass). */
export function classifyCleanupOnly(t: Type | null, ctx: TransformContext): RcInfo {
	return classifyType(t, ctx, HookSymbols.LeftOut);
}

function makeRcInfo(hooks: HookSymbols, kind: RcKind, typeName: string, destroy: string, copy: string, wasMoved: string, sink: string, seqLike: boolean): RcInfo {
	if (hooks == HookSymbols.LeftOut) return { rcKind: kind, typeName, needsCleanup: true, seqLike, destroyFn: null, copyFn: null, wasMovedFn: null, sinkFn: null, dupFn: null };
	return {
		rcKind: kind, typeName, needsCleanup: true, seqLike,
		destroyFn: destroy != "" ? attachedOpSym(destroy, AttachedOp.AttachedDestructor) : null,
		copyFn: copy != "" ? attachedOpSym(copy, AttachedOp.AttachedAsgn) : null,
		wasMovedFn: wasMoved != "" ? attachedOpSym(wasMoved, AttachedOp.AttachedWasMoved) : null,
		sinkFn: sink != "" ? attachedOpSym(sink, AttachedOp.AttachedSink) : null,
		dupFn: null,
	};
}

function countedRefInfo(hooks: HookSymbols, cyclic: boolean, readonlyView: boolean): RcInfo {
	const flavor = readonlyView ? "Ro" : "";
	return cyclic
		? makeRcInfo(hooks, RcKind.Ref, "", "msDecrefCyclic" + flavor, "msIncrefCyclic" + flavor, "msPtrWasMoved", "", false)
		: makeRcInfo(hooks, RcKind.Ref, "", "msDecref" + flavor, "msIncref" + flavor, "msPtrWasMoved", "", false);
}

function makeOpsInfo(kind: RcKind, typeName: string, t: Type, seqLike: boolean, hooks: HookSymbols): RcInfo {
	return {
		rcKind: kind, typeName, needsCleanup: true, seqLike,
		destroyFn: lookupOp(t, AttachedOp.AttachedDestructor, hooks),
		copyFn: lookupOp(t, AttachedOp.AttachedAsgn, hooks),
		wasMovedFn: lookupOp(t, AttachedOp.AttachedWasMoved, hooks),
		sinkFn: lookupOp(t, AttachedOp.AttachedSink, hooks),
		dupFn: userDupOf(t),
	};
}

function lookupOp(t: Type, op: AttachedOp, hooks: HookSymbols): Symbol | null {
	return hooks == HookSymbols.Required ? requireOpByKey(t, op) : getOpByKey(t, op);
}

function userDupOf(t: Type): Symbol | null {
	const dup = getOpByKey(t, AttachedOp.AttachedDup);
	return dup != null && !hasFlag(dup, SymbolFlag.GeneratedOp) ? dup : null;
}

// ===== Array Subclassification =====
// Reference parity: use hasAsgnFlag (propagated at type creation) instead of runtime element inspection.

function classifyArray(t: Type, ctx: TransformContext, hooks: HookSymbols): RcInfo {
	const elem = t.typeReturn;
	const elemBody = distinctBody(elem);
	if (elemBody != null) return classifyArray(createArray(elemBody), ctx, hooks);
	const elemInst = elem != null ? peelTransparentInstance(elem) : null;
	if (elemInst != null && elemInst != elem) return classifyArray(createArray(elemInst), ctx, hooks);
	if (elem != null && elem.kind == TypeKind.Uint8) {
		return makeRcInfo(hooks, RcKind.Array, "", "msArrayUint8Destroy", "msArrayUint8Copy", "msArrayUint8WasMoved", "msArrayUint8Sink", false);
	}
	if (elem == null || isPrimitiveKind(elem.kind) || elem.kind == TypeKind.Set || isPlainFunctionPointer(elem)) {
		return makeRcInfo(hooks, RcKind.Array, "", "msArrayDestroy", "msArrayCopy", "msArrayNumberWasMoved", "msArrayNumberSink", false);
	}
	if (elem.kind == TypeKind.String) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayStringDestroy", "msArrayStringCopy", "msArrayStringWasMoved", "msArrayStringSink", true);
	}
	if (elem.kind == TypeKind.Array) return makeOpsInfo(RcKind.Named, arrayCTypeName(t), t, true, hooks);
	if (elem.kind == TypeKind.BigInt) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayRefDestroy", "msArrayBigIntCopy", "msArrayRefWasMoved", "msArrayRefSink", true);
	}
	if (elem.kind == TypeKind.Tuple || elem.kind == TypeKind.SizedArray) {
		if (!classifyType(elem, ctx, hooks).needsCleanup) {
			return makeRcInfo(hooks, RcKind.Array, "", "msArrayDestroy", "msArrayCopy", "msArrayNumberWasMoved", "msArrayNumberSink", false);
		}
		return makeOpsInfo(RcKind.Named, arrayCTypeName(t), t, true, hooks);
	}
	// Named struct/union elements — use hasAsgnFlag to decide if per-type hooks
	// are needed. Reference parity: fillBody checks tfHasAsgn regardless of
	// kind (Struct/Union/GenericInstance). GenericInstance whose base
	// (typeExtra) is a Struct with fields also qualifies.
	if (isAwaitable(elem)) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayRefDestroy", "msArrayRefCopy", "msArrayRefWasMoved", "msArrayRefSink", true);
	}
	let structElem = elem;
	if (elem.kind == TypeKind.GenericInstance && elem.typeExtra != null && (elem.typeExtra.kind == TypeKind.Struct || elem.typeExtra.kind == TypeKind.Union)) {
		structElem = elem.typeExtra;
	}
	const isManaged = (structElem.kind == TypeKind.Struct || structElem.kind == TypeKind.Union)
		&& structElem.typeName != "";
	if (isManaged) {
		// GenericInstance: typeExtra (base, e.g. Entry<K,V>) inherits abstract-param flags so
		// HasAsgn is absent; the real HasAsgn lives on typeReturn (the instantiated body, fields
		// substituted to concrete). Check both — mirrors the GenericInstance arm in classifyType.
		// Without this, arrays of a mono'd generic struct (Entry__string[]) misclassify as non-RC
		// → no per-element destroy → leak on field-reassign/scope-exit.
		const bodyAsgn = elem.kind == TypeKind.GenericInstance && elem.typeReturn != null && hasAsgnFlag(elem.typeReturn);
		if (hasAsgnFlag(structElem) || bodyAsgn) return makeOpsInfo(RcKind.Named, arrayCTypeName(t), t, true, hooks);
		// POD elements: no per-element hooks, but the seq payload is still owned —
		// Nim lifts =destroy/=copy for every tySequence regardless of element
		// triviality (liftdestructors fillSeqOp). The generic macros size the
		// stride from the per-type C array (sizeof data[0]), so they are exact.
		return makeRcInfo(hooks, RcKind.Array, "", "msArrayDestroy", "msArrayCopy", "msArrayNumberWasMoved", "msArrayNumberSink", false);
	}
	if (elem.kind == TypeKind.Union && elem.typeName == "" && unwrapRefNullUnion(elem) == null
			&& !isAllStringLiteralUnion(elem)) {
		if (anonUnionOwnsRc(elem, ctx, hooks)) return makeOpsInfo(RcKind.Named, arrayCTypeName(t), t, true, hooks);
		return makeRcInfo(hooks, RcKind.Array, "", "msArrayDestroy", "msArrayCopy", "msArrayNumberWasMoved", "msArrayNumberSink", false);
	}
	if (isUncountedElement(elem)) {
		return makeRcInfo(hooks, RcKind.Array, "", "msArrayDestroy", "msArrayCopy", "msArrayNumberWasMoved", "msArrayNumberSink", false);
	}
	if (readonlyCountedElement(t, elem)) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayRoRefDestroy", "msArrayRoRefCopy", "msArrayRefWasMoved", "msArrayRoRefSink", true);
	}
	if (isUnownedSlot(elem) && (isReadonlyView(t) || isReadonlyUnownedSlot(elem))) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayUnownedRoRefDestroy", "msArrayUnownedRoRefCopy", "msArrayRefWasMoved", "msArrayUnownedRoRefSink", true);
	}
	if (isUnownedSlot(elem)) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayUnownedRefDestroy", "msArrayUnownedRefCopy", "msArrayRefWasMoved", "msArrayUnownedRefSink", true);
	}
	if (isAcyclicRefElement(elem, ctx.cyclicCache, ctx.acyclicCache)) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayAcyclicRefDestroy", "msArrayAcyclicRefCopy", "msArrayRefWasMoved", "msArrayAcyclicRefSink", true);
	}
	// Ref/Ptr elements (class arrays) — msRefArray (all pointers are void*)
	// Actor elements are exempt from DRC (managed by actor runtime).
	if (elem.kind == TypeKind.Ref || elem.kind == TypeKind.Ptr) {
		if (elem.sym != null && elem.sym.symbolKind == SymbolKind.Actor) {
			return makeRcInfo(hooks, RcKind.Array, "", "msArrayDestroy", "msArrayCopy", "msArrayNumberWasMoved", "msArrayNumberSink", false);
		}
		// Ref-array elements keep their per-type struct (codegen elemIsRefArray, types.ms:1270)
		// instead of collapsing to msRefArray, so the hooks must match that name.
		if (elem.kind == TypeKind.Ref && elem.typeReturn != null && elem.typeReturn.kind == TypeKind.Array) {
			return makeOpsInfo(RcKind.Named, arrayCTypeName(t), t, true, hooks);
		}
		if (isAtomicRef(elem)) {
			return makeRcInfo(hooks, RcKind.Named, "", "msArrayAtomicRefDestroy", "msArrayAtomicRefCopy", "msArrayRefWasMoved", "msArrayAtomicRefCopy", true);
		}
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayRefDestroy", "msArrayRefCopy", "msArrayRefWasMoved", "msArrayRefSink", true);
	}
	// Closure element (function type) — msClosureArray stores msClosure structs
	// INLINE (16B stride), NOT as void* pointers. Routing to msArrayRefDestroy
	// would misread struct data as void* → misalignment crash on cleanup
	// (BUG #3). Use the dedicated runtime helper.
	if (elem.kind == TypeKind.Function && (isSendableFunction(elem) || isReadonlyView(t))) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayClosureRoDestroy", "msArrayClosureRoCopy", "msArrayClosureWasMoved", "msArrayClosureRoSink", true);
	}
	if (elem.kind == TypeKind.Function) {
		return makeRcInfo(hooks, RcKind.Named, "", "msArrayClosureDestroy", "msArrayClosureCopy", "msArrayClosureWasMoved", "msArrayClosureSink", true);
	}
	// Distinct nominal wrapper — share underlying type's representation
	// (codegen emits underlying T as the storage). Recurse with the wrapped
	// type so we pick the correct helper for the actual layout. E.g.,
	// `distinct int32` → primitive path → msArrayDestroy (4B stride correct).
	if (elem.kind == TypeKind.Distinct && elem.typeReturn != null) {
		const unwrapped = createArray(elem.typeReturn);
		return classifyArray(unwrapped, ctx, hooks);
	}
	// Catch-all assumes void*-stride layout. Correct ONLY when the element
	// is pointer-indirected (which the Ref/Ptr branch above already covers).
	// Any TypeKind reaching this fallthrough with non-pointer layout is the
	// BUG #3 family — msArrayRefDestroy will misread struct data. Future
	// TypeKind additions in element position must add an explicit case
	// above (verify with a runtime cleanup probe before falling through).
	return makeRcInfo(hooks, RcKind.Named, "", "msArrayRefDestroy", "msArrayRefCopy", "msArrayRefWasMoved", "msArrayRefSink", true);
}

// ===== Sub-classifiers for complex arms =====

// Structural-hash view of the DU-variant registry (checker/types stampInlineDuVariants).
// The flag alone misses structurally-equal COPIES (eager per-module imports,
// exploratory literal types) that never pass through createUnion — the hash is
// copy-immune. Lazily ingests new registrations; the registry only grows within a build.
let _duHashes: NameSet = null as unknown as NameSet;
let _duHashCursor: number = 0;

export function resetDuHashes(): void {
	_duHashes = null as unknown as NameSet;
	_duHashCursor = 0;
}

export class DuHashesState {
	hashes: NameSet;
	cursor: number;
}

export function swapDuHashes(next: DuHashesState | null): DuHashesState {
	const prev: DuHashesState = { hashes: _duHashes, cursor: _duHashCursor };
	resetDuHashes();
	if (next != null) {
		_duHashes = next.hashes;
		_duHashCursor = next.cursor;
	}
	return prev;
}
function isDuVariantHashName(name: string): boolean {
	if (_duHashes == null) _duHashes = createNameSet();
	const reg = duVariantRegistry();
	while (_duHashCursor < reg.length) {
		nameSetAdd(_duHashes, anonTypeName(reg[_duHashCursor]));
		_duHashCursor = _duHashCursor + 1;
	}
	return nameSetContains(_duHashes, name);
}

function classifyObject(t: Type, ctx: TransformContext, hooks: HookSymbols): RcInfo {
	// Objects are always value types now — Ref<Object> is handled by TypeKind.Ref arm
	// Anon structs (typeName "" or checker "__anon" pseudo-name) are named msAnon_<hash>
	// by codegen (anonTypeName); destructorLifting's field recursion generates their
	// hooks under that name — resolve identically here (same recipe as fillBody's
	// Struct arm) or anon-struct locals classify as unmanaged: no init copy, no scope
	// destroy, while field stores still release old values (UAF + leak).
	const resolvedName = (t.typeName != "" && !isAnonTypeName(t.typeName))
		? t.typeName
		: (t.typeNames.length > 0 ? anonTypeName(t) : "");
	if (isDuVariantHashName(resolvedName)) return noRcInfo();
	if (resolvedName != "") {
		// Reference parity: hasAsgnFlag checks propagated flag (set at type creation)
		if (hasAsgnFlag(t)) {
			return makeOpsInfo(RcKind.Named, resolvedName, t, false, hooks);
		}
	}
	if (ctx.raiserBackend) return isMaybeType(t) && !classifyType(unwrapMaybeType(t), ctx, hooks).needsCleanup ? noRcInfo() : structCellInfo();
	return noRcInfo();
}

// A union arm held as a value struct: a struct, or a generic instance whose body is one.
export function raiserStructArm(arm: Readonly<Type>): boolean {
	const held = valueCopyRepr(arm);
	return held != null && held.kind == TypeKind.Struct;
}

// A Raiser union whose members are value structs, beside closures at most, is the member's cell, with no tag beside
// it; the cell is released and copied through the analyzer's cell rows.
export function raiserFlatCellUnion(t: Readonly<Type>): boolean {
	if (!isSlotUnion(t) || storesUnionTag(t)) return false;
	let structs = 0;
	for (const child of t.typeChildren) {
		if (raiserStructArm(child)) structs += 1;
		else if (child.kind != TypeKind.Function) return false;
	}
	return structs > 0;
}

// A Raiser union of value structs and class or interface refs, strings, bigints or scalars, with no tag beside it, is the
// member's own value: the released value carries its own kind, so a release by dynamic kind frees the held struct
// cell or the ref and leaves a scalar alone.
export function raiserStructSlotUnion(t: Readonly<Type>): boolean {
	if (!isSlotUnion(t) || storesUnionTag(t)) return false;
	let structs = 0;
	for (const child of t.typeChildren) {
		if (raiserStructArm(child)) structs += 1;
		else if (child.kind == TypeKind.Ref) {
			if (isAtomicRef(child) || (child.sym != null && child.sym.symbolKind == SymbolKind.Actor)) return false;
		} else if (child.kind != TypeKind.String && child.kind != TypeKind.StringLiteral && child.kind != TypeKind.BigInt && !isPrimitiveKind(child.kind)) {
			return false;
		}
	}
	return structs > 0;
}

// A Raiser union whose members are class refs, closures, strings, bigints, arrays, tuples or scalars stays the member's own
// value, with no tag beside it: the held value is released by its dynamic kind, and a scalar has nothing to release.
// A distinct member with no destroy of its own, a brand among them, is held as its body.
export function raiserBareUnion(t: Type): boolean {
	if (!isSlotUnion(t) || storesUnionTag(t)) return false;
	for (const member of t.typeChildren) {
		let child = member;
		while (child.kind == TypeKind.Distinct && child.typeReturn != null && getOpByKey(child, AttachedOp.AttachedDestructor) == null) child = child.typeReturn;
		if (child.kind == TypeKind.Ref) {
			if (isAtomicRef(child) || (child.sym != null && child.sym.symbolKind == SymbolKind.Actor)) return false;
		} else if (child.kind != TypeKind.String && child.kind != TypeKind.StringLiteral && child.kind != TypeKind.BigInt && child.kind != TypeKind.Function
				&& child.kind != TypeKind.Array && child.kind != TypeKind.SizedArray && child.kind != TypeKind.Tuple && !isPrimitiveKind(child.kind)) {
			return false;
		}
	}
	return true;
}

// A Raiser struct is a heap cell until typed memory lays structs inline, so a struct with no hook of its own
// still has a cell to release, copy and move.
export function structCellInfo(): RcInfo {
	return {
		rcKind: RcKind.Named, typeName: "", needsCleanup: true, seqLike: false,
		destroyFn: cellOpSym("msStructCellDestroy", AttachedOp.AttachedDestructor),
		copyFn: cellOpSym("msStructCellCopy", AttachedOp.AttachedAsgn),
		wasMovedFn: cellOpSym("msStructCellWasMoved", AttachedOp.AttachedWasMoved),
		sinkFn: cellOpSym("msStructCellSink", AttachedOp.AttachedSink),
		dupFn: null,
	};
}

// A union cell is copied by the cell row unless the union's own copy is unavailable (onDestroy and no onCopy): the analyzer
// then meets that copy, as it does on a value struct, and refuses it.
function unionCellInfo(t: Type): RcInfo {
	const info = structCellInfo();
	const own = getOpByKey(t, AttachedOp.AttachedAsgn);
	if (own != null && hasFlag(own, SymbolFlag.UnavailableOp)) info.copyFn = own;
	return info;
}

function cellOpSym(name: string, op: AttachedOp): Symbol {
	const sym = generatedProcSym(name);
	if (op == AttachedOp.AttachedDestructor) setFlag(sym, SymbolFlag.DestroyOp);
	else if (op == AttachedOp.AttachedWasMoved) setFlag(sym, SymbolFlag.WasMovedOp);
	return sym;
}

// ===== Main Classification Entry Point =====

export function unwrapGenericInstance(gi: Type): { mangledName: string, body: Type } {
	if (gi == null || gi.kind != TypeKind.GenericInstance) {
		return { mangledName: "", body: null as unknown as Type };
	}
	if (isAwaitable(gi) || peelTransparentInstance(gi) != gi) {
		return { mangledName: "", body: null as unknown as Type };
	}
	// Lazy-instantiate body when encountering nested generics. Outer instantiation
	// (instantiateGenericBody at checker types.ms:787) substitutes K/V → concrete types
	// in the containing struct's fields, but doesn't recursively populate `typeReturn`
	// on inner GIs. Codegen does the same lazy pattern at types.ms:601 via genericParamsOf.
	if (gi.typeReturn == null) {
		const decl = genericParamsOf(gi);
		if (decl != "") instantiateGenericBody(gi, decl);
	}
	if (gi.typeReturn == null) {
		return { mangledName: "", body: null as unknown as Type };
	}
	const mangledName = monoInstanceName(gi);
	const src = gi.typeReturn;
	// Preserve src kind: Union bodies (match-type / TS-style DU) must NOT be
	// wrapped as Struct — `generateHook` dispatches on `objType.kind` to route
	// Unions through `generateUnionArms` (per-variant tag dispatch). Coercing
	// to Struct here makes the hook walk `typeNames` (discriminator metadata)
	// as if they were field names, emitting bogus `dest.ok = src.ok` accesses.
	let body: Type;
	if (src.kind == TypeKind.Union) {
		body = createUnionInOrder(src.typeChildren);
		body.typeName = mangledName;
		body.typeNames = src.typeNames;
		body.typeExtra = src.typeExtra;
		body.typeFlags = src.typeFlags;
		spelled(body);
	} else {
		body = spelled(createStruct(mangledName, src.typeNames, src.typeChildren, isStructType(src)));
		body.typeInst = src.typeInst;
	}
	return { mangledName, body };
}

export function classifyType(t: Type | null, ctx: TransformContext, hooks: HookSymbols = HookSymbols.Required): RcInfo {
	if (t == null) return noRcInfo();
	if (isPrimitiveKind(t.kind)) return noRcInfo();

	return match (t.kind) {
		TypeKind.String => makeRcInfo(hooks, RcKind.String, "", "msStringDecref", "msStringCopy", "msStringWasMoved", "msStringSink", false),
		TypeKind.BigInt => makeRcInfo(hooks, RcKind.String, "", "msDecref", "msBigIntCopy", "msPtrWasMoved", "msBigIntSink", false),
		TypeKind.Array => classifyArray(t, ctx, hooks),
		TypeKind.Ref => {
			// Actors are exempt from DRC — their lifecycle is managed by the actor
			// runtime (mailbox processing, supervision, ORCA-style collection).
			// DRC scope cleanup would null actor pointers in arrays/variables while
			// messages are still in flight. Pony parity: actors are never GC'd while
			// reachable; Malebolgia parity: concurrency primitives bypass GC entirely.
			if (t.sym != null && t.sym.symbolKind == SymbolKind.Actor) return noRcInfo();
			if (isForeignPointer(t)) return noRcInfo();
			if (isAtomicRef(t)) return makeRcInfo(hooks, RcKind.Ref, "", "msAtomicDecref", "msAtomicIncref", "msPtrWasMoved", "", false);
			// Reference atomicRefOp (liftdestructors.nim:725): cyclic ops — which unregister
			// from the ORC rootset BEFORE the destructor (:748) — only for pointees that can
			// be part of a cycle; plain RC otherwise.
			return countedRefInfo(hooks, canFormAcycle(t, ctx.cyclicCache, ctx.acyclicCache), isReadonlyView(t) || isReadonlyArray(t));
		},
		TypeKind.GenericInstance => {
			// Awaitables (`Promise<T>`, plain or affine) are Ref-shaped heap allocs
			// via msAllocTyped — track like any other Ref. msDecrefFuture routes to
			// msFutureDeferredRelease (Amendment H — deferred decref to dispatcher,
			// serializing with the drain decref to eliminate the concurrent-decref
			// race without atomic rc).
			if (isAwaitable(t)) return makeRcInfo(hooks, RcKind.Ref, "", "msDecrefFuture", "msIncref", "msPtrWasMoved", "", false);
			if (distinctBody(t) != null) return classifyDistinct(t, ctx, hooks);
			const transparentInner = peelTransparentInstance(t);
			if (transparentInner != t) return classifyType(transparentInner, ctx, hooks);
			// Result is a boolean-discriminated match-type Union post-migration —
			// flow through the standard mangled hook generation below.
			// Monomorphized struct instance: build hook names via `monoInstanceName` so they match
			// codegen's struct naming (src/codegen/c/types.ms:582-588) and destructorLifting's
			// hook emission (unwrapGenericInstance).
			//
			// hasAsgn check: the GenericInstance wrapper's typeFlags inherit from the generic
			// BASE (e.g. `Entry<K,V>`) where K/V are GenericParam (no hasAsgn). Only after
			// `instantiateGenericBody` populates `typeReturn` with concrete fields do we know
			// whether the substituted body has managed fields. Check both the wrapper AND the
			// instantiated body.
			if (t.typeName != "") {
				const bodyHasAsgn = t.typeReturn != null && hasAsgnFlag(t.typeReturn);
				if (hasAsgnFlag(t) || bodyHasAsgn) {
					const canonical = unwrapGenericInstance(t);
					if (canonical.mangledName != "" && getOpByKey(t, AttachedOp.AttachedDestructor) == null) {
						return classifyType(canonical.body, ctx, hooks);
					}
					const mangled = monoInstanceName(t);
					return makeOpsInfo(RcKind.Named, mangled, t, false, hooks);
				}
			}
			if (ctx.raiserBackend && (isIteratorResult(t) || (t.typeReturn != null && isStructType(t.typeReturn)))) return structCellInfo();
			return noRcInfo();
		},
		TypeKind.Ptr | TypeKind.Cursor => {
			// Ptr<T> is always unmanaged — no RC, no lifecycle hooks.
			// Reference parity: cursor fields skip all RC operations.
			return noRcInfo();
		},
		TypeKind.Function => {
			if (t.callConv != CallingConvention.CcClosure) return noRcInfo();
			const flavor = isSendableFunction(t) ? "Ro" : "";
			return makeRcInfo(hooks, RcKind.Closure, "", "msClosureDestroy" + flavor, "msClosureCopy" + flavor, "msClosureWasMoved", "msClosureSink" + flavor, true);
		},
		TypeKind.Struct => classifyObject(t, ctx, hooks),
		TypeKind.TypeReference => noRcInfo(),
		TypeKind.Distinct => classifyDistinct(t, ctx, hooks),
		TypeKind.Alias => classifyType(t.typeReturn, ctx, hooks),
		TypeKind.Sink => { if (t.typeReturn != null) { return classifyType(t.typeReturn, ctx, hooks); } else { return noRcInfo(); } },
		TypeKind.Union => {
			// Anonymous nullable-Ref union (`Ref<T> | Null` / `Ptr<T> | Null`):
			// codegen lowers this to a bare T* (see types.ms unwrapRefNullUnion +
			// pointer-size path). DRC must see it as Ref so field assignments emit
			// msIncref and scope cleanup decrefs. Without this, fields typed
			// `T | null` (e.g. `Type.typeReturn`) are not refcounted and dangle
			// when the original allocation is destroyed.
			let refInner = unwrapRefNullUnion(t);
			while (distinctLayerBody(refInner) != null) {
				if (distinctBody(refInner) != null && getOpByKey(refInner as Type, AttachedOp.AttachedDestructor) != null) return makeOpsInfo(RcKind.Named, anonUnionCName(t), t, false, hooks);
				refInner = distinctLayerBody(refInner);
			}
			if (refInner != null && refInner.kind == TypeKind.BigInt) return classifyType(refInner, ctx, hooks);
			if (refInner != null) {
				// Ptr<T> | null shares the bare-pointer C repr with Ref<T> | null,
				// but Ptr is UNMANAGED — incref/decref on a raw pointer (e.g. a
				// C-library allocation with no ms header) corrupts memory.
				if (refInner.kind == TypeKind.Ptr || refInner.kind == TypeKind.Cursor || refInner.kind == TypeKind.CString || isPlainFunctionPointer(refInner)) return noRcInfo();
				if (refInner.sym != null && refInner.sym.symbolKind == SymbolKind.Actor) return noRcInfo();
				if (isForeignPointer(refInner)) return noRcInfo();
				if (isAtomicRef(refInner)) return makeRcInfo(hooks, RcKind.Ref, "", "msAtomicDecref", "msAtomicIncref", "msPtrWasMoved", "", false);
				if (isAwaitable(refInner) && !canFormAcycle(t, ctx.cyclicCache, ctx.acyclicCache)) return makeRcInfo(hooks, RcKind.Ref, "", "msDecrefFuture", "msIncref", "msPtrWasMoved", "", false);
				return countedRefInfo(hooks, canFormAcycle(t, ctx.cyclicCache, ctx.acyclicCache), isReadonlyView(t) || isReadonlyView(refInner) || isReadonlyArray(refInner));
			}
			// Pure string-literal union — msString at runtime (genUnionType), so the
			// String ops apply; the Named path would fabricate <Alias>{Destroy,Copy}
			// hooks for a typedef that never exists.
			if (isAllStringLiteralUnion(t)) {
				return makeRcInfo(hooks, RcKind.String, "", "msStringDecref", "msStringCopy", "msStringWasMoved", "msStringSink", false);
			}
			if (ctx.raiserBackend && raiserBareUnion(t) && getOpByKey(t, AttachedOp.AttachedDestructor) == null) {
				if (canFormAcycle(t, ctx.cyclicCache, ctx.acyclicCache)) return makeRcInfo(hooks, RcKind.Ref, "", "msDecrefCyclic", "msIncrefCyclic", "msPtrWasMoved", "", false);
				return makeRcInfo(hooks, RcKind.Ref, "", "msDecref", "msIncref", "msPtrWasMoved", "", false);
			}
			if (ctx.raiserBackend && (raiserFlatCellUnion(t) || storesUnionTag(t))) return unionCellInfo(t);
			if (t.typeName != "" && hasAsgnFlag(t)) {
				return makeOpsInfo(RcKind.Named, t.typeName, t, false, hooks);
			}
			if (t.typeName == "" && anonUnionOwnsRc(t, ctx, hooks)) {
				const an = anonUnionCName(t);
				return makeOpsInfo(RcKind.Named, an, t, false, hooks);
			}
			if (ctx.raiserBackend && (t.typeFlags.has(TypeFlag.ValueUnion) || storesUnionTag(t))) return structCellInfo();
			return noRcInfo();
		},
		TypeKind.SizedArray => {
			if (!classifyType(t.typeReturn, ctx, hooks).needsCleanup) return ctx.raiserBackend ? structCellInfo() : noRcInfo();
			const sn = sizedArrayHookName(t);
			return makeOpsInfo(RcKind.Named, sn, t, false, hooks);
		},
		TypeKind.Tuple => {
			// RC tuples get first-class named hooks (destructorLifting ensureTupleHooks); the
			// name MUST be tupleTypeName — the single source codegen + hooks share — so
			// moveOrCopy's msTuple_<hash>{Copy,Destroy} calls resolve.
			let hasRc = false;
			for (const child of t.typeChildren) {
				if (classifyType(child, ctx, hooks).needsCleanup) { hasRc = true; }
			}
			if (!hasRc) return ctx.raiserBackend ? structCellInfo() : noRcInfo();
			return makeOpsInfo(RcKind.Named, tupleTypeName(t), t, false, hooks);
		},
		TypeKind.Set => setRepr(t) != null ? classifyType(setRepr(t), ctx, hooks) : noRcInfo(),
		TypeKind.Unknown => countedRefInfo(hooks, true, isReadonlyView(t)),
		_ => noRcInfo(),
	};
}

function classifyDistinct(t: Type, ctx: TransformContext, hooks: HookSymbols): RcInfo {
	if (getOpByKey(t, AttachedOp.AttachedDestructor) != null) return makeOpsInfo(RcKind.Named, t.kind == TypeKind.GenericInstance ? monoInstanceName(t) : t.typeName, t, false, hooks);
	return classifyType(distinctBody(t), ctx, hooks);
}

export function sizedArrayHookName(t: Type): string {
	return "msSized_" + hashToBase36(typeKey(t));
}

export function anonUnionOwnsRc(t: Type, ctx: TransformContext, hooks: HookSymbols = HookSymbols.Required): boolean {
	if (t.typeChildren == null || t.typeChildren.length < 2) return false;
	let owns = false;
	for (const c of t.typeChildren) {
		if (c == null || c.kind == TypeKind.Null || c.kind == TypeKind.Ptr) return false;
		if (classifyType(c, ctx, hooks).needsCleanup) owns = true;
	}
	return owns;
}

// ===== Fresh Expression Detection =====
// Fresh expressions produce owned values — no copy needed on init.

export function isFreshExpr(kind: NodeKind): boolean {
	return match (kind) {
		NodeKind.CallExpr | NodeKind.NewExpr
		| NodeKind.ObjectLiteral | NodeKind.ArrayLiteral
		| NodeKind.StringLiteral | NodeKind.NumberLiteral
		| NodeKind.BooleanLiteral | NodeKind.NullLiteral
		| NodeKind.ArrowFunction | NodeKind.FunctionExpr
		| NodeKind.MoveExpr | NodeKind.ConditionalExpr | NodeKind.AwaitExpr => true,
		_ => false,
	};
}

// ===== Tests =====
test "Ptr | null → None (raw pointer, never refcounted)" {
	const ctx = makeCtx();
	const info = classifyType(createUnion([createPtr(voidType()), nullType()]), ctx);
	assert info.rcKind == RcKind.None;
	assert !info.needsCleanup;
}

test "unknown | null → the same cyclic Ref as bare unknown" {
	const ctx = makeCtx();
	const info = classifyType(createUnion([unknownType(), nullType()]), ctx);
	assert info.rcKind == RcKind.Ref;
	assert (info.destroyFn as Symbol).name == "msDecrefCyclic";
}

test "pure strlit union → String ops (msString repr)" {
	const ctx = makeCtx();
	const u = createUnion([createStringLiteral("column"), createStringLiteral("row")]);
	const info = classifyType(u, ctx);
	assert info.rcKind == RcKind.String;
	assert (info.destroyFn as Symbol).name == "msStringDecref";
}

test "number → None" {
	const ctx = makeCtx();
	const info = classifyType(numberType(), ctx);
	assert info.rcKind == RcKind.None;
	assert !info.needsCleanup;
}

test "boolean → None" {
	const ctx = makeCtx();
	const info = classifyType(booleanType(), ctx);
	assert info.rcKind == RcKind.None;
}

test "void → None" {
	const ctx = makeCtx();
	const info = classifyType(voidType(), ctx);
	assert info.rcKind == RcKind.None;
}

test "null → None" {
	const ctx = makeCtx();
	const info = classifyType(nullType(), ctx);
	assert info.rcKind == RcKind.None;
}

test "unknown → cyclic Ref, released through the header type" {
	const ctx = makeCtx();
	const info = classifyType(unknownType(), ctx);
	assert info.rcKind == RcKind.Ref;
	assert (info.destroyFn as Symbol).name == "msDecrefCyclic";
}

test "int32 → None" {
	const ctx = makeCtx();
	const info = classifyType(createPrimitive(TypeKind.Int32), ctx);
	assert info.rcKind == RcKind.None;
}

test "enum → None" {
	const ctx = makeCtx();
	const info = classifyType(createPrimitive(TypeKind.Enum), ctx);
	assert info.rcKind == RcKind.None;
}

test "null type input → None" {
	const ctx = makeCtx();
	const info = classifyType(null, ctx);
	assert info.rcKind == RcKind.None;
}

test "string → String" {
	const ctx = makeCtx();
	const info = classifyType(stringType(), ctx);
	assert info.rcKind == RcKind.String;
	assert info.needsCleanup;
	assert (info.destroyFn as Symbol).name == "msStringDecref";
	assert hasFlag(info.destroyFn as Symbol, SymbolFlag.DestroyOp);
	assert (info.copyFn as Symbol).name == "msStringCopy";
	assert (info.wasMovedFn as Symbol).name == "msStringWasMoved";
	assert hasFlag(info.wasMovedFn as Symbol, SymbolFlag.WasMovedOp);
}

test "array of number → Array" {
	const ctx = makeCtx();
	const info = classifyType(createArray(numberType()), ctx);
	assert info.rcKind == RcKind.Array;
	assert info.needsCleanup;
	assert (info.destroyFn as Symbol).name == "msArrayDestroy";
	assert hasFlag(info.destroyFn as Symbol, SymbolFlag.DestroyOp);
}

test "array of string → Named (standalone procs)" {
	const ctx = makeCtx();
	const info = classifyType(createArray(stringType()), ctx);
	assert info.rcKind == RcKind.Named;
	assert info.seqLike;
	assert (info.destroyFn as Symbol).name == "msArrayStringDestroy";
}

test "closure function type → Closure" {
	const ctx = makeCtx();
	const info = classifyType(createClosureType([], [], voidType()), ctx);
	assert info.rcKind == RcKind.Closure;
	assert info.needsCleanup;
	assert (info.destroyFn as Symbol).name == "msClosureDestroy";
}

test "plain function pointer type holds no count" {
	const info = classifyType(createFunction([], [], voidType()), makeCtx());
	assert !info.needsCleanup;
	assert info.rcKind != RcKind.Closure;
}

function declaredTestStruct(t: Type): Type {
	t.sym = makeSymbol(t.typeName, SymbolKind.Struct, t, false);
	return t;
}

function liftTestOps(t: Type, n: string): Type {
	resetHookSyms();
	liftedOp(t, AttachedOp.AttachedDestructor, n + "Destroy", null);
	liftedOp(t, AttachedOp.AttachedAsgn, n + "Copy", null);
	liftedOp(t, AttachedOp.AttachedWasMoved, n + "WasMoved", null);
	liftedOp(t, AttachedOp.AttachedSink, n + "Sink", null);
	return t;
}

test "named object with managed field → Named" {
	const ctx = makeCtx();
	const info = classifyType(liftTestOps(declaredTestStruct(createStruct("Token", ["value"], [stringType()], false)), "Token"), ctx);
	assert info.rcKind == RcKind.Named;
	assert info.needsCleanup;
	assert (info.destroyFn as Symbol).name == "TokenDestroy";
	assert hasFlag(info.destroyFn as Symbol, SymbolFlag.DestroyOp);
	assert (info.copyFn as Symbol).name == "TokenCopy";
	assert (info.wasMovedFn as Symbol).name == "TokenWasMoved";
}

test "named object without managed field → noRcInfo" {
	const ctx = makeCtx();
	const info = classifyType(createStruct("Point", ["x", "y"], [numberType(), numberType()], false), ctx);
	assert !info.needsCleanup;
}

test "anonymous object → None" {
	const ctx = makeCtx();
	const info = classifyType(createStruct("", ["x"], [numberType()], false), ctx);
	assert info.rcKind == RcKind.None;
}

test "ref → Ref" {
	const ctx = makeCtx();
	const t = createPrimitive(TypeKind.Ref);
	const info = classifyType(t, ctx);
	assert info.rcKind == RcKind.Ref;
	assert (info.destroyFn as Symbol).name == "msDecrefCyclic";
}

test "ref to self-cyclic struct → cyclic ops" {
	const ctx = makeCtx();
	const s = declaredTestStruct(createStruct("CycNode", ["next"], [numberType()], false));
	s.typeChildren[0] = createRef(s);
	const info = classifyType(createRef(s), ctx);
	assert info.rcKind == RcKind.Ref;
	assert (info.destroyFn as Symbol).name == "msDecrefCyclic";
	assert hasFlag(info.destroyFn as Symbol, SymbolFlag.DestroyOp);
	assert (info.copyFn as Symbol).name == "msIncrefCyclic";
}

test "ref to leaf struct → plain ops" {
	const ctx = makeCtx();
	const inner = declaredTestStruct(createStruct("LeafInner", ["value"], [numberType()], false));
	const leaf = declaredTestStruct(createStruct("LeafOuter", ["x", "child"], [numberType(), createRef(inner)], false));
	const info = classifyType(createRef(leaf), ctx);
	assert info.rcKind == RcKind.Ref;
	assert (info.destroyFn as Symbol).name == "msDecref";
	assert (info.copyFn as Symbol).name == "msIncref";
}

test "ptr → None (unmanaged)" {
	const ctx = makeCtx();
	const info = classifyType(createPtr(stringType()), ctx);
	assert info.rcKind == RcKind.None;
	assert !info.needsCleanup;
}

test "array of Ptr<void> → inert Array hooks" {
	const ctx = createTransformContext();
	const info = classifyType(createArray(createPtr(voidType())), ctx);
	assert info.rcKind == RcKind.Array;
	assert (info.destroyFn as Symbol).name == "msArrayDestroy";
	assert (info.copyFn as Symbol).name == "msArrayCopy";
}

test "array of nullable Ptr<void> → inert Array hooks" {
	const ctx = createTransformContext();
	const info = classifyType(createArray(createUnion([createPtr(voidType()), nullType()])), ctx);
	assert info.rcKind == RcKind.Array;
	assert (info.destroyFn as Symbol).name == "msArrayDestroy";
}

test "array of Ptr to a counted ref → Ref hooks" {
	const ctx = createTransformContext();
	const leaf = createStruct("PtrLeaf", ["x"], [numberType()], false);
	const info = classifyType(createArray(createPtr(createRef(leaf))), ctx);
	assert (info.destroyFn as Symbol).name == "msArrayRefDestroy";
}

test "array of Promise → Ref hooks" {
	const ctx = createTransformContext();
	const info = classifyType(createArray(createPromise(numberType())), ctx);
	assert (info.destroyFn as Symbol).name == "msArrayRefDestroy";
	assert (info.copyFn as Symbol).name == "msArrayRefCopy";
}

test "a Promise releases through msDecrefFuture" {
	const ctx = createTransformContext();
	const plain = classifyType(createPromise(numberType()), ctx);
	assert plain.rcKind == RcKind.Ref;
	assert (plain.destroyFn as Symbol).name == "msDecrefFuture";
	assert (plain.copyFn as Symbol).name == "msIncref";
}

test "isCountedRef agrees with classifyType's Ref arms" {
	const ctx = createTransformContext();
	const leaf = declaredTestStruct(createStruct("CountedLeaf", ["x"], [numberType()], false));
	const samples: Type[] = [
		createRef(leaf), unknownType(), stringType(), numberType(),
		createPtr(voidType()), createPtr(createRef(leaf)), createUnion([createRef(leaf), nullType()]),
		createUnion([createPtr(createRef(leaf)), nullType()]), createFunction([], [], voidType()),
		liftTestOps(declaredTestStruct(createStruct("CountedToken", ["value"], [stringType()], false)), "CountedToken"), createArray(numberType()),
	];
	for (const t of samples) {
		assert isCountedRef(t) == (classifyType(t, ctx).rcKind == RcKind.Ref);
	}
}

test "a bigint is a counted cell whose copy duplicates it" {
	const ctx = createTransformContext();
	const big = createPrimitive(TypeKind.BigInt);
	for (const t of [big, createUnion([big, nullType()])]) {
		const info = classifyType(t, ctx);
		assert isCountedRef(t);
		assert info.rcKind == RcKind.String;
		assert (info.copyFn as Symbol).name == "msBigIntCopy";
		assert (info.sinkFn as Symbol).name == "msBigIntSink";
		assert (info.destroyFn as Symbol).name == "msDecref";
	}
}

test "a bigint array copies each element by duplicating it" {
	const ctx = createTransformContext();
	const info = classifyType(createArray(createPrimitive(TypeKind.BigInt)), ctx);
	assert (info.copyFn as Symbol).name == "msArrayBigIntCopy";
	assert (info.destroyFn as Symbol).name == "msArrayRefDestroy";
}

test "call is fresh" { assert isFreshExpr(NodeKind.CallExpr); }

test "await is fresh, as the call it stands for" { assert isFreshExpr(NodeKind.AwaitExpr); }

test "new is fresh" { assert isFreshExpr(NodeKind.NewExpr); }

test "object literal is fresh" { assert isFreshExpr(NodeKind.ObjectLiteral); }

test "string literal is fresh" { assert isFreshExpr(NodeKind.StringLiteral); }

test "identifier is NOT fresh" { assert !isFreshExpr(NodeKind.Identifier); }

test "member access is NOT fresh" { assert !isFreshExpr(NodeKind.MemberExpr); }

test "binary expr is NOT fresh" { assert !isFreshExpr(NodeKind.BinaryExpr); }

// DU-variant identity: inline (nameless) union payloads defer to the DU machinery;
// standalone anon structs are owned via msAnon hooks; structurally-equal COPIES of a
// registered variant defer via the structural-hash registry. Distinct field names per
// test — the registry is process-global and keys by structural hash.
test "nameless anon struct with RC field → owned msAnon hooks" {
	const ctx = makeCtx();
	const solo = createStruct("", ["solo"], [stringType()], false);
	const info = classifyType(liftTestOps(solo, anonTypeName(solo)), ctx);
	assert info.rcKind == RcKind.Named;
	assert info.needsCleanup;
	assert info.typeName.startsWith("msAnon_");
}

test "nameless DuVariant payload defers to the DU machinery" {
	const ctx = makeCtx();
	const v = createStruct("", ["vpay"], [stringType()], false);
	createUnion([v, numberType()]);
	assert v.typeFlags.has(TypeFlag.DuVariant);
	const info = classifyType(v, ctx);
	assert !info.needsCleanup;
}

test "named DuVariant arm with RC field → its own lifted ops" {
	const ctx = makeCtx();
	const arm = declaredTestStruct(createStruct("Shape.Circle", ["armLabel"], [stringType()], false));
	markDuVariant(arm);
	const info = classifyType(liftTestOps(arm, "ShapeCircle"), ctx);
	assert info.rcKind == RcKind.Named;
	assert info.needsCleanup;
	assert (info.destroyFn as Symbol).name == "ShapeCircleDestroy";
	assert (info.copyFn as Symbol).name == "ShapeCircleCopy";
	assert (info.sinkFn as Symbol).name == "ShapeCircleSink";
}

test "structurally-equal copy of a registered variant defers via hash registry" {
	const ctx = makeCtx();
	const original = createStruct("", ["vpay2"], [stringType()], false);
	createUnion([original, numberType()]);
	const copy = createStruct("", ["vpay2"], [stringType()], false);
	assert !copy.typeFlags.has(TypeFlag.DuVariant);
	const info = classifyType(copy, ctx);
	assert !info.needsCleanup;
}

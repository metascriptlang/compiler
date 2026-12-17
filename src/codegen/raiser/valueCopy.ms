import { Type, TypeKind, TypeFlag, AttachedOp, SymbolKind } from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { SymbolFlag, hasFlag } from "../../checker/symbol";
import { userHookOf } from "../../transform/lowering/destructorLifting";
import { TAG_FIELD, VALUE_FIELD } from "../../transform/lowering/unionTagLower";
import { getOpByKey } from "../c/types";
import { isSlotUnion, storesUnionTag } from "../../checker/fit";
import { RaiserCopyPlan, RaiserCopyKind } from "../../raiser/valueCopy";
import { peelTransparentInstance, classParentOf, distinctBody, enumMemberValue, isDiscriminatedUnion, isMaybeType, isStructType, needsValueCopy, valueCopyRepr, skipModifier, peelToStructOrUnion, findUnionVariant, setRepr, isAwaitable, numberLiteralBase, literalBase, literalUnionBase, typeDisplayName, offsetOfField, peelToRepr, unwrapRef, isUncountedElement, getElementType, unwrapRefNullUnion, isPlainFunctionPointer, isCountedRef, isUnownedSlot, runtimeClassSym, storesNothing } from "../../checker/types";
import { RaiserOpcode, RaiserInstruction, RaiserRegClass, raiserABC, raiserAx, MAX_SLOT, arrayClassSlot, ElemWidth, slotPlace, MAX_PLACE_OFFSET, immField, RaiserSlotShape, TYPED_SLOTS } from "../../raiser/bytecode";
import { MemKind, VmPlacement, NOT_MAYBE } from "../../raiser/layout";
import { VmLayouts, memKindOf, vmLayoutOf, vmStructPlacement, structPlacementFits, isScalarClass } from "./layout";
import { raiserPackedEligible, raiserCountedBlockEligible, raiserStructSlotUnion, raiserStructArm } from "../../analyzer/classify";
import { RaiserValue, RaiserValueKind, RaiserConst, constKindOf, createClassType, setClassPlacement, CLOSURE_LAYOUT, raiserInt, raiserFloat, raiserBool, raiserNil, ARITY_ADAPTER_LAYOUT } from "../../raiser/value";
import { isMetaWireSym } from "../../compiler/meta/nodeSym";
import { canFormAcycle } from "../../transform/cycles";
import { RaiserCompState, emitInst, allocReg, allocWord, allocBool, allocRef, allocDyn, classOfReg, addConst, emitLoadConst, classOfConstant, emitBranchIfFalsy, emitJumpPlaceholder, patchJumpTo, codeLen, queueRaiserCompileError, emitTrap, emitTrapNil, resolveRoutine, slotInst, closurePairFields, closurePairKinds, classSymOfType } from "./context";
import { sameType, nonNullMemberOfNullable } from "../../checker/compat";
import { sizeOfType, alignOfType } from "../../checker/types";

export function packedSlotShapeOf(
	st: InstantiationState,
	layouts: VmLayouts,
	valueType: Type | null,
): RaiserSlotShape | null {
	if (!raiserPackedEligible(st, valueType) || valueType == null) return null;
	let body = valueType;
	while ((body.kind == TypeKind.Alias || body.kind == TypeKind.Distinct ||
		body.kind == TypeKind.GenericInstance) && body.typeReturn != null) {
		body = body.typeReturn;
	}
	if (body.kind != TypeKind.Struct && body.kind != TypeKind.Tuple &&
		body.kind != TypeKind.SizedArray) return null;
	const layout = vmLayoutOf(layouts, valueType);
	if (layout.kind != MemKind.Block) return null;
	const words = Math.max(1, Math.ceil((layout.size as number) / 8));
	return { words, block: true };
}

export function countedSlotShapeOf(
	st: InstantiationState,
	layouts: VmLayouts,
	valueType: Type | null,
): RaiserSlotShape | null {
	if (valueType == null || !raiserCountedBlockEligible(st, valueType)) return null;
	const layout = vmLayoutOf(layouts, valueType);
	if (layout.kind != MemKind.Block) return null;
	return { words: Math.max(1, Math.ceil((layout.size as number) / 8)), block: true };
}

export function frameSlotShapeOf(
	st: InstantiationState,
	layouts: VmLayouts,
	valueType: Type | null,
): RaiserSlotShape | null {
	return packedSlotShapeOf(st, layouts, valueType) ?? countedSlotShapeOf(st, layouts, valueType);
}

function copyPlan(s: RaiserCompState, valueType: Readonly<Type | null>): int32 {
	const base = distinctBody(valueType);
	if (base != null) return copyPlan(s, base);
	if (valueType != null && valueType.kind == TypeKind.Alias) {
		return copyPlan(s, valueType.typeReturn);
	}
	if (valueType != null && (valueType.kind == TypeKind.GenericInstance || isMaybeType(valueType))) {
		const repr = valueCopyRepr(valueType);
		if (repr != valueType) return copyPlan(s, repr);
		if (valueType.typeReturn != null && valueType.typeReturn.kind == TypeKind.Union) return copyPlan(s, valueType.typeReturn);
	}
	if (valueType != null && valueType.kind == TypeKind.GenericInstance) {
		const peeled = peelTransparentInstance(valueType);
		const body = peeled.kind == TypeKind.Ref && peeled.typeReturn != null
			&& (peeled.typeReturn.kind == TypeKind.Array || peeled.typeReturn.kind == TypeKind.SizedArray) ? peeled.typeReturn : peeled;
		if (body != valueType) return copyPlan(s, body);
	}
	if (valueType == null) return -1;
	const byShape = s.funcMap.links != null;
	for (let i = 0; i < s.copyTypes.length; i += 1) {
		if (s.copyTypes[i] == valueType || (byShape && sameType(s.copyTypes[i], valueType))) return i;
	}
	const plan: RaiserCopyPlan = { kind: RaiserCopyKind.Preserve, names: [], children: [], discriminants: [], laid: null, laidChildren: [] };
	const index = s.copyPlans.length;
	s.copyTypes.push(valueType);
	s.copyPlans.push(plan);
	if (valueType.kind == TypeKind.Array || valueType.kind == TypeKind.SizedArray) {
		plan.kind = RaiserCopyKind.Array;
		plan.children.push(copyPlan(s, valueType.typeReturn));
	} else if (valueType.kind == TypeKind.Tuple) {
		plan.kind = RaiserCopyKind.Tuple;
		for (const member of valueType.typeChildren) plan.children.push(copyPlan(s, member));
	} else if (valueType.kind == TypeKind.Struct) {
		plan.kind = RaiserCopyKind.Object;
		for (let i = 0; i < valueType.typeNames.length; i += 1) {
			plan.names.push(valueType.typeNames[i]);
			plan.children.push(copyPlan(s, valueType.typeChildren[i]));
		}
	} else if (valueType.kind == TypeKind.Union && isStructSlotUnion(valueType) && !isDiscriminatedUnion(valueType)) {
		plan.kind = RaiserCopyKind.Object;
		for (const arm of valueType.typeChildren) {
			if (arm.kind == TypeKind.Function) continue;
			for (let i = 0; i < arm.typeNames.length; i += 1) {
				const child = copyPlan(s, arm.typeChildren[i]);
				const at = plan.names.indexOf(arm.typeNames[i]);
				if (at < 0) {
					plan.names.push(arm.typeNames[i]);
					plan.children.push(child);
				} else {
					plan.children[at] = mergeArmPlans(s, valueType, arm.typeNames[i], plan.children[at], child);
				}
			}
		}
	} else if (valueType.kind == TypeKind.Union && needsValueCopy(valueType)) {
		plan.kind = RaiserCopyKind.Union;
		plan.names.push(valueType.typeNames[0]);
		for (let i = 0; i < valueType.typeChildren.length; i += 1) {
			plan.discriminants.push(armDiscriminant(valueType, valueType.typeNames[i + 1]));
			plan.children.push(copyPlan(s, valueType.typeChildren[i]));
		}
	}
	return index;
}

function mergeArmPlans(s: RaiserCompState, union: Readonly<Type>, field: string, held: int32, other: int32): int32 {
	if (held == other || s.copyPlans[other].kind == RaiserCopyKind.Preserve) return held;
	if (s.copyPlans[held].kind == RaiserCopyKind.Preserve) return other;
	const left = s.copyPlans[held];
	const right = s.copyPlans[other];
	if (left.kind == right.kind && (left.kind == RaiserCopyKind.Tuple || left.kind == RaiserCopyKind.Array)) return mergeElementPlans(s, union, field, held, other);
	if (left.kind == RaiserCopyKind.Tuple) return other;
	if (right.kind == RaiserCopyKind.Tuple) return held;
	if (left.kind != RaiserCopyKind.Object || right.kind != RaiserCopyKind.Object) {
		throw new Error(`internal: the arms of union '${union.typeName}' give field '${field}' copy plans of different kinds`);
	}
	const merged: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: left.names.slice(), children: left.children.slice(), discriminants: [], laid: null, laidChildren: [] };
	const index = s.copyPlans.length;
	s.copyTypes.push(union);
	s.copyPlans.push(merged);
	for (let i = 0; i < right.names.length; i += 1) {
		const at = merged.names.indexOf(right.names[i]);
		if (at < 0) {
			merged.names.push(right.names[i]);
			merged.children.push(right.children[i]);
		} else {
			merged.children[at] = mergeArmPlans(s, union, right.names[i], merged.children[at], right.children[i]);
		}
	}
	return index;
}

function mergeElementPlans(s: RaiserCompState, union: Readonly<Type>, field: string, held: int32, other: int32): int32 {
	const left = s.copyPlans[held];
	const right = s.copyPlans[other];
	const merged: RaiserCopyPlan = { kind: left.kind, names: [], children: left.children.slice(), discriminants: [], laid: null, laidChildren: [] };
	const index = s.copyPlans.length;
	s.copyTypes.push(union);
	s.copyPlans.push(merged);
	for (let i = 0; i < right.children.length; i += 1) {
		if (i < merged.children.length) merged.children[i] = mergeArmPlans(s, union, field, merged.children[i], right.children[i]);
		else merged.children.push(right.children[i]);
	}
	return index;
}

function armDiscriminant(union: Readonly<Type>, key: string): int64 {
	const discriminant = union.typeExtra as Readonly<Type>;
	if (discriminant.kind == TypeKind.Boolean) return key == "true" ? 1 : 0;
	const member = key.slice(key.lastIndexOf(".") + 1);
	const at = discriminant.typeNames.indexOf(member);
	if (at < 0) throw new Error(`internal: value union '${union.typeName}' names arm '${key}', which is no member of its discriminant enum`);
	return enumMemberValue(discriminant, at as int32);
}

export function emitValueCopy(
	s: RaiserCompState,
	source: int32,
	valueType: Readonly<Type | null>,
): int32 {
	const index = copyPlan(s, valueType);
	if (index < 0 || s.copyPlans[index].kind == RaiserCopyKind.Preserve) return source;
	const destination = allocReg(s, classOfReg(s, source));
	emitInst(s, raiserABC(RaiserOpcode.CopyValue, destination, source, index));
	return destination;
}

export function needsValueAssign(s: RaiserCompState, valueType: Type | null): boolean {
	const index = copyPlan(s, valueType);
	if (index < 0) return false;
	const kind = s.copyPlans[index].kind;
	return kind == RaiserCopyKind.Array || kind == RaiserCopyKind.Object;
}

function valueShape(t: Type | null): Type | null {
	if (t != null && (t.kind == TypeKind.Alias || t.kind == TypeKind.Distinct)) return valueShape(t.typeReturn);
	if (t != null && t.kind == TypeKind.Struct && t.typeFlags.has(TypeFlag.IsMaybe)) return valueShape(t.typeReturn);
	if (t != null && t.kind == TypeKind.GenericInstance && isStructType(t.typeReturn)) return valueShape(t.typeReturn);
	return t;
}

function inlineExtentOf(s: RaiserCompState, t: Type | null, slot: number): number {
	const placement = slotPlacementOf(s, t, slotKindsOf(s, t));
	return placement != null && slot < placement.extents.length ? placement.extents[slot] : 0;
}

export function emitCellAddress(s: RaiserCompState, cell: int32, offset: number): int32 {
	const base = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.AddrCell, base, cell, 0));
	return emitAddressPlus(s, base, offset);
}

export function emitAddressPlus(s: RaiserCompState, base: int32, offset: number): int32 {
	if (offset == 0) return base;
	const address = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.AddI64Imm, address, base, immField(offset as int64)));
	return address;
}

function emitChunkLoad(s: RaiserCompState, address: int32, at: number, kind: MemKind): int32 {
	const value = allocWord(s);
	const load = raiserABC(RaiserOpcode.LoadAt, value, address, at);
	load.slot = kind as int32;
	emitInst(s, load);
	return value;
}

function emitChunkStore(s: RaiserCompState, address: int32, at: number, kind: MemKind, value: int32): void {
	const store = raiserABC(RaiserOpcode.StoreAt, address, at, value);
	store.slot = kind as int32;
	emitInst(s, store);
}

function inlineChunkWidth(kind: MemKind): number {
	return kind == MemKind.I64 ? 8 : kind == MemKind.U32 ? 4 : kind == MemKind.U16 ? 2 : 1;
}

function emitInlineBytes(s: RaiserCompState, destination: int32, source: int32, t: Type | null, slot: number, exchange: boolean): void {
	const names = layoutOf(s, t);
	const at = inlineSlotOffset(s, t, names[slot]);
	const size = inlineExtentOf(s, t, slot);
	const to = emitCellAddress(s, destination, 0);
	const from = emitCellAddress(s, source, 0);
	let done: number = 0;
	while (done < size) {
		const offset = at + done;
		const kind = alignedChunkAt(offset, size - done);
		const taken = emitChunkLoad(s, from, offset, kind);
		if (exchange) emitChunkStore(s, from, offset, kind, emitChunkLoad(s, to, offset, kind));
		emitChunkStore(s, to, offset, kind, taken);
		done += inlineChunkWidth(kind);
	}
}

function alignedChunkAt(offset: number, left: number): MemKind {
	if (left >= 8 && offset % 8 == 0) return MemKind.I64;
	if (left >= 4 && offset % 4 == 0) return MemKind.U32;
	if (left >= 2 && offset % 2 == 0) return MemKind.U16;
	if (left >= 1) return MemKind.U8;
	throw new Error(`internal: no chunk of ${left} bytes fits offset ${offset} of an inline field`);
}

// Assignment of a value into a location that already holds one writes into that
// location's object, so every pointer to the location keeps seeing it (NIM-REF CG-40).
export function emitValueAssign(s: RaiserCompState, destination: int32, source: int32, valueType: Type | null): int32 {
	const t = valueShape(valueType);
	if (t == null) return source;
	if (!needsValueAssign(s, t)) return source;
	const result = allocRef(s);
	const toEnd: int32[] = [];
	const sourceNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, sourceNil, source, RaiserValueKind.Nil as number));
	const sourceHeld = emitBranchIfFalsy(s, sourceNil);
	emitInst(s, raiserABC(RaiserOpcode.Move, result, source, 0));
	toEnd.push(emitJumpPlaceholder(s));
	patchJumpTo(s, sourceHeld, codeLen(s));
	const destinationNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, destinationNil, destination, RaiserValueKind.Nil as number));
	const destinationHeld = emitBranchIfFalsy(s, destinationNil);
	emitInst(s, raiserABC(RaiserOpcode.Move, result, source, 0));
	toEnd.push(emitJumpPlaceholder(s));
	patchJumpTo(s, destinationHeld, codeLen(s));
	if (t.kind == TypeKind.Struct) {
		for (let i = 0; i < t.typeNames.length; i += 1) {
			if (isInlineSlot(s, t, i)) {
				emitInlineBytes(s, destination, source, t, i, false);
				continue;
			}
			const name = addConst(s, t.typeNames[i]);
			const fieldType = i < t.typeChildren.length ? t.typeChildren[i] : null;
			const held = allocFor(s, fieldType);
			emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, held, destination, name));
			const next = allocFor(s, fieldType);
			emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, next, source, name));
			const assigned = emitValueAssign(s, held, next, fieldType);
			emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, destination, name, assigned));
		}
	} else if (blockElementStride(s, t.typeReturn) > 0) {
		emitInst(s, raiserABC(RaiserOpcode.ArrayCopyBlocks, destination, source, 0));
	} else {
		const nextLen = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.ArrayLen, nextLen, source, 0));
		emitInst(s, raiserABC(RaiserOpcode.ArraySetLen, destination, nextLen, 0));
		const at = allocWord(s);
		emitLoadConst(s, at, raiserInt(0));
		const one = allocWord(s);
		emitLoadConst(s, one, raiserInt(1));
		const loopStart = codeLen(s);
		emitInst(s, raiserABC(RaiserOpcode.BltI64, at, nextLen, 1));
		const toDone = emitJumpPlaceholder(s);
		const held = allocDyn(s);
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, held, destination, at));
		const next = allocFor(s, t.typeReturn);
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, next, source, at));
		emitInst(s, raiserABC(RaiserOpcode.StoreIndex, destination, at, emitValueAssign(s, held, next, t.typeReturn)));
		emitInst(s, raiserABC(RaiserOpcode.AddI64, at, at, one));
		emitInst(s, raiserAx(RaiserOpcode.Jump, loopStart - codeLen(s) - 1));
		patchJumpTo(s, toDone, codeLen(s));
	}
	emitInst(s, raiserABC(RaiserOpcode.Move, result, destination, 0));
	for (const jump of toEnd) patchJumpTo(s, jump, codeLen(s));
	return result;
}

export function isInPlaceCell(s: RaiserCompState, valueType: Type | null): boolean {
	const t = valueShape(valueType);
	return t != null && t.kind == TypeKind.Struct && needsValueAssign(s, t);
}

export function aggregateAssignPlan(s: RaiserCompState, valueType: Type | null): int32 {
	const t = valueShape(valueType);
	if (t == null) return -1;
	if (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray) return copyPlan(s, t);
	if (t.kind == TypeKind.Union && isUnionCell(t) && userHookOf(s.funcMap.instantiation, t, AttachedOp.AttachedDestructor) == null) return copyPlan(s, t);
	return -1;
}

export function emitAggregateAssign(s: RaiserCompState, destination: int32, source: int32, valueType: Type | null, sourceIsFresh: boolean): int32 {
	const plan = aggregateAssignPlan(s, valueType);
	if (plan < 0 && !isInPlaceCell(s, valueType)) return -1;
	const incoming = sourceIsFresh ? source : emitValueCopy(s, source, valueType);
	if (plan < 0) {
		emitCellSwap(s, destination, incoming, valueType);
		emitInst(s, raiserABC(RaiserOpcode.RcDec, incoming, 0, 0));
		return destination;
	}
	emitInst(s, raiserABC(RaiserOpcode.AssignInPlace, destination, incoming, plan));
	return destination;
}

export function isNilBranch(s: RaiserCompState, reg: int32): int32 {
	const isNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, isNil, reg, RaiserValueKind.Nil as number));
	return emitBranchIfFalsy(s, isNil);
}

export function emitCellSwap(s: RaiserCompState, destination: int32, source: int32, valueType: Type | null): void {
	const t = valueShape(valueType);
	if (t == null || t.kind != TypeKind.Struct) throw new Error("internal: Raiser exchanges the cells of a struct only");
	for (let i = 0; i < t.typeNames.length; i += 1) {
		if (isInlineSlot(s, t, i)) {
			emitInlineBytes(s, destination, source, t, i, true);
			continue;
		}
		const fieldType = i < t.typeChildren.length ? t.typeChildren[i] : null;
		const name = addConst(s, t.typeNames[i]);
		const held = allocFor(s, fieldType);
		emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, held, destination, name));
		const next = allocFor(s, fieldType);
		emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, next, source, name));
		const toNext: int32[] = [];
		const toExchange: int32[] = [];
		if (isInPlaceCell(s, fieldType)) {
			const heldPresent = isNilBranch(s, held);
			toExchange.push(emitJumpPlaceholder(s));
			patchJumpTo(s, heldPresent, codeLen(s));
			const nextPresent = isNilBranch(s, next);
			toExchange.push(emitJumpPlaceholder(s));
			patchJumpTo(s, nextPresent, codeLen(s));
			emitCellSwap(s, held, next, fieldType);
			toNext.push(emitJumpPlaceholder(s));
		}
		for (const jump of toExchange) patchJumpTo(s, jump, codeLen(s));
		emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, destination, name, next));
		emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, source, name, held));
		for (const jump of toNext) patchJumpTo(s, jump, codeLen(s));
	}
}

function zeroShape(t: Type | null): Type | null {
	if (t == null) return null;
	if (t.kind == TypeKind.Alias || t.kind == TypeKind.GenericInstance) return zeroShape(t.typeReturn);
	const repr = peelToRepr(t);
	if (repr == null || repr == t) return t;
	return zeroShape(repr);
}

export function zeroScalar(s: RaiserCompState, t: Type | null): RaiserConst {
	if (t == null) return raiserNil();
	if (isPlainFunctionPointer(t) || addressedPtrTo(s, t) != null && skipModifier(t)!.kind == TypeKind.Ptr) return raiserInt(0);
	return match (literalBase(t).kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64 | TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64 | TypeKind.Enum | TypeKind.Char => raiserInt(0),
		TypeKind.Number | TypeKind.Float32 | TypeKind.Float64 => raiserFloat(0),
		TypeKind.Boolean => raiserBool(false),
		TypeKind.String => "",
		_ => raiserNil(),
	};
}

function isValueStruct(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Struct && !t.typeFlags.has(TypeFlag.IsMaybe);
}

function isArityAdapterEnv(t: Type | null): boolean {
	const env = t != null && t.kind == TypeKind.Ref ? t.typeReturn : t;
	return env != null && env.typeFlags.has(TypeFlag.ArityAdapter);
}

// `laid` is the type `fields` and `kinds` come from, so the cell's placement and slot flags are the ones a slot
// opcode on that type carries; `t` names the value's own type, whose hooks the cell runs.
export function structShapeOperand(s: RaiserCompState, t: Type | null, laid: Type | null, fields: string[], kinds: RaiserRegClass[]): int32 {
	const held = t != null && t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.GenericInstance && !isAwaitable(t.typeReturn) ? t.typeReturn : t;
	const body = held != null && held.kind == TypeKind.GenericInstance && held.typeReturn != null ? held.typeReturn : held;
	const destroyOp = held != null && body != null && (body.kind != TypeKind.Union || userHookOf(s.funcMap.instantiation, held, AttachedOp.AttachedDestructor) != null) ? getOpByKey(held, AttachedOp.AttachedDestructor) : null;
	if (fields.length == 0 && destroyOp == null) return 0;
	const tagged = fields.length == 0 && body != null && body.kind == TypeKind.Union;
	const classType = tagged ? createClassType("", -1, [], [TAG_FIELD, VALUE_FIELD], [RaiserRegClass.Word, RaiserRegClass.Dyn]) : createClassType(isClosureValue(t) ? CLOSURE_LAYOUT : isArityAdapterEnv(t) ? ARITY_ADAPTER_LAYOUT : "", -1, [], fields, kinds);
	if (!tagged) {
		const placement = slotPlacementOf(s, laid, kinds);
		if (placement != null) setClassPlacement(classType, placement, placedMaybeValues(s, laid, placement));
	}
	const cyclic = slotCyclicOf(s, laid);
	for (let i = 0; i < cyclic.length && i < classType.cyclic.length; i += 1) classType.cyclic[i] = cyclic[i];
	const uncounted = slotUncountedOf(laid);
	for (let i = 0; i < uncounted.length && i < classType.uncounted.length; i += 1) classType.uncounted[i] = uncounted[i];
	if (destroyOp != null) classType.destroyFn = resolveRoutine(s, destroyOp);
	classType.dropRunsHook = destroyOp != null && held != null && dropRunsUserHook(s.funcMap.instantiation, held, []);
	s.classTypes.push(classType);
	return s.classTypes.length;
}

function emitZeroOf(s: RaiserCompState, valueType: Type | null, open: Type[]): int32 {
	const t = isAwaitable(valueType) ? null : zeroShape(valueType);
	if (t != null && (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray)) {
		const array = allocRef(s);
		emitInst(s, newArrayInst(s, array, 0, t.typeReturn));
		if (t.kind == TypeKind.SizedArray) {
			const count = allocWord(s);
			emitLoadConst(s, count, raiserInt(t.typeValue as int64));
			emitZeroElements(s, array, count, t.typeReturn, open);
		}
		return array;
	}
	if (t != null && t.kind == TypeKind.Tuple) {
		const tuple = allocRef(s);
		emitInst(s, newArrayInst(s, tuple, 0, getElementType(t), true));
		for (const member of t.typeChildren) {
			emitInst(s, raiserABC(RaiserOpcode.ArrayPush, tuple, emitZeroOf(s, member, open), 0));
		}
		return tuple;
	}
	if (t != null && isValueStruct(t)) {
		for (const outer of open) {
			if (outer == t) {
				const message = `struct '${t.typeName}' holds itself by value, so it has no zero value`;
				queueRaiserCompileError(s.funcMap, message, 0, 0);
				return emitTrapNil(s, message);
			}
		}
		const object = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.NewObject, object, structShapeOperand(s, valueType, t, t.typeNames, slotClassesOf(s, t)), 0));
		open.push(t);
		for (let i = 0; i < t.typeNames.length; i += 1) {
			if (isInlineSlot(s, t, i)) continue;
			const field = emitZeroOf(s, i < t.typeChildren.length ? t.typeChildren[i] : null, open);
			emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, object, addConst(s, t.typeNames[i]), field));
		}
		open.pop();
		return object;
	}
	const zero = zeroScalar(s, t);
	const scalar = allocReg(s, classOfConstant(zero));
	emitLoadConst(s, scalar, zero);
	return scalar;
}

function emitZeroElements(s: RaiserCompState, array: int32, count: int32, elementType: Type | null, open: Type[]): void {
	if (blockElementStride(s, elementType) > 0) {
		emitInst(s, raiserABC(RaiserOpcode.ArraySetLen, array, count, 0));
		return;
	}
	const at = allocWord(s);
	emitLoadConst(s, at, raiserInt(0));
	const one = allocWord(s);
	emitLoadConst(s, one, raiserInt(1));
	const loopStart = codeLen(s);
	emitInst(s, raiserABC(RaiserOpcode.BltI64, at, count, 1));
	const toDone = emitJumpPlaceholder(s);
	const element = emitZeroOf(s, elementType, open);
	emitInst(s, raiserABC(RaiserOpcode.ArrayPush, array, element, 0));
	emitInst(s, raiserABC(RaiserOpcode.AddI64, at, at, one));
	emitInst(s, raiserAx(RaiserOpcode.Jump, loopStart - codeLen(s) - 1));
	patchJumpTo(s, toDone, codeLen(s));
}

export function nullIsZeroValue(valueType: Type | null): boolean {
	const t = valueType != null ? zeroShape(unwrapRef(valueType)) : null;
	return t != null && (t.kind == TypeKind.Tuple || t.kind == TypeKind.SizedArray || isValueStruct(t));
}

export function zeroIsNil(s: RaiserCompState, valueType: Type | null): boolean {
	const t = isAwaitable(valueType) ? null : zeroShape(valueType);
	if (t != null && (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray || t.kind == TypeKind.Tuple || isValueStruct(t))) return false;
	return constKindOf(zeroScalar(s, t)) == RaiserValueKind.Nil;
}

export function emitZeroValue(s: RaiserCompState, valueType: Type | null): int32 {
	return emitZeroOf(s, valueType, []);
}

export function emitTrapValue(s: RaiserCompState, message: string, valueType: Type | null): int32 {
	emitTrap(s, message);
	return emitZeroValue(s, valueType);
}

export function emitZeroNilElements(s: RaiserCompState, array: int32, arrayType: Type | null): void {
	const t = zeroArrayType(arrayType);
	if (t == null || !(nullIsZeroValue(t.typeReturn) || zeroArrayType(t.typeReturn) != null)) return;
	if (blockElementStride(s, t.typeReturn) > 0) return;
	const count = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.ArrayLen, count, array, 0));
	const at = allocWord(s);
	emitLoadConst(s, at, raiserInt(0));
	const one = allocWord(s);
	emitLoadConst(s, one, raiserInt(1));
	const loopStart = codeLen(s);
	emitInst(s, raiserABC(RaiserOpcode.BltI64, at, count, 1));
	const toDone = emitJumpPlaceholder(s);
	const held = allocDyn(s);
	emitInst(s, raiserABC(RaiserOpcode.LoadIndex, held, array, at));
	const present = isNilBranch(s, held);
	emitInst(s, raiserABC(RaiserOpcode.StoreIndex, array, at, emitZeroValue(s, t.typeReturn)));
	patchJumpTo(s, present, codeLen(s));
	emitInst(s, raiserABC(RaiserOpcode.AddI64, at, at, one));
	emitInst(s, raiserAx(RaiserOpcode.Jump, loopStart - codeLen(s) - 1));
	patchJumpTo(s, toDone, codeLen(s));
}

export function emitZeroFill(s: RaiserCompState, array: int32, count: int32, elementType: Type | null): void {
	emitZeroElements(s, array, count, elementType, []);
}

export function zeroArrayType(t: Type | null): Type | null {
	const shape = t != null ? zeroShape(unwrapRef(t)) : null;
	return shape != null && shape.kind == TypeKind.Array ? shape : null;
}

export function emitOmittedFieldZeros(s: RaiserCompState, object: int32, literalType: Type | null, keys: string[]): void {
	const t = literalType != null ? zeroShape(unwrapRef(literalType)) : null;
	if (t == null || !isValueStruct(t) || keys.includes("...")) return;
	for (let i = 0; i < t.typeNames.length; i += 1) {
		const name = t.typeNames[i];
		if (keys.includes(name) || isInlineSlot(s, t, i)) continue;
		const field = emitZeroValue(s, i < t.typeChildren.length ? t.typeChildren[i] : null);
		emitInst(s, fieldInst(s, t, name, RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, object, addConst(s, name), field));
	}
}

const MAX_TYPE_DEPTH = 32;

// NIM-REF CG-53
export function borrowHoldsReference(t: Type | null): boolean {
	const b = skipModifier(t);
	return b != null && b.kind == TypeKind.Borrow && isCountedRef(b.typeReturn);
}

export function placedUnionArm(s: RaiserCompState, t: Type | null, keys: string[], valueTypes: Type[]): Type | null {
	const shape = peelToStructOrUnion(valueCopyRepr(skipModifier(t)));
	if (shape == null || shape.kind != TypeKind.Union || !raiserStructSlotUnion(shape)) return null;
	const at = findUnionVariant(shape, keys, valueTypes);
	const arm = at >= 0 ? shape.typeChildren[at] : null;
	return arm != null && arm.kind == TypeKind.Struct && (userHookOf(s.funcMap.instantiation, arm, AttachedOp.AttachedDestructor) != null || addressedStructOf(s, arm) != null) ? arm : null;
}

function isStructSlotUnion(t: Readonly<Type>): boolean {
	if (!isSlotUnion(t)) return false;
	let structs = 0;
	for (const child of t.typeChildren) {
		if (raiserStructArm(child)) structs += 1;
		else if (child.kind != TypeKind.Function) return false;
	}
	return structs > 0;
}

export function dropRunsUserHook(st: InstantiationState, type: Type | null, open: Type[]): boolean {
	const t = skipModifier(type);
	if (t == null || open.includes(t)) return false;
	if (userHookOf(st, t, AttachedOp.AttachedDestructor) != null) return true;
	open.push(t);
	const own = t.kind == TypeKind.Ref && t.typeReturn != null ? skipModifier(t.typeReturn) : t;
	if (own == null) return false;
	if (own.kind == TypeKind.SizedArray) return dropRunsUserHook(st, own.typeReturn, open);
	if (own != t && open.includes(own)) return false;
	if (!isStructType(own) && own.kind != TypeKind.Tuple && !(own.kind == TypeKind.Union && isUnionCell(own))) return false;
	open.push(own);
	for (const child of own.typeChildren) {
		const field = skipModifier(child);
		if (field != null && (isStructType(field) || field.kind == TypeKind.Tuple || field.kind == TypeKind.SizedArray || field.kind == TypeKind.Union && isUnionCell(field)) && dropRunsUserHook(st, field, open)) return true;
	}
	return false;
}

export function isUnionCell(t: Type): boolean {
	const body = t.kind == TypeKind.GenericInstance && t.typeReturn != null ? t.typeReturn : t;
	return body.kind == TypeKind.Union && (body.typeFlags.has(TypeFlag.ValueUnion) || isStructSlotUnion(body));
}

// A struct of scalars, or of scalars and flat strings, laid at the C offsets in its cell and in its frame block alike (a
// string part is its handle word). A `ref`, `out` or borrowed parameter or local, a by-address `this` and a lent-first
// parameter of it holds the address of its memory in a Word register, a frame block's own slot or the memory of its cell,
// and its parts are read and written at that address plus the part's byte offset. The answer comes from the type alone,
// so a caller and a callee in any chunk agree on it.
export function addressedStructOf(s: RaiserCompState, t: Type | null): Type | null {
	return scalarAddressedOf(s, t) ?? countedStructOf(s, t);
}

function scalarAddressedOf(s: RaiserCompState, t: Type | null): Type | null {
	const body = scalarTreeOf(s, t);
	if (body == null) return null;
	const kinds = slotKindsOf(s, body);
	if (kinds.length != body.typeNames.length) return null;
	const inline = slotInlineOf(s, body);
	for (let i = 0; i < body.typeChildren.length; i += 1) if (memKindOf(body.typeChildren[i]) == MemKind.Block && !(i < inline.length && inline[i])) return null;
	const placement = slotPlacementOf(s, body, kinds);
	if (placement == null || placement.size > MAX_PLACE_OFFSET) return null;
	for (const present of placement.maybePresent) if (present != NOT_MAYBE) return null;
	return body;
}

export function countedStructOf(s: RaiserCompState, t: Type | null): Type | null {
	const bare = skipModifier(t);
	if (bare == null || !raiserCountedBlockEligible(s.funcMap.instantiation, bare)) return null;
	let body: Type = bare;
	while ((body.kind == TypeKind.Alias || body.kind == TypeKind.Distinct || body.kind == TypeKind.GenericInstance) && body.typeReturn != null) body = body.typeReturn;
	if (body.kind != TypeKind.Struct || body.typeNames.length != body.typeChildren.length || (body.sym != null && hasFlag(body.sym, SymbolFlag.ClosureEnv)) || keepsOmittedField(body)) return null;
	const placement = slotPlacementOf(s, body, slotKindsOf(s, body));
	if (placement == null || placement.size > MAX_PLACE_OFFSET) return null;
	for (const present of placement.maybePresent) if (present != NOT_MAYBE) return null;
	return body;
}

function inlineStructOf(s: RaiserCompState, t: Type | null, slot: int32): Type | null {
	return addressedStructOf(s, t) ?? (slot < TYPED_SLOTS ? countedStructOf(s, t) : null);
}

// A match arm whose C struct omits a one-value field keeps that field in its cell (structPlacementFits), so a part sits at another offset in the cell than at
// the C offset an address reaches it at: such an arm is held as a cell and reached by slot, never by address.
function keepsOmittedField(body: Type): boolean {
	if (!body.typeFlags.has(TypeFlag.DuVariant)) return false;
	for (const field of body.typeChildren) if (storesNothing(body, field)) return true;
	return false;
}

function scalarTreeOf(s: RaiserCompState, t: Type | null): Type | null {
	const bare = skipModifier(t);
	if (bare == null || !raiserPackedEligible(s.funcMap.instantiation, bare)) return null;
	let body: Type = bare;
	while ((body.kind == TypeKind.Alias || body.kind == TypeKind.Distinct || body.kind == TypeKind.GenericInstance) && body.typeReturn != null) body = body.typeReturn;
	if (body.kind != TypeKind.Struct || !isStructType(body) || isMaybeType(body) || body.typeNames.length == 0 || body.typeNames.length != body.typeChildren.length) return null;
	if (body.sym != null && hasFlag(body.sym, SymbolFlag.ClosureEnv) || keepsOmittedField(body)) return null;
	for (const field of body.typeChildren) {
		if (memKindOf(field) == MemKind.Block) {
			if (scalarTreeOf(s, field) == null) return null;
		} else if (!isScalarClass(regClassOf(s, field))) return null;
	}
	return body;
}

function hasStructPart(body: Type): boolean {
	for (const field of body.typeChildren) if (memKindOf(field) == MemKind.Block) return true;
	return false;
}

function addressPointee(t: Type | null): Type | null {
	let u = t;
	while (u != null && (u.kind == TypeKind.Sink || u.kind == TypeKind.Lent || u.kind == TypeKind.Cursor || u.kind == TypeKind.Alias) && u.typeReturn != null) u = u.typeReturn;
	return u != null && (u.kind == TypeKind.Var || u.kind == TypeKind.Borrow) ? u.typeReturn : null;
}

// The struct a by-address type points at, null for every other type.
export function addressedRefTo(s: RaiserCompState, t: Type | null): Type | null {
	const pointee = addressPointee(t);
	return pointee != null ? addressedStructOf(s, pointee) : null;
}

// The struct a `Ptr` points at when it is one `addressedStructOf` takes, null for every other type. A nullable pointer
// answers for its pointer arm, whose register is a Dyn that holds the address or nil.
export function addressedPtrTo(s: RaiserCompState, t: Type | null): Type | null {
	let bare = skipModifier(t);
	if (bare == null) return null;
	const nonNull = nonNullMemberOfNullable(bare);
	if (nonNull != null) bare = skipModifier(nonNull);
	return bare != null && bare.kind == TypeKind.Ptr ? addressedStructOf(s, bare.typeReturn) : null;
}

export function heldByLocation(s: RaiserCompState, pointee: Type | null): boolean {
	const t = skipModifier(pointee);
	if (t == null) return false;
	if (isMaybeType(t)) return true;
	if (t.kind == TypeKind.GenericInstance) {
		const body = peelToStructOrUnion(t);
		if (body != null && body.kind == TypeKind.Struct) return false;
	}
	if (isUnionCell(t) || t.kind == TypeKind.SizedArray) return false;
	return !needsValueAssign(s, t);
}

export function joinClass(a: RaiserRegClass, b: RaiserRegClass): RaiserRegClass {
	return a == b ? a : RaiserRegClass.Dyn;
}

export function regClassOf(s: RaiserCompState, t: Type | null): RaiserRegClass {
	return classOfType(s, t, 0);
}

// The register class of each field of a struct shape, in the order of its names: the class its slot holds.
// A field laid inline holds its struct in the cell, so its slot is a Word slot.
export function slotClassesOf(s: RaiserCompState, shape: Type): RaiserRegClass[] {
	const kinds = handleSlotClasses(s, shape);
	const inline = slotInlineOf(s, shape);
	for (let i = 0; i < inline.length; i += 1) if (inline[i]) kinds[i] = RaiserRegClass.Word;
	return kinds;
}

function handleSlotClasses(s: RaiserCompState, shape: Type): RaiserRegClass[] {
	const kinds: RaiserRegClass[] = [];
	for (let i = 0; i < shape.typeNames.length; i += 1) kinds.push(i < shape.typeChildren.length ? regClassOf(s, shape.typeChildren[i]) : RaiserRegClass.Dyn);
	return kinds;
}

function isClassShape(shape: Type): boolean {
	return shape.sym != null && shape.sym.symbolKind == SymbolKind.Class && !hasFlag(shape.sym, SymbolFlag.ClosureEnv);
}

function cellClassOf(shape: Type): Type | null {
	if (isClassShape(shape)) return shape;
	const instance = shape.sym == null ? shape.typeInst : null;
	return instance != null && runtimeClassSym(instance) != null ? instance : null;
}

function cellParentOf(t: Type | null, shape: Type): Type | null {
	const cls = cellClassOf(shape);
	return cls != null ? classParentOf(cls) : classParentOf(t) ?? classParentOf(shape);
}

// Per field of the class `t`: whether its struct of scalars, or of scalars and strings, sits in the class cell itself. A subclass keeps its base's
// choice for the fields it inherits and lays its own as handles. The fields are laid inline together or not at all: when the
// class cannot be placed at the C offsets with them inline, every field keeps a handle word.
export function slotInlineOf(s: RaiserCompState, t: Type | null): boolean[] {
	const shape = peelToStructOrUnion(t);
	if (shape == null || shape.kind != TypeKind.Struct || isMaybeType(shape)) return [];
	const cached = s.layouts.inlineMasks.get(shape);
	if (cached != null) return cached;
	const none: boolean[] = [];
	for (let i = 0; i < shape.typeNames.length; i += 1) none.push(false);
	s.layouts.inlineMasks.set(shape, none);
	const mask = classInlineMask(s, shape, none);
	s.layouts.inlineMasks.set(shape, mask);
	return mask;
}

function classInlineMask(s: RaiserCompState, shape: Type, none: boolean[]): boolean[] {
	const cls = cellClassOf(shape);
	if (cls == null) return structCellInlineMask(s, shape, none);
	const parent = classParentOf(cls);
	const mask = none.slice();
	if (parent != null) {
		const inherited = slotInlineOf(s, parent);
		for (let i = 0; i < inherited.length && i < mask.length; i += 1) mask[i] = inherited[i];
		return mask;
	}
	let any = false;
	for (let i = 0; i < mask.length && i < shape.typeChildren.length; i += 1) {
		mask[i] = inlineStructOf(s, shape.typeChildren[i], i) != null;
		if (mask[i]) any = true;
	}
	if (!any) return none;
	const kinds = handleSlotClasses(s, shape);
	for (let i = 0; i < mask.length; i += 1) if (mask[i]) kinds[i] = RaiserRegClass.Word;
	return structPlacementFits(s.layouts, shape, kinds, maybeValueClassesOf(s, shape), mask) ? mask : none;
}

function structCellInlineMask(s: RaiserCompState, shape: Type, none: boolean[]): boolean[] {
	if (shape.typeFlags.has(TypeFlag.DuVariant) || shape.sym == null || shape.sym.symbolKind != SymbolKind.Struct || scalarTreeOf(s, shape) == null || !hasStructPart(shape)) return none;
	const mask = none.slice();
	for (let i = 0; i < mask.length && i < shape.typeChildren.length; i += 1) mask[i] = memKindOf(shape.typeChildren[i]) == MemKind.Block;
	const kinds = handleSlotClasses(s, shape);
	for (let i = 0; i < mask.length; i += 1) if (mask[i]) kinds[i] = RaiserRegClass.Word;
	return structPlacementFits(s.layouts, shape, kinds, maybeValueClassesOf(s, shape), mask) ? mask : none;
}

export function inlineSlotOffset(s: RaiserCompState, t: Type | null, name: string): number {
	if (t == null) return -1;
	const slot = layoutOf(s, t).indexOf(name);
	if (!isInlineSlot(s, t, slot)) return -1;
	const placement = slotPlacementOf(s, t, slotKindsOf(s, t));
	if (placement == null || placement.extents[slot] == 0 || placement.offsets[slot] > MAX_PLACE_OFFSET) throw new Error(`internal: field '${name}' of ${typeDisplayName(t)} is marked inline without an extent in a placement that fits an address opcode`);
	return placement.offsets[slot];
}

export function isInlineSlot(s: RaiserCompState, t: Type | null, slot: number): boolean {
	const mask = slotInlineOf(s, t);
	return slot >= 0 && slot < mask.length && mask[slot];
}

function isClosureValue(t: Type | null): boolean {
	const bare = skipModifier(t);
	return bare != null && bare.kind == TypeKind.Function && !isPlainFunctionPointer(bare);
}

// Every object of a struct, interface or class type holds its fields in the order
// of `typeNames`, which puts a parent's fields first; a structural match is a prefix
// of it. A function value is a closure pair. NewObject lays that order out, so the
// type fixes each field's slot.
export function layoutOf(s: RaiserCompState, t: Type | null): string[] {
	if (isMetaWireSym(classSymOfType(skipModifier(t)), s.funcMap.stdPath)) return [];
	if (isClosureValue(t)) return closurePairFields();
	const shape = peelToStructOrUnion(t);
	return shape != null && shape.kind == TypeKind.Struct && !isMaybeType(shape) ? shape.typeNames : [];
}

// Per slot of layoutOf(t): a cursor field borrows its referent.
export function slotUncountedOf(t: Type | null): boolean[] {
	const shape = peelToStructOrUnion(t);
	const flags: boolean[] = [];
	if (shape == null || shape.kind != TypeKind.Struct || isMaybeType(shape)) return flags;
	for (let i = 0; i < shape.typeNames.length; i += 1) flags.push(i < shape.typeChildren.length && (isUncountedElement(shape.typeChildren[i]) || isViewSlot(shape.typeChildren[i]) || isUnownedSlot(shape.typeChildren[i])));
	return flags;
}

function isViewSlot(t: Type | null): boolean {
	if (t == null) return false;
	const bare = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	return bare != null && bare.kind == TypeKind.Span;
}

export function isCyclicType(s: RaiserCompState, t: Type | null): boolean {
	return canFormAcycle(t, s.funcMap.cycles);
}

export function slotCyclicOf(s: RaiserCompState, t: Type | null): boolean[] {
	const shape = peelToStructOrUnion(t);
	const flags: boolean[] = [];
	if (shape == null || shape.kind != TypeKind.Struct || isMaybeType(shape)) return flags;
	for (let i = 0; i < shape.typeNames.length; i += 1) flags.push(i < shape.typeChildren.length && isCyclicType(s, shape.typeChildren[i]) && !isUnownedSlot(shape.typeChildren[i]));
	return flags;
}

// The register class each slot of layoutOf(t) holds.
export function slotKindsOf(s: RaiserCompState, t: Type | null): RaiserRegClass[] {
	if (isMetaWireSym(classSymOfType(skipModifier(t)), s.funcMap.stdPath)) return [];
	if (isClosureValue(t)) return closurePairKinds();
	const shape = peelToStructOrUnion(t);
	return shape != null && shape.kind == TypeKind.Struct && !isMaybeType(shape) ? slotClassesOf(s, shape) : [];
}

// Per slot of layoutOf(t): where the C backend puts the field, null when the class keeps 8 byte slots.
export function slotPlacementOf(s: RaiserCompState, t: Type | null, kinds: RaiserRegClass[]): VmPlacement | null {
	const shape = peelToStructOrUnion(t);
	if (isClosureValue(t) || shape == null || shape.kind != TypeKind.Struct || isMaybeType(shape)) return null;
	const parent = cellParentOf(t, shape);
	const maybeValues = maybeValueClassesOf(s, shape);
	const inline = slotInlineOf(s, t);
	if (parent == null) return vmStructPlacement(s.layouts, shape, kinds, maybeValues, null, inline);
	const base = slotPlacementOf(s, parent, slotKindsOf(s, parent));
	return base == null ? null : vmStructPlacement(s.layouts, shape, kinds, maybeValues, base, inline);
}

function maybeValueClassesOf(s: RaiserCompState, shape: Type): RaiserRegClass[] {
	const classes: RaiserRegClass[] = [];
	for (let i = 0; i < shape.typeNames.length; i += 1) {
		const bare = i < shape.typeChildren.length ? skipModifier(shape.typeChildren[i]) : null;
		const child = bare != null ? peelTransparentInstance(bare) : null;
		const value = child != null && isMaybeType(child) && child.typeReturn != null ? regClassOf(s, child.typeReturn) : RaiserRegClass.Dyn;
		classes.push(isScalarClass(value) ? value : RaiserRegClass.Dyn);
	}
	return classes;
}

// Per slot of a placed class: the class of the value a Maybe field holds in place, Dyn for every other field.
export function placedMaybeValues(s: RaiserCompState, t: Type | null, placement: VmPlacement): RaiserRegClass[] {
	const declared = maybeValueClassesOf(s, peelToStructOrUnion(t)!);
	const classes: RaiserRegClass[] = [];
	for (let i = 0; i < placement.maybePresent.length; i += 1) classes.push(placement.maybePresent[i] != NOT_MAYBE ? declared[i] : RaiserRegClass.Dyn);
	return classes;
}

// The placement a slot opcode on slot `slot` of `t` carries: the offset and width its cell holds the field at, 0 when
// the offset does not fit the instruction.
export function slotPlaceOf(s: RaiserCompState, t: Type | null, slot: number): number {
	const placement = slotPlacementOf(s, t, slotKindsOf(s, t));
	if (placement != null && placement.extents[slot] != 0) return 0;
	const offset = placement != null ? placement.offsets[slot] : slot * 8;
	if (offset > MAX_PLACE_OFFSET) return 0;
	return slotPlace(offset as int32, placement != null ? placement.mems[slot] : MemKind.I64);
}

// A slot opcode moves the slot's word as it is, so a field goes by slot only when the value's
// register is of the class its slot holds; any other register converts by name.
export function fieldInst(s: RaiserCompState, t: Type | null, name: string, byName: RaiserOpcode, bySlot: RaiserOpcode, a: number, b: number, c: number): RaiserInstruction {
	const owner = (bySlot == RaiserOpcode.LoadSlot ? b : a) as int32;
	if (classOfReg(s, owner) == RaiserRegClass.Word) return addressedFieldInst(s, t, name, bySlot == RaiserOpcode.LoadSlot, a, b, c);
	const laid = bySlot == RaiserOpcode.LoadSlot ? memberLayingAlike(s, t, name) : t;
	const slot = layoutOf(s, laid).indexOf(name);
	if (isInlineSlot(s, laid, slot)) throw new Error(`internal: field '${name}' of ${t == null ? "an untyped owner" : typeDisplayName(t)} is laid inline in its cell and is reached by its address, not by ${bySlot == RaiserOpcode.LoadSlot ? "a load" : "a store"} of its slot`);
	if (slot < 0 || slot > MAX_SLOT) return raiserABC(byName, a, b, c);
	const value = bySlot == RaiserOpcode.LoadSlot ? a : c;
	if (classOfReg(s, value as int32) != slotKindsOf(s, laid)[slot]) return raiserABC(byName, a, b, c);
	const place = slotPlaceOf(s, laid, slot);
	return place == 0 ? raiserABC(byName, a, b, c) : slotInst(bySlot, a, b, c, slot, place);
}

// A field of a struct whose address sits in a Word register: a typed load or store at the part's byte offset.
function addressedFieldInst(s: RaiserCompState, t: Type | null, name: string, load: boolean, a: number, b: number, c: number): RaiserInstruction {
	const pointee = addressPointee(skipPointerAlias(t));
	const body = addressedStructOf(s, pointee != null ? pointee : t);
	if (body == null) throw new Error(`internal: field '${name}' is read through a Word register, which holds an address only for a struct of scalars and strings, but its owner is ${t == null ? "untyped" : typeDisplayName(t)}`);
	const slot = body.typeNames.indexOf(name);
	if (slot < 0) throw new Error(`internal: struct ${typeDisplayName(body)} has no field '${name}' to reach through its address`);
	const part = body.typeChildren[slot];
	const mem = part.kind == TypeKind.String ? MemKind.Ptr : memKindOf(part);
	if (mem == MemKind.Block) throw new Error(`internal: field '${name}' of ${typeDisplayName(body)} is a struct held in place, which is reached by its address and not by a typed load or store`);
	const at = offsetOfField(s.layouts.target, body, name);
	if (at < 0 || at > MAX_PLACE_OFFSET) throw new Error(`internal: field '${name}' of ${typeDisplayName(body)} lies past the offsets an address opcode carries`);
	const op = load ? RaiserOpcode.LoadAt : RaiserOpcode.StoreAt;
	const inst = load ? raiserABC(op, a, b, at) : raiserABC(op, a, at, c);
	inst.slot = mem as int32;
	return inst;
}

function skipPointerAlias(t: Type | null): Type | null {
	let u = t;
	while (u != null && u.kind == TypeKind.Alias && u.typeReturn != null) u = u.typeReturn;
	return u;
}

function memberLayingAlike(s: RaiserCompState, t: Type | null, name: string): Type | null {
	const shape = peelToStructOrUnion(t);
	if (shape == null || shape.kind != TypeKind.Union || isMaybeType(shape) || unwrapRefNullUnion(shape) != null || storesUnionTag(shape)) return t;
	let first: Type | null = null;
	let slot: number = -1;
	let cls = RaiserRegClass.Dyn;
	let firstPlace: number = 0;
	for (const m of shape.typeChildren) {
		const at = layoutOf(s, m).indexOf(name);
		if (at < 0) return null;
		const k = slotKindsOf(s, m)[at];
		const place = slotPlaceOf(s, m, at);
		if (first == null) {
			first = m;
			slot = at;
			cls = k;
			firstPlace = place;
		} else if (at != slot || k != cls || place != firstPlace) return null;
	}
	return first;
}

// An array holds its elements in the register class of their type, each as wide in memory as the type is.
export function elemWidthOf(cls: RaiserRegClass, t: Type | null): ElemWidth {
	if (t == null || (cls != RaiserRegClass.Word && cls != RaiserRegClass.Float && cls != RaiserRegClass.Bool)) return ElemWidth.Wide;
	const kind = memKindOf(t);
	if (cls == RaiserRegClass.Float) return kind == MemKind.F32 ? ElemWidth.F32 : ElemWidth.Wide;
	if (cls == RaiserRegClass.Bool) return ElemWidth.U8;
	return match (kind) {
		MemKind.I32 => ElemWidth.I32,
		MemKind.I16 => ElemWidth.I16,
		MemKind.I8 => ElemWidth.I8,
		MemKind.U32 => ElemWidth.U32,
		MemKind.U16 => ElemWidth.U16,
		MemKind.U8 => ElemWidth.U8,
		_ => ElemWidth.Wide,
	};
}

// The bytes one element takes in an array that holds its structs in its own memory (a block array), 0 for any
// other element: a struct of scalars and flat strings at its C layout, whose address is the array's memory plus the index times this.
export function blockElementStride(s: RaiserCompState, t: Type | null): number {
	if (t == null || (t.kind != TypeKind.Struct && t.kind != TypeKind.Alias && t.kind != TypeKind.Distinct && t.kind != TypeKind.GenericInstance)) return 0;
	const body = addressedStructOf(s, t);
	if (body == null) return 0;
	const size = sizeOfType(s.layouts.target, body);
	const align = alignOfType(s.layouts.target, body);
	return size > 0 && size <= 65535 && align >= 1 && align <= 8 && size % align == 0 ? size : 0;
}

// The class type operand (1-based) that lays out the elements of a block array of `elementType`, 0 when no block array holds them.
export function blockElementClassOperand(s: RaiserCompState, elementType: Type | null): number {
	if (blockElementStride(s, elementType) == 0) return 0;
	const body = addressedStructOf(s, elementType)!;
	return structShapeOperand(s, elementType, body, body.typeNames, slotClassesOf(s, body));
}

export function newArrayInst(s: RaiserCompState, dest: number, count: number, elementType: Type | null, tuple: boolean = false): RaiserInstruction {
	const stride = tuple ? 0 : blockElementStride(s, elementType);
	if (stride > 0) {
		if (count != 0) throw new Error("internal: a block array is made empty and its elements opened one by one");
		return raiserABC(RaiserOpcode.NewBlockArray, dest, stride, blockElementClassOperand(s, elementType));
	}
	const cls = regClassOf(s, elementType);
	return slotInst(RaiserOpcode.NewArray, dest, count, 0, arrayClassSlot(cls, isCyclicType(s, elementType), isUncountedElement(elementType), elemWidthOf(cls, elementType), isUnownedSlot(elementType)));
}

export function allocFor(s: RaiserCompState, t: Type | null): int32 {
	return allocReg(s, regClassOf(s, t));
}

function classOfUnion(s: RaiserCompState, t: Type, depth: int32): RaiserRegClass {
	if (t.typeChildren.length == 0) return RaiserRegClass.Dyn;
	const carried = literalUnionBase(t);
	if (carried != null) return classOfType(s, carried, depth + 1);
	let joined = classOfType(s, t.typeChildren[0], depth + 1);
	for (let i = 1; i < t.typeChildren.length; i += 1) joined = joinClass(joined, classOfType(s, t.typeChildren[i], depth + 1));
	return joined != RaiserRegClass.Ref && joined != RaiserRegClass.Dyn && t.typeChildren.length > 1 ? RaiserRegClass.Dyn : joined;
}

function classOfType(s: RaiserCompState, t: Type | null, depth: int32): RaiserRegClass {
	if (t == null) return RaiserRegClass.Dyn;
	if (depth > MAX_TYPE_DEPTH) throw new Error(`internal: a type nested deeper than ${MAX_TYPE_DEPTH} levels has no register class`);
	if (isPlainFunctionPointer(t)) return RaiserRegClass.Word;
	return match (t.kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64
			| TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64
			| TypeKind.Char | TypeKind.Enum | TypeKind.EnumLiteral => RaiserRegClass.Word,
		TypeKind.Number | TypeKind.Float32 | TypeKind.Float64 => RaiserRegClass.Float,
		TypeKind.Boolean | TypeKind.BooleanLiteral => RaiserRegClass.Bool,
		TypeKind.String | TypeKind.StringLiteral | TypeKind.CString | TypeKind.Null
			| TypeKind.Array | TypeKind.SizedArray | TypeKind.Span | TypeKind.Function | TypeKind.Tuple | TypeKind.Varargs => RaiserRegClass.Ref,
		TypeKind.Struct => {
			if (!t.typeFlags.has(TypeFlag.IsMaybe) || t.typeReturn == null) return RaiserRegClass.Ref;
			const held = classOfType(s, t.typeReturn, depth + 1);
			return held == RaiserRegClass.Ref ? RaiserRegClass.Ref : RaiserRegClass.Dyn;
		},
		TypeKind.Ref | TypeKind.Ptr | TypeKind.Var | TypeKind.Borrow => {
			if (t.kind == TypeKind.Ptr && skipModifier(t.typeReturn) != null && skipModifier(t.typeReturn)!.kind == TypeKind.Void) return RaiserRegClass.Ref;
			if ((t.kind == TypeKind.Var || t.kind == TypeKind.Borrow || t.kind == TypeKind.Ptr) && addressedStructOf(s, t.typeReturn) != null) return RaiserRegClass.Word;
			if (heldByLocation(s, t.typeReturn) && !borrowHoldsReference(t)) return RaiserRegClass.Dyn;
			return classOfType(s, t.typeReturn, depth + 1);
		},
		TypeKind.Sink | TypeKind.Lent | TypeKind.Cursor | TypeKind.Alias | TypeKind.Distinct => classOfType(s, t.typeReturn, depth + 1),
		TypeKind.NumberLiteral => classOfType(s, numberLiteralBase(t), depth + 1),
		TypeKind.GenericInstance => {
			if (isAwaitable(t)) return RaiserRegClass.Dyn;
			const repr = distinctBody(t);
			if (repr != null) return classOfType(s, repr, depth + 1);
			const body = peelToStructOrUnion(t);
			if (body != null) return classOfType(s, body, depth + 1);
			return t.typeReturn != null ? classOfType(s, t.typeReturn, depth + 1) : RaiserRegClass.Ref;
		},
		TypeKind.Union => classOfUnion(s, t, depth),
		TypeKind.Set => classOfType(s, setRepr(t), depth + 1),
		TypeKind.Pending | TypeKind.GenericParam | TypeKind.TypeReference | TypeKind.Result | TypeKind.Error
			| TypeKind.Conditional | TypeKind.Void | TypeKind.Unknown | TypeKind.Never | TypeKind.None | TypeKind.Inferred | TypeKind.BigInt
			| TypeKind.Module | TypeKind.IndexedAccess | TypeKind.KeyOf | TypeKind.Mapped | TypeKind.Intersection => RaiserRegClass.Dyn,
		_ => { throw new Error(`internal: type kind ${t.kind} has no register class`); },
	};
}

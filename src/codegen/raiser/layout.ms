import { Type, TypeKind, TypeFlag } from "../../ast/node";
import {
	TargetInfo, hostTargetInfo, sizeOfType, alignOfType, offsetOfField, storesNothing, enumStorageKind, unwrapRefNullUnion, literalUnionBase,
	createStruct, createPrimitive, isAwaitable, typeDisplayName, typeKey, offsetOfUnionPayload, isPlainFunctionPointer, numberLiteralBase,
} from "../../checker/types";
import { MemKind, VmSlot, VmLayout, VmPlacement, CELL_HEADER_SIZE, NOT_MAYBE, noMaybeFields, noExtents } from "../../raiser/layout";
import { RaiserRegClass, MAX_PLACE_OFFSET } from "../../raiser/bytecode";

export interface VmLayouts {
	target: TargetInfo;
	values: HashMap<string, VmLayout>;
	cells: HashMap<string, VmLayout>;
	placements: HashMap<Type, VmPlacement>;
	inlineMasks: HashMap<Type, boolean[]>;
}

export function createVmLayouts(): VmLayouts {
	return { target: hostTargetInfo(), values: new HashMap<string, VmLayout>(), cells: new HashMap<string, VmLayout>(), placements: new HashMap<Type, VmPlacement>(), inlineMasks: new HashMap<Type, boolean[]>() };
}

function stripped(t: Type): Type {
	let cur = t;
	while (true) {
		if (cur.kind == TypeKind.NumberLiteral) {
			cur = numberLiteralBase(cur);
		} else if ((cur.kind == TypeKind.Distinct || cur.kind == TypeKind.Alias ||
			cur.kind == TypeKind.Sink || cur.kind == TypeKind.Lent ||
			cur.kind == TypeKind.GenericInstance && !isAwaitable(cur)) &&
			cur.typeReturn != null) {
			cur = cur.typeReturn;
		} else return cur;
	}
}

export function memKindOf(t: Type): MemKind {
	const cur = stripped(t);
	if (cur.kind == TypeKind.Union) {
		if (unwrapRefNullUnion(cur) != null) return MemKind.Ptr;
		const carried = literalUnionBase(cur);
		return carried != null ? memKindOf(carried) : MemKind.Block;
	}
	if ((cur.kind == TypeKind.GenericInstance && isAwaitable(cur)) || isPlainFunctionPointer(cur)) return MemKind.Ptr;
	return match (cur.kind == TypeKind.Enum || cur.kind == TypeKind.EnumLiteral ? enumStorageKind(cur) : cur.kind) {
		TypeKind.Boolean | TypeKind.BooleanLiteral | TypeKind.Char | TypeKind.Uint8 => MemKind.U8,
		TypeKind.Int8 => MemKind.I8,
		TypeKind.Int16 => MemKind.I16,
		TypeKind.Uint16 => MemKind.U16,
		TypeKind.Int32 => MemKind.I32,
		TypeKind.Uint32 => MemKind.U32,
		TypeKind.Int64 => MemKind.I64,
		TypeKind.Uint64 => MemKind.U64,
		TypeKind.Float32 => MemKind.F32,
		TypeKind.Number | TypeKind.Float64 => MemKind.F64,
		TypeKind.CString | TypeKind.Ref | TypeKind.Ptr | TypeKind.Borrow | TypeKind.Null | TypeKind.BigInt => MemKind.Ptr,
		_ => MemKind.Block,
	};
}

function fieldSlots(tg: TargetInfo, owner: Type, names: string[], children: readonly Unowned<Type>[]): VmSlot[] {
	const slots: VmSlot[] = [];
	for (let i = 0; i < children.length; i += 1) {
		if (storesNothing(owner, children[i])) continue;
		slots.push({ name: names[i], offset: offsetOfField(tg, owner, names[i]), kind: memKindOf(children[i]) });
	}
	return slots;
}

function tupleSlots(tg: TargetInfo, t: Type): VmSlot[] {
	const names: string[] = [];
	for (let i = 0; i < t.typeChildren.length; i += 1) names.push(`_${i}`);
	return fieldSlots(tg, createStruct("", names, t.typeChildren, true), names, t.typeChildren);
}

function unionSlots(tg: TargetInfo, t: Type): VmSlot[] {
	const tag = t.typeExtra != null && t.typeExtra.kind == TypeKind.Enum ? t.typeExtra : createPrimitive(TypeKind.Int32);
	const slots: VmSlot[] = [{ name: "_tag", offset: 0, kind: memKindOf(tag) }];
	const payload = offsetOfUnionPayload(tg, t);
	for (let i = 0; i < t.typeChildren.length; i += 1) {
		if (t.typeChildren[i].kind == TypeKind.Null) continue;
		slots.push({ name: `v${i}`, offset: payload, kind: memKindOf(t.typeChildren[i]) });
	}
	return slots;
}

function lenPtrSlots(): VmSlot[] {
	return [{ name: "len", offset: 0, kind: MemKind.I64 }, { name: "p", offset: 8, kind: MemKind.Ptr }];
}

function closureSlots(): VmSlot[] {
	return [{ name: "fn", offset: 0, kind: MemKind.Ptr }, { name: "env", offset: 8, kind: MemKind.Ptr }];
}

function slotsOf(tg: TargetInfo, t: Type): VmSlot[] {
	if (t.kind == TypeKind.Struct) return fieldSlots(tg, t, t.typeNames, t.typeChildren);
	if (t.kind == TypeKind.Tuple) return tupleSlots(tg, t);
	if (t.kind == TypeKind.Union) {
		if (unwrapRefNullUnion(t) != null) return [];
		const carried = literalUnionBase(t);
		return carried != null ? slotsOf(tg, stripped(carried)) : unionSlots(tg, t);
	}
	if (t.kind == TypeKind.String || t.kind == TypeKind.StringLiteral || t.kind == TypeKind.Array) return lenPtrSlots();
	if (t.kind == TypeKind.Function && !isPlainFunctionPointer(t)) return closureSlots();
	return [];
}

function buildLayout(tg: TargetInfo, t: Type, header: int32): VmLayout {
	const size = sizeOfType(tg, t);
	const align = alignOfType(tg, t);
	if (size < 0 || align < 1) throw new Error(`internal: no VM layout for type ${typeDisplayName(t)} (kind ${t.kind as number})`);
	return { size, align, kind: memKindOf(t), header, slots: slotsOf(tg, stripped(t)) };
}

export function vmLayoutOf(layouts: VmLayouts, t: Type): VmLayout {
	const key = typeKey(t);
	const cached = layouts.values.get(key);
	if (cached != null) return cached;
	const built = buildLayout(layouts.target, t, 0);
	layouts.values.set(key, built);
	return built;
}

export function vmCellOf(layouts: VmLayouts, classType: Type): VmLayout {
	const key = typeKey(classType);
	const cached = layouts.cells.get(key);
	if (cached != null) return cached;
	const body = stripped(classType);
	if (body.kind != TypeKind.Ref || body.typeReturn == null) throw new Error(`internal: ${typeDisplayName(classType)} is not a class reference`);
	const built = buildLayout(layouts.target, body.typeReturn, CELL_HEADER_SIZE);
	layouts.cells.set(key, built);
	return built;
}

function fieldFits(cls: RaiserRegClass, mem: MemKind, size: int32): boolean {
	return match (cls) {
		RaiserRegClass.Word => mem >= MemKind.I8 && mem <= MemKind.U64 || mem == MemKind.Ptr,
		RaiserRegClass.Float => mem == MemKind.F32 || mem == MemKind.F64,
		RaiserRegClass.Bool => mem >= MemKind.I8 && mem <= MemKind.U64,
		RaiserRegClass.Ref | RaiserRegClass.Dyn => size >= 8,
	};
}

function holdsHandle(cls: RaiserRegClass): boolean {
	return cls == RaiserRegClass.Ref || cls == RaiserRegClass.Dyn;
}

// The placement of a class struct's fields at the C backend's offsets and widths, or null when a field cannot
// sit there (it stores nothing, its C width cannot hold its register class, a handle would sit off an 8 byte boundary, the struct is over-aligned):
// that class keeps one 8 byte slot per field. A subclass of a placed `base` keeps the base's placement for the
// fields it inherits, so a read through the base type finds them, and lays its own fields in 8 byte slots past the
// base when they cannot sit at their C offsets.
export function vmStructPlacement(layouts: VmLayouts, shape: Type, kinds: RaiserRegClass[], maybeValues: RaiserRegClass[], base: VmPlacement | null, inline: boolean[]): VmPlacement | null {
	const cached = layouts.placements.get(shape);
	if (cached != null) return cached.size < 0 ? null : cached;
	const placed = buildStructPlacement(layouts, shape, kinds, maybeValues, inline);
	const built = placed == null && base != null ? extendPacked(base, kinds.length) : placed;
	layouts.placements.set(shape, built != null ? built : { offsets: [], mems: [], maybePresent: [], extents: [], held: [], size: -1 });
	return built;
}

function extendPacked(base: VmPlacement, count: number): VmPlacement {
	const offsets = base.offsets.slice();
	const mems = base.mems.slice();
	const maybePresent = base.maybePresent.slice();
	const extents = base.extents.slice();
	const held = base.held.slice();
	let at = (base.size + 7) & ~7;
	for (let i = offsets.length; i < count; i += 1) {
		offsets.push(at);
		mems.push(MemKind.I64);
		maybePresent.push(NOT_MAYBE);
		extents.push(0);
		at += 8;
	}
	return { offsets, mems, maybePresent, extents, held, size: at };
}

export function isScalarClass(cls: RaiserRegClass): boolean {
	return cls != RaiserRegClass.Ref && cls != RaiserRegClass.Dyn;
}

// A match arm's C struct omits its one-value fields, while its VM cell keeps them and an object converted into the
// arm passes as it is: the arm's cell lays every field in order as that object's struct does, so both read alike.
export function structPlacementFits(layouts: VmLayouts, shape: Type, kinds: RaiserRegClass[], maybeValues: RaiserRegClass[], inline: boolean[]): boolean {
	return buildStructPlacement(layouts, shape, kinds, maybeValues, inline) != null;
}

function heldStringOffsets(tg: TargetInfo, t: Type, at: int32, out: int32[]): void {
	const body = stripped(t);
	if (body.kind == TypeKind.String) {
		out.push(at);
		return;
	}
	if (body.kind != TypeKind.Struct) return;
	for (let i = 0; i < body.typeChildren.length; i += 1) {
		if (storesNothing(body, body.typeChildren[i])) continue;
		heldStringOffsets(tg, body.typeChildren[i], at + offsetOfField(tg, body, body.typeNames[i]), out);
	}
}

// A field marked inline holds a struct of scalars and strings in the cell itself, `sizeof` bytes from its C offset, in a Word slot that no whole-slot opcode reads.
function buildStructPlacement(layouts: VmLayouts, shape: Type, kinds: RaiserRegClass[], maybeValues: RaiserRegClass[], inline: boolean[]): VmPlacement | null {
	const tg = layouts.target;
	if (shape.typeNames.length != kinds.length || shape.typeChildren.length != kinds.length || maybeValues.length != kinds.length) return null;
	const keepsOmitted = shape.typeFlags.has(TypeFlag.DuVariant);
	const offsets: int32[] = [];
	const mems: MemKind[] = [];
	const maybePresent = noMaybeFields(kinds.length);
	const extents = noExtents(kinds.length);
	const held: int32[] = [];
	let end: int32 = 0;
	let maxAlign: int32 = 1;
	for (let i = 0; i < kinds.length; i += 1) {
		const child = shape.typeChildren[i];
		if (child.kind == TypeKind.Void || storesNothing(shape, child) && !keepsOmitted) return null;
		const mem = memKindOf(child);
		const width = sizeOfType(tg, child);
		const align = alignOfType(tg, child);
		if (width < 0 || align < 1) return null;
		const offset = keepsOmitted ? (end + align - 1) & ~(align - 1) : offsetOfField(tg, shape, shape.typeNames[i]);
		end = offset + width;
		if (align > maxAlign) maxAlign = align;
		if (i < inline.length && inline[i]) {
			if (kinds[i] != RaiserRegClass.Word || isScalarClass(maybeValues[i]) || width <= 0 || offset > MAX_PLACE_OFFSET) return null;
			offsets.push(offset);
			mems.push(MemKind.Block);
			extents[i] = width;
			const before = held.length;
			heldStringOffsets(tg, child, offset, held);
			if (held.length > before && offset + width > MAX_PLACE_OFFSET + 1) return null;
			continue;
		}
		if (isScalarClass(maybeValues[i])) {
			const maybe = stripped(child);
			const value = maybe.typeReturn!;
			const valueMem = memKindOf(value);
			if (kinds[i] != RaiserRegClass.Dyn || !fieldFits(maybeValues[i], valueMem, sizeOfType(tg, value)) || offsetOfField(tg, maybe, "value") != 0) return null;
			offsets.push(offset);
			mems.push(valueMem == MemKind.U64 ? MemKind.I64 : valueMem);
			maybePresent[i] = offset + offsetOfField(tg, maybe, "present");
			continue;
		}
		if (!fieldFits(kinds[i], mem, width) || (holdsHandle(kinds[i]) && offset % 8 != 0)) return null;
		offsets.push(offset);
		mems.push(holdsHandle(kinds[i]) ? MemKind.I64 : mem == MemKind.Ptr || mem == MemKind.U64 ? MemKind.I64 : mem);
	}
	const size = keepsOmitted ? (end == 0 ? 0 : (end + maxAlign - 1) & ~(maxAlign - 1)) : sizeOfType(tg, shape);
	if (size < 0 || (keepsOmitted ? maxAlign : alignOfType(tg, shape)) > 8) return null;
	return { offsets, mems, maybePresent, extents, held, size };
}

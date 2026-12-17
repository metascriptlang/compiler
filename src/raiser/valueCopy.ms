import {
	RaiserValue, RaiserValueKind, RaiserArrayHeap, RaiserObjectHeap,
	handleIndex, raiserArray, raiserObject,
	heapAllocArray, heapSeqHandles, heapAllocArrayLike, heapArrayIsBlock, heapArrayAppendBlocks, heapArrayUncounted, heapArrayUnowned, heapUnownedRc, heapAllocObject, heapArrayPush, heapArrayLen, heapArrayGet, heapObjectSetField, rcIncref,
	isObjectCell, objectCellClass, objectCellHandle, seqCellOf, handleValue, rcCountOf, OWNED_BY_RECEIVER_RC,
	createArrayHeap, createStructHeap, heapObjectGetField, raiserInt, rcDecref, fieldNameAt, appendField, objectFieldCount, fieldValueAt,
	RaiserClassType, RaiserObjectData, RAISER_NO_CLASS, createClassType, layOutObject, fieldStoreAt, heapAllocBox, heapBoxValue, raiserFloat, raiserBool,
	holdsBox, copyMaybeField, isInlineField, inlineHeld, copyInlineField, setClassPlacement, placeClassType,
} from "./value";
import { RaiserRegClass } from "./bytecode";
import { MemKind, noMaybeFields } from "./layout";
import { memLoad, memStore, ld64, liveCellBlocks } from "./memory";
import { objectCellNew, objectCellSlot, objectCellSetSlot, objectCellType } from "./objectCell";

export enum RaiserCopyKind {
	Preserve,
	Array,
	Object,
	Union,
	Tuple,
}

export interface RaiserCopyPlan {
	kind: RaiserCopyKind;
	names: string[];
	children: int32[];
	discriminants: int64[];
	laid: Readonly<RaiserClassType> | null;   // the class `laidChildren` was resolved for, null before the first: the plan child of each slot of its layout, -1 for none
	laidChildren: int32[];
}

function laidChildrenOf(plan: RaiserCopyPlan, cls: Readonly<RaiserClassType>): int32[] {
	if (plan.laid == cls) return plan.laidChildren;
	const children: int32[] = [];
	for (let f = 0; f < cls.fields.length; f += 1) {
		let child: int32 = -1;
		for (let i = 0; i < plan.names.length; i += 1) {
			if (plan.names[i] == cls.fields[f]) {
				child = plan.children[i];
				break;
			}
		}
		children.push(child);
	}
	plan.laid = cls;
	plan.laidChildren = children;
	return children;
}

function holdCopied(arrays: RaiserArrayHeap, objects: RaiserObjectHeap, original: RaiserValue, copied: RaiserValue): void {
	if (copied.intVal != original.intVal) return;
	rcIncref(arrays, objects, copied);
}

// A fully laid object copies slot by slot: word, float and bool slots as their bits, the others through their plan child.
function copyLaid(arrays: RaiserArrayHeap, objects: RaiserObjectHeap, source: RaiserObjectData, plans: RaiserCopyPlan[], plan: RaiserCopyPlan): RaiserValue {
	const cls = source.classType;
	const children = laidChildrenOf(plan, cls);
	const handle = heapAllocObject(objects);
	const at = handleIndex(handle);
	layOutObject(objects.objects[at], cls);
	for (let f = 0; f < children.length; f += 1) {
		const kind = cls.kinds[f];
		if (kind == RaiserRegClass.Ref || kind == RaiserRegClass.Dyn) {
			const original = fieldValueAt(source, f);
			let copied = original;
			if (children[f] >= 0 && !cls.uncounted[f]) copied = copyTypedValue(arrays, objects, original, plans, children[f]);
			fieldStoreAt(objects.objects[at], f, copied);
			if (!cls.uncounted[f]) holdCopied(arrays, objects, original, copied);
		} else {
			objects.objects[at].slots[f] = source.slots[f];
		}
	}
	return raiserObject(handle);
}

// A cell copies like a laid heap object: word, float and bool slots as their bits, the others through their plan child.
function copyCell(arrays: RaiserArrayHeap, objects: RaiserObjectHeap, source: int64, plans: RaiserCopyPlan[], plan: RaiserCopyPlan): RaiserValue {
	const cls = objectCellClass(arrays.types, source);
	const children = laidChildrenOf(plan, cls);
	const from = seqCellOf(source);
	const cell = objectCellNew(arrays.mem, cls, OWNED_BY_RECEIVER_RC as int64);
	for (let f = 0; f < children.length; f += 1) {
		if (cls.kinds[f] == RaiserRegClass.Ref) {
			const original = handleValue(objectCellSlot(cls, from, f));
			let copied = original;
			if (children[f] >= 0 && !cls.uncounted[f]) copied = copyTypedValue(arrays, objects, original, plans, children[f]);
			objectCellSetSlot(cls, cell, f, copied.kind == RaiserValueKind.Nil ? 0 : copied.intVal);
			if (!cls.uncounted[f]) holdCopied(arrays, objects, original, copied);
		} else if (holdsBox(cls, f)) {
			const box = objectCellSlot(cls, from, f);
			if (box == 0) continue;
			const original = heapBoxValue(arrays, box);
			let copied = original;
			if (children[f] >= 0 && !cls.uncounted[f]) copied = copyTypedValue(arrays, objects, original, plans, children[f]);
			objectCellSetSlot(cls, cell, f, heapAllocBox(arrays, copied));
			if (!cls.uncounted[f]) holdCopied(arrays, objects, original, copied);
		} else if (isInlineField(cls, f)) {
			copyInlineField(from, cell, cls, f);
			for (const part of inlineHeld(cls, f)) rcIncref(arrays, objects, handleValue(ld64(from + (part as int64))));
		} else if (cls.kinds[f] == RaiserRegClass.Dyn) {
			copyMaybeField(from, cell, cls, f);
		} else {
			objectCellSetSlot(cls, cell, f, objectCellSlot(cls, from, f));
		}
	}
	return raiserObject(objectCellHandle(cell));
}

export function elementPlanAt(plan: RaiserCopyPlan, index: number): int32 {
	return plan.kind == RaiserCopyKind.Tuple ? plan.children[index] : plan.children[0];
}

export function copyTypedValue(
	arrays: RaiserArrayHeap,
	objects: RaiserObjectHeap,
	value: RaiserValue,
	plans: RaiserCopyPlan[],
	index: int32,
): RaiserValue {
	if (index < 0) {
		return value;
	}
	const plan = plans[index];
	if ((plan.kind == RaiserCopyKind.Array || plan.kind == RaiserCopyKind.Tuple) && value.kind == RaiserValueKind.Array) {
		const handle = heapAllocArrayLike(arrays, arrays, value.intVal);
		if (heapArrayIsBlock(arrays, value.intVal)) {
			heapArrayAppendBlocks(arrays, handle, value.intVal, 0, heapArrayLen(arrays, value.intVal) as int64);
			return raiserArray(handle);
		}
		const uncounted = heapArrayUncounted(arrays, value.intVal);
		const unowned = heapArrayUnowned(arrays, value.intVal);
		const count = heapArrayLen(arrays, value.intVal);
		for (let i = 0; i < count; i = i + 1) {
			const original = heapArrayGet(arrays, value.intVal, i);
			if (uncounted) {
				heapArrayPush(arrays, handle, original);
				if (unowned) heapUnownedRc(arrays, objects, original.intVal, true);
				continue;
			}
			const copied = copyTypedValue(arrays, objects, original, plans, elementPlanAt(plan, i));
			heapArrayPush(arrays, handle, copied);
			holdCopied(arrays, objects, original, copied);
		}
		return raiserArray(handle);
	}
	if (plan.kind == RaiserCopyKind.Object && value.kind == RaiserValueKind.Object && isObjectCell(value.intVal)) {
		return copyCell(arrays, objects, value.intVal, plans, plan);
	}
	if (plan.kind == RaiserCopyKind.Object && value.kind == RaiserValueKind.Object) {
		const source = objects.objects[handleIndex(value.intVal)];
		if (source.added.length == 0 && source.classType != RAISER_NO_CLASS && source.slots.length == source.classType.fields.length) {
			return copyLaid(arrays, objects, source, plans, plan);
		}
		const handle = heapAllocObject(objects);
		objects.objects[handleIndex(handle)].classType = source.classType;
		const count = objectFieldCount(source);
		for (let f = 0; f < count; f += 1) {
			const name = fieldNameAt(source, f);
			const original = fieldValueAt(source, f);
			let copied = original;
			for (let i = 0; i < plan.names.length; i += 1) {
				if (plan.names[i] == name) {
					copied = copyTypedValue(arrays, objects, original, plans, plan.children[i]);
					break;
				}
			}
			appendField(objects.objects[handleIndex(handle)], name, copied);
			holdCopied(arrays, objects, original, copied);
		}
		return raiserObject(handle);
	}
	if (plan.kind == RaiserCopyKind.Union && value.kind == RaiserValueKind.Object) {
		const discriminant = heapObjectGetField(arrays, objects, value.intVal, plan.names[0]);
		if (discriminant.kind != RaiserValueKind.Nil) {
			for (let i = 0; i < plan.discriminants.length; i += 1) {
				if (plan.discriminants[i] == discriminant.intVal) {
					return copyTypedValue(arrays, objects, value, plans, plan.children[i]);
				}
			}
		}
		throw new Error(`internal: copy of a value union whose '${plan.names[0]}' matches no arm`);
	}
	return value;
}

test "typed copy releases owned children and retained shared references" {
	const arrays = createArrayHeap();
	const objects = createStructHeap();
	const items = raiserArray(heapAllocArray(arrays));
	heapArrayPush(arrays, items.intVal, raiserInt(1));
	const shared = raiserObject(heapAllocObject(objects));
	const source = raiserObject(heapAllocObject(objects));
	heapObjectSetField(arrays, objects, source.intVal, "items", items);
	heapObjectSetField(arrays, objects, source.intVal, "shared", shared);
	const preserve: RaiserCopyPlan = {
		kind: RaiserCopyKind.Preserve, names: [], children: [], discriminants: [], laid: null, laidChildren: [],
	};
	const sequence: RaiserCopyPlan = {
		kind: RaiserCopyKind.Array, names: [], children: [0], discriminants: [], laid: null, laidChildren: [],
	};
	const plan: RaiserCopyPlan = {
		kind: RaiserCopyKind.Object,
		names: ["items", "shared"],
		children: [1, 0],
		discriminants: [], laid: null, laidChildren: [],
	};
	const copied = copyTypedValue(arrays, objects, source, [preserve, sequence, plan], 2);
	assert heapObjectGetField(arrays, objects, copied.intVal, "items").intVal != items.intVal;
	assert heapObjectGetField(arrays, objects, copied.intVal, "shared").intVal == shared.intVal;
	assert objects.objects[handleIndex(shared.intVal)].rc == 2;
	rcDecref(arrays, objects, copied);
	assert objects.objects[handleIndex(shared.intVal)].rc == 1;
	rcDecref(arrays, objects, source);
	assert heapSeqHandles(arrays).length == 0;
	assert objects.freeList.length == 3;
}

test "union plan copies the arm its discriminant selects" {
	const arrays = createArrayHeap();
	const objects = createStructHeap();
	const inner = raiserObject(heapAllocObject(objects));
	const source = raiserObject(heapAllocObject(objects));
	heapObjectSetField(arrays, objects, source.intVal, "kind", raiserInt(9));
	heapObjectSetField(arrays, objects, source.intVal, "side", inner);
	const preserve: RaiserCopyPlan = { kind: RaiserCopyKind.Preserve, names: [], children: [], discriminants: [], laid: null, laidChildren: [] };
	const left: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: ["kind", "side"], children: [0, 0], discriminants: [], laid: null, laidChildren: [] };
	const right: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: ["kind", "side"], children: [0, 3], discriminants: [], laid: null, laidChildren: [] };
	const struct: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: [], children: [], discriminants: [], laid: null, laidChildren: [] };
	const union: RaiserCopyPlan = { kind: RaiserCopyKind.Union, names: ["kind"], children: [1, 2], discriminants: [5, 9], laid: null, laidChildren: [] };
	const copied = copyTypedValue(arrays, objects, source, [preserve, left, right, struct, union], 4);
	assert copied.intVal != source.intVal;
	assert heapObjectGetField(arrays, objects, copied.intVal, "side").intVal != inner.intVal;
}

test "laid struct copies word, float, bool, ref and dyn slots, and a nested struct is a new object" {
	const types: RaiserClassType[] = [];
	const arrays = createArrayHeap(types);
	const objects = createStructHeap(types);
	const inner = raiserObject(heapAllocObject(objects));
	const innerClass: RaiserClassType = placeClassType(types, createClassType("Inner", -1, [], ["n"], [RaiserRegClass.Word]));
	layOutObject(objects.objects[handleIndex(inner.intVal)], innerClass);
	objects.objects[handleIndex(inner.intVal)].slots[0] = 7;
	const source = raiserObject(heapAllocObject(objects));
	const outerClass: RaiserClassType = placeClassType(types, createClassType("Outer", -1, [], ["w", "f", "b", "next", "any"], [RaiserRegClass.Word, RaiserRegClass.Float, RaiserRegClass.Bool, RaiserRegClass.Ref, RaiserRegClass.Dyn]));
	layOutObject(objects.objects[handleIndex(source.intVal)], outerClass);
	const box: RaiserValue = { kind: RaiserValueKind.Box, intVal: heapAllocBox(arrays, raiserInt(5)), floatVal: 0.0 };
	const at = handleIndex(source.intVal);
	fieldStoreAt(objects.objects[at], 0, raiserInt(41));
	fieldStoreAt(objects.objects[at], 1, raiserFloat(2.5));
	fieldStoreAt(objects.objects[at], 2, raiserBool(true));
	fieldStoreAt(objects.objects[at], 3, inner);
	fieldStoreAt(objects.objects[at], 4, box);
	const preserve: RaiserCopyPlan = { kind: RaiserCopyKind.Preserve, names: [], children: [], discriminants: [], laid: null, laidChildren: [] };
	const innerPlan: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: ["n"], children: [0], discriminants: [], laid: null, laidChildren: [] };
	const outerPlan: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: ["any", "next", "w"], children: [0, 1, 0], discriminants: [], laid: null, laidChildren: [] };
	const plans = [preserve, innerPlan, outerPlan];
	for (let round = 0; round < 2; round += 1) {
		const copied = copyTypedValue(arrays, objects, source, plans, 2);
		assert copied.intVal != source.intVal;
		assert heapObjectGetField(arrays, objects, copied.intVal, "w").intVal == 41;
		assert heapObjectGetField(arrays, objects, copied.intVal, "f").floatVal == 2.5;
		assert heapObjectGetField(arrays, objects, copied.intVal, "b").intVal == 1;
		const next = heapObjectGetField(arrays, objects, copied.intVal, "next");
		assert next.intVal != inner.intVal;
		assert heapObjectGetField(arrays, objects, next.intVal, "n").intVal == 7;
		const any = heapObjectGetField(arrays, objects, copied.intVal, "any");
		assert any.kind == RaiserValueKind.Box && any.intVal == box.intVal;
		assert objects.objects[handleIndex(copied.intVal)].classType == outerClass;
		assert objects.objects[handleIndex(source.intVal)].rc == 1;
	}
	assert outerPlan.laid == outerClass;
	assert outerPlan.laidChildren.length == 5 && outerPlan.laidChildren[0] == 0 && outerPlan.laidChildren[3] == 1 && outerPlan.laidChildren[4] == 0;
}

test "a typed copy of an object cell copies its words and holds the references it shares" {
	const types: RaiserClassType[] = [];
	const arrays = createArrayHeap(types);
	const objects = createStructHeap(types);
	const cls: RaiserClassType = placeClassType(types, createClassType("Node", -1, [], ["w", "next"], [RaiserRegClass.Word, RaiserRegClass.Ref]));
	const inner = objectCellNew(arrays.mem, cls, 1);
	const outer = objectCellNew(arrays.mem, cls, 1);
	objectCellSetSlot(objectCellType(types, outer), outer, 0, 5);
	objectCellSetSlot(objectCellType(types, outer), outer, 1, objectCellHandle(inner));
	const plan: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: [], children: [], discriminants: [], laid: null, laidChildren: [] };
	const copied = copyTypedValue(arrays, objects, raiserObject(objectCellHandle(outer)), [plan], 0);
	assert copied.intVal != objectCellHandle(outer);
	assert heapObjectGetField(arrays, objects, copied.intVal, "w").intVal == 5;
	assert heapObjectGetField(arrays, objects, copied.intVal, "next").intVal == objectCellHandle(inner);
	assert rcCountOf(arrays, objects, objectCellHandle(inner)) == 2;
}

test "a typed copy of an object cell copies the bytes of an inline field and keeps the source" {
	const types: RaiserClassType[] = [];
	const arrays = createArrayHeap(types);
	const objects = createStructHeap(types);
	const cls: RaiserClassType = placeClassType(types, createClassType("Holder", -1, [], ["a", "p"], [RaiserRegClass.Word, RaiserRegClass.Word]));
	setClassPlacement(cls, { offsets: [0, 8], mems: [MemKind.I64, MemKind.Block], maybePresent: noMaybeFields(2), extents: [0, 12], held: [], size: 24 }, [RaiserRegClass.Dyn, RaiserRegClass.Dyn]);
	const source = objectCellNew(arrays.mem, cls, 1);
	objectCellSetSlot(objectCellType(types, source), source, 0, 5);
	for (let k = 0; k < 3; k += 1) memStore(source + 8 + ((k * 4) as int64), MemKind.I32, (k + 1) as int64);
	const plan: RaiserCopyPlan = { kind: RaiserCopyKind.Object, names: [], children: [], discriminants: [], laid: null, laidChildren: [] };
	const copied = copyTypedValue(arrays, objects, raiserObject(objectCellHandle(source)), [plan], 0);
	const to = seqCellOf(copied.intVal);
	assert to != source && objectCellSlot(objectCellType(types, to), to, 0) == 5;
	assert memLoad(to + 8, MemKind.I32) == 1 && memLoad(to + 12, MemKind.I32) == 2 && memLoad(to + 16, MemKind.I32) == 3;
	assert memLoad(source + 16, MemKind.I32) == 3 && liveCellBlocks(arrays.mem).length == 2;
}

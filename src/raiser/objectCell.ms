import { VmMemory, createVmMemory, memLoad, memStore, disposeCell, cellRc, cellTypeIndex, cellAllocSize, isLiveCell, liveCellBlocks } from "./memory";
import { RaiserRegClass } from "./bytecode";
import { MemKind, noMaybeFields } from "./layout";
import { RaiserClassType, RaiserValueKind, createClassType, placeClassType, copyGraph, heapNewObjectCell, setClassPlacement, seqCellOf, objectCellHandle, raiserObject, createArrayHeap, createStructHeap, handleKind, handleAgrees, rcIncrefHandle, rcDecrefHandle, rcDecIsLast, rcCountOf, rcFreeHandle, raiserInt, raiserFloat, heapObjectSetField, heapObjectGetField, heapObjectFieldCount, heapObjectFieldNameAt, heapObjectFieldRefusal, heapObjectFieldIndex, heapObjectClass, cellSlotLoad, cellSlotStore, classTypeAt, raiserNil, heapAllocString, heapBoxLive, heapStringText, handleValue } from "./value";

// An object with a layout is a cell: the reference header, then the laid fields at the offsets and widths its class places them.
// The header's type word indexes the class type table, so a cell knows its class and its destroy routine without a handle
// heap. A Dyn slot holds the handle of its box, as a Dyn register does; every other slot holds the word its class holds.
export function objectCellNew(mem: VmMemory, t: Readonly<RaiserClassType>, rc: int64): int64 {
	return heapNewObjectCell(mem, t, rc);
}

export function objectCellType(types: Readonly<RaiserClassType[]>, cell: int64): Readonly<RaiserClassType> {
	return classTypeAt(types, cellTypeIndex(cell));
}

@inline
export function objectCellSlot(t: Readonly<RaiserClassType>, cell: int64, i: number): int64 {
	return cellSlotLoad(t, cell, i);
}

@inline
export function objectCellSetSlot(t: Readonly<RaiserClassType>, cell: int64, i: number, v: int64): void {
	cellSlotStore(t, cell, i, v);
}

export function objectCellSlotCount(types: Readonly<RaiserClassType[]>, cell: int64): number {
	return objectCellType(types, cell).fields.length;
}

export function objectCellFree(mem: VmMemory, cell: int64): void {
	if (!disposeCell(mem, cell, 8)) throw new Error(`internal: object cell ${cell} is not a live cell`);
}

function pointType(types: RaiserClassType[]): RaiserClassType {
	return placeClassType(types, createClassType("Point", 0, [1], ["x", "y", "name"], [RaiserRegClass.Word, RaiserRegClass.Float, RaiserRegClass.Ref]));
}

test "an object cell starts zeroed, keeps its slots and names its class through the header" {
	const types: RaiserClassType[] = [];
	const mem = createVmMemory();
	const t = pointType(types);
	const cell = objectCellNew(mem, t, 0);
	assert isLiveCell(cell);
	assert objectCellType(types, cell).name == "Point" && objectCellSlotCount(types, cell) == 3;
	for (let i = 0; i < 3; i += 1) assert objectCellSlot(objectCellType(types, cell), cell, i) == 0;
	objectCellSetSlot(objectCellType(types, cell), cell, 0, 7);
	objectCellSetSlot(objectCellType(types, cell), cell, 2, 99);
	assert objectCellSlot(objectCellType(types, cell), cell, 0) == 7 && objectCellSlot(objectCellType(types, cell), cell, 1) == 0 && objectCellSlot(objectCellType(types, cell), cell, 2) == 99;
	assert cellRc(cell) == 0 && cellAllocSize(cell) >= 24 + 24;
	objectCellFree(mem, cell);
	assert liveCellBlocks(mem).length == 0;
}

test "an object cell's handle reads as an object and a release of the last holder frees the cells it holds" {
	const types: RaiserClassType[] = [];
	const arr = createArrayHeap(types);
	const obj = createStructHeap(types);
	const t = pointType(types);
	const inner = objectCellNew(arr.mem, t, 1);
	const outer = objectCellNew(arr.mem, t, 1);
	objectCellSetSlot(objectCellType(types, outer), outer, 2, objectCellHandle(inner));
	assert handleKind(objectCellHandle(outer)) == RaiserValueKind.Object;
	assert handleAgrees(RaiserValueKind.Object, objectCellHandle(outer)) && !handleAgrees(RaiserValueKind.Array, objectCellHandle(outer));
	rcIncrefHandle(arr, obj, objectCellHandle(inner));
	assert rcCountOf(arr, obj, objectCellHandle(inner)) == 2;
	rcDecrefHandle(arr, obj, objectCellHandle(outer));
	assert rcCountOf(arr, obj, objectCellHandle(inner)) == 1;
	assert liveCellBlocks(arr.mem).length == 1;
	assert rcDecIsLast(arr, obj, objectCellHandle(inner));
	rcFreeHandle(arr, obj, objectCellHandle(inner));
	assert liveCellBlocks(arr.mem).length == 0;
}

test "the host field accessors read and store a cell's laid slots in their classes" {
	const types: RaiserClassType[] = [];
	const arr = createArrayHeap(types);
	const obj = createStructHeap(types);
	const cell = objectCellNew(arr.mem, pointType(types), 0);
	const h = objectCellHandle(cell);
	heapObjectSetField(arr, obj, h, "x", raiserInt(7));
	heapObjectSetField(arr, obj, h, "y", raiserInt(2));
	assert heapObjectFieldCount(obj, h) == 3 && heapObjectFieldNameAt(obj, h, 1) == "y";
	assert heapObjectGetField(arr, obj, h, "x").intVal == 7 && heapObjectGetField(arr, obj, h, "y").floatVal == 2.0;
	assert heapObjectGetField(arr, obj, h, "name").kind == RaiserValueKind.Nil && heapObjectGetField(arr, obj, h, "none").kind == RaiserValueKind.Nil;
	assert heapObjectFieldRefusal(obj, h, 0, raiserFloat(1.5)) != "" && heapObjectFieldRefusal(obj, h, 1, raiserInt(1)) == "";
	assert heapObjectFieldIndex(obj, h, "name") == 2 && heapObjectClass(obj, h).name == "Point";
}

test "copyGraph copies a ring of cells into another heap, keeping the ring and leaving the source alone" {
	const types: RaiserClassType[] = [];
	const sArr = createArrayHeap(types);
	const sObj = createStructHeap(types);
	const dArr = createArrayHeap(types);
	const dObj = createStructHeap(types);
	const a = objectCellNew(sArr.mem, pointType(types), 1);
	const b = objectCellNew(sArr.mem, pointType(types), 1);
	objectCellSetSlot(objectCellType(types, a), a, 0, 3);
	objectCellSetSlot(objectCellType(types, a), a, 2, objectCellHandle(b));
	objectCellSetSlot(objectCellType(types, b), b, 2, objectCellHandle(a));
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(objectCellHandle(a)));
	assert copied.intVal != objectCellHandle(a) && heapObjectGetField(dArr, dObj, copied.intVal, "x").intVal == 3;
	const next = heapObjectGetField(dArr, dObj, copied.intVal, "name");
	assert next.intVal != objectCellHandle(b) && heapObjectGetField(dArr, dObj, next.intVal, "name").intVal == copied.intVal;
	assert liveCellBlocks(dArr.mem).length == 2 && liveCellBlocks(sArr.mem).length == 2;
	assert objectCellSlot(objectCellType(types, a), a, 2) == objectCellHandle(b);
}

test "one class type shares a table index however many cells hold it" {
	const types: RaiserClassType[] = [];
	const mem = createVmMemory();
	const t = pointType(types);
	const a = objectCellNew(mem, t, 0);
	const b = objectCellNew(mem, t, 0);
	assert cellTypeIndex(a) == cellTypeIndex(b) && objectCellType(types, a) == t;
	const other = objectCellNew(mem, pointType(types), 0);
	assert cellTypeIndex(other) != cellTypeIndex(a);
	assert objectCellType(types, a).fields.length == 3;
	objectCellFree(mem, other);
	objectCellFree(mem, a);
	objectCellFree(mem, b);
	assert liveCellBlocks(mem).length == 0;
}

function dynType(types: RaiserClassType[]): RaiserClassType {
	return placeClassType(types, createClassType("Dynamo", -1, [], ["n", "d"], [RaiserRegClass.Word, RaiserRegClass.Dyn]));
}

test "a Dyn slot of a cell holds one box for the cell's lifetime, written in place and freed with the cell" {
	const types: RaiserClassType[] = [];
	const arr = createArrayHeap(types);
	const obj = createStructHeap(types);
	const cell = objectCellNew(arr.mem, dynType(types), 1);
	const h = objectCellHandle(cell);
	assert heapObjectGetField(arr, obj, h, "d").kind == RaiserValueKind.Nil && heapBoxLive(arr) == 0;
	heapObjectSetField(arr, obj, h, "d", raiserNil());
	assert heapBoxLive(arr) == 0;
	for (let i = 0; i < 200; i += 1) heapObjectSetField(arr, obj, h, "d", raiserInt(i));
	assert heapObjectGetField(arr, obj, h, "d").intVal == 199;
	assert heapBoxLive(arr) == 1;
	heapObjectSetField(arr, obj, h, "d", heapAllocString(arr, "kept"));
	assert heapBoxLive(arr) == 1;
	assert heapStringText(arr, heapObjectGetField(arr, obj, h, "d")) == "kept";
	rcDecrefHandle(arr, obj, h);
	assert heapBoxLive(arr) == 0 && liveCellBlocks(arr.mem).length == 0;
}

test "a copied cell takes its own box for a Dyn slot and keeps the references the slot holds" {
	const types: RaiserClassType[] = [];
	const sArr = createArrayHeap(types);
	const sObj = createStructHeap(types);
	const dArr = createArrayHeap(types);
	const dObj = createStructHeap(types);
	const cell = objectCellNew(sArr.mem, dynType(types), 1);
	heapObjectSetField(sArr, sObj, objectCellHandle(cell), "d", heapAllocString(sArr, "shared"));
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(objectCellHandle(cell)));
	assert heapBoxLive(sArr) == 1 && heapBoxLive(dArr) == 1;
	assert heapStringText(dArr, heapObjectGetField(dArr, dObj, copied.intVal, "d")) == "shared";
	heapObjectSetField(dArr, dObj, copied.intVal, "d", raiserInt(4));
	assert heapStringText(sArr, heapObjectGetField(sArr, sObj, objectCellHandle(cell), "d")) == "shared";
}

function holderType(types: RaiserClassType[]): RaiserClassType {
	const t = createClassType("Holder", -1, [], ["a", "p", "b"], [RaiserRegClass.Word, RaiserRegClass.Word, RaiserRegClass.Word]);
	setClassPlacement(t, { offsets: [0, 8, 24], mems: [MemKind.I64, MemKind.Block, MemKind.I64], maybePresent: noMaybeFields(3), extents: [0, 12, 0], held: [], size: 32 }, [RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn]);
	return placeClassType(types, t);
}

function fillInline(cell: int64, first: int64): void {
	for (let k = 0; k < 3; k += 1) memStore(cell + 8 + ((k * 4) as int64), MemKind.I32, first + (k as int64));
}

function readInline(cell: int64): int64 {
	return memLoad(cell + 8, MemKind.I32) * 10000 + memLoad(cell + 12, MemKind.I32) * 100 + memLoad(cell + 16, MemKind.I32);
}

test "copyGraph copies the bytes of an inline field and leaves the source and its neighbours alone" {
	const types: RaiserClassType[] = [];
	const sArr = createArrayHeap(types);
	const sObj = createStructHeap(types);
	const dArr = createArrayHeap(types);
	const dObj = createStructHeap(types);
	const a = objectCellNew(sArr.mem, holderType(types), 1);
	objectCellSetSlot(objectCellType(types, a), a, 0, 5);
	objectCellSetSlot(objectCellType(types, a), a, 2, 6);
	fillInline(a, 1);
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(objectCellHandle(a)));
	const to = seqCellOf(copied.intVal);
	assert to != a && readInline(to) == 10203 && objectCellSlot(objectCellType(types, to), to, 0) == 5 && objectCellSlot(objectCellType(types, to), to, 2) == 6;
	assert readInline(a) == 10203 && liveCellBlocks(dArr.mem).length == 1 && liveCellBlocks(sArr.mem).length == 1;
}

test "a field laid inline is refused by name and by slot, and a placement that cannot hold one is refused" {
	const types: RaiserClassType[] = [];
	const arr = createArrayHeap(types);
	const obj = createStructHeap(types);
	const h = objectCellHandle(objectCellNew(arr.mem, holderType(types), 1));
	assert heapObjectFieldRefusal(obj, h, 1, raiserInt(1)).includes("field 'p' of Holder is laid inline");
	assert heapObjectFieldRefusal(obj, h, 0, raiserInt(1)) == "";
	let message = "";
	try {
		heapObjectGetField(arr, obj, h, "p");
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("field 'p' of Holder is laid inline"), message;
	const bad = createClassType("Bad", -1, [], ["p"], [RaiserRegClass.Ref]);
	let refused = "";
	try {
		setClassPlacement(bad, { offsets: [0], mems: [MemKind.Block], maybePresent: noMaybeFields(1), extents: [8], held: [], size: 8 }, [RaiserRegClass.Dyn]);
	} catch (e) {
		refused = (e as Error).message;
	}
	assert refused.includes("laid inline for 8 bytes"), refused;
	const past = createClassType("Past", -1, [], ["p"], [RaiserRegClass.Word]);
	let overran = "";
	try {
		setClassPlacement(past, { offsets: [8], mems: [MemKind.Block], maybePresent: noMaybeFields(1), extents: [12], held: [], size: 16 }, [RaiserRegClass.Dyn]);
	} catch (e) {
		overran = (e as Error).message;
	}
	assert overran.includes("laid inline for 12 bytes"), overran;
}

function namedType(types: RaiserClassType[]): RaiserClassType {
	const t = createClassType("Named", -1, [], ["a", "t"], [RaiserRegClass.Word, RaiserRegClass.Word]);
	setClassPlacement(t, { offsets: [0, 8], mems: [MemKind.I64, MemKind.Block], maybePresent: noMaybeFields(2), extents: [0, 24], held: [8], size: 32 }, [RaiserRegClass.Dyn, RaiserRegClass.Dyn]);
	return placeClassType(types, t);
}

test "a cell frees the strings its inline field holds with the last release, and a copy into another heap takes its own" {
	const types: RaiserClassType[] = [];
	const sArr = createArrayHeap(types);
	const sObj = createStructHeap(types);
	const dArr = createArrayHeap(types);
	const dObj = createStructHeap(types);
	const cell = objectCellNew(sArr.mem, namedType(types), 1);
	const name = heapAllocString(sArr, "kept");
	memStore(cell + 8, MemKind.I64, name.intVal);
	memStore(cell + 24, MemKind.I64, 9);
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(objectCellHandle(cell)));
	const to = seqCellOf(copied.intVal);
	const there = memLoad(to + 8, MemKind.I64);
	assert there != name.intVal && memLoad(to + 24, MemKind.I64) == 9 && heapStringText(dArr, handleValue(there)) == "kept";
	assert liveCellBlocks(sArr.mem).length == 2 && liveCellBlocks(dArr.mem).length == 2;
	rcDecrefHandle(sArr, sObj, objectCellHandle(cell));
	assert liveCellBlocks(sArr.mem).length == 0;
	assert heapStringText(dArr, handleValue(memLoad(to + 8, MemKind.I64))) == "kept";
	rcDecrefHandle(dArr, dObj, copied.intVal);
	assert liveCellBlocks(dArr.mem).length == 0;
}

test "a placement that holds a string handle outside every inline field is refused by name" {
	const t = createClassType("Stray", -1, [], ["a", "t"], [RaiserRegClass.Word, RaiserRegClass.Word]);
	let message = "";
	try {
		setClassPlacement(t, { offsets: [0, 8], mems: [MemKind.I64, MemKind.Block], maybePresent: noMaybeFields(2), extents: [0, 16], held: [0], size: 24 }, [RaiserRegClass.Dyn, RaiserRegClass.Dyn]);
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("holds a string handle at 0"), message;
}

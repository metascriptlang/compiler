// Native callbacks of the std Map and Set for scalar keys and scalar values (T1: std known at host build time runs native).
// Storage stays the VM's own cells and seqs; a callback reads its arguments where the call's registers hold them, reads and
// overwrites slots at their placed offsets, and runs no VM code.
// A Map call whose key and value types a callback holds is emitted as that callback at the call site, chosen by type alone, and
// the callback does the whole operation (probe, insert, growth, the writing guard): none of them hands back to the std body.
// `std/core/struct` names the routines the Set and the indirect calls still use (`mapEntryScalar`, `setEntryScalar`, `mapSetExisting`).

import { RaiserClassType, seqCellOf, classTypeAt, raiserInt, raiserFloat, raiserBool } from "./value";
import { RaiserVM, addRuntimeInPlace, hostArgBits, hostArgIsFloat, hostFatalExit, hostReturn, hostReturnNull, hostReturnInt, hostReturnBool } from "./vm";
import { HostCapability, HostRoutines } from "./hostRegistry";
import { seqLen, seqDataAt, seqWidth, seqSetLen, seqElemAddr, seqOpen, seqBlockType } from "./vmSeq";
import { ld64, memLoad, memStore, cellTypeIndex } from "./memory";
import { MemKind } from "./layout";
import { ElemWidth, RaiserRegClass } from "./bytecode";
import { hashWangYi1, hashNumber } from "std/core/struct";

@include("runtime/core/hashBits.h")
extern function msBitsFloat64(u: int64): float64;
@include("runtime/core/hashBits.h")
extern function msFloat64Bits(d: float64): int64;

export const MAP_SET_KERNEL = "std/core/struct.mapSetNative";
export const MAP_HAS_KERNEL = "std/core/struct.mapHasNative";
export const MAP_GET_KERNEL = "std/core/struct.mapGetNative";

const ENTRIES_SLOT = 0;
const INDICES_SLOT = 1;
const SIZE_SLOT = 2;
const TOMBSTONES_SLOT = 3;
const WRITING_SLOT = 4;
const HCODE_SLOT = 0;
const KEY_SLOT = 1;
const VALUE_SLOT = 2;
const INITIAL_CAPACITY: int64 = 32;
const MIN_EMPTY_SLOTS: int64 = 4;
const ZERO_HASH_REPLACEMENT: int64 = 314159265;

function slotWord(cell: int64, type: Readonly<RaiserClassType>, i: number): int64 {
	const p = type.placement;
	const mem = p.mems[i];
	const at = cell + (p.offsets[i] as int64);
	return mem == MemKind.I64 ? ld64(at) : memLoad(at, mem);
}

function slotSet(cell: int64, type: Readonly<RaiserClassType>, i: number, v: int64): void {
	const p = type.placement;
	memStore(cell + (p.offsets[i] as int64), p.mems[i], v);
}

// The entries of a table are the elements of its block array, laid as the struct type the array names says.
function entryTypeOf(types: Readonly<RaiserClassType[]>, entries: int64): Readonly<RaiserClassType> {
	const type = seqBlockType(entries);
	if (type == 0) throw new Error("internal: the entry array of a Map or Set is not a block array of its entry struct");
	return classTypeAt(types, type - 1);
}

function sameKey(stored: int64, bits: int64, isFloat: boolean): boolean {
	if (!isFloat) return stored == bits;
	const a = msBitsFloat64(stored);
	const b = msBitsFloat64(bits);
	return a == b || (a != a && b != b);
}

function keyHashOf(bits: int64, isFloat: boolean): int64 {
	const h = isFloat ? hashNumber(msBitsFloat64(bits)) : hashWangYi1(bits as uint64);
	return h == 0 ? ZERO_HASH_REPLACEMENT : h;
}

function indexWord(at: int64, h: int32): int32 {
	return ((at + ((h as int64) << 2)) as Ptr<int32>)[0];
}

function entryIndexOf(types: Readonly<RaiserClassType[]>, map: int64, mapType: Readonly<RaiserClassType>, hc: int64, bits: int64, isFloat: boolean): int32 {
	const indices = seqCellOf(slotWord(map, mapType, INDICES_SLOT));
	const mask: int32 = (seqLen(indices) as int32) - 1;
	if (mask < 0) return -1;
	if (seqWidth(indices) != ElemWidth.I32) throw new Error("internal: the index table of a Map or Set is not an int32 array");
	const entries = seqCellOf(slotWord(map, mapType, ENTRIES_SLOT));
	const entryType = entryTypeOf(types, entries);
	const indexAt = seqDataAt(indices);
	let h: int32 = (hc & (mask as int64)) as int32;
	while (true) {
		const slot = indexWord(indexAt, h);
		if (slot == -1) return -1;
		if (slot != -2) {
			const entry = seqElemAddr(entries, slot as int64);
			if (slotWord(entry, entryType, HCODE_SLOT) == hc && sameKey(slotWord(entry, entryType, KEY_SLOT), bits, isFloat)) return slot;
		}
		h = (h + 1) & mask;
	}
}

function entryIndex(vm: RaiserVM): void {
	vm.mapKernelCalls += 1;
	const map = seqCellOf(hostArgBits(vm, 0));
	const bits = hostArgBits(vm, 1);
	const isFloat = hostArgIsFloat(vm, 1);
	hostReturnInt(vm, entryIndexOf(vm.arrayHeap.types, map, classTypeAt(vm.arrayHeap.types, cellTypeIndex(map)), keyHashOf(bits, isFloat), bits, isFloat) as int64);
}

function mapSetExisting(vm: RaiserVM): void {
	vm.mapKernelCalls += 1;
	const map = seqCellOf(hostArgBits(vm, 0));
	const mapType = classTypeAt(vm.arrayHeap.types, cellTypeIndex(map));
	if (slotWord(map, mapType, WRITING_SLOT) != 0) {
		hostReturnBool(vm, false);
		return;
	}
	const bits = hostArgBits(vm, 1);
	const isFloat = hostArgIsFloat(vm, 1);
	const index = entryIndexOf(vm.arrayHeap.types, map, mapType, keyHashOf(bits, isFloat), bits, isFloat);
	if (index < 0) {
		hostReturnBool(vm, false);
		return;
	}
	const entries = seqCellOf(slotWord(map, mapType, ENTRIES_SLOT));
	slotSet(seqElemAddr(entries, index as int64), entryTypeOf(vm.arrayHeap.types, entries), VALUE_SLOT, hostArgBits(vm, 2));
	hostReturnBool(vm, true);
}

// The index table of a Map is its own seq: it is resized in place and every slot marked empty, so the Map keeps one table cell for life.
function emptyIndices(vm: RaiserVM, indices: int64, capacity: int64): void {
	seqSetLen(vm.arrayHeap.mem, indices, capacity);
	const at = seqDataAt(indices);
	for (let h: int32 = 0; (h as int64) < capacity; h += 1) ((at + ((h as int64) << 2)) as Ptr<int32>)[0] = -1;
}

function rebuildIndices(vm: RaiserVM, map: int64, mapType: Readonly<RaiserClassType>, indices: int64, capacity: int64): void {
	emptyIndices(vm, indices, capacity);
	const at = seqDataAt(indices);
	const mask: int32 = (capacity as int32) - 1;
	const entries = seqCellOf(slotWord(map, mapType, ENTRIES_SLOT));
	const count = seqLen(entries);
	const entryType = entryTypeOf(vm.arrayHeap.types, entries);
	for (let i = 0; i < count; i += 1) {
		const hc = slotWord(seqElemAddr(entries, i as int64), entryType, HCODE_SLOT);
		if (hc == 0) continue;
		let h: int32 = (hc & (mask as int64)) as int32;
		while (indexWord(at, h) != -1) h = (h + 1) & mask;
		((at + ((h as int64) << 2)) as Ptr<int32>)[0] = i as int32;
	}
}

function mapSet(vm: RaiserVM): void {
	vm.mapKernelCalls += 1;
	const map = seqCellOf(hostArgBits(vm, 0));
	const mapType = classTypeAt(vm.arrayHeap.types, cellTypeIndex(map));
	if (slotWord(map, mapType, WRITING_SLOT) != 0) {
		hostFatalExit(vm, "concurrent map writes");
		return;
	}
	const bits = hostArgBits(vm, 1);
	const isFloat = hostArgIsFloat(vm, 1);
	const hc = keyHashOf(bits, isFloat);
	const indices = seqCellOf(slotWord(map, mapType, INDICES_SLOT));
	if (seqLen(indices) == 0) emptyIndices(vm, indices, INITIAL_CAPACITY);
	const found = entryIndexOf(vm.arrayHeap.types, map, mapType, hc, bits, isFloat);
	if (found >= 0) {
		const entries = seqCellOf(slotWord(map, mapType, ENTRIES_SLOT));
		slotSet(seqElemAddr(entries, found as int64), entryTypeOf(vm.arrayHeap.types, entries), VALUE_SLOT, hostArgBits(vm, 2));
		return;
	}
	const size = slotWord(map, mapType, SIZE_SLOT);
	const tombstones = slotWord(map, mapType, TOMBSTONES_SLOT);
	let capacity = seqLen(indices) as int64;
	if (capacity < size + size / 2 || capacity - size - tombstones < MIN_EMPTY_SLOTS) {
		capacity = capacity * 2;
		rebuildIndices(vm, map, mapType, indices, capacity);
	}
	const mask: int32 = (capacity as int32) - 1;
	const at = seqDataAt(indices);
	let h: int32 = (hc & (mask as int64)) as int32;
	let firstOpen: int32 = -1;
	while (true) {
		const cur = indexWord(at, h);
		if (cur == -1) {
			if (firstOpen >= 0) h = firstOpen;
			break;
		}
		if (cur == -2 && firstOpen < 0) firstOpen = h;
		h = (h + 1) & mask;
	}
	const entries = seqCellOf(slotWord(map, mapType, ENTRIES_SLOT));
	const entryType = entryTypeOf(vm.arrayHeap.types, entries);
	const entry = seqOpen(vm.arrayHeap.mem, entries, seqLen(entries));
	slotSet(entry, entryType, HCODE_SLOT, hc);
	slotSet(entry, entryType, KEY_SLOT, bits);
	slotSet(entry, entryType, VALUE_SLOT, hostArgBits(vm, 2));
	((at + ((h as int64) << 2)) as Ptr<int32>)[0] = (seqLen(entries) - 1) as int32;
	slotSet(map, mapType, SIZE_SLOT, size + 1);
}

function mapHas(vm: RaiserVM): void {
	vm.mapKernelCalls += 1;
	const map = seqCellOf(hostArgBits(vm, 0));
	const mapType = classTypeAt(vm.arrayHeap.types, cellTypeIndex(map));
	if (slotWord(map, mapType, WRITING_SLOT) != 0) {
		hostFatalExit(vm, "concurrent map read and map write");
		return;
	}
	const bits = hostArgBits(vm, 1);
	const isFloat = hostArgIsFloat(vm, 1);
	hostReturnBool(vm, entryIndexOf(vm.arrayHeap.types, map, mapType, keyHashOf(bits, isFloat), bits, isFloat) >= 0);
}

function mapGet(vm: RaiserVM): void {
	vm.mapKernelCalls += 1;
	const map = seqCellOf(hostArgBits(vm, 0));
	const mapType = classTypeAt(vm.arrayHeap.types, cellTypeIndex(map));
	if (slotWord(map, mapType, WRITING_SLOT) != 0) {
		hostFatalExit(vm, "concurrent map read and map write");
		return;
	}
	const bits = hostArgBits(vm, 1);
	const isFloat = hostArgIsFloat(vm, 1);
	const index = entryIndexOf(vm.arrayHeap.types, map, mapType, keyHashOf(bits, isFloat), bits, isFloat);
	if (index < 0) {
		hostReturnNull(vm);
		return;
	}
	const entries = seqCellOf(slotWord(map, mapType, ENTRIES_SLOT));
	const entryType = entryTypeOf(vm.arrayHeap.types, entries);
	const value = slotWord(seqElemAddr(entries, index as int64), entryType, VALUE_SLOT);
	const cls = entryType.kinds[VALUE_SLOT];
	hostReturn(vm, cls == RaiserRegClass.Float ? raiserFloat(msBitsFloat64(value)) : cls == RaiserRegClass.Bool ? raiserBool(value != 0) : raiserInt(value));
}

export function registerNativeMapKernels(routines: HostRoutines): void {
	addRuntimeInPlace(routines, "std/core/struct.mapEntryScalar", entryIndex, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/struct.setEntryScalar", entryIndex, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/struct.mapSetExisting", mapSetExisting, HostCapability.Pure);
	addRuntimeInPlace(routines, MAP_SET_KERNEL, mapSet, HostCapability.Pure);
	addRuntimeInPlace(routines, MAP_HAS_KERNEL, mapHas, HostCapability.Pure);
	addRuntimeInPlace(routines, MAP_GET_KERNEL, mapGet, HostCapability.Pure);
}

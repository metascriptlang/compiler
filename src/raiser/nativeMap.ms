// Native callbacks of the std Map and Set for scalar keys and scalar values (T1: std known at host build time runs native).
// Storage stays the VM's own cells and seqs; a callback reads its arguments where the call's registers hold them, reads and
// overwrites slots at their placed offsets, and runs no VM code.
// `std/core/struct` names each routine (`mapEntryScalar`, `setEntryScalar`, `mapSetExisting`) and keeps the same body for C.

import { RaiserClassType, seqCellOf, classTypeAt } from "./value";
import { RaiserVM, registerInPlaceHostFn, hostArgBits, hostArgIsFloat, hostReturnInt, hostReturnBool } from "./vm";
import { HostCapability } from "./hostRegistry";
import { seqLen, seqLoad, seqDataAt, seqWidth } from "./vmSeq";
import { ld64, memLoad, memStore, cellTypeIndex } from "./memory";
import { MemKind } from "./layout";
import { ElemWidth } from "./bytecode";
import { hashWangYi1, hashNumber } from "std/core/struct";

@include("runtime/core/hashBits.h")
extern function msBitsFloat64(u: int64): float64;
@include("runtime/core/hashBits.h")
extern function msFloat64Bits(d: float64): int64;

let hostCalls = 0;

export function nativeMapHostCalls(): number {
	return hostCalls;
}

export function resetNativeMapHostCalls(): void {
	hostCalls = 0;
}

const ENTRIES_SLOT = 0;
const INDICES_SLOT = 1;
const WRITING_SLOT = 4;
const HCODE_SLOT = 0;
const KEY_SLOT = 1;
const VALUE_SLOT = 2;

function slotWord(cell: int64, type: RaiserClassType, i: number): int64 {
	const p = type.placement;
	const mem = p.mems[i];
	const at = cell + (p.offsets[i] as int64);
	return mem == MemKind.I64 ? ld64(at) : memLoad(at, mem);
}

function sameKey(stored: int64, bits: int64, isFloat: boolean): boolean {
	if (!isFloat) return stored == bits;
	const a = msBitsFloat64(stored);
	const b = msBitsFloat64(bits);
	return a == b || (a != a && b != b);
}

function entryIndexOf(map: int64, mapType: RaiserClassType, bits: int64, isFloat: boolean): int32 {
	const indices = seqCellOf(slotWord(map, mapType, INDICES_SLOT));
	const mask: int32 = (seqLen(indices) as int32) - 1;
	if (mask < 0) return -1;
	if (seqWidth(indices) != ElemWidth.I32) throw new Error("internal: the index table of a Map or Set is not an int32 array");
	const entries = seqCellOf(slotWord(map, mapType, ENTRIES_SLOT));
	const hc = isFloat ? hashNumber(msBitsFloat64(bits)) : hashWangYi1(bits as uint64);
	const indexAt = seqDataAt(indices);
	let entryType: RaiserClassType | null = null;
	let h: int32 = (hc & (mask as int64)) as int32;
	while (true) {
		const slot = ((indexAt + ((h as int64) << 2)) as Ptr<int32>)[0];
		if (slot == -1) return -1;
		if (slot != -2) {
			const entry = seqCellOf(seqLoad(entries, slot as number));
			if (entryType == null) entryType = classTypeAt(cellTypeIndex(entry));
			if (slotWord(entry, entryType, HCODE_SLOT) == hc && sameKey(slotWord(entry, entryType, KEY_SLOT), bits, isFloat)) return slot;
		}
		h = (h + 1) & mask;
	}
}

function entryIndex(vm: RaiserVM): void {
	hostCalls += 1;
	const map = seqCellOf(hostArgBits(vm, 0));
	hostReturnInt(vm, entryIndexOf(map, classTypeAt(cellTypeIndex(map)), hostArgBits(vm, 1), hostArgIsFloat(vm, 1)) as int64);
}

function mapSetExisting(vm: RaiserVM): void {
	hostCalls += 1;
	const map = seqCellOf(hostArgBits(vm, 0));
	const mapType = classTypeAt(cellTypeIndex(map));
	if (slotWord(map, mapType, WRITING_SLOT) != 0) {
		hostReturnBool(vm, false);
		return;
	}
	const index = entryIndexOf(map, mapType, hostArgBits(vm, 1), hostArgIsFloat(vm, 1));
	if (index < 0) {
		hostReturnBool(vm, false);
		return;
	}
	const entry = seqCellOf(seqLoad(seqCellOf(slotWord(map, mapType, ENTRIES_SLOT)), index as number));
	const p = classTypeAt(cellTypeIndex(entry)).placement;
	memStore(entry + (p.offsets[VALUE_SLOT] as int64), p.mems[VALUE_SLOT], hostArgBits(vm, 2));
	hostReturnBool(vm, true);
}

export function registerNativeMapKernels(): void {
	registerInPlaceHostFn("std/core/struct.mapEntryScalar", entryIndex, HostCapability.Pure);
	registerInPlaceHostFn("std/core/struct.setEntryScalar", entryIndex, HostCapability.Pure);
	registerInPlaceHostFn("std/core/struct.mapSetExisting", mapSetExisting, HostCapability.Pure);
}

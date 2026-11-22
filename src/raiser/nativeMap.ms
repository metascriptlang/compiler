// Native callbacks of the std Map and Set for scalar keys and scalar values (T1: std known at host build time runs native).
// Storage stays the VM's own cells and seqs; a callback only reads and overwrites slots and runs no VM code.
// `std/core/struct` names each routine (`mapEntryScalar`, `setEntryScalar`, `mapSetExisting`) and keeps the same body for C.

import { RaiserValue, RaiserValueKind, seqCellOf } from "./value";
import { RaiserVM, registerInPlaceHostFn, hostArg, hostReturnInt, hostReturnBool } from "./vm";
import { HostCapability } from "./hostRegistry";
import { seqLen, seqLoad } from "./vmSeq";
import { objectCellSlot, objectCellSetSlot } from "./objectCell";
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

function keyHashOf(key: RaiserValue): int64 {
	if (key.kind == RaiserValueKind.Float) return hashNumber(key.floatVal);
	return hashWangYi1(key.intVal as uint64);
}

function sameKeyOf(key: RaiserValue, slotBits: int64): boolean {
	if (key.kind == RaiserValueKind.Float) {
		const stored = msBitsFloat64(slotBits);
		return stored == key.floatVal || (stored != stored && key.floatVal != key.floatVal);
	}
	return slotBits == key.intVal;
}

function entryIndexOf(container: int64, key: RaiserValue): int32 {
	const indices = seqCellOf(objectCellSlot(container, INDICES_SLOT));
	const mask: int32 = (seqLen(indices) as int32) - 1;
	if (mask < 0) return -1;
	const entries = seqCellOf(objectCellSlot(container, ENTRIES_SLOT));
	const hc = keyHashOf(key);
	let h: int32 = (hc & (mask as int64)) as int32;
	while (true) {
		const slot = seqLoad(indices, h as number) as int32;
		if (slot == -1) return -1;
		if (slot != -2) {
			const entry = seqCellOf(seqLoad(entries, slot as number));
			if (objectCellSlot(entry, HCODE_SLOT) == hc && sameKeyOf(key, objectCellSlot(entry, KEY_SLOT))) return slot;
		}
		h = (h + 1) & mask;
	}
}

function bitsOf(v: RaiserValue): int64 {
	if (v.kind == RaiserValueKind.Float) return msFloat64Bits(v.floatVal);
	if (v.kind == RaiserValueKind.Int || v.kind == RaiserValueKind.Bool) return v.intVal;
	throw new Error(`internal: a value of kind ${v.kind as int32} reached the native scalar set`);
}

function entryIndex(vm: RaiserVM): void {
	hostCalls += 1;
	hostReturnInt(vm, entryIndexOf(seqCellOf(hostArg(vm, 0).intVal), hostArg(vm, 1)) as int64);
}

function mapSetExisting(vm: RaiserVM): void {
	hostCalls += 1;
	const map = seqCellOf(hostArg(vm, 0).intVal);
	if (objectCellSlot(map, WRITING_SLOT) != 0) {
		hostReturnBool(vm, false);
		return;
	}
	const index = entryIndexOf(map, hostArg(vm, 1));
	if (index < 0) {
		hostReturnBool(vm, false);
		return;
	}
	const entry = seqCellOf(seqLoad(seqCellOf(objectCellSlot(map, ENTRIES_SLOT)), index as number));
	objectCellSetSlot(entry, VALUE_SLOT, bitsOf(hostArg(vm, 2)));
	hostReturnBool(vm, true);
}

export function registerNativeMapKernels(): void {
	registerInPlaceHostFn("std/core/struct.mapEntryScalar", entryIndex, HostCapability.Pure);
	registerInPlaceHostFn("std/core/struct.setEntryScalar", entryIndex, HostCapability.Pure);
	registerInPlaceHostFn("std/core/struct.mapSetExisting", mapSetExisting, HostCapability.Pure);
}

// Native kernels of the std Map and Set for builtin scalar keys (T1: std known at host build time runs native).
// Storage stays the VM's own cells and seqs; a kernel only reads them and runs no VM code.
// `std/core/struct` names each one (`builtinKeyHash`, `mapProbeBuiltin`, `setProbeBuiltin`) and keeps the same body for C.

import { RaiserValue, RaiserValueKind, seqCellOf } from "./value";
import { RaiserVM, registerInPlaceHostFn, hostArg, hostArgInt, hostReturnInt } from "./vm";
import { HostCapability } from "./hostRegistry";
import { seqLen, seqLoad } from "./vmSeq";
import { objectCellSlot } from "./objectCell";
import { hashWangYi1, hashNumber } from "std/core/struct";

@include("runtime/core/hashBits.h")
extern function msBitsFloat64(u: int64): float64;

let kernelCalls = 0;

export function nativeMapKernelCalls(): number {
	return kernelCalls;
}

export function resetNativeMapKernelCalls(): void {
	kernelCalls = 0;
}

const HCODE_SLOT = 0;
const KEY_SLOT = 1;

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

function probe(vm: RaiserVM): void {
	kernelCalls += 1;
	const indices = seqCellOf(hostArg(vm, 0).intVal);
	const entries = seqCellOf(hostArg(vm, 1).intVal);
	const key = hostArg(vm, 2);
	const hc = hostArgInt(vm, 3);
	const mask: int32 = (seqLen(indices) as int32) - 1;
	let h: int32 = (hc & (mask as int64)) as int32;
	let firstOpen: int32 = -1;
	while (true) {
		const slot = seqLoad(indices, h as number) as int32;
		if (slot == -1) {
			hostReturnInt(vm, (firstOpen >= 0 ? -1 - firstOpen : -1 - h) as int64);
			return;
		}
		if (slot == -2) {
			if (firstOpen < 0) firstOpen = h;
		} else {
			const cell = seqCellOf(seqLoad(entries, slot as number));
			if (objectCellSlot(cell, HCODE_SLOT) == hc && sameKeyOf(key, objectCellSlot(cell, KEY_SLOT))) {
				hostReturnInt(vm, h as int64);
				return;
			}
		}
		h = (h + 1) & mask;
	}
}

export function registerNativeMapKernels(): void {
	registerInPlaceHostFn("std/core/struct.builtinKeyHash", (vm: RaiserVM): void => { kernelCalls += 1; hostReturnInt(vm, keyHashOf(hostArg(vm, 0))); }, HostCapability.Pure);
	registerInPlaceHostFn("std/core/struct.mapProbeBuiltin", probe, HostCapability.Pure);
	registerInPlaceHostFn("std/core/struct.setProbeBuiltin", probe, HostCapability.Pure);
}

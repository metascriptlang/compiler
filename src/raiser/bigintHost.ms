// Host bridges for the bigint runtime entries (runtime/bigint/bigint.h); src/raiser/bigint.ms does the work.

import { RaiserValue, raiserInt, heapAllocString, heapAllocBigInt, heapBigIntText } from "./value";
import { HostCapability, HostRoutines, raiseFromHost } from "./hostRegistry";
import { RaiserVM, HostCall, addRuntimeInPlace, hostArg, hostArgFloat, hostArgInt, hostArgString, hostReturn, hostReturnInt, hostReturnFloat, hostReturnString, hostReturnBool } from "./vm";
import {
	bigFromLit, bigParses, bigParse, bigToString, bigToDebug, bigFromInt64, bigFromUint64, bigFromFloat64,
	bigToInt64, bigToSigned, bigToFloat32, bigToFloat64, bigAsIntN, bigAsUintN, bigAdd, bigSub, bigMul,
	bigDiv, bigMod, bigPow, bigAnd, bigOr, bigXor, bigShl, bigShr, bigNeg, bigNot, bigCmp, bigIsZero,
	bigCompareFloat64, float64CompareBig,
} from "./bigint";

function guarded(vm: RaiserVM, run: () => RaiserValue): void {
	try {
		hostReturn(vm, run());
	} catch (e) {
		raiseFromHost(vm, e.message, true);
	}
}

function bigArg(vm: RaiserVM, i: int32): string {
	return heapBigIntText(vm.arrayHeap, hostArg(vm, i));
}

function binary(op: Sendable<(a: string, b: string) => string>): Sendable<(vm: RaiserVM) => void> {
	return (call: HostCall): void => guarded(call, (): RaiserValue => heapAllocBigInt(call.arrayHeap, op(bigArg(call, 0), bigArg(call, 1))));
}

function unary(op: Sendable<(a: string) => string>): Sendable<(vm: RaiserVM) => void> {
	return (call: HostCall): void => guarded(call, (): RaiserValue => heapAllocBigInt(call.arrayHeap, op(bigArg(call, 0))));
}

function parsed(op: Sendable<(text: string) => string>): Sendable<(vm: RaiserVM) => void> {
	return (call: HostCall): void => guarded(call, (): RaiserValue => heapAllocBigInt(call.arrayHeap, op(hostArgString(call, 0))));
}

export function registerBigIntKernels(routines: HostRoutines): void {
	addRuntimeInPlace(routines, "msBigIntAdd", binary(bigAdd), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntSub", binary(bigSub), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntMul", binary(bigMul), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntDiv", binary(bigDiv), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntMod", binary(bigMod), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntPow", binary(bigPow), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntAnd", binary(bigAnd), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntOr", binary(bigOr), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntXor", binary(bigXor), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntShl", binary(bigShl), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntShr", binary(bigShr), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntNeg", unary(bigNeg), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntNot", unary(bigNot), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntFromLit", parsed(bigFromLit), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntParse", parsed(bigParse), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToDebugString", (call: HostCall): void => hostReturnString(call, bigToDebug(bigArg(call, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntParses", (call: HostCall): void => hostReturnBool(call, bigParses(hostArgString(call, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntIsZero", (call: HostCall): void => hostReturnBool(call, bigIsZero(bigArg(call, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntCmp", (call: HostCall): void => hostReturnInt(call, bigCmp(bigArg(call, 0), bigArg(call, 1))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToString", (call: HostCall): void => guarded(call, (): RaiserValue => heapAllocString(call.arrayHeap, bigToString(bigArg(call, 0), hostArgInt(call, 1) as int32))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntFromInt64", (call: HostCall): void => hostReturn(call, heapAllocBigInt(call.arrayHeap, bigFromInt64(hostArgInt(call, 0)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntFromUint64", (call: HostCall): void => hostReturn(call, heapAllocBigInt(call.arrayHeap, bigFromUint64(hostArgInt(call, 0)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntFromFloat64", (call: HostCall): void => guarded(call, (): RaiserValue => heapAllocBigInt(call.arrayHeap, bigFromFloat64(hostArgFloat(call, 0)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToInt64", (call: HostCall): void => hostReturnInt(call, bigToInt64(bigArg(call, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToSigned", (call: HostCall): void => guarded(call, (): RaiserValue => raiserInt(bigToSigned(bigArg(call, 0), hostArgInt(call, 1) as int32))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToFloat32", (call: HostCall): void => hostReturnFloat(call, bigToFloat32(bigArg(call, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToFloat64", (call: HostCall): void => hostReturnFloat(call, bigToFloat64(bigArg(call, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntAsIntN", (call: HostCall): void => guarded(call, (): RaiserValue => heapAllocBigInt(call.arrayHeap, bigAsIntN(hostArgInt(call, 0), bigArg(call, 1)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntAsUintN", (call: HostCall): void => guarded(call, (): RaiserValue => heapAllocBigInt(call.arrayHeap, bigAsUintN(hostArgInt(call, 0), bigArg(call, 1)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntCompareFloat64", (call: HostCall): void => hostReturnInt(call, bigCompareFloat64(bigArg(call, 0), hostArgFloat(call, 1), hostArgInt(call, 2) as int32)), HostCapability.Pure);
	addRuntimeInPlace(routines, "msFloat64CompareBigInt", (call: HostCall): void => hostReturnInt(call, float64CompareBig(hostArgFloat(call, 0), bigArg(call, 1), hostArgInt(call, 2) as int32)), HostCapability.Pure);
}

// Host bridges for the bigint runtime entries (runtime/bigint/bigint.h); src/raiser/bigint.ms does the work.

import { RaiserValue, raiserInt, heapAllocString, heapAllocBigInt, heapBigIntText } from "./value";
import { HostCapability, HostRoutines, raiseFromHost } from "./hostRegistry";
import { RaiserVM, addRuntimeInPlace, hostArg, hostArgFloat, hostArgInt, hostArgString, hostReturn, hostReturnInt, hostReturnFloat, hostReturnString, hostReturnBool } from "./vm";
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
		raiseFromHost(e.message, true);
	}
}

function bigArg(vm: RaiserVM, i: int32): string {
	return heapBigIntText(vm.arrayHeap, hostArg(vm, i));
}

function binary(op: (a: string, b: string) => string): (vm: RaiserVM) => void {
	return (vm: RaiserVM): void => guarded(vm, (): RaiserValue => heapAllocBigInt(vm.arrayHeap, op(bigArg(vm, 0), bigArg(vm, 1))));
}

function unary(op: (a: string) => string): (vm: RaiserVM) => void {
	return (vm: RaiserVM): void => guarded(vm, (): RaiserValue => heapAllocBigInt(vm.arrayHeap, op(bigArg(vm, 0))));
}

function parsed(op: (text: string) => string): (vm: RaiserVM) => void {
	return (vm: RaiserVM): void => guarded(vm, (): RaiserValue => heapAllocBigInt(vm.arrayHeap, op(hostArgString(vm, 0))));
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
	addRuntimeInPlace(routines, "msBigIntToDebugString", (vm: RaiserVM): void => hostReturnString(vm, bigToDebug(bigArg(vm, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntParses", (vm: RaiserVM): void => hostReturnBool(vm, bigParses(hostArgString(vm, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntIsZero", (vm: RaiserVM): void => hostReturnBool(vm, bigIsZero(bigArg(vm, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntCmp", (vm: RaiserVM): void => hostReturnInt(vm, bigCmp(bigArg(vm, 0), bigArg(vm, 1))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToString", (vm: RaiserVM): void => guarded(vm, (): RaiserValue => heapAllocString(vm.arrayHeap, bigToString(bigArg(vm, 0), hostArgInt(vm, 1) as int32))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntFromInt64", (vm: RaiserVM): void => hostReturn(vm, heapAllocBigInt(vm.arrayHeap, bigFromInt64(hostArgInt(vm, 0)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntFromUint64", (vm: RaiserVM): void => hostReturn(vm, heapAllocBigInt(vm.arrayHeap, bigFromUint64(hostArgInt(vm, 0)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntFromFloat64", (vm: RaiserVM): void => guarded(vm, (): RaiserValue => heapAllocBigInt(vm.arrayHeap, bigFromFloat64(hostArgFloat(vm, 0)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToInt64", (vm: RaiserVM): void => hostReturnInt(vm, bigToInt64(bigArg(vm, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToSigned", (vm: RaiserVM): void => guarded(vm, (): RaiserValue => raiserInt(bigToSigned(bigArg(vm, 0), hostArgInt(vm, 1) as int32))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToFloat32", (vm: RaiserVM): void => hostReturnFloat(vm, bigToFloat32(bigArg(vm, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntToFloat64", (vm: RaiserVM): void => hostReturnFloat(vm, bigToFloat64(bigArg(vm, 0))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntAsIntN", (vm: RaiserVM): void => guarded(vm, (): RaiserValue => heapAllocBigInt(vm.arrayHeap, bigAsIntN(hostArgInt(vm, 0), bigArg(vm, 1)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntAsUintN", (vm: RaiserVM): void => guarded(vm, (): RaiserValue => heapAllocBigInt(vm.arrayHeap, bigAsUintN(hostArgInt(vm, 0), bigArg(vm, 1)))), HostCapability.Pure);
	addRuntimeInPlace(routines, "msBigIntCompareFloat64", (vm: RaiserVM): void => hostReturnInt(vm, bigCompareFloat64(bigArg(vm, 0), hostArgFloat(vm, 1), hostArgInt(vm, 2) as int32)), HostCapability.Pure);
	addRuntimeInPlace(routines, "msFloat64CompareBigInt", (vm: RaiserVM): void => hostReturnInt(vm, float64CompareBig(hostArgFloat(vm, 0), bigArg(vm, 1), hostArgInt(vm, 2) as int32)), HostCapability.Pure);
}

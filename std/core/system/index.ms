@include("runtime/core/system.h");
@compile("runtime/core/system.c");
@compile("runtime/drc.c");
@compile("runtime/allocator.c");
@compile("runtime/allocatorPages.c");

export class console {
	/**
	 * The **`console.log()`** static method outputs a message to the console.
	 *
	 * [MDN Reference](https://developer.mozilla.org/docs/Web/API/console/log_static)
	 */
	@builtin("Echo")
	static extern log(...values: unknown[]): void from "msPrintln";

	@builtin("Echo")
	static extern warn(...values: unknown[]): void from "msWarnln";

	@builtin("Echo")
	static extern error(...values: unknown[]): void from "msEprintln";
}

export class process {
	/** Terminate the process with the given status code. */
	@builtin("Exit")
	static extern exit(code: int32 = 0): never from "msExit";
}

/**
 * Schedules `fn` to run after `ms` milliseconds, returning a handle for
 * `clearTimeout`. The callback runs on the event loop, so a program that never
 * enters one (a purely synchronous `main`) exits before its timers fire.
 */
export extern function setTimeout(fn: () => void, ms: number): number from "msSetTimeout";
/** Cancels a pending `setTimeout`. Unknown handles are ignored. */
export extern function clearTimeout(id: number): void from "msClearTimeout";
/** Schedules `fn` to run every `ms` milliseconds until `clearInterval`. */
export extern function setInterval(fn: () => void, ms: number): number from "msSetInterval";
/** Cancels a repeating `setInterval`. Unknown handles are ignored. */
export extern function clearInterval(id: number): void from "msClearInterval";

@builtin("Result")
export class Result<T, E> {
	ok: boolean;
	value: T;
	error: E;

	/** Creates a successful Result wrapping the given value. */
	@builtin("ResultOk")
	static extern ok(val: T): Result<T, E>;
	/** Creates an error Result wrapping the given error. */
	@builtin("ResultErr")
	static extern err(e: E): Result<T, E>;
}

export class Error {
	message: string;
	name: string = "Error";

	constructor(message: string) {
		this.message = message;
	}

	toString(): string {
		if (this.name.length == 0) return this.message;
		if (this.message.length == 0) return this.name;
		return `${this.name}: ${this.message}`;
	}
}

export class RangeError extends Error {
	constructor(message: string) {
		super(message);
		this.name = "RangeError";
	}
}

export class SyntaxError extends Error {
	constructor(message: string) {
		super(message);
		this.name = "SyntaxError";
	}
}

export class TypeError extends Error {
	constructor(message: string) {
		super(message);
		this.name = "TypeError";
	}
}

@builtin("compilerFunc")
export extern function compilerFunc(): void;

@builtin("throws")
export extern function throws(): void;

@compilerFunc
function msModuleBindingUninitialized(name: string): never {
	throw new Error(`Cannot access '${name}' before initialization`);
}

@builtin("delegate")
export extern function delegate(): void;

export { swap } from "./swap";
import "./console";
import "./exceptions";
import "./drc/registry";
import "./drc/collect";
import "./drc/immortal";
import "./drc/dispose";
import "./drc/drop";
import "./drc/lock";
import "./drc/ledger";
import "./drc/stat";
import "./heap/pages";
import "./heap/regionIndex";
import "./numLitConv";
when (hcr && c) {
	import "../../hcr/threadVars";
	import "../../hcr/registry";
}
import "./raise";

@compilerFunc @throws
extern function msAssertFail(msg: cstring, file: cstring, line: int32): void from "msAssertFail";

@compilerFunc @throws
extern function msAwaitGroupCheckFailed(group: Ptr<void>): void from "msAwaitGroupCheckFailed";

@compilerFunc @throws
extern function msWaitFor(fut: Ptr<void>): Ptr<void> from "msWaitFor";

@compilerFunc
extern function msFutureCompleteT(fut: Ptr<void>, sink value: Ptr<void>): void from "msFutureCompleteT";

@compilerFunc
extern function msGenericArrayPush(arr: Ptr<void>, sink value: Ptr<void>): void from "msGenericArrayPush";

@compilerFunc
extern function msGenericArrayReserveMore(arr: Ptr<void>, n: int64): void from "msGenericArrayReserveMore";

@compilerFunc
extern function msGenericArrayAppendBlock(arr: Ptr<void>, src: Ptr<void>): void from "msGenericArrayAppendBlock";

@compilerFunc @builtin("SpawnInto")
extern function msSpawnInto(sink fut: Ptr<void>, fn: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("SpawnInto")
extern function msSpawnIntoHeldSubmit(sink fut: Ptr<void>, fn: Ptr<void>, hp: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("FutureCreateInline")
extern function msFutureCreateInline(): Ptr<void>;

@compilerFunc @builtin("WaitForStruct")
extern function msWaitForStruct(fut: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("FutureThenBoxed")
extern function msFutureThenBoxed(input: Ptr<void>, onFulfilled: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("ModuleImport")
extern function msModuleImport(name: string): Ptr<void>;

@compilerFunc
extern function msModuleAsyncBody(fut: Ptr<void>): void;

@compilerFunc
extern function msFutureOwnResult(fut: Ptr<void>, drop: Ptr<void>): void;

@compilerFunc @builtin("SinkBoxStruct")
extern function msSinkBoxStruct(sink val: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("UnboxStruct")
extern function msUnboxStruct(box: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("BoxRefArray")
extern function msBoxRefArray(arr: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("BoxArc")
extern function msBoxArc(val: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("BoxLocked")
extern function msBoxLocked(val: Ptr<void>): Ptr<void>;

@compilerFunc @builtin("StringConcatArr")
extern function msStringConcatArr(count: int32, ...parts: string[]): string;

@compilerFunc @builtin("StringAppendArr")
extern function msStringAppendArr(dest: Ptr<void>, count: int32, ...parts: string[]): void;

@compilerFunc @builtin("StringArrayFromArr")
extern function msStringArrayFromArr(count: int32, ...parts: string[]): string[];

extern function codePointString(cp: int64): string from "msStringFromCodePoint";

@compilerFunc
export function msCharToString(c: char): string {
	const b = c as uint8;
	return codePointString(b < 0x80 ? b as int64 : 0xFFFD);
}

@compilerFunc
extern function msUnionRead(u: Ptr<void>, slots: int32[], head: string, labels: string[]): Ptr<void>;

@compilerFunc
extern function msUnionReadMaybe(u: Ptr<void>, slots: int32[], head: string, labels: string[]): Ptr<void>;

@compilerFunc
extern function msUnionWrapMaybe(v: Ptr<void>, tag: int32): Ptr<void>;

@compilerFunc
extern function msIsArray(v: Ptr<void>): boolean;

@compilerFunc
extern function msMaybeGet(v: Ptr<void>, head: string, labels: string): Ptr<void>;

@compilerFunc
extern function msClosureSame(a: () => void, b: () => void): boolean;

class AbortListener {
	fn: () => void;
	next: AbortListener | null = null;
	constructor(fn: () => void) { this.fn = fn; }
}

export class AbortSignal {
	aborted: boolean;
	reason: string;
	private abortListeners: AbortListener | null;

	constructor() {
		this.aborted = false;
		this.reason = "";
		this.abortListeners = null;
	}

	addEventListener(type: string, listener: () => void): void {
		if (msStringCompare(type, "abort") != 0) return;
		if (this.abortListeners == null) {
			this.abortListeners = new AbortListener(listener);
			return;
		}
		let at = this.abortListeners!;
		while (true) {
			if (at.fn === listener) return;
			if (at.next == null) break;
			at = at.next!;
		}
		at.next = new AbortListener(listener);
	}

	removeEventListener(type: string, listener: () => void): void {
		if (msStringCompare(type, "abort") != 0 || this.abortListeners == null) return;
		if (this.abortListeners!.fn === listener) {
			this.abortListeners = this.abortListeners!.next;
			return;
		}
		let at = this.abortListeners!;
		while (at.next != null) {
			if (at.next!.fn === listener) {
				at.next = at.next!.next;
				return;
			}
			at = at.next!;
		}
	}

	dispatchAbort(reason: string): void {
		if (this.aborted) return;
		this.aborted = true;
		this.reason = reason;
		let at = this.abortListeners;
		this.abortListeners = null;
		while (at != null) {
			const fn = at.fn;
			at = at.next;
			fn();
		}
	}

	throwIfAborted(): void {
		if (this.aborted) throw new Error("AbortError");
	}

	static abort(reason: string = "AbortError: This operation was aborted"): AbortSignal {
		const s = new AbortSignal();
		s.aborted = true;
		s.reason = reason;
		return s;
	}
}

export class AbortController {
	signal: AbortSignal;

	constructor() {
		this.signal = new AbortSignal();
	}

	abort(reason: string = "AbortError: This operation was aborted"): void {
		this.signal.dispatchAbort(reason);
	}
}

// ===== Runtime routines the compiler synthesizes calls to =====
// A macro that dispatches on its argument count is declared at its widest arity.

@compilerFunc
extern function msIncref(p: Ptr<void>): void;

@compilerFunc
extern function msDecref(p: Ptr<void>): void;

@compilerFunc
extern function msDecrefAny(p: Ptr<void>): void;

@compilerFunc
extern function msDecrefFuture(p: Ptr<void>): void;

@compilerFunc
extern function msIncRef(p: Ptr<void>): void;

@compilerFunc
extern function msIncrefCyclic(p: Ptr<void>): void;

@compilerFunc
extern function msDecrefCyclic(p: Ptr<void>): void;

@compilerFunc
extern function msImmortalize(p: Ptr<void>): void;

@compilerFunc
extern function msImmortalizeClosure(c: Ptr<void>): void;

@compilerFunc
extern function msImmortalBegin(): Ptr<void>;

@compilerFunc
extern function msImmortalEnd(): void;

@compilerFunc
extern function msIncrefRo(p: Ptr<void>): void;

@compilerFunc
extern function msDecrefRo(p: Ptr<void>): void;

@compilerFunc
extern function msIncrefCyclicRo(p: Ptr<void>): void;

@compilerFunc
extern function msDecrefCyclicRo(p: Ptr<void>): void;

@compilerFunc
extern function msDecrefCyclicEdgeRo(owner: Ptr<void>, p: Ptr<void>): boolean;

@compilerFunc
extern function msDecrefAcyclicEdge(owner: Ptr<void>, p: Ptr<void>): boolean;

@compilerFunc
extern function msDecrefAcyclicEdgeRo(owner: Ptr<void>, p: Ptr<void>): boolean;

@compilerFunc
extern function msDecrefEdge(owner: Ptr<void>, p: Ptr<void>): boolean;

@compilerFunc
extern function msDecrefCyclicEdge(owner: Ptr<void>, p: Ptr<void>): boolean;

@compilerFunc
extern function msRefArrayDropEdges(owner: Ptr<void>, arr: Ptr<void>): boolean;

@compilerFunc
extern function msAcyclicRefArrayDropEdges(owner: Ptr<void>, arr: Ptr<void>): boolean;

@compilerFunc
extern function msDropDefer(owner: Ptr<void>, fn: Ptr<void>, resume: int32): void;

@compilerFunc
extern function msOrcDisown(p: Ptr<void>): void;

@compilerFunc
extern function msOrcDisownRo(p: Ptr<void>): void;

@compilerFunc @builtin("OrcDisownValue")
extern function msOrcDisownValue(value: Ptr<void>): void;

@compilerFunc
extern function msAtomicIncref(p: Ptr<void>): void;

@compilerFunc
extern function msAtomicDecref(p: Ptr<void>): void;

@compilerFunc
extern function msUnownedIncref(p: Ptr<void>): void;

@compilerFunc
extern function msUnownedDecref(p: Ptr<void>): void;

@compilerFunc
extern function msUnownedAssign(slot: Ptr<void>, p: Ptr<void>): void;

@compilerFunc
extern function msUnownedTake(p: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msUnownedGive(sink p: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msUnownedPeek(p: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msUnownedIncrefRo(p: Ptr<void>): void;

@compilerFunc
extern function msUnownedDecrefRo(p: Ptr<void>): void;

@compilerFunc
extern function msUnownedAssignRo(slot: Ptr<void>, p: Ptr<void>): void;

@compilerFunc
extern function msUnownedTakeRo(p: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msUnownedGiveRo(sink p: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msUnownedPeekRo(p: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msPtrWasMoved(p: Ptr<void>): void;

@compilerFunc
extern function msPlainWasMoved(x: Ptr<void>): void;

@compilerFunc
extern function msRefCopyCyclic(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msOrcTraceRef(child: Ptr<void>, env: Ptr<void>): void;

@compilerFunc
extern function msOrcTraceRefRo(child: Ptr<void>, env: Ptr<void>): void;

@compilerFunc
extern function msHeldCount(p: Ptr<void>): int64;

@compilerFunc
extern function msDestroyLeftNoRef(p: Ptr<void>, held: int64): void;

@compilerFunc
extern function msStringDecref(s: string): void;

@compilerFunc
extern function msStringIncref(s: string): void;

@compilerFunc
extern function msStringWasMoved(s: string): void;

@compilerFunc
extern function msStringSink(d: string, v: string): void;

@compilerFunc
extern function msStringCopy(dest: Ptr<void>, src: string): void;

@compilerFunc
extern function msStringAppend(dest: Ptr<void>, src: string): void;

@compilerFunc
extern function msStringAppendChar(dest: Ptr<void>, ch: char): void;

@compilerFunc
extern function msStringAppendCodePoint(dest: Ptr<void>, cp: number): void;

@compilerFunc
extern function msStringSliceEquals(s: string, start: int64, end: int64, t: string): boolean;

@compilerFunc
extern function msStringConcat(a: string, b: string): string;

@compilerFunc
extern function msStringCompare(a: string, b: string): int32;

@compilerFunc
extern function msStringHash(s: string): int32;

@compilerFunc
extern function msRaiseFieldError(head: string, labels: string, tag: int64): never;

@compilerFunc
extern function msStringLength(s: string): int64;

@compilerFunc
extern function msStringByteLength(s: string): int64;

@compilerFunc
extern function msStringUnicodeLength(s: string): int64;

@compilerFunc
extern function msStringByteAt(s: string, idx: int64): int64;

@compilerFunc
extern function msStringByteSlice(s: string, start: int64, end: int64): string;

@compilerFunc
extern function msStringCodePointEnd(s: string, at: int64): int64;

@compilerFunc
extern function msStringToCString(s: string): cstring;

@compilerFunc
extern function msStringFromCStr(s: cstring): string;

@compilerFunc
extern function msBoolToString(value: int32): string;

@compilerFunc
extern function msIntToString(value: int64): string;

@compilerFunc
extern function msIntToStringRadix(value: int64, radix: float64): string;

@compilerFunc
extern function msUint64ToString(value: uint64): string;

@compilerFunc
extern function msUint64ToStringRadix(value: uint64, radix: float64): string;

@compilerFunc
extern function msNumberToString(value: float64): string;

@compilerFunc
extern function msNumberToStringRadix(value: float64, radix: float64): string;

@compilerFunc
extern function msArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayWasMoved(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayNumberWasMoved(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayRefDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayRefWasMoved(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayStringDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayStringWasMoved(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayUint8Destroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayUint8WasMoved(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayClosureDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayClosureWasMoved(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayAtomicRefDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayAcyclicRefDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayRoRefDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayRoRefCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayRoRefSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msRoRefArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayUnownedRoRefDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayUnownedRoRefCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayUnownedRoRefSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msUnownedRoRefArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msUnownedRoRefArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msRoRefArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msRoRefArraySplice(arr: Ptr<void>, start: int64, deleteCount: int64): void;

@compilerFunc
extern function msRoRefArraySplice3(arr: Ptr<void>, start: int64, deleteCount: int64, item: Ptr<void>): void;

@compilerFunc
extern function msArrayUnownedRefDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayCopyWindow(d: Ptr<void>, data: Ptr<void>, n: int64): void;

@compilerFunc
extern function msArrayRefCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayStringCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayUint8Copy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayClosureCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayAtomicRefCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayAcyclicRefCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayUnownedRefCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArraySetLen(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayCopyPayload(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayNumberSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msArrayRefSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msArrayAcyclicRefSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msArrayUnownedRefSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msArrayStringSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msArrayUint8Sink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msArrayClosureSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msNumberArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msRefArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msStringArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msClosureArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msRoClosureArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayClosureRoDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msArrayClosureRoCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msArrayClosureRoSink(d: Ptr<void>, v: Ptr<void>): void;

@compilerFunc
extern function msAtomicRefArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msAcyclicRefArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msUnownedRefArrayDestroy(arr: Ptr<void>): void;

@compilerFunc
extern function msUnownedRefArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msGenericArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msGenericArraySetLenUninit(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msGenericArrayFitCap(arr: Ptr<void>): void;

@compilerFunc
extern function msNumberArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msRefArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msStringArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msAtomicRefArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msAcyclicRefArraySetLen(arr: Ptr<void>, newLen: int64): void;

@compilerFunc
extern function msRefArraySplice(arr: Ptr<void>, start: int64, deleteCount: int64): void;

@compilerFunc
extern function msAtomicRefArraySplice(arr: Ptr<void>, start: int64, deleteCount: int64): void;

@compilerFunc
extern function msRefArraySplice3(arr: Ptr<void>, start: int64, deleteCount: int64, item: Ptr<void>): void;

@compilerFunc
extern function msAtomicRefArraySplice3(arr: Ptr<void>, start: int64, deleteCount: int64, item: Ptr<void>): void;

@compilerFunc
extern function msAcyclicRefArraySplice3(arr: Ptr<void>, start: int64, deleteCount: int64, item: Ptr<void>): void;

extern function msRaiseSliceError(start: int64, end: int64, len: int64): never;

@compilerFunc @inline @checks(false)
function msSliceLen(start: int64, end: int64, len: int64): int64 {
	if (end != start && (start < 0 || end < start || end > len)) msRaiseSliceError(start, end, len);
	return end - start;
}

@compilerFunc @inline @checks(false)
function msSliceLenUnchecked(start: int64, end: int64, len: int64): int64 {
	return end - start;
}

@compilerFunc
extern function msClosureCopy(c: () => void): void;

@compilerFunc
extern function msClosureDestroy(c: () => void): void;

@compilerFunc
extern function msClosureWasMoved(c: () => void): void;

@compilerFunc
extern function msClosureSink(d: () => void, v: () => void): void;

@compilerFunc
extern function msClosureCopyRo(c: () => void): void;

@compilerFunc
extern function msClosureDestroyRo(c: () => void): void;

@compilerFunc
extern function msClosureSinkRo(d: () => void, v: () => void): void;

@compilerFunc
extern function msClosureTrace(c: () => void, env: Ptr<void>): void;

@compilerFunc
extern function msClosureDisown(c: () => void): void;

@compilerFunc
extern function msClosureDisownRo(c: () => void): void;

@compilerFunc
function msSetCard32(v: uint32): int32 {
	let n: uint32 = v;
	let c: int32 = 0;
	while (n != 0) {
		c += (n & 1) as int32;
		n = n >> 1;
	}
	return c;
}

@compilerFunc
function msSetHashWord(acc: int64, word: uint32): int64 {
	let h: uint64 = ((acc as uint64) ^ (word as uint64)) * 2654435761;
	h = (h ^ (h >> 16)) & 0xFFFFFFFF;
	if (h == 0) h = 314159265;
	return h as int64;
}

@compilerFunc
extern function msToInt32(x: float64): int32;

extern function msRaiseIndexNotInteger(v: float64): never;

@compilerFunc @inline @checks(false)
function msCheckRangeI64(v: float64): int64 {
	if (!(v >= -9223372036854775808.0 && v < 9223372036854775808.0)) msRaiseRangeErrorF(v, -9223372036854775807 - 1, 9223372036854775807);
	return v as int64;
}

@compilerFunc @inline @checks(false)
function msCheckIndexI64(v: float64): int64 {
	const i = msCheckRangeI64(v);
	if ((i as float64) != v) msRaiseIndexNotInteger(v);
	return i;
}

@compilerFunc @inline @checks(false)
function msCheckRangeExactI8(v: int64, lo: int64, hi: int64): int8 {
	if (v < lo || v > hi) msRaiseRangeErrorF(v as float64, lo, hi);
	return v as int8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeExactU8(v: int64, lo: int64, hi: int64): uint8 {
	if (v < lo || v > hi) msRaiseRangeErrorF(v as float64, lo, hi);
	return v as uint8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeExactI16(v: int64, lo: int64, hi: int64): int16 {
	if (v < lo || v > hi) msRaiseRangeErrorF(v as float64, lo, hi);
	return v as int16;
}

@compilerFunc @inline @checks(false)
function msCheckRangeExactU16(v: int64, lo: int64, hi: int64): uint16 {
	if (v < lo || v > hi) msRaiseRangeErrorF(v as float64, lo, hi);
	return v as uint16;
}

extern function msRaiseRangeErrorF(v: float64, lo: int64, hi: int64): never;

@compilerFunc @inline @checks(false)
function msCheckRangeI8(v: float64, lo: int64, hi: int64): int8 {
	if (!(v > (lo as float64) - 1.0 && v < (hi as float64) + 1.0)) msRaiseRangeErrorF(v, lo, hi);
	return v as int8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeIntI8(v: int64, lo: int64, hi: int64): int8 {
	if (v < lo || v > hi) msRaiseRangeError(v, lo, hi);
	return v as int8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeUintI8(v: uint64, lo: int64, hi: int64): int8 {
	if (hi < 0 || v > (hi as uint64) || (lo > 0 && v < (lo as uint64))) msRaiseRangeErrorU64(v, lo, hi);
	return v as int8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeU8(v: float64, lo: int64, hi: int64): uint8 {
	if (!(v > (lo as float64) - 1.0 && v < (hi as float64) + 1.0)) msRaiseRangeErrorF(v, lo, hi);
	return v as uint8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeIntU8(v: int64, lo: int64, hi: int64): uint8 {
	if (v < lo || v > hi) msRaiseRangeError(v, lo, hi);
	return v as uint8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeUintU8(v: uint64, lo: int64, hi: int64): uint8 {
	if (hi < 0 || v > (hi as uint64) || (lo > 0 && v < (lo as uint64))) msRaiseRangeErrorU64(v, lo, hi);
	return v as uint8;
}

@compilerFunc @inline @checks(false)
function msCheckRangeI16(v: float64, lo: int64, hi: int64): int16 {
	if (!(v > (lo as float64) - 1.0 && v < (hi as float64) + 1.0)) msRaiseRangeErrorF(v, lo, hi);
	return v as int16;
}

@compilerFunc @inline @checks(false)
function msCheckRangeIntI16(v: int64, lo: int64, hi: int64): int16 {
	if (v < lo || v > hi) msRaiseRangeError(v, lo, hi);
	return v as int16;
}

@compilerFunc @inline @checks(false)
function msCheckRangeUintI16(v: uint64, lo: int64, hi: int64): int16 {
	if (hi < 0 || v > (hi as uint64) || (lo > 0 && v < (lo as uint64))) msRaiseRangeErrorU64(v, lo, hi);
	return v as int16;
}

@compilerFunc @inline @checks(false)
function msCheckRangeU16(v: float64, lo: int64, hi: int64): uint16 {
	if (!(v > (lo as float64) - 1.0 && v < (hi as float64) + 1.0)) msRaiseRangeErrorF(v, lo, hi);
	return v as uint16;
}

@compilerFunc @inline @checks(false)
function msCheckRangeIntU16(v: int64, lo: int64, hi: int64): uint16 {
	if (v < lo || v > hi) msRaiseRangeError(v, lo, hi);
	return v as uint16;
}

@compilerFunc @inline @checks(false)
function msCheckRangeUintU16(v: uint64, lo: int64, hi: int64): uint16 {
	if (hi < 0 || v > (hi as uint64) || (lo > 0 && v < (lo as uint64))) msRaiseRangeErrorU64(v, lo, hi);
	return v as uint16;
}

@compilerFunc @inline @checks(false)
function msCheckRangeI32(v: float64, lo: int64, hi: int64): int32 {
	if (!(v > (lo as float64) - 1.0 && v < (hi as float64) + 1.0)) msRaiseRangeErrorF(v, lo, hi);
	return v as int32;
}

@compilerFunc @inline @checks(false)
function msCheckRangeIntI32(v: int64, lo: int64, hi: int64): int32 {
	if (v < lo || v > hi) msRaiseRangeError(v, lo, hi);
	return v as int32;
}

@compilerFunc @inline @checks(false)
function msCheckRangeUintI32(v: uint64, lo: int64, hi: int64): int32 {
	if (hi < 0 || v > (hi as uint64) || (lo > 0 && v < (lo as uint64))) msRaiseRangeErrorU64(v, lo, hi);
	return v as int32;
}

@compilerFunc @inline @checks(false)
function msCheckRangeU32(v: float64, lo: int64, hi: int64): uint32 {
	if (!(v > (lo as float64) - 1.0 && v < (hi as float64) + 1.0)) msRaiseRangeErrorF(v, lo, hi);
	return v as uint32;
}

@compilerFunc @inline @checks(false)
function msCheckRangeIntU32(v: int64, lo: int64, hi: int64): uint32 {
	if (v < lo || v > hi) msRaiseRangeError(v, lo, hi);
	return v as uint32;
}

@compilerFunc @inline @checks(false)
function msCheckRangeUintU32(v: uint64, lo: int64, hi: int64): uint32 {
	if (hi < 0 || v > (hi as uint64) || (lo > 0 && v < (lo as uint64))) msRaiseRangeErrorU64(v, lo, hi);
	return v as uint32;
}

@compilerFunc @inline @checks(false)
function msCheckRangeExactI32(v: int64, lo: int64, hi: int64): int32 {
	if (v < lo || v > hi) msRaiseRangeErrorF(v as float64, lo, hi);
	return v as int32;
}

@compilerFunc @inline @checks(false)
function msCheckRangeExactU32(v: int64, lo: int64, hi: int64): uint32 {
	if (v < lo || v > hi) msRaiseRangeErrorF(v as float64, lo, hi);
	return v as uint32;
}

@compilerFunc @inline @checks(false)
function msExactI64(v: int64): int64 {
	return v > -9007199254740992 && v < 9007199254740992 ? v : msCheckRangeI64(v as float64);
}

@compilerFunc @inline @checks(false)
function msExactI64Unchecked(v: int64): int64 {
	return v > -9007199254740992 && v < 9007199254740992 ? v : (v as float64) as int64;
}

extern function msRaiseRangeErrorU64(v: uint64, lo: int64, hi: int64): never;

@compilerFunc @inline @checks(false)
function msCheckRangeI64FromU64(v: uint64): int64 {
	if (v > 9223372036854775807) msRaiseRangeErrorU64(v, -9223372036854775807 - 1, 9223372036854775807);
	return v as int64;
}

@compilerFunc
extern function msCheckRangeI32FromU64(v: uint64, lo: int64, hi: int64): int32;

extern function msRaiseRangeErrorFToU64(v: float64): never;

@compilerFunc @inline @checks(false)
function msCheckRangeU64(v: float64): uint64 {
	if (!(v > -1.0 && v < 18446744073709551616.0)) msRaiseRangeErrorFToU64(v);
	return v as uint64;
}

@compilerFunc
extern function msDivI32(a: int32, b: int32): int32;

@compilerFunc
extern function msModI32(a: int32, b: int32): int32;

@compilerFunc
extern function msDivI64(a: int64, b: int64): int64;

@compilerFunc
extern function msModI64(a: int64, b: int64): int64;

@compilerFunc
extern function msDivU32(a: uint32, b: uint32): uint32;

@compilerFunc
extern function msModU32(a: uint32, b: uint32): uint32;

@compilerFunc
extern function msDivU64(a: uint64, b: uint64): uint64;

@compilerFunc
extern function msModU64(a: uint64, b: uint64): uint64;

@compilerFunc
extern function msRaiseRangeError(v: int64, lo: int64, hi: int64): never;

@compilerFunc
extern function msRaiseOverflow(): never;

@inline
function powChecked<T>(a: T, b: T, max: T): T {
	if (b < 0) msRaiseRangeError(b as int64, 0, max as int64);
	let r: T = 1;
	let x = a;
	let y = b;
	while (true) {
		if ((y & 1) != 0) r *= x;
		y >>= 1;
		if (y == 0) return r;
		x *= x;
	}
}

@inline
function powWrap<T>(a: T, b: T): T {
	let r: T = 1;
	let x = a;
	let y = b;
	while (y != 0) {
		if ((y & 1) != 0) r *= x;
		y >>= 1;
		x *= x;
	}
	return r;
}

@inline
function powWrapNegativeExponent<T>(a: T, b: T): T {
	return a == 1 ? 1 : (a == -1 ? ((b & 1) != 0 ? -1 : 1) : 0);
}

@compilerFunc @inline
function msPowI32(a: int32, b: int32): int32 {
	return powChecked(a, b, 2147483647);
}

@compilerFunc @inline
function msPowI64(a: int64, b: int64): int64 {
	return powChecked(a, b, 9223372036854775807);
}

@compilerFunc @inline
function msPowU32(a: uint32, b: uint32): uint32 {
	return powWrap(a, b);
}

@compilerFunc @inline
function msPowU64(a: uint64, b: uint64): uint64 {
	return powWrap(a, b);
}

@compilerFunc @inline
function msPowWrapU32(a: uint32, b: uint32): uint32 {
	return powWrap(a, b);
}

@compilerFunc @inline
function msPowWrapU64(a: uint64, b: uint64): uint64 {
	return powWrap(a, b);
}

@compilerFunc @inline
function msPowWrapI32(a: int32, b: int32): int32 {
	if (b < 0) return powWrapNegativeExponent(a, b);
	return msPowWrapU32(a as uint32, b as uint32) as int32;
}

@compilerFunc @inline
function msPowWrapI64(a: int64, b: int64): int64 {
	if (b < 0) return powWrapNegativeExponent(a, b);
	return msPowWrapU64(a as uint64, b as uint64) as int64;
}

@compilerFunc @inline
function msPowI8(a: int8, b: int8): int8 {
	const r = msPowI32(a, b);
	if (r < -128 || r > 127) msRaiseOverflow();
	return r as int8;
}

@compilerFunc @inline
function msPowI16(a: int16, b: int16): int16 {
	const r = msPowI32(a, b);
	if (r < -32768 || r > 32767) msRaiseOverflow();
	return r as int16;
}

@compilerFunc @inline
function msPowAssignI8(ref lv: int8, b: int8): int8 {
	lv = msPowI8(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowAssignI16(ref lv: int16, b: int16): int16 {
	lv = msPowI16(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowAssignI32(ref lv: int32, b: int32): int32 {
	lv = msPowI32(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowAssignI64(ref lv: int64, b: int64): int64 {
	lv = msPowI64(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowAssignU8(ref lv: uint8, b: uint8): uint8 {
	lv = (msPowU32(lv, b) & 255) as uint8;
	return lv;
}

@compilerFunc @inline
function msPowAssignU16(ref lv: uint16, b: uint16): uint16 {
	lv = (msPowU32(lv, b) & 65535) as uint16;
	return lv;
}

@compilerFunc @inline
function msPowAssignU32(ref lv: uint32, b: uint32): uint32 {
	lv = msPowU32(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowAssignU64(ref lv: uint64, b: uint64): uint64 {
	lv = msPowU64(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignI8(ref lv: int8, b: int8): int8 {
	lv = msPowWrapI32(lv, b) as int8;
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignI16(ref lv: int16, b: int16): int16 {
	lv = msPowWrapI32(lv, b) as int16;
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignI32(ref lv: int32, b: int32): int32 {
	lv = msPowWrapI32(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignI64(ref lv: int64, b: int64): int64 {
	lv = msPowWrapI64(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignU8(ref lv: uint8, b: uint8): uint8 {
	lv = msPowWrapU32(lv, b) as uint8;
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignU16(ref lv: uint16, b: uint16): uint16 {
	lv = msPowWrapU32(lv, b) as uint16;
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignU32(ref lv: uint32, b: uint32): uint32 {
	lv = msPowWrapU32(lv, b);
	return lv;
}

@compilerFunc @inline
function msPowWrapAssignU64(ref lv: uint64, b: uint64): uint64 {
	lv = msPowWrapU64(lv, b);
	return lv;
}

@compilerFunc
extern function msDivAssignI32(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msModAssignI32(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msDivAssignI64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msModAssignI64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msDivAssignU32(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msModAssignU32(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msDivAssignU64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msModAssignU64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msModAssignF64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msAndAssignF64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msOrAssignF64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msXorAssignF64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msShlAssignF64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msShrAssignF64(lv: Ptr<void>, b: Ptr<void>): void;
@compilerFunc
extern function msArrDataAt(p: Ptr<void>, i: int64): Ptr<void>;
@compilerFunc
extern function msBlockEnd(b: int64, len: int64): int64;
@compilerFunc
extern function msBlockEndOf(b: int64, len: int64, size: int64): int64;
@compilerFunc
extern function msStickyAddI8(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyAddI16(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyAddI32(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyAddI64(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickySubI8(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickySubI16(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickySubI32(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickySubI64(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyMulI8(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyMulI16(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyMulI32(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyMulI64(a: int64, b: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyMulMagI32(a: int64, b: int64, ma: uint32, mb: uint32): int64;
@compilerFunc
extern function msStickyNegI8(a: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyNegI16(a: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyNegI32(a: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyNegI64(a: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyRangeI8(v: int64, lo: int64, hi: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyRangeU8(v: int64, lo: int64, hi: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyRangeI16(v: int64, lo: int64, hi: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyRangeU16(v: int64, lo: int64, hi: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyRangeI32(v: int64, lo: int64, hi: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyRangeU32(v: int64, lo: int64, hi: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyExactI64(v: int64, bad: boolean): int64;
@compilerFunc
extern function msStickyAt(a: Ptr<void>, i: int64, bad: boolean): int64;
@compilerFunc
extern function msStickySpanAt(s: Ptr<void>, i: int64, bad: boolean): int64;
@compilerFunc
extern function msBlockRangeFits(acc: int64, n: int64, lo: int64, hi: int64, sub: boolean, min: int64, max: int64): boolean;
@compilerFunc
extern function msBlockSizeOf(acc: int64, n: int64, lo: int64, hi: int64, sub: boolean, min: int64, max: int64, fallback: int64): int64;
@compilerFunc
extern function msBlockWithin(a: Ptr<void>, b: int64, e: int64): boolean;
@compilerFunc
extern function msBlockWithinSpan(s: Ptr<void>, b: int64, e: int64): boolean;
@compilerFunc
extern function msBlockRoomSpan(s: Ptr<void>, b: int64, n: int64): boolean;
@compilerFunc
extern function msBlockSameData(a: Ptr<void>, b: Ptr<void>): boolean;
@compilerFunc
extern function msBlockSumOf(acc: int64, sum: int64, sub: boolean): int64;
@compilerFunc
extern function msBlockMagnitude(bits: int64): int64;
@compilerFunc
extern function msTermMagnitudeU32(v: int64): uint32;
@compilerFunc
extern function msTermMagnitudeU64(v: int64): uint64;
@compilerFunc
extern function msBlockProductFits(ma: uint32, mb: uint32): boolean;
@compilerFunc
extern function msPowF64(x: float64, y: float64): float64;
@compilerFunc
extern function msAddI8(a: int8, b: int8): int8;
@compilerFunc
extern function msAddI16(a: int16, b: int16): int16;
@compilerFunc
extern function msAddI32(a: int32, b: int32): int32;
@compilerFunc
extern function msAddI64(a: int64, b: int64): int64;
@compilerFunc
extern function msSubI8(a: int8, b: int8): int8;
@compilerFunc
extern function msSubI16(a: int16, b: int16): int16;
@compilerFunc
extern function msSubI32(a: int32, b: int32): int32;
@compilerFunc
extern function msSubI64(a: int64, b: int64): int64;
@compilerFunc
extern function msMulI8(a: int8, b: int8): int8;
@compilerFunc
extern function msMulI16(a: int16, b: int16): int16;
@compilerFunc
extern function msMulI32(a: int32, b: int32): int32;
@compilerFunc
extern function msMulI64(a: int64, b: int64): int64;
@compilerFunc
extern function msNegI8(a: int8): int8;
@compilerFunc
extern function msNegI16(a: int16): int16;
@compilerFunc
extern function msNegI32(a: int32): int32;
@compilerFunc
extern function msNegI64(a: int64): int64;
@compilerFunc
extern function msDivI8(a: int8, b: int8): int8;
@compilerFunc
extern function msDivI16(a: int16, b: int16): int16;
@compilerFunc
extern function msDivAssignI8(lv: Ptr<void>, b: Ptr<void>): void;
@compilerFunc
extern function msDivAssignI16(lv: Ptr<void>, b: Ptr<void>): void;
@compilerFunc
extern function msPowAssignF64(lv: Ptr<void>, b: Ptr<void>): void;
@compilerFunc
extern function msAddAssign(lv: Ptr<void>, b: Ptr<void>): void;
@compilerFunc
extern function msSubAssign(lv: Ptr<void>, b: Ptr<void>): void;
@compilerFunc
extern function msMulAssign(lv: Ptr<void>, b: Ptr<void>): void;
@compilerFunc
extern function msPostInc(lv: Ptr<void>): int64;
@compilerFunc
extern function msPostDec(lv: Ptr<void>): int64;
@compilerFunc
extern function msSumTryAddI8I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI16I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI16I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI32I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI32I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI32I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI64I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI64I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI64I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTryAddI64I64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI8I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI16I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI16I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI32I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI32I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI32I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI64I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI64I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI64I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumTrySubI64I64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI8I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI16I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI16I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI32I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI32I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI32I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI64I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI64I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI64I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumFitsI64I64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msSumAddI8I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI16I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI16I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI32I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI32I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI32I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI64I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI64I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI64I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumAddI64I64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI8I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI16I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI16I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI32I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI32I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI32I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI64I8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI64I16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI64I32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msSumSubI64I64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotFitsI8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msDotFitsI16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msDotFitsI32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msDotFitsI64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): boolean;
@compilerFunc
extern function msDotAddI8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotAddI16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotAddI32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotAddI64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotSubI8(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotSubI16(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotSubI32(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;
@compilerFunc
extern function msDotSubI64(acc: Ptr<void>, a: Ptr<void>, b: Ptr<void>, s: Ptr<void>, e: int64): void;

@compilerFunc
extern function msShrUAssignF64(lv: Ptr<void>, b: Ptr<void>): void;

@compilerFunc
extern function msUnboxString(p: Ptr<void>): string;

@compilerFunc
extern function msFutureCreate(): Ptr<void>;

@compilerFunc
extern function msFutureComplete(fp: Ptr<void>, val: Ptr<void>): void;

@compilerFunc
extern function msFutureCompleteVoid(fp: Ptr<void>): void;

@compilerFunc
extern function msFutureFail(fp: Ptr<void>, err: Ptr<void>): void;

@compilerFunc
extern function msFutureDrcDestroy(f: Ptr<void>): void;

@compilerFunc
extern function msMaybeAccess(m: Ptr<void>, head: string, labels: string): Ptr<void>;

@compilerFunc
extern function msMaybeAccessVal(m: Ptr<void>, head: string, labels: string): Ptr<void>;

@compilerFunc
extern function msFutureSetValueDrop(fp: Ptr<void>, drop: () => void): void;

@compilerFunc
extern function msActorLendFuture(sink fp: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msFutureKeepLent(fp: Ptr<void>, sink lent: Ptr<void>, op: int32): void;

@compilerFunc
extern function msFutureTakeStringRaw(fp: Ptr<void>): string;

@compilerFunc
extern function msHcrVariableStorage(cell: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msHcrThreadVariable(cell: Ptr<void>, size: int32): Ptr<void>;

@compilerFunc
extern function msActorSuspendReplyDouble(a: Ptr<void>, implFut: Ptr<void>, replyFut: Ptr<void>): void;

@compilerFunc
extern function msActorSuspendReplyInt32(a: Ptr<void>, implFut: Ptr<void>, replyFut: Ptr<void>): void;

@compilerFunc
extern function msActorSuspendReplyInt64(a: Ptr<void>, implFut: Ptr<void>, replyFut: Ptr<void>): void;

@compilerFunc
extern function msActorSuspendReplyBool(a: Ptr<void>, implFut: Ptr<void>, replyFut: Ptr<void>): void;

@compilerFunc
extern function msActorSuspendReplyString(a: Ptr<void>, implFut: Ptr<void>, replyFut: Ptr<void>): void;

@compilerFunc
extern function msActorSuspendReplyPtr(a: Ptr<void>, implFut: Ptr<void>, replyFut: Ptr<void>): void;

@compilerFunc
extern function msActorSuspendReplyVoid(a: Ptr<void>, implFut: Ptr<void>, replyFut: Ptr<void>): void;

@compilerFunc
extern function msFutureThen_double(input: Ptr<void>, onFulfilled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_doubleWithRejected(input: Ptr<void>, onFulfilled: () => void, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_int32(input: Ptr<void>, onFulfilled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_int32WithRejected(input: Ptr<void>, onFulfilled: () => void, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_int64(input: Ptr<void>, onFulfilled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_int64WithRejected(input: Ptr<void>, onFulfilled: () => void, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_bool(input: Ptr<void>, onFulfilled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_boolWithRejected(input: Ptr<void>, onFulfilled: () => void, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_msString(input: Ptr<void>, onFulfilled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_msStringWithRejected(input: Ptr<void>, onFulfilled: () => void, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_ptr(input: Ptr<void>, onFulfilled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_ptrWithRejected(input: Ptr<void>, onFulfilled: () => void, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_ref(input: Ptr<void>, onFulfilled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThen_refWithRejected(input: Ptr<void>, onFulfilled: () => void, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureCatch_double(input: Ptr<void>, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureCatch_int32(input: Ptr<void>, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureCatch_int64(input: Ptr<void>, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureCatch_bool(input: Ptr<void>, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureCatch_msString(input: Ptr<void>, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureCatch_ptr(input: Ptr<void>, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureFinally(input: Ptr<void>, onSettled: () => void): Ptr<void>;

@compilerFunc
extern function msFutureThenTyped(input: Ptr<void>, onFulfilled: () => void, typeTag: int32): Ptr<void>;

@compilerFunc
extern function msFutureThenTypedWithRejected(input: Ptr<void>, onFulfilled: () => void, typeTag: int32, onRejected: () => void): Ptr<void>;

@compilerFunc
extern function msFutureCatchTyped(input: Ptr<void>, onRejected: () => void, typeTag: int32): Ptr<void>;

@compilerFunc
extern function msPromiseNew(executor: () => void): Ptr<void>;

@compilerFunc
extern function msPromiseResolve(value: Ptr<void>): Ptr<void>;

@compilerFunc
extern function msAsyncStart(retFut: Ptr<void>, stepper: () => void): void;

@compilerFunc
extern function msWaitForReady(fut: Ptr<void>): void;

@compilerFunc
extern function msMonoTimeMs(): int64;

@compilerFunc
extern function msSpawn(fn: () => void): Ptr<void>;

@compilerFunc
extern function msSpawnSlotSubmit(s: Ptr<void>, slot: int32, fn: () => void): void;

@compilerFunc
extern function msSpawnTaskSubmit(group: Ptr<void>, slot: int32, fn: () => void): void;

@compilerFunc
extern function msAwaitGroupInit(n: int32): Ptr<void>;

@compilerFunc
extern function msAwaitGroupBlocking(g: Ptr<void>): void;

@compilerFunc
extern function msAwaitGroupFree(g: Ptr<void>): void;

@compilerFunc
extern function msAwaitGroupBlockingWithDeadline(g: Ptr<void>, deadlineMs: int64): void;

@compilerFunc
extern function msAwaitGroupArmDeadline(g: Ptr<void>, timeoutMs: int64): void;

@compilerFunc
extern function msAwaitGroupDisarmDeadline(g: Ptr<void>): void;

@compilerFunc
extern function msAwaitSlotCreate(n: int32): Ptr<void>;

@compilerFunc
extern function msAwaitSlotRelease(sp: Ptr<void>): void;

@compilerFunc
extern function msAwaitSlotWait(sp: Ptr<void>): void;

@compilerFunc
extern function msAwaitSlotSettle(sp: Ptr<void>): void;

@compilerFunc
extern function msSpawnHeldCreate(): Ptr<void>;

@compilerFunc
extern function msSpawnHeldSubmit(hp: Ptr<void>, fn: () => void): Ptr<void>;

@compilerFunc
extern function msSpawnHeldKeep(hp: Ptr<void>, fut: Ptr<void>): void;

@compilerFunc
extern function msSpawnHeldSettle(hp: Ptr<void>): void;

@compilerFunc
extern function msActorCreatePid(state: Ptr<void>, dispatch: Ptr<void>, drop: Ptr<void>): int64;

@compilerFunc
extern function msActorFromPid(pid: int64): Ptr<void>;

@compilerFunc
extern function msActorPin(pid: int64): int32;

@compilerFunc
extern function msActorPinnedState(slot: int32): Ptr<void>;

@compilerFunc
extern function msActorUnpin(slot: int32): void;

@compilerFunc
extern function msActorCopyString(s: string): string;

@compilerFunc
extern function msBigIntClone(a: bigint): bigint;

@compilerFunc
extern function msBigIntCopy(dest: Ptr<void>, src: bigint | null): void;

@compilerFunc
extern function msBigIntIncref(b: bigint | null): void;

@compilerFunc
extern function msBigIntSink(d: bigint | null, v: bigint | null): void;

@compilerFunc
extern function msArrayBigIntCopy(d: Ptr<void>, s: Ptr<void>): void;

@compilerFunc
extern function msActorPollAll(): boolean;

@compilerFunc
extern function msActorRegister(a: Ptr<void>): void;

@compilerFunc
extern function msActorCtorEnter(pid: int64): void;

@compilerFunc
extern function msActorCtorLeave(pid: int64): void;

when (c) {
	extern struct msActor { trapExits: boolean; }
	extern function msHazardClear(p: Ptr<msActor>): void;

	@compilerFunc @inline
	export function msActorTrapExits(pid: int64, trap: boolean): void {
		const a = msActorFromPid(pid) as Ptr<msActor> | null;
		if (a == null) return;
		a.trapExits = trap;
		msHazardClear(a);
	}
} else {
	@compilerFunc
	extern function msActorTrapExits(pid: int64, trap: boolean): void;
}

@compilerFunc
extern function msActorSetOnTerminate(actor: Ptr<void>, fn: Ptr<void>): void;

@compilerFunc
extern function msActorSetSystemMsgHandler(actor: Ptr<void>, fn: Ptr<void>): void;

@compilerFunc
extern function msNoteOrphanError(err: Ptr<void>): void;

@compilerFunc
extern function msPrintln(s: string): void;

@compilerFunc
extern function msWarnln(s: string): void;

@compilerFunc
extern function msEprintln(s: string): void;

@compilerFunc
extern function __FILE__(): cstring from "__FILE__";

@compilerFunc
extern function strlen(s: cstring): uint64;

// ===== Power-assert reporting (JS test builds) =====

@compilerFunc
extern function __paBegin(source: cstring): void;

@compilerFunc
extern function __paEnd(): void;

@compilerFunc
extern function __paValueStr(col: int32, label: cstring, val: cstring): void;

@compilerFunc
extern function __paValueNum(col: int32, label: cstring, val: float64): void;

@compilerFunc
extern function __paValueInt(col: int32, label: cstring, val: int64): void;

@compilerFunc
extern function __paValueBool(col: int32, label: cstring, val: int32): void;

// ===== Derived comparison operators (standard library parity) =====
// Given ==, < and <= for a type, derive !=, > and >= at zero cost.
// `<=` stays a per-type base operator: deriving it as !(b < a) only holds for a
// total order, and silently inverts the answer for partial ones (NaN, subset).
export template `!=`<T>(a: T, b: T): boolean { return !(a == b); }
export template `>`<T>(a: T, b: T): boolean { return b < a; }
export template `>=`<T>(a: T, b: T): boolean { return b <= a; }

when (bare || solana || wasm || emcc) {
	@compilerFunc
	extern function msMsgAllocSized(kind: int32, replyFut: Ptr<void>, argCount: int32): Ptr<void>;

	@compilerFunc
	extern function msMsgGetDouble(m: Ptr<void>, idx: int32): float64;

	@compilerFunc
	extern function msMsgGetInt32(m: Ptr<void>, idx: int32): int32;

	@compilerFunc
	extern function msMsgGetInt64(m: Ptr<void>, idx: int32): int64;

	@compilerFunc
	extern function msMsgGetBool(m: Ptr<void>, idx: int32): boolean;

	@compilerFunc
	extern function msMsgGetString(m: Ptr<void>, idx: int32): string;

	@compilerFunc
	extern function msMsgGetPtr(m: Ptr<void>, idx: int32): Ptr<void>;

	@compilerFunc
	extern function msMsgSetDouble(m: Ptr<void>, idx: int32, val: float64): void;

	@compilerFunc
	extern function msMsgSetInt32(m: Ptr<void>, idx: int32, val: int32): void;

	@compilerFunc
	extern function msMsgSetInt64(m: Ptr<void>, idx: int32, val: int64): void;

	@compilerFunc
	extern function msMsgSetBool(m: Ptr<void>, idx: int32, val: boolean): void;

	@compilerFunc
	extern function msMsgSetString(m: Ptr<void>, idx: int32, s: string): void;

	@compilerFunc
	extern function msMsgSetPtr(m: Ptr<void>, idx: int32, val: Ptr<void>): void;

	@compilerFunc
	extern function msMsgCompleteDouble(fut: Ptr<void>, sink val: float64): void from "msMsgCompleteDouble";

	@compilerFunc
	extern function msMsgCompleteInt32(fut: Ptr<void>, sink val: int32): void from "msMsgCompleteInt32";

	@compilerFunc
	extern function msMsgCompleteInt64(fut: Ptr<void>, sink val: int64): void from "msMsgCompleteInt64";

	@compilerFunc
	extern function msMsgCompleteBool(fut: Ptr<void>, sink val: boolean): void from "msMsgCompleteBool";

	@compilerFunc
	extern function msMsgCompletePtr(fut: Ptr<void>, sink val: Ptr<void>): void from "msMsgCompletePtr";

	@compilerFunc
	extern function msMsgCompleteString(fut: Ptr<void>, sink val: string): void from "msMsgCompleteString";

	@compilerFunc
	extern function msMsgCompleteBigInt(fut: Ptr<void>, sink val: bigint): void from "msMsgCompleteBigInt";

	@compilerFunc
	extern function msMsgCompleteVoid(fut: Ptr<void>): void from "msMsgCompleteVoid";

	@compilerFunc
	extern function msActorSendOrDrop(a: Ptr<void>, msg: Ptr<void>, drop: Ptr<void>): void;

	@compilerFunc
	extern function msMsgKind(msg: Ptr<void>): int32;

	@compilerFunc
	extern function msMsgReplyFuture(msg: Ptr<void>): Ptr<void>;

	@compilerFunc
	extern function msMsgCompleteFailed(fut: Ptr<void>, err: Ptr<void>): void;

	@compilerFunc
	extern function msMsgSetPtrShared(m: Ptr<void>, idx: int32, val: Ptr<void>): void;
}

when (!c) {
	@compilerFunc @throws
	extern function msFutureRead(fut: Ptr<void>): Ptr<void> from "msFutureRead";

	@compilerFunc @throws
	extern function msFutureReadDouble(fut: Ptr<void>): number from "msFutureReadDouble";

	@compilerFunc @throws
	extern function msFutureReadInt32(fut: Ptr<void>): int32 from "msFutureReadInt32";

	@compilerFunc @throws
	extern function msFutureReadInt64(fut: Ptr<void>): int64 from "msFutureReadInt64";

	@compilerFunc @throws
	extern function msFutureReadBool(fut: Ptr<void>): boolean from "msFutureReadBool";

	@compilerFunc @throws
	extern function msFutureReadString(fut: Ptr<void>): string from "msFutureReadString";

	@compilerFunc
	extern function msFutureValueAt(fp: Ptr<void>): Ptr<void>;

	@compilerFunc
	extern function msFutureBoxAt(fp: Ptr<void>): Ptr<void>;

	@compilerFunc
	extern function msFutureOwnsValue(fp: Ptr<void>): boolean;

	@compilerFunc
	extern function msFutureDropUnread(sink fp: Ptr<void>, drop: () => void): Ptr<void>;

	@compilerFunc
	extern function msFutureValueTracedAsRef(fp: Ptr<void>): void;

	@compilerFunc
	extern function msFutureValueTracedAsClosure(fp: Ptr<void>): void;

	@compilerFunc
	extern function msFutureTakeRaw(fp: Ptr<void>): Ptr<void>;

	@compilerFunc @throws
	extern function msAwaitSlotResult(slot: Ptr<void>): Ptr<void> from "msAwaitSlotResult";

	@compilerFunc @throws
	extern function msFutureCheckErr(fut: Ptr<void>): boolean from "msFutureCheckErr";

	@compilerFunc
	extern function msBoxDouble(v: float64): Ptr<void>;

	@compilerFunc
	extern function msBoxInt32(v: int32): Ptr<void>;

	@compilerFunc
	extern function msBoxInt64(v: int64): Ptr<void>;

	@compilerFunc
	extern function msBoxBool(v: boolean): Ptr<void>;

	@compilerFunc
	extern function msUnboxDouble(p: Ptr<void>): float64;

	@compilerFunc
	extern function msUnboxInt32(p: Ptr<void>): int32;

	@compilerFunc
	extern function msUnboxInt64(p: Ptr<void>): int64;

	@compilerFunc
	extern function msUnboxBool(p: Ptr<void>): boolean;

	@compilerFunc
	extern function msFutureFinished(fp: Ptr<void>): boolean;

	@compilerFunc
	extern function msSpawnCheckCancel(g: Ptr<void>): boolean;

	@compilerFunc
	extern function msAwaitGroupResult(g: Ptr<void>, slot: int32): Ptr<void>;

	@compilerFunc
	extern function msAwaitGroupSetDoneFut(g: Ptr<void>, fut: Ptr<void>): void;

	@compilerFunc
	extern function msAwaitGroupTimedOut(g: Ptr<void>): boolean;
}

// Raiser VM — Marshalling helpers for host-call boundary
//
// Defines the uniform ABI between Raiser bytecode and native host functions:
// every registered host function takes the call it serves and `RaiserValue[]`,
// and returns one `RaiserValue`. These helpers extract typed values from the boxed register
// representation and box returns back into the register file.
//
// Auto-generated wrappers (see codegen/raiser/hostTable.ms) call into these
// to bridge between Raiser's tagged register file and the host's native C
// types (cstring, int32, etc.).
//
// The scalar unbox helpers are defensive: kind mismatches return a safe
// zero-equivalent rather than corrupting register state. Callers should pass
// already-validated values where possible (extern type signatures enforce this
// at the call site).

import {
	RaiserValue, RaiserValueKind,
	raiserNil, raiserBool, raiserInt, raiserFloat, raiserObject, raiserArray,
	RaiserArrayHeap, RaiserObjectHeap, createArrayHeap, createStructHeap, copyGraph, copyGraphWith, createCopyMap,
	heapAllocObject, heapObjectSetField, heapObjectGetField,
	heapAllocArray, heapArrayPush, heapArrayLen, heapArrayGet, heapArrayRc,
	heapAllocString, heapStringText, heapAllocBigInt, heapBigIntText, handleIndex, handleKind, heapStringHandles,
	rcIncref, rcCountOf, OWNED_BY_RECEIVER_RC,
} from "./value";
import { HostCall } from "./vm";

// The field of a lowered adapter closure's env that holds the closure it adapts.
export const ADAPTEE_FIELD: string = "$adaptee";

export { RaiserHostFn } from "./hostRegistry";

export type RaiserPrintSink = (text: string) => void;

// --- Unbox helpers ---

function wrongKind(expected: string, v: RaiserValue): Error {
	return new Error(`internal: a host routine expected ${expected} but got a ${v.kind.toString()} value`);
}

// A host function sees a string as a handle on the running strand's heap; these four
// are where text crosses to and from a host string, on the call that holds it.
export function unboxString(call: HostCall, v: RaiserValue): string {
	if (v.kind != RaiserValueKind.String) throw wrongKind("a string", v);
	return heapStringText(call.arrayHeap, v);
}

export function unboxBigInt(call: HostCall, v: RaiserValue): string {
	return heapBigIntText(call.arrayHeap, v);
}

export function unboxInt(v: RaiserValue): number {
	if (v.kind == RaiserValueKind.Float) return v.floatVal;
	if (v.kind == RaiserValueKind.Int || v.kind == RaiserValueKind.Bool) return v.intVal as number;
	throw wrongKind("an int", v);
}

export function unboxFloat(v: RaiserValue): number {
	if (v.kind == RaiserValueKind.Float) return v.floatVal;
	if (v.kind == RaiserValueKind.Int) return v.intVal as number;
	throw wrongKind("a float", v);
}

export function unboxBool(v: RaiserValue): boolean {
	if (v.kind == RaiserValueKind.Bool || v.kind == RaiserValueKind.Int) return v.intVal != 0;
	throw wrongKind("a bool", v);
}

// --- Box helpers ---

export function boxVoid(): RaiserValue {
	return raiserNil();
}

export function boxString(call: HostCall, s: string): RaiserValue {
	return heapAllocString(call.arrayHeap, s);
}

export function boxBigInt(call: HostCall, text: string): RaiserValue {
	return heapAllocBigInt(call.arrayHeap, text);
}

export function boxInt(n: number): RaiserValue {
	return raiserInt(n as int64);
}

export function boxFloat(f: number): RaiserValue {
	return raiserFloat(f);
}

export function boxBool(b: boolean): RaiserValue {
	return raiserBool(b);
}

// --- Host-owned values ---

export interface RaiserHostValue {
	root: RaiserValue;
	arrayHeap: RaiserArrayHeap;
	objectHeap: RaiserObjectHeap;
}

function isScalarKind(kind: RaiserValueKind): boolean {
	return kind == RaiserValueKind.Nil || kind == RaiserValueKind.Bool
		|| kind == RaiserValueKind.Int || kind == RaiserValueKind.Float
		|| kind == RaiserValueKind.String;
}

function isHeapString(v: RaiserValue): boolean {
	return v.kind == RaiserValueKind.String && v.intVal >= 0;
}

function crossHeaps(
	v: RaiserValue,
	fromArrays: RaiserArrayHeap,
	fromObjects: RaiserObjectHeap,
	toArrays: RaiserArrayHeap,
	toObjects: RaiserObjectHeap,
): RaiserValue {
	return copyGraph(fromArrays, fromObjects, toArrays, toObjects, v);
}

function copyIntoHost(fromArrays: RaiserArrayHeap, fromObjects: RaiserObjectHeap, toArrays: RaiserArrayHeap, toObjects: RaiserObjectHeap, v: RaiserValue): RaiserValue {
	const map = createCopyMap();
	map.toHost = true;
	return copyGraphWith(fromArrays, fromObjects, toArrays, toObjects, v, map);
}

export function hostValue(v: RaiserValue): RaiserHostValue {
	if (!isScalarKind(v.kind)) {
		const kind = v.kind.toString();
		throw new Error(`hostValue takes a boxed scalar, not a handle of kind ${kind}: `
			+ "build an aggregate with hostObject or hostArray");
	}
	if (isHeapString(v)) throw new Error("hostValue takes a boxed number, boolean or nil: build a string with hostString");
	return { root: v, arrayHeap: createArrayHeap(), objectHeap: createStructHeap() };
}

export function hostString(s: string): RaiserHostValue {
	const arrayHeap = createArrayHeap();
	return { root: heapAllocString(arrayHeap, s), arrayHeap, objectHeap: createStructHeap() };
}

export function hostObject(names: string[], values: RaiserHostValue[]): RaiserHostValue {
	if (names.length != values.length) {
		throw new Error(`hostObject: ${names.length} field name(s) for ${values.length} value(s)`);
	}
	const arrayHeap = createArrayHeap();
	const objectHeap = createStructHeap();
	const handle = heapAllocObject(objectHeap);
	for (let i = 0; i < names.length; i += 1) {
		const v = values[i];
		const copied = copyIntoHost(v.arrayHeap, v.objectHeap, arrayHeap, objectHeap, v.root);
		heapObjectSetField(arrayHeap, objectHeap, handle, names[i], copied);
	}
	return { root: raiserObject(handle), arrayHeap, objectHeap };
}

export function hostArray(items: RaiserHostValue[]): RaiserHostValue {
	const arrayHeap = createArrayHeap();
	const objectHeap = createStructHeap();
	const handle = heapAllocArray(arrayHeap);
	for (const v of items) {
		const copied = copyIntoHost(v.arrayHeap, v.objectHeap, arrayHeap, objectHeap, v.root);
		heapArrayPush(arrayHeap, handle, copied);
	}
	return { root: raiserArray(handle), arrayHeap, objectHeap };
}

function part(v: RaiserHostValue, slot: RaiserValue): RaiserHostValue {
	return { root: slot, arrayHeap: v.arrayHeap, objectHeap: v.objectHeap };
}

export function field(this v: RaiserHostValue, name: string): RaiserHostValue {
	if (v.root.kind != RaiserValueKind.Object) {
		const kind = v.root.kind.toString();
		throw new Error(`field '${name}' of a value of kind ${kind}: only an object has fields`);
	}
	return part(v, heapObjectGetField(v.arrayHeap, v.objectHeap, v.root.intVal, name));
}

export function length(this v: RaiserHostValue): int32 {
	if (v.root.kind != RaiserValueKind.Array) {
		const kind = v.root.kind.toString();
		throw new Error(`length of a value of kind ${kind}: only an array has a length`);
	}
	return heapArrayLen(v.arrayHeap, v.root.intVal);
}

export function text(this v: RaiserHostValue): string {
	if (v.root.kind != RaiserValueKind.String) {
		const kind = v.root.kind.toString();
		throw new Error(`text of a value of kind ${kind}: only a string has text`);
	}
	return heapStringText(v.arrayHeap, v.root);
}

export function at(this v: RaiserHostValue, index: int32): RaiserHostValue {
	const count = v.length();
	if (index < 0 || index >= count) throw new Error(`element ${index} of an array of ${count}`);
	return part(v, heapArrayGet(v.arrayHeap, v.root.intVal, index));
}

export function copyToHost(
	arrayHeap: RaiserArrayHeap,
	objectHeap: RaiserObjectHeap,
	v: RaiserValue,
): RaiserHostValue {
	if (isScalarKind(v.kind) && !isHeapString(v)) return hostValue(v);
	const arrays = createArrayHeap();
	const objects = createStructHeap();
	const root = copyIntoHost(arrayHeap, objectHeap, arrays, objects, v);
	return { root, arrayHeap: arrays, objectHeap: objects };
}

export function copyToVm(
	arrayHeap: RaiserArrayHeap,
	objectHeap: RaiserObjectHeap,
	v: RaiserHostValue,
): RaiserValue {
	return crossHeaps(v.root, v.arrayHeap, v.objectHeap, arrayHeap, objectHeap);
}

// A host routine's result is owned by the register that receives it, as every fresh VM value is;
// copyToVm leaves the root uncounted for a caller such as vmCallHeld that takes its own count.
export function returnToVm(
	arrayHeap: RaiserArrayHeap,
	objectHeap: RaiserObjectHeap,
	v: RaiserHostValue,
): RaiserValue {
	const placed = copyToVm(arrayHeap, objectHeap, v);
	rcIncref(arrayHeap, objectHeap, placed);
	return placed;
}

// --- Tests ---

import { createVM, execLoop } from "./vm";
import { createRaiserModule, makeTestModule } from "./module";
import { RaiserOpcode, raiserABx, raiserABC } from "./bytecode";
import { RaiserHeapKind, handleHeapKind } from "./value";

function testCall(): HostCall {
	return createVM(createRaiserModule("host", [], -1), null);
}

function keptFromProgram(text: string): RaiserHostValue {
	const vm = createVM(makeTestModule([raiserABx(RaiserOpcode.LoadConst, 0, 0), raiserABC(RaiserOpcode.Halt, 0, 0, 0)], [text]), null);
	execLoop(vm);
	return copyToHost(vm.arrayHeap, vm.objectHeap, vm.exitValue);
}

test "a string constant the host keeps is its own copy, which reads the same once its program and image are gone" {
	const kept = keptFromProgram("kept after its program");
	assert handleHeapKind(kept.root.intVal) == RaiserHeapKind.String;
	const next = keptFromProgram("a later program's text");
	assert kept.text() == "kept after its program" && next.text() == "a later program's text";
}

test "unboxString from string value" {
	const call = testCall();
	const v = boxString(call, "hello");
	assert unboxString(call, v) == "hello";
}

test "a host read of the wrong kind is refused by name, with the kind it got" {
	const call = testCall();
	let got = "";
	try { unboxString(call, raiserInt(42)); } catch (e) { got = e.message; }
	assert got == "internal: a host routine expected a string but got a Int value";
	got = "";
	try { unboxInt(raiserNil()); } catch (e) { got = e.message; }
	assert got == "internal: a host routine expected an int but got a Nil value";
	got = "";
	try { unboxFloat(boxString(call, "1.5")); } catch (e) { got = e.message; }
	assert got == "internal: a host routine expected a float but got a String value";
	got = "";
	try { unboxBool(raiserNil()); } catch (e) { got = e.message; }
	assert got == "internal: a host routine expected a bool but got a Nil value";
}

test "unboxInt from int value" {
	const v = raiserInt(7);
	assert unboxInt(v) == 7;
}

test "unboxInt coerces bool" {
	const v = raiserBool(true);
	assert unboxInt(v) == 1;
}

test "unboxBool from bool" {
	assert unboxBool(raiserBool(true)) == true;
	assert unboxBool(raiserBool(false)) == false;
}

test "unboxBool from int" {
	assert unboxBool(raiserInt(1)) == true;
	assert unboxBool(raiserInt(0)) == false;
}

test "boxString roundtrip keeps non-ASCII bytes" {
	const call = testCall();
	const v = boxString(call, "hi é 日本");
	assert v.kind == RaiserValueKind.String;
	assert unboxString(call, v) == "hi é 日本";
}

test "a boxed bigint is its own kind and unboxes to the text it was boxed with" {
	const call = testCall();
	const v = boxBigInt(call, "-1f");
	assert v.kind == RaiserValueKind.BigInt && handleKind(v.intVal) == RaiserValueKind.BigInt;
	assert unboxBigInt(call, v) == "-1f";
	assert handleKind(boxString(call, "-1f").intVal) == RaiserValueKind.String;
}

test "boxInt roundtrip" {
	const v = boxInt(99);
	assert v.kind == RaiserValueKind.Int;
	assert v.intVal == 99;
}

test "boxBool roundtrip" {
	const v = boxBool(true);
	assert v.kind == RaiserValueKind.Bool;
	assert v.intVal == 1;
}

test "boxVoid is nil" {
	const v = boxVoid();
	assert v.kind == RaiserValueKind.Nil;
}

test "a host value built from scalars crosses into a VM heap and back with its children counted" {
	const keys = hostString("ctrl+a");
	const bind = hostObject(["keys", "text"], [keys, hostString("home")]);
	const binds = hostArray([bind, bind]);
	const config = hostObject(["binds", "fontSize"], [binds, hostValue(boxVoid())]);
	const vmArrays = createArrayHeap();
	const vmObjects = createStructHeap();
	const placed = copyToVm(vmArrays, vmObjects, config);
	assert vmObjects.objects[handleIndex(placed.intVal)].rc == 0;
	const placedBinds = heapObjectGetField(vmArrays, vmObjects, placed.intVal, "binds");
	assert heapArrayRc(vmArrays, placedBinds.intVal) == 1;
	assert vmObjects.objects[handleIndex(heapArrayGet(vmArrays, placedBinds.intVal, 1).intVal)].rc == 1;
	const back = copyToHost(vmArrays, vmObjects, placed);
	assert back.objectHeap != vmObjects;
	assert back.field("binds").length() == 2;
	assert back.field("binds").at(1).field("text").text() == "home";
	assert back.field("fontSize").root.kind == RaiserValueKind.Nil;
	assert back.field("absent").root.kind == RaiserValueKind.Nil;
}

test "a host string leaves no string live on the strand's heap until it is copied in" {
	const strandArrays = testCall().arrayHeap;
	const taken = hostString("hello");
	assert taken.text() == "hello";
	assert heapStringHandles(strandArrays).length == 0;
	const failure = hostObject(["path", "message"], [hostString("a.txt"), hostString("no such file")]);
	copyToVm(strandArrays, createStructHeap(), failure);
	assert heapStringHandles(strandArrays).length == 2;
}

test "a host value refuses a walk its kind does not have" {
	let refused = "";
	try { hostValue(boxInt(1)).field("x"); } catch (e) { refused = e.message; }
	assert refused == "field 'x' of a value of kind Int: only an object has fields";
	try { hostArray([]).at(0); } catch (e) { refused = e.message; }
	assert refused == "element 0 of an array of 0";
	try { hostValue(raiserObject(0)); } catch (e) { refused = e.message; }
	assert refused.startsWith("hostValue takes a boxed scalar, not a handle of kind Object");
	const call = testCall();
	try { hostValue(boxString(call, "haro")); } catch (e) { refused = e.message; }
	assert refused == "hostValue takes a boxed number, boolean or nil: build a string with hostString";
}

test "a host string is built on its own heap and never on the heap of a running host routine" {
	const running = testCall().arrayHeap;
	const key = hostObject(["code"], [hostString("KeyA")]);
	assert heapStringHandles(running).length == 0;
	const vmArrays = createArrayHeap();
	const vmObjects = createStructHeap();
	const placed = copyToVm(vmArrays, vmObjects, hostArray([key, hostString("日本")]));
	const back = copyToHost(vmArrays, vmObjects, placed);
	assert back.at(0).field("code").text() == "KeyA";
	assert back.at(1).text() == "日本";
}

test "two host values share no heap, so values built on different threads touch nothing in common" {
	const one = hostValue(boxInt(1));
	const two = hostValue(boxFloat(2.5));
	assert one.arrayHeap != two.arrayHeap && one.objectHeap != two.objectHeap;
	assert hostString("a").objectHeap != hostString("b").objectHeap;
	const vmArrays = createArrayHeap();
	const vmObjects = createStructHeap();
	assert copyToVm(vmArrays, vmObjects, two).floatVal == 2.5;
}

test "a record, an array and a string a host routine returns are each owned by the register that receives them" {
	const vmArrays = createArrayHeap();
	const vmObjects = createStructHeap();
	for (const v of [hostObject(["output"], [hostString("cold")]), hostArray([hostString("cold")]), hostString("cold")]) {
		const placed = returnToVm(vmArrays, vmObjects, v);
		assert rcCountOf(vmArrays, vmObjects, placed.intVal) == OWNED_BY_RECEIVER_RC, `${placed.kind}`;
	}
}

import { SEQ_TYPE_INDEX, seqNew, seqNewView, seqNewViewAs, seqFree, seqDynKind, seqDynBits, seqDynStore, seqPushDyn, seqInsertDyn, seqLen, seqClass, seqWidth, seqCyclic, seqUncounted, seqUnowned, seqSetFlags, seqBase, seqLoad, seqStore, seqPush, seqSetLen, seqRemove, seqInsert, seqReverse, seqViewOffset, seqPointViewInto, seqSetLenUnfilled, seqDataAt, seqNewBlock, seqIsBlock, seqStride, seqElemAddr, seqBlockType } from "./vmSeq";
// Raiser VM — Value representation
// Day-1: flat tagged interface. No NaN-boxing.
// Bool stored as intVal (0/1) to keep the interface simple.

import { RaiserRegClass, ElemWidth, regClassLetter, TYPED_SLOTS } from "./bytecode";
import { VmMemory, createVmMemory, reserveSlots, st64, liveCellBlocks, refBlockOffset, ld64, ldByte, isHeapBlock, isConstMemory, cellRc, setCellRc, cellTypeIndex, disposeCell, newCell, setCellRootIdx, cellRootIdx, copyBytes, memLoad, memStore } from "./memory";
import { MemKind, VmPlacement, NOT_MAYBE, noMaybeFields, noExtents } from "./layout";
import { bigToString, bigIsZero } from "./bigint";
import { EMPTY_TEXT, asciiText, isFrozenText, allocConstText, allocHeapText, freeHeapText, textRc, setTextRc, textLoad, textByteLength, textLength, textEquals, textLess, textLessEq, textSlice, textSliceEquals, textCharCodeAt, textByteAt, textConcat, textAppend, allocHeapTextToFill, textDataAt } from "./vmString";

@include("runtime/core/hashBits.h");
extern function msBitsFloat64(u: int64): float64;
extern function msFloat64Bits(d: float64): int64;


// A kind from String up holds one heap handle in intVal; the kinds below it hold no reference.
export enum RaiserValueKind {
	Nil,
	Bool,
	Int,        // i64 integer
	Float,      // f64 float
	RegAddr,    // address of a register slot: intVal = the slot's address | its register class
	GlobalAddr, // address of a global: intVal = global index
	String,     // string value
	Array,      // handle into RaiserArrayHeap
	Object,     // handle into RaiserObjectHeap
	Future,     // handle into RaiserFutures — the VM's msFuture
	ElemAddr,   // address of an array element: intVal = array handle, floatVal = index
	FieldAddr,  // address of an object field: intVal = object handle, floatVal = field name constant handle
	Box,        // handle into RaiserArrayHeap.boxes: a dynamic value held by a Dyn register
	BigInt,     // a string cell holding src/raiser/bigint.ms text, BIGINT_TYPE_INDEX in its header
	Address,    // a host address a ref register holds: intVal = the handle (address << 3) | 7, which names no cell and carries no count
}

// A heap reference is one word: (index << 3) | heapKind, and 0 is nil. The word names its own heap,
// so reference counting, a copy and a read dispatch on it without the value's kind.
export enum RaiserHeapKind {
	None,
	String,       // text on the running strand's string heap
	ConstString,  // text in its image's constant segment, or a frozen one-character text
	Object,
	Future,       // the VM-wide future table
	Box,
	Seq,          // a typed array: the address of its cell in the running strand's VM memory
	Address,      // a host address a ref register holds, (address << 3) | 7: it names no cell and carries no count
}

const HEAP_KIND_BITS = 3;
const HEAP_KIND_MASK = 7;

export function bitsToFloat(w: int64): float64 {
	return msBitsFloat64(w);
}

export function makeHandle(index: int64, heapKind: RaiserHeapKind): int64 {
	return (index << HEAP_KIND_BITS) | (heapKind as int64);
}

export function handleIndex(handle: int64): int64 {
	return handle >> HEAP_KIND_BITS;
}

export function handleTag(handle: int64): int64 {
	return handle & HEAP_KIND_MASK;
}

export function handleHeapKind(handle: int64): RaiserHeapKind {
	return handleTag(handle) as RaiserHeapKind;
}

// The value kind a handle's heap kind implies; nil for the empty handle.
export function handleKind(handle: int64): RaiserValueKind {
	when (mode != "danger") { checkHeapKind(handle); }
	return match (handleHeapKind(handle)) {
		RaiserHeapKind.None => RaiserValueKind.Nil,
		RaiserHeapKind.String => cellTypeIndex(textAddress(handle)) == BIGINT_TYPE_INDEX ? RaiserValueKind.BigInt : RaiserValueKind.String,
		RaiserHeapKind.ConstString => RaiserValueKind.String,
		RaiserHeapKind.Seq => isObjectCell(handle) ? RaiserValueKind.Object : RaiserValueKind.Array,
		RaiserHeapKind.Object => RaiserValueKind.Object,
		RaiserHeapKind.Future => RaiserValueKind.Future,
		RaiserHeapKind.Box => RaiserValueKind.Box,
		RaiserHeapKind.Address => RaiserValueKind.Address,
	};
}

function checkHeapKind(handle: int64): void {
	if (handleTag(handle) > (RaiserHeapKind.Address as int64)) throw new Error(`internal: handle ${handle} names no heap kind`);
}

// The value a ref register's handle stands for.
export function handleValue(h: int64): RaiserValue {
	if (h == 0) return raiserNil();
	return { kind: handleKind(h), intVal: h, floatVal: 0.0 };
}

// The handle a ref register holds for an address: no address is the empty handle.
export function addressHandle(address: int64): int64 {
	return address == 0 ? 0 : (address << HEAP_KIND_BITS) | (RaiserHeapKind.Address as int64);
}

// The address an Address value stands for.
export function addressOfHandle(handle: int64): int64 {
	return handle >> HEAP_KIND_BITS;
}

export function raiserAddress(address: int64): RaiserValue {
	return address == 0 ? raiserNil() : { kind: RaiserValueKind.Address, intVal: addressHandle(address), floatVal: 0.0 };
}

// A reference-holding value's kind must be the one its handle names; location values name the heap they point into.
export function handleAgrees(kind: RaiserValueKind, handle: int64): boolean {
	const tag = handleTag(handle);
	return match (kind) {
		RaiserValueKind.ElemAddr | RaiserValueKind.Array => tag == (RaiserHeapKind.Seq as int64) && !isObjectCell(handle),
		RaiserValueKind.FieldAddr | RaiserValueKind.Object => tag == (RaiserHeapKind.Object as int64) || (tag == (RaiserHeapKind.Seq as int64) && isObjectCell(handle)),
		RaiserValueKind.String => (tag == (RaiserHeapKind.String as int64) && !isBigIntCell(handle)) || tag == (RaiserHeapKind.ConstString as int64),
		RaiserValueKind.BigInt => isBigIntCell(handle),
		RaiserValueKind.Future => tag == (RaiserHeapKind.Future as int64),
		RaiserValueKind.Box => tag == (RaiserHeapKind.Box as int64),
		RaiserValueKind.Address => tag == (RaiserHeapKind.Address as int64),
		RaiserValueKind.Nil => handle == 0,
		_ => true,
	};
}

// Flat interface — all fields always present, unused ones zeroed.
// Matches project convention (see checker/types.ms Type interface).
// A String's text lives on a string heap: a String handle indexes the running
// strand's heap, a ConstString handle names a constant (see "String Heap" below).
export struct RaiserValue {
	kind: RaiserValueKind;
	intVal: int64;
	floatVal: number;
}

// --- Constructors ---

export function raiserNil(): RaiserValue {
	return { kind: RaiserValueKind.Nil, intVal: 0, floatVal: 0.0 };
}

export function raiserBool(b: boolean): RaiserValue {
	let v = 0;
	if (b) { v = 1; }
	return { kind: RaiserValueKind.Bool, intVal: v, floatVal: 0.0 };
}

export function raiserInt(n: int64): RaiserValue {
	return { kind: RaiserValueKind.Int, intVal: n, floatVal: 0.0 };
}

export function raiserFloat(f: number): RaiserValue {
	return { kind: RaiserValueKind.Float, intVal: 0, floatVal: f };
}

export type RaiserConst = RaiserValue | string;

export function constKindOf(c: RaiserConst): RaiserValueKind {
	return typeof c == "string" ? RaiserValueKind.String : c.kind;
}

export function constValueOf(c: RaiserConst): RaiserValue {
	if (typeof c == "string") throw new Error(`internal: the text constant '${c}' is read as a value before its function is placed in an image`);
	return c;
}

export function constTextOf(c: RaiserConst): string {
	if (typeof c != "string") throw new Error(`internal: a constant of value kind ${c.kind} is read as text`);
	return c;
}

export function raiserArray(handle: int64): RaiserValue {
	return { kind: RaiserValueKind.Array, intVal: handle, floatVal: 0.0 };
}

export function raiserObject(handle: int64): RaiserValue {
	return { kind: RaiserValueKind.Object, intVal: handle, floatVal: 0.0 };
}

export function raiserFuture(handle: int64): RaiserValue {
	return { kind: RaiserValueKind.Future, intVal: handle, floatVal: 0.0 };
}

export function raiserRegAddr(slot: int64): RaiserValue {
	return { kind: RaiserValueKind.RegAddr, intVal: slot, floatVal: 0.0 };
}

export function raiserElemAddr(handle: int64, index: int64): RaiserValue {
	return { kind: RaiserValueKind.ElemAddr, intVal: handle, floatVal: index as number };
}

// floatVal holds the field name's constant handle.
export function raiserFieldAddrAt(handle: int64, nameHandle: int64): RaiserValue {
	return { kind: RaiserValueKind.FieldAddr, intVal: handle, floatVal: nameHandle as number };
}

export function fieldAddrName(v: RaiserValue): string {
	return constText(v.floatVal as int64);
}

export function kindFitsClass(kind: RaiserValueKind, cls: RaiserRegClass): boolean {
	return match (kind) {
		RaiserValueKind.Int => cls == RaiserRegClass.Word,
		RaiserValueKind.Float => cls == RaiserRegClass.Float,
		RaiserValueKind.Bool => cls == RaiserRegClass.Bool,
		RaiserValueKind.Nil => cls == RaiserRegClass.Ref || cls == RaiserRegClass.Dyn,
		RaiserValueKind.String | RaiserValueKind.Array | RaiserValueKind.Object | RaiserValueKind.Future | RaiserValueKind.BigInt | RaiserValueKind.Address => cls == RaiserRegClass.Ref,
		RaiserValueKind.Box => cls == RaiserRegClass.Dyn,
		RaiserValueKind.RegAddr | RaiserValueKind.GlobalAddr | RaiserValueKind.ElemAddr | RaiserValueKind.FieldAddr => false,
		_ => { throw new Error(`internal: value kind ${kind} has no register class`); },
	};
}

export function holdsCount(kind: RaiserValueKind): boolean {
	return kind >= RaiserValueKind.String && kind != RaiserValueKind.ElemAddr && kind != RaiserValueKind.FieldAddr && kind != RaiserValueKind.Address;
}

// --- String Heap ---
// A string is an msString value (len, payload) in VM memory, and its handle is the address of that value with the heap
// kind in the low bits. A run-time string is a counted cell on the strand's VmMemory; a constant sits in its image's
// constant segment, append-only and freed with the image, or in the frozen block of one-character texts. Read-only
// operations run the string runtime on the stored value in place.

function constMemoryHandle(at: int64): int64 {
	return at | (RaiserHeapKind.ConstString as int64);
}

function heapTextHandle(at: int64): int64 {
	return at | (RaiserHeapKind.String as int64);
}

@inline
function textAddress(handle: int64): int64 {
	return handle - handleTag(handle);
}

// One handle per text in an image, so two different constant handles of one image are different texts.
export function constTextHandle(index: Map<string, int64>, memory: VmMemory, text: string): int64 {
	if (text.byteLength == 0) return emptyTextHandle();
	if (text.byteLength == 1) return asciiCharString(text.charCodeAt(0) as int64).intVal;
	const known = index.get(text);
	if (known != null) return known;
	const handle = constMemoryHandle(allocConstText(memory, text));
	index.set(text, handle);
	return handle;
}

export function isFrozenConstant(handle: int64): boolean {
	return handleTag(handle) == (RaiserHeapKind.ConstString as int64) && isFrozenText(textAddress(handle));
}

export function asciiCharString(byte: int64): RaiserValue {
	return { kind: RaiserValueKind.String, intVal: constMemoryHandle(asciiText(byte)), floatVal: 0.0 };
}

@inline
export function bothInternedConstants(a: int64, b: int64): boolean {
	return handleTag(a) == (RaiserHeapKind.ConstString as int64) && handleTag(b) == (RaiserHeapKind.ConstString as int64);
}

function constText(handle: int64): string {
	return textLoad(textAddress(handle));
}

function isConstHandle(handle: int64): boolean {
	return handleHeapKind(handle) == RaiserHeapKind.ConstString;
}

function isTextHandle(handle: int64): boolean {
	const kind = handleHeapKind(handle);
	return kind == RaiserHeapKind.String || kind == RaiserHeapKind.ConstString;
}

// The stored value a handle names; a handle that names no string reads as the empty constant, like a non-String value.
function textOf(handle: int64): int64 {
	return isTextHandle(handle) ? textAddress(handle) : EMPTY_TEXT;
}

// The byte array a placed asBytes handed out for this string, or 0. A borrowed view in the C runtime, so
// the string holds the only count and frees the array with itself; the array stays when the text changes
// and is refilled by the next asBytes.
export function stringBytesHandle(arr: RaiserArrayHeap, str: RaiserValue): int64 {
	const held = arr.stringBytes.get(str.intVal);
	return held != null ? held : 0;
}

export function setStringBytesHandle(arr: RaiserArrayHeap, str: RaiserValue, bytes: int64): void {
	arr.stringBytes.set(str.intVal, bytes);
}

export function stringBytesHandles(arr: RaiserArrayHeap): int64[] {
	const held: int64[] = [];
	for (const h of arr.stringBytes.values()) if (h != 0) held.push(h);
	return held;
}

// Module constants and field names are interned, so reading one needs no heap.
export function constStringText(v: RaiserValue): string {
	if (v.kind != RaiserValueKind.String || !isConstHandle(v.intVal)) throw new Error("internal: a module constant must be an interned string");
	return constText(v.intVal);
}

export function emptyTextHandle(): int64 {
	return constMemoryHandle(EMPTY_TEXT);
}

export function heapAllocString(arr: RaiserArrayHeap, text: string): RaiserValue {
	if (text.byteLength == 0) return { kind: RaiserValueKind.String, intVal: emptyTextHandle(), floatVal: 0.0 };
	return { kind: RaiserValueKind.String, intVal: heapTextHandle(allocHeapText(arr.mem, text, OWNED_BY_RECEIVER_RC as int64)), floatVal: 0.0 };
}

// A string the host stores into a container it built: the container holds the first count.
export function heapAllocStoredString(arr: RaiserArrayHeap, text: string): RaiserValue {
	const v = heapAllocString(arr, text);
	if (!isConstHandle(v.intVal)) setTextRc(textAddress(v.intVal), 1);
	return v;
}

export const BIGINT_TYPE_INDEX: int64 = -4;

export function isBigIntCell(handle: int64): boolean {
	return handleHeapKind(handle) == RaiserHeapKind.String && cellTypeIndex(textAddress(handle)) == BIGINT_TYPE_INDEX;
}

export function heapAllocBigInt(arr: RaiserArrayHeap, text: string): RaiserValue {
	return { kind: RaiserValueKind.BigInt, intVal: heapTextHandle(allocHeapText(arr.mem, text, OWNED_BY_RECEIVER_RC as int64, BIGINT_TYPE_INDEX)), floatVal: 0.0 };
}

export function heapBigIntText(arr: RaiserArrayHeap, v: RaiserValue): string {
	if (v.kind != RaiserValueKind.BigInt) throw new Error(`internal: a bigint read met a value of kind ${v.kind}`);
	return textLoad(textAddress(v.intVal));
}

function bigIntEquals(a: RaiserValue, b: RaiserValue): boolean {
	return a.intVal == b.intVal || textEquals(textAddress(a.intVal), textAddress(b.intVal));
}

// A value that is not a String reads as "", the way an unset text field always did.
export function heapStringText(arr: RaiserArrayHeap, v: RaiserValue): string {
	if (v.kind != RaiserValueKind.String) return "";
	return textLoad(textOf(v.intVal));
}

// The operations below read a string where it lives and never hand its text out as an owned copy.

function textOfValue(v: RaiserValue): int64 {
	return v.kind == RaiserValueKind.String ? textOf(v.intVal) : EMPTY_TEXT;
}

export function heapStringEquals(arr: RaiserArrayHeap, a: RaiserValue, b: RaiserValue): boolean {
	if (a.intVal == b.intVal) return true;
	return textEquals(textOfValue(a), textOfValue(b));
}

export function heapStringLess(arr: RaiserArrayHeap, a: RaiserValue, b: RaiserValue): boolean {
	return textLess(textOfValue(a), textOfValue(b));
}

export function heapStringLessEq(arr: RaiserArrayHeap, a: RaiserValue, b: RaiserValue): boolean {
	return textLessEq(textOfValue(a), textOfValue(b));
}

export function heapStringLength(arr: RaiserArrayHeap, v: RaiserValue): int64 {
	return textLength(textOfValue(v));
}

export function heapStringByteLength(arr: RaiserArrayHeap, v: RaiserValue): int64 {
	return textByteLength(textOfValue(v));
}

export function heapStringDataAt(v: RaiserValue): int64 {
	return textDataAt(textOfValue(v));
}

export function heapAllocStringUnfilled(arr: RaiserArrayHeap, len: int64): RaiserValue {
	if (len == 0) return { kind: RaiserValueKind.String, intVal: emptyTextHandle(), floatVal: 0.0 };
	return { kind: RaiserValueKind.String, intVal: heapTextHandle(allocHeapTextToFill(arr.mem, len, OWNED_BY_RECEIVER_RC as int64)), floatVal: 0.0 };
}

export function heapAllocStringOfBytes(arr: RaiserArrayHeap, at: int64, len: int64): RaiserValue {
	const text = heapAllocStringUnfilled(arr, len);
	copyBytes(heapStringDataAt(text), at, len);
	return text;
}

export function heapStringSlice(arr: RaiserArrayHeap, v: RaiserValue, start: int32, end: int32): string {
	return textSlice(textOfValue(v), start, end);
}

export function heapStringSliceEquals(v: RaiserValue, start: int64, end: int64, other: RaiserValue): boolean {
	return textSliceEquals(textOfValue(v), start, end, textOfValue(other));
}

export function heapHandleSliceEquals(h: int64, start: int64, end: int64, other: int64): boolean {
	return textSliceEquals(textOf(h), start, end, textOf(other));
}

function concatText(arr: RaiserArrayHeap, a: int64, b: int64): int64 {
	if (textByteLength(a) + textByteLength(b) == 0) return emptyTextHandle();
	return heapTextHandle(textConcat(arr.mem, a, b, OWNED_BY_RECEIVER_RC as int64));
}

export function heapConcat(arr: RaiserArrayHeap, a: RaiserValue, b: RaiserValue): RaiserValue {
	return { kind: RaiserValueKind.String, intVal: concatText(arr, textOfValue(a), textOfValue(b)), floatVal: 0.0 };
}

// Appends in place to a heap string; the caller has checked that the destination is
// held once and that the suffix is not the destination itself.
export function heapAppend(arr: RaiserArrayHeap, dst: int64, suffix: RaiserValue): void {
	textAppend(arr.mem, textAddress(dst), textOfValue(suffix));
}

export function heapStringHeldOnce(arr: RaiserArrayHeap, v: RaiserValue): boolean {
	return handleHeapKind(v.intVal) == RaiserHeapKind.String && textRc(textAddress(v.intVal)) == 1;
}

// The handle forms of the readers above, for an operand a typed Ref register holds: a handle that names no
// string reads as "" like a non-String value.
export function heapConcatHandles(arr: RaiserArrayHeap, a: int64, b: int64): int64 {
	return concatText(arr, textOf(a), textOf(b));
}

export function heapAppendHandle(arr: RaiserArrayHeap, dst: int64, suffix: int64): void {
	textAppend(arr.mem, textAddress(dst), textOf(suffix));
}

export function heapHandleHeldOnce(arr: RaiserArrayHeap, h: int64): boolean {
	return handleHeapKind(h) == RaiserHeapKind.String && textRc(textAddress(h)) == 1;
}

// -1 outside the text, the way msStringByteAt answers.
export function heapHandleCharCodeAt(arr: RaiserArrayHeap, h: int64, idx: int64): int64 {
	return textCharCodeAt(textOf(h), idx);
}

export function heapHandleLength(h: int64): int64 {
	return textLength(textOf(h));
}

export function heapHandleByteAt(arr: RaiserArrayHeap, h: int64, idx: int64): int64 {
	return textByteAt(textOf(h), idx);
}

export function heapStringLive(arr: RaiserArrayHeap): number {
	return heapStringHandles(arr).length;
}

// The handle of every live string cell on the heap, for the ledger.
export function heapStringHandles(arr: RaiserArrayHeap): int64[] {
	const handles: int64[] = [];
	for (const block of liveCellBlocks(arr.mem)) {
		const cell = block + refBlockOffset(8);
		const typeIndex = cellTypeIndex(cell);
		if (typeIndex < 0 && typeIndex != SEQ_TYPE_INDEX && typeIndex != BOX_TYPE_INDEX) handles.push(heapTextHandle(cell));
	}
	return handles;
}

// The handle of every live typed array cell on the heap, for the ledger.
export function heapSeqHandles(arr: RaiserArrayHeap): int64[] {
	const handles: int64[] = [];
	for (const block of liveCellBlocks(arr.mem)) {
		const cell = block + refBlockOffset(8);
		if (cellTypeIndex(cell) == SEQ_TYPE_INDEX) handles.push(cell | (RaiserHeapKind.Seq as int64));
	}
	return handles;
}

// The handle of every live object cell on the heap, for the ledger.
export function heapObjectCellHandles(arr: RaiserArrayHeap): int64[] {
	const handles: int64[] = [];
	for (const block of liveCellBlocks(arr.mem)) {
		const cell = block + refBlockOffset(8);
		if (cellTypeIndex(cell) >= 0) handles.push(objectCellHandle(cell));
	}
	return handles;
}

export function stringHandleRc(handle: int64): int64 {
	return textRc(textAddress(handle));
}

// --- Accessors ---

export function raiserToInt(v: RaiserValue): number {
	return v.intVal as number;
}

export function raiserToFloat(v: RaiserValue): number {
	if (v.kind == RaiserValueKind.Float) return v.floatVal;
	return v.intVal as float64;
}

// A Dyn register holds a box; every generic operation reads its operand through the box.
export function readDyn(arr: RaiserArrayHeap, v: RaiserValue): RaiserValue {
	if (v.kind == RaiserValueKind.Box) return heapBoxValue(arr, v.intVal);
	return v;
}

export function raiserToBool(arr: RaiserArrayHeap, v: RaiserValue): boolean {
	return match (v.kind) {
		RaiserValueKind.Box => raiserToBool(arr, heapBoxValue(arr, v.intVal)),
		RaiserValueKind.Nil => false,
		RaiserValueKind.Bool | RaiserValueKind.Int => v.intVal != 0,
		RaiserValueKind.Float => v.floatVal != 0.0 && v.floatVal == v.floatVal,
		RaiserValueKind.String => heapStringLength(arr, v) > 0,
		RaiserValueKind.BigInt => !bigIsZero(heapBigIntText(arr, v)),
		RaiserValueKind.Array | RaiserValueKind.Object | RaiserValueKind.Future | RaiserValueKind.Address => true,
		RaiserValueKind.RegAddr | RaiserValueKind.GlobalAddr | RaiserValueKind.ElemAddr | RaiserValueKind.FieldAddr => true,
	};
}

export function raiserIsNil(v: RaiserValue): boolean {
	return v.kind == RaiserValueKind.Nil;
}

// --- Equality ---

export function raiserEqual(arr: RaiserArrayHeap, left: RaiserValue, right: RaiserValue): boolean {
	const a = readDyn(arr, left);
	const b = readDyn(arr, right);
	if (a.kind != b.kind) return false;
	return match (a.kind) {
		RaiserValueKind.Nil => true,
		RaiserValueKind.Bool | RaiserValueKind.Int | RaiserValueKind.Array | RaiserValueKind.Object | RaiserValueKind.Address => a.intVal == b.intVal,
		RaiserValueKind.Float => a.floatVal == b.floatVal,
		RaiserValueKind.String => heapStringEquals(arr, a, b),
		RaiserValueKind.BigInt => bigIntEquals(a, b),
		_ => false,
	};
}

// --- Debug ---

export function raiserToString(arr: RaiserArrayHeap, v: RaiserValue): string {
	return match (v.kind) {
		RaiserValueKind.Box => raiserToString(arr, heapBoxValue(arr, v.intVal)),
		RaiserValueKind.Nil => "null",
		RaiserValueKind.Bool => { if (v.intVal != 0) { return "true"; } else { return "false"; } },
		RaiserValueKind.Int => `${v.intVal}`,
		RaiserValueKind.Float => `${v.floatVal}`,
		RaiserValueKind.String => heapStringText(arr, v),
		RaiserValueKind.BigInt => bigToString(heapBigIntText(arr, v), 10),
		RaiserValueKind.Array => "[array]",
		RaiserValueKind.Object => "[object]",
		RaiserValueKind.Address => `[address ${addressOfHandle(v.intVal)}]`,
		_ => "?",
	};
}

// --- Tests ---
function testConstant(index: Map<string, int64>, memory: VmMemory, text: string): RaiserValue {
	return { kind: RaiserValueKind.String, intVal: constTextHandle(index, memory, text), floatVal: 0.0 };
}

test "a text interned twice in one image is one constant handle, so two different constant handles of an image are different texts" {
	const index = new Map<string, int64>();
	const memory = createVmMemory();
	const circle = constTextHandle(index, memory, "circle");
	const rect = constTextHandle(index, memory, "rect");
	assert constTextHandle(index, memory, "circ" + "le") == circle;
	assert circle != rect && bothInternedConstants(circle, rect);
	const arr = createArrayHeap();
	assert !bothInternedConstants(circle, heapAllocString(arr, "circle").intVal);
}

test "a one-character ASCII constant is the frozen text asciiCharString hands out, and the empty constant is the empty text, in every image" {
	const index = new Map<string, int64>();
	const memory = createVmMemory();
	for (let byte: int64 = 0; byte < 0x80; byte += 1) {
		const text = String.fromCharCode(byte as int32);
		assert constTextHandle(index, memory, text) == asciiCharString(byte).intVal && constStringText(asciiCharString(byte)) == text;
		assert isFrozenConstant(asciiCharString(byte).intVal);
	}
	assert constTextHandle(index, memory, "") == emptyTextHandle() && heapAllocString(createArrayHeap(), "").intVal == emptyTextHandle();
	assert index.size == 0 && !isFrozenConstant(constTextHandle(index, memory, "ab"));
}

test "nil" {
	const v = raiserNil();
	assert v.kind == RaiserValueKind.Nil;
	assert raiserIsNil(v);
	assert !raiserToBool(createArrayHeap(), v);
}

test "bool true" {
	const v = raiserBool(true);
	assert v.kind == RaiserValueKind.Bool;
	assert v.intVal == 1;
	assert raiserToBool(createArrayHeap(), v);
}

test "bool false" {
	const v = raiserBool(false);
	assert v.kind == RaiserValueKind.Bool;
	assert v.intVal == 0;
	assert !raiserToBool(createArrayHeap(), v);
}

test "int" {
	const v = raiserInt(42);
	assert v.kind == RaiserValueKind.Int;
	assert raiserToInt(v) == 42;
	assert raiserToBool(createArrayHeap(), v);
}

test "int zero is falsy" {
	const v = raiserInt(0);
	assert !raiserToBool(createArrayHeap(), v);
}

test "float" {
	const v = raiserFloat(3.14);
	assert v.kind == RaiserValueKind.Float;
	assert v.floatVal == 3.14;
}

test "float NaN, 0 and -0 are falsy" {
	const zero = 0.0;
	assert !raiserToBool(createArrayHeap(), raiserFloat(zero / zero));
	assert !raiserToBool(createArrayHeap(), raiserFloat(zero));
	assert !raiserToBool(createArrayHeap(), raiserFloat(-zero));
	assert raiserToBool(createArrayHeap(), raiserFloat(0.5));
}

test "int to float conversion" {
	const v = raiserInt(5);
	assert raiserToFloat(v) == 5.0;
}

test "nil equals nil" { assert raiserEqual(createArrayHeap(), raiserNil(), raiserNil()); }

test "int equals same int" { assert raiserEqual(createArrayHeap(), raiserInt(42), raiserInt(42)); }

test "int not equals different int" { assert !raiserEqual(createArrayHeap(), raiserInt(1), raiserInt(2)); }

test "different kinds not equal" {
	assert !raiserEqual(createArrayHeap(), raiserInt(0), raiserNil());
	assert !raiserEqual(createArrayHeap(), raiserInt(1), raiserBool(true));
}

test "bool equality" {
	assert raiserEqual(createArrayHeap(), raiserBool(true), raiserBool(true));
	assert !raiserEqual(createArrayHeap(), raiserBool(true), raiserBool(false));
}

test "nil prints as null" { assert raiserToString(createArrayHeap(), raiserNil()) == "null"; }

test "true" { assert raiserToString(createArrayHeap(), raiserBool(true)) == "true"; }

test "false" { assert raiserToString(createArrayHeap(), raiserBool(false)) == "false"; }

test "int" { assert raiserToString(createArrayHeap(), raiserInt(42)) == "42"; }

test "array" { assert raiserToString(createArrayHeap(), raiserArray(0)) == "[array]"; }

// --- Array Heap ---
// Every array is a cell in VM memory (vmSeq.ms) and its handle is the address of the cell: a Word, Float or Bool element
// as raw bits at the width its type has, a Ref element as its handle (0 is nil), a Dyn element as 16 bytes of kind and
// payload. Reference semantics (shared handle). A view holds only the array it stands on, as `base`.
export interface RaiserArrayHeap {
	mem: VmMemory;
	stringBytes: HashMap<int64, int64>;
	seqViews: HashMap<int64, int64[]>;
	orcRoots: int64[];
	orcThreshold: number;
	futures: RaiserFutureCounts | null;
	unowned: HashMap<int64, int32>;  // per object: the Unowned<T> edges that point at it; an object with none has no entry
	husks: HashMap<int64, boolean>;  // destroyed objects kept until the last Unowned<T> edge to them goes
	dying: HashMap<int64, boolean>;  // objects whose last strong reference went and whose cell is not freed yet
	types: Readonly<RaiserClassType[]>;   // the image's class types, which a cell's header indexes
}

// The counts of the VM's future table, which every heap of that VM shares, so a future held in a register, a
// cell or a copy is counted as C counts an msFuture. A count that reaches zero queues the handle on `dead`
// for the VM to destroy; a heap with no table (a host or test heap) leaves futures uncounted.
export interface RaiserFutureCounts {
	rc: int32[];
	gen: int32[];
	dead: int64[];
	color: int32[];   // per slot, as an object's color: the collector's color and the root position, ORC_COLOR_MASK and ORC_ROOT_SHIFT
	edges: RaiserFutureEdges | null;
}

// The counted references a future holds, which the VM that owns the table enumerates for the cycle collector:
// its value and error, and what each pending `.then` holds. `at` is the handle of edge `index`, 0 when that edge
// holds nothing the collector can reach; `clear` drops edge `index` without releasing it, as a collected object's slot is.
export interface RaiserFutureEdges {
	count: (handle: int64) => int32;
	at: (handle: int64, index: int32) => int64;
	clear: (handle: int64, index: int32) => void;
}

export function createFutureCounts(): RaiserFutureCounts {
	return { rc: [] as int32[], gen: [] as int32[], dead: [] as int64[], color: [] as int32[], edges: null };
}

const FUTURE_SLOT_MASK: int64 = 0xFFFFFFFF;

export function futureHandle(slot: int64, gen: int32): int64 {
	return makeHandle(slot | ((gen as int64) << 32), RaiserHeapKind.Future);
}

export function futureSlot(handle: int64): int64 {
	return handleIndex(handle) & FUTURE_SLOT_MASK;
}

export function futureGen(handle: int64): int32 {
	return (handleIndex(handle) >> 32) as int32;
}

export function futureHandleLive(counts: RaiserFutureCounts, handle: int64): boolean {
	const at = futureSlot(handle);
	return at < counts.gen.length && counts.gen[at] == futureGen(handle);
}

function countedFutureSlot(counts: RaiserFutureCounts, handle: int64): int64 {
	if (!futureHandleLive(counts, handle) || counts.rc[futureSlot(handle)] <= 0) throw new Error(`internal: future handle ${handle} is counted after its last reference was released`);
	return futureSlot(handle);
}

export function futureCountUp(counts: RaiserFutureCounts, handle: int64): void {
	counts.rc[countedFutureSlot(counts, handle)] += 1;
}

export function futureCountDown(counts: RaiserFutureCounts, handle: int64): void {
	const at = countedFutureSlot(counts, handle);
	counts.rc[at] -= 1;
	if (counts.rc[at] == 0) counts.dead.push(handle);
}

function futureIncref(arrHeap: RaiserArrayHeap, handle: int64): void {
	const counts = arrHeap.futures;
	if (counts != null) futureCountUp(counts, handle);
}

function futureDecref(arrHeap: RaiserArrayHeap, handle: int64): void {
	const counts = arrHeap.futures;
	if (counts != null) futureCountDown(counts, handle);
}

export const ORC_DEFAULT_THRESHOLD = 128;

export const OWNED_BY_RECEIVER_RC: int32 = 1;

export function createArrayHeap(types: Readonly<RaiserClassType[]> = NO_CLASS_TYPES): RaiserArrayHeap {
	const orcRoots: int64[] = [];
	return { mem: createVmMemory(), stringBytes: new HashMap<int64, int64>(), seqViews: new HashMap<int64, int64[]>(), orcRoots, orcThreshold: ORC_DEFAULT_THRESHOLD, futures: null, unowned: new HashMap<int64, int32>(), husks: new HashMap<int64, boolean>(), dying: new HashMap<int64, boolean>(), types };
}

@inline
export function isSeqHandle(handle: int64): boolean {
	return (handle & HEAP_KIND_MASK) == (RaiserHeapKind.Seq as int64);
}

@inline
export function seqCellOf(handle: int64): int64 {
	return (handle >> HEAP_KIND_BITS) << HEAP_KIND_BITS;
}

// A Seq-tagged handle is a cell; an array cell carries SEQ_TYPE_INDEX in its header and an object cell its class's table index.
export function isObjectCell(handle: int64): boolean {
	return isSeqHandle(handle) && cellTypeIndex(seqCellOf(handle)) >= 0;
}

export function heapAllocArray(heap: RaiserArrayHeap): int64 {
	return heapAllocArrayOf(heap, RaiserRegClass.Dyn);
}


export function heapAllocArrayOf(heap: RaiserArrayHeap, elemClass: RaiserRegClass, width: ElemWidth = ElemWidth.Wide): int64 {
	const stored = elemClass == RaiserRegClass.Bool ? ElemWidth.U8 : elemClass == RaiserRegClass.Float ? (width == ElemWidth.F32 ? ElemWidth.F32 : ElemWidth.Wide) : elemClass == RaiserRegClass.Word && width != ElemWidth.F32 ? width : ElemWidth.Wide;
	return seqNew(heap.mem, elemClass, stored, false, false, OWNED_BY_RECEIVER_RC as int64) | (RaiserHeapKind.Seq as int64);
}

// A new empty array whose elements are `stride`-byte blocks laid out in the array's own memory.
export function heapAllocBlockArray(heap: RaiserArrayHeap, stride: int64, partsType: int64 = 0): int64 {
	return seqNewBlock(heap.mem, stride, OWNED_BY_RECEIVER_RC as int64, partsType) | (RaiserHeapKind.Seq as int64);
}

// The byte offsets of the counted string handles inside each element of a block array: empty for an element of scalars.
export function blockParts(types: Readonly<RaiserClassType[]>, c: int64): Readonly<int32[]> {
	const type = seqBlockType(c);
	return type == 0 ? NO_PARTS : classTypeAt(types, (type - 1) as int32).parts;
}

const NO_PARTS: Readonly<int32[]> = [];

// Counts the strings at `parts` of the element at `at`, which another holder of that element now shares.
export function blockHoldAt(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, parts: Readonly<int32[]>, at: int64): void {
	for (const part of parts) {
		const string = ld64(at + (part as int64));
		if (string != 0) rcIncrefHandle(arrHeap, objHeap, string);
	}
}

// Releases the strings at `parts` of the element at `at`, which its holder stops holding.
export function blockReleaseAt(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, parts: Readonly<int32[]>, at: int64): void {
	for (const part of parts) {
		const string = ld64(at + (part as int64));
		if (string != 0) rcDecrefHandle(arrHeap, objHeap, string);
	}
}

export function blockHoldParts(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, c: int64, start: int64, count: int64): void {
	const parts = blockParts(arrHeap.types, c);
	if (parts.length == 0) return;
	for (let i = start; i < start + count; i += 1) blockHoldAt(arrHeap, objHeap, parts, seqElemAddr(c, i));
}

export function blockReleaseParts(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, c: int64, start: int64, count: int64): void {
	const parts = blockParts(arrHeap.types, c);
	if (parts.length == 0) return;
	for (let i = start; i < start + count; i += 1) blockReleaseAt(arrHeap, objHeap, parts, seqElemAddr(c, i));
}

// The string handles the elements of a block array hold, for a walk that counts them.
export function blockHeldStrings(types: Readonly<RaiserClassType[]>, c: int64): RaiserValue[] {
	const out: RaiserValue[] = [];
	const parts = blockParts(types, c);
	if (parts.length == 0) return out;
	const n = seqLen(c) as int64;
	for (let i: int64 = 0; i < n; i += 1) {
		const at = seqElemAddr(c, i);
		for (const part of parts) {
			const string = ld64(at + (part as int64));
			if (string != 0) out.push(handleValue(string));
		}
	}
	return out;
}

export function heapArrayIsBlock(heap: RaiserArrayHeap, handle: int64): boolean {
	return seqIsBlock(seqCellOf(handle));
}

// Appends `count` elements of the block array `from`, starting at `start`, to the block array `into` of the same stride.
export function heapArrayAppendBlocks(heap: RaiserArrayHeap, into: int64, from: int64, start: int64, count: int64): void {
	const to = seqCellOf(into);
	const src = seqCellOf(from);
	if (count <= 0) return;
	const old = seqLen(to) as int64;
	seqSetLenUnfilled(heap.mem, to, old + count);
	copyBytes(seqElemAddr(to, old), seqElemAddr(src, start), count * seqStride(src));
}

export function heapAllocBytes(heap: RaiserArrayHeap, len: int64): int64 {
	const handle = heapAllocArrayOf(heap, RaiserRegClass.Word, ElemWidth.U8);
	seqSetLenUnfilled(heap.mem, seqCellOf(handle), len);
	return handle;
}

export function heapAllocBytesOf(heap: RaiserArrayHeap, at: int64, len: int64): int64 {
	const handle = heapAllocArrayOf(heap, RaiserRegClass.Word, ElemWidth.U8);
	heapArrayAssignBytes(heap, handle, at, len);
	return handle;
}

export function heapArrayAssignBytes(heap: RaiserArrayHeap, handle: int64, at: int64, len: int64): void {
	const c = seqCellOf(handle);
	seqSetLenUnfilled(heap.mem, c, len);
	copyBytes(seqDataAt(c), at, len);
}

// A view (a slice) owns no elements: it stands on the plain array it views, which it keeps alive through RC, the
// collector and copyGraph.
export function heapAllocView(heap: RaiserArrayHeap, base: RaiserValue, off: int64, len: int32): int64 {
	return heldView(heap, base, seqNewView(heap.mem, seqCellOf(base.intVal), base.intVal, off, len as int64, OWNED_BY_RECEIVER_RC as int64) | (RaiserHeapKind.Seq as int64));
}

// A view of a byte array as `len` elements of `cls` and `width`, starting `byteOff` bytes into its payload.
export function heapAllocViewAs(heap: RaiserArrayHeap, base: RaiserValue, byteOff: int64, len: int64, cls: RaiserRegClass, width: ElemWidth): int64 {
	return heldView(heap, base, seqNewViewAs(heap.mem, seqCellOf(base.intVal), base.intVal, byteOff, len, OWNED_BY_RECEIVER_RC as int64, cls, width) | (RaiserHeapKind.Seq as int64));
}

function heldView(heap: RaiserArrayHeap, base: RaiserValue, view: int64): int64 {
	const held = heap.seqViews.get(base.intVal);
	if (held == null) {
		const list: int64[] = [view];
		heap.seqViews.set(base.intVal, list);
	} else {
		held.push(view);
	}
	return view;
}

export function heapArrayIsView(heap: RaiserArrayHeap, handle: int64): boolean {
	return seqBase(seqCellOf(handle)) != 0;
}

// The array a view stands on, or the array itself.
export function arrayBaseOf(heap: RaiserArrayHeap, handle: int64): int64 {
	const base = seqBase(seqCellOf(handle));
	return base != 0 ? base : handle;
}

export function heapArrayClass(heap: RaiserArrayHeap, handle: int64): RaiserRegClass {
	return seqClass(seqCellOf(handle));
}

export function heapArrayCyclic(heap: RaiserArrayHeap, handle: int64): boolean {
	return seqCyclic(seqCellOf(arrayBaseOf(heap, handle)));
}

export function heapArrayUncounted(heap: RaiserArrayHeap, handle: int64): boolean {
	return seqUncounted(seqCellOf(arrayBaseOf(heap, handle)));
}

export function heapArrayUnowned(heap: RaiserArrayHeap, handle: int64): boolean {
	return seqUnowned(seqCellOf(arrayBaseOf(heap, handle)));
}

export function heapUnownedRc(heap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64, up: boolean): void {
	if (handle == 0) return;
	const left = (heap.unowned.has(handle) ? heap.unowned.get(handle)! : 0) + (up ? 1 : -1);
	if (left != 0) {
		heap.unowned.set(handle, left);
		return;
	}
	heap.unowned.delete(handle);
	if (heap.husks.size > 0 && heap.husks.delete(handle)) rcFreeHandle(heap, objHeap, handle);
}

export function heapUnownedElements(heap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64, from: number, up: boolean): void {
	const c = seqCellOf(handle);
	for (let i = from; i < seqLen(c); i += 1) heapUnownedRc(heap, objHeap, seqLoad(c, i), up);
}

// A destroyed object that Unowned<T> edges still point at keeps its cell until the last of them goes.
export function heapKeepsHusk(heap: RaiserArrayHeap, handle: int64): boolean {
	if (heap.unowned.size == 0 || !heap.unowned.has(handle)) return false;
	heap.husks.set(handle, true);
	return true;
}

export function heapIsHusk(heap: RaiserArrayHeap, handle: int64): boolean {
	return heap.husks.size > 0 && heap.husks.has(handle);
}

// An object is dead to its Unowned<T> edges from the moment its last strong reference goes until its cell is
// freed, and as a husk after that.
export function heapIsDeadToEdges(heap: RaiserArrayHeap, handle: int64): boolean {
	return (heap.dying.size > 0 && heap.dying.has(handle)) || heapIsHusk(heap, handle);
}

// A new empty array in `dst` of the element class, width and flags of the array `source` (or the one it stands on) in `src`.
export function heapAllocArrayLike(dst: RaiserArrayHeap, src: RaiserArrayHeap, source: int64): int64 {
	const base = seqCellOf(arrayBaseOf(src, source));
	if (seqIsBlock(base)) return heapAllocBlockArray(dst, seqStride(base), seqBlockType(base));
	const handle = heapAllocArrayOf(dst, seqClass(base), seqWidth(base));
	heapArraySetFlags(dst, handle, seqCyclic(base), seqUncounted(base), seqUnowned(base));
	return handle;
}

export function heapArrayRc(heap: RaiserArrayHeap, handle: int64): int32 {
	return cellRc(seqCellOf(handle)) as int32;
}

export function heapArraySetRc(heap: RaiserArrayHeap, handle: int64, rc: int32): void {
	setCellRc(seqCellOf(handle), rc as int64);
}

export function heapArraySetFlags(heap: RaiserArrayHeap, handle: int64, cyclic: boolean, uncounted: boolean, unowned: boolean): void {
	seqSetFlags(seqCellOf(handle), cyclic, uncounted, unowned);
}

// The number of values the array holds: its elements, or the one array a Dyn view stands on.
export function arrayHeldCount(heap: RaiserArrayHeap, handle: int64): number {
	return seqLen(seqCellOf(handle));
}

// Whether any held value can be a heap reference.
export function arrayHoldsHandles(heap: RaiserArrayHeap, handle: int64): boolean {
	const c = seqCellOf(handle);
	const cls = seqClass(c);
	return !seqUncounted(c) && (cls == RaiserRegClass.Ref || cls == RaiserRegClass.Dyn);
}

function heldFromWord(cls: RaiserRegClass, w: int64): RaiserValue {
	if (cls == RaiserRegClass.Word) return raiserInt(w);
	if (cls == RaiserRegClass.Float) return raiserFloat(msBitsFloat64(w));
	if (cls == RaiserRegClass.Bool) return raiserBool(w != 0);
	if (cls == RaiserRegClass.Ref) return handleValue(w);
	throw new Error("internal: a typed array cell holds no tagged value");
}

// A Dyn element is two words: the kind with, for an address value, its index or name above the kind byte, and the payload.
const DYN_KIND_MASK: int64 = 255;

function isAddrKind(kind: RaiserValueKind): boolean {
	return kind == RaiserValueKind.ElemAddr || kind == RaiserValueKind.FieldAddr || kind == RaiserValueKind.Address;
}

function dynKindWord(val: RaiserValue): int64 {
	return (val.kind as int64) | (isAddrKind(val.kind) ? (val.floatVal as int64) << 8 : 0);
}

function dynBits(val: RaiserValue): int64 {
	return val.kind == RaiserValueKind.Float ? msFloat64Bits(val.floatVal) : val.intVal;
}

function dynValue(word: int64, bits: int64): RaiserValue {
	const kind = (word & DYN_KIND_MASK) as RaiserValueKind;
	if (kind == RaiserValueKind.Float) return raiserFloat(msBitsFloat64(bits));
	const held: RaiserValue = { kind, intVal: bits, floatVal: isAddrKind(kind) ? (word >> 8) as float64 : 0.0 };
	return held;
}

// The value held at `index`, read in the array's element class.
export function arrayHeldAt(heap: RaiserArrayHeap, handle: int64, index: number): RaiserValue {
	const c = seqCellOf(handle);
	when (mode != "danger") { if (index < 0 || index >= seqLen(c)) throw new Error(`internal: array index ${index} outside its ${seqLen(c)} elements`); }
	if (seqIsBlock(c)) throw new Error("internal: an element of a block array is read at its address, not as a held value");
	if (seqClass(c) == RaiserRegClass.Dyn) return dynValue(seqDynKind(c, index), seqDynBits(c, index));
	return heldFromWord(seqClass(c), seqLoad(c, index));
}

// "" when the array can hold the value, otherwise why it cannot. A view holds what the array it stands on does.
export function arrayRefusal(heap: RaiserArrayHeap, handle: int64, val: RaiserValue): string {
	const cls = seqClass(seqCellOf(arrayBaseOf(heap, handle)));
	if (seqIsBlock(seqCellOf(arrayBaseOf(heap, handle)))) return "internal: a block array holds elements in its own memory, not tagged values";
	if (cls == RaiserRegClass.Dyn) return "";
	if (slotFits(cls, val)) return "";
	return `internal: an array of ${regClassLetter(cls)} elements got a value of kind ${val.kind}`;
}

// Stores a value at `index` without counting: the array takes over the caller's count of it.
export function arrayHeldStore(heap: RaiserArrayHeap, handle: int64, index: number, val: RaiserValue): void {
	const c = seqCellOf(handle);
	const refused = arrayRefusal(heap, handle, val);
	if (refused != "") throw new Error(refused);
	when (mode != "danger") { if (index < 0 || index >= seqLen(c)) throw new Error(`internal: array index ${index} outside its ${seqLen(c)} elements`); }
	if (seqClass(c) == RaiserRegClass.Dyn) {
		seqDynStore(c, index, dynKindWord(val), dynBits(val));
		return;
	}
	seqStore(c, index, slotWord(seqClass(c), val));
}


// Removes `count` held values from `start` without counting: the caller reads and releases them first.
export function arrayHeldRemove(heap: RaiserArrayHeap, handle: int64, start: number, count: number): void {
	seqRemove(seqCellOf(handle), start, count);
}

// Inserts a value at `index` without counting: the array takes over the caller's count of it.
export function arrayHeldInsert(heap: RaiserArrayHeap, handle: int64, index: number, val: RaiserValue): void {
	const refused = arrayRefusal(heap, handle, val);
	if (refused != "") throw new Error(refused);
	const c = seqCellOf(handle);
	if (seqClass(c) == RaiserRegClass.Dyn) {
		seqInsertDyn(heap.mem, c, index, dynKindWord(val), dynBits(val));
		return;
	}
	seqInsert(heap.mem, c, index, slotWord(seqClass(c), val));
}

export function arrayHeldReverse(heap: RaiserArrayHeap, handle: int64): void {
	seqReverse(seqCellOf(handle));
}

function heldLess(heap: RaiserArrayHeap, cls: RaiserRegClass, x: int64, y: int64): boolean {
	if (cls == RaiserRegClass.Float) return msBitsFloat64(x) < msBitsFloat64(y);
	if (cls == RaiserRegClass.Ref) return heapStringLess(heap, handleValue(x), handleValue(y));
	return x < y;
}

// Sorts the held values in place, stable: numbers by value (a NaN compares equal to everything, as the C kernel's
// comparator does) and strings by bytes. "" on success, otherwise why the array cannot be sorted.
export function arrayHeldSort(heap: RaiserArrayHeap, handle: int64): string {
	const c = seqCellOf(handle);
	const cls = seqClass(c);
	if (seqIsBlock(c)) return "internal: sort of an array of blocks";
	if (cls == RaiserRegClass.Dyn) return "internal: sort of an array of tagged values";
	const n = seqLen(c);
	if (cls == RaiserRegClass.Ref) {
		for (let i = 0; i < n; i += 1) {
			if (!isStringHandleTag(handleTag(seqLoad(c, i)))) return "internal: sort of an array whose element is no string";
		}
	}
	const from: int64[] = [];
	const to: int64[] = [];
	for (let i = 0; i < n; i += 1) {
		from.push(seqLoad(c, i));
		to.push(0);
	}
	let width = 1;
	while (width < n) {
		let lo = 0;
		while (lo < n) {
			const mid = lo + width < n ? lo + width : n;
			const hi = lo + 2 * width < n ? lo + 2 * width : n;
			let i = lo;
			let j = mid;
			let k = lo;
			while (i < mid && j < hi) {
				if (heldLess(heap, cls, from[j], from[i])) {
					to[k] = from[j];
					j += 1;
				} else {
					to[k] = from[i];
					i += 1;
				}
				k += 1;
			}
			while (i < mid) {
				to[k] = from[i];
				i += 1;
				k += 1;
			}
			while (j < hi) {
				to[k] = from[j];
				j += 1;
				k += 1;
			}
			lo += 2 * width;
		}
		for (let i = 0; i < n; i += 1) from[i] = to[i];
		width *= 2;
	}
	for (let i = 0; i < n; i += 1) seqStore(c, i, from[i]);
	return "";
}

function isStringHandleTag(tag: int64): boolean {
	return tag == (RaiserHeapKind.String as int64) || tag == (RaiserHeapKind.ConstString as int64);
}

function arrayHeldPush(heap: RaiserArrayHeap, handle: int64, val: RaiserValue): void {
	const refused = arrayRefusal(heap, handle, val);
	if (refused != "") throw new Error(refused);
	const c = seqCellOf(handle);
	if (seqClass(c) == RaiserRegClass.Dyn) {
		seqPushDyn(heap.mem, c, dynKindWord(val), dynBits(val));
		return;
	}
	seqPush(heap.mem, c, slotWord(seqClass(c), val));
}

export function heapArrayLen(heap: RaiserArrayHeap, handle: int64): int32 {
	return seqLen(seqCellOf(handle)) as int32;
}

export function heapArrayGet(heap: RaiserArrayHeap, handle: int64, index: int64): RaiserValue {
	return arrayHeldAt(heap, handle, index as number);
}

export function heapArraySet(heap: RaiserArrayHeap, handle: int64, index: int64, val: RaiserValue): void {
	arrayHeldStore(heap, handle, index as number, val);
}

export function heapArrayPush(heap: RaiserArrayHeap, handle: int64, val: RaiserValue): void {
	arrayHeldPush(heap, handle, val);
}

// The only shrink primitive on the heap: truncate drops references (arena
// regime — no per-value RC), extend pads with the zero of the element class.
export function heapArraySetLen(heap: RaiserArrayHeap, handle: int64, newLen: int64): void {
	seqSetLen(heap.mem, seqCellOf(handle), newLen < 0 ? 0 : newLen);
}

// --- Array Heap Tests ---
test "alloc empty array" {
	const heap = createArrayHeap();
	const h = heapAllocArray(heap);
	assert heapArrayLen(heap, h) == 0;
}

test "push and get" {
	const heap = createArrayHeap();
	const h = heapAllocArray(heap);
	const v1 = raiserInt(10);
	const v2 = raiserInt(20);
	heapArrayPush(heap, h, v1);
	heapArrayPush(heap, h, v2);
	assert heapArrayLen(heap, h) == 2;
	assert heapArrayGet(heap, h, 0).intVal == 10;
	assert heapArrayGet(heap, h, 1).intVal == 20;
}

test "set element" {
	const heap = createArrayHeap();
	const h = heapAllocArray(heap);
	const v0 = raiserInt(0);
	heapArrayPush(heap, h, v0);
	const v42 = raiserInt(42);
	heapArraySet(heap, h, 0, v42);
	assert heapArrayGet(heap, h, 0).intVal == 42;
}

test "multiple arrays independent" {
	const heap = createArrayHeap();
	const h1 = heapAllocArray(heap);
	const h2 = heapAllocArray(heap);
	const v1 = raiserInt(1);
	const v2 = raiserInt(2);
	heapArrayPush(heap, h1, v1);
	heapArrayPush(heap, h2, v2);
	assert heapArrayGet(heap, h1, 0).intVal == 1;
	assert heapArrayGet(heap, h2, 0).intVal == 2;
}

test "array value kind" {
	const v = raiserArray(3);
	assert v.kind == RaiserValueKind.Array;
	assert v.intVal == 3;
	assert raiserToBool(createArrayHeap(), v);
}

// --- Boxes ---
// A box holds one dynamic value for a Dyn register or slot, in a cell of VM memory: the value's kind word and payload,
// as a Dyn array element holds them. It can be shared by any number of registers; under orc its count is the number of
// holders. A box handle carries the Box tag so that a stale word in a register is told from a box without reading memory.

export const BOX_TYPE_INDEX: int64 = -3;
const BOX_CELL_SIZE: int64 = 16;

@inline
function boxCellOf(handle: int64): int64 {
	return (handle >> HEAP_KIND_BITS) << HEAP_KIND_BITS;
}

// The box holds the value's reference; the caller counts it where the heaps are counted.
export function heapAllocBox(heap: RaiserArrayHeap, value: RaiserValue): int64 {
	const cell = newCell(heap.mem, BOX_CELL_SIZE, 8, BOX_TYPE_INDEX, true);
	setCellRc(cell, OWNED_BY_RECEIVER_RC as int64);
	setCellRootIdx(cell, 0);
	st64(cell, dynKindWord(value));
	st64(cell + 8, dynBits(value));
	return cell | (RaiserHeapKind.Box as int64);
}

export function heapBoxValue(heap: RaiserArrayHeap, handle: int64): RaiserValue {
	const cell = boxCellOf(handle);
	return dynValue(ld64(cell), ld64(cell + 8));
}

export function heapBoxSetValue(handle: int64, value: RaiserValue): void {
	const cell = boxCellOf(handle);
	st64(cell, dynKindWord(value));
	st64(cell + 8, dynBits(value));
}

export function heapBoxRc(handle: int64): int32 {
	return cellRc(boxCellOf(handle)) as int32;
}

export function heapBoxSetRc(handle: int64, rc: int32): void {
	setCellRc(boxCellOf(handle), rc as int64);
}

function heapFreeBox(heap: RaiserArrayHeap, handle: int64): void {
	if (!disposeCell(heap.mem, boxCellOf(handle), 8)) throw new Error(`internal: box ${handle} is not a live cell`);
}

// The handle of every live box on the heap, for the ledger.
export function heapBoxHandles(heap: RaiserArrayHeap): int64[] {
	const handles: int64[] = [];
	for (const block of liveCellBlocks(heap.mem)) {
		const cell = block + refBlockOffset(8);
		if (cellTypeIndex(cell) == BOX_TYPE_INDEX) handles.push(cell | (RaiserHeapKind.Box as int64));
	}
	return handles;
}

export function heapBoxLive(heap: RaiserArrayHeap): number {
	return heapBoxHandles(heap).length;
}

// --- Object Heap ---
// Objects live on a side heap like arrays. A slot inside the class layout is named by the
// class and holds one word in its register class: a Word, Float or Bool slot its raw bits, a
// Ref slot its handle (0 is nil), a Dyn slot the index of its value in `values`. A field added
// past the layout carries its name on the object and its value in `values`, after the Dyn slots'.
// Linear scan for field lookup (fast for typical <20 field objects).

export interface RaiserClassType {
	name: string;
	depth: int32;       // the number of ancestors; -1 for a layout that is no class
	display: int64[];   // the ids of the class and its ancestors, indexed by depth, so display[depth] is the class's own
	fields: string[];   // the layout NewObject lays out, so a field sits at the slot its type gives it
	fieldIds: int64[];   // the handle of each field name in the image that placed the type, 0 until placed, so a cached field read compares integers
	kinds: RaiserRegClass[];
	maybeValues: RaiserRegClass[];
	zeroSlots: int64[];   // the slots of a fresh object: zero bits, a nil handle, the index of each Dyn slot's value in order
	zeroWordSlots: int64;
	zeroRefSlots: int64;
	dynCount: int32;   // the nil values a fresh object holds, one per Dyn slot
	cyclic: boolean[];   // per slot: the slot's type can reach the object again, so a release that leaves its referent alive registers it with the cycle collector
	uncounted: boolean[];   // per slot: the slot borrows its referent (a cursor), so a destroy or copy of the object never counts it
	destroyFn: int32;   // function index of the lifted destroy routine of the type, -1 when the VM destroys its cells by walking them
	plain: boolean;   // every slot is a Word, Float or Bool, so a cell holds no reference to release
	ownedCycle: boolean;   // under the collector only because this build checks owned cycles: a dead set holding one stops the program
	dropRunsHook: boolean;   // the last release of a cell runs a user onDestroy, its own or one of a field it holds by value
	tableIndex: int32;   // the entry of this type in the class types of the image that placed it, which a cell's header names; -1 until placed
	placement: VmPlacement;   // where each field sits in a cell: its byte offset and the width it is read in, and the cell's size
	parts: int32[];   // the byte offsets of the counted string handles of a cell, laid by setClassPlacement: what an element of a block array of this struct counts
}

export const CLOSURE_LAYOUT = "(closure)";

// A class type with its zero object computed once, so NewObject copies it instead of laying out each slot.
export function createClassType(name: string, depth: int32, display: int64[], fields: string[], kinds: RaiserRegClass[]): RaiserClassType {
	const zeroSlots: int64[] = [];
	let zeroWordSlots: int64 = 0;
	let zeroRefSlots: int64 = 0;
	let dynCount: int32 = 0;
	const cyclic: boolean[] = [];
	const uncounted: boolean[] = [];
	let plain = true;
	for (let i = 0; i < fields.length; i += 1) {
		cyclic.push(name == CLOSURE_LAYOUT && fields[i] == "env");
		uncounted.push(false);
		const cls = kinds[i];
		if (cls == RaiserRegClass.Ref || cls == RaiserRegClass.Dyn) plain = false;
		const bit: int64 = i < TYPED_SLOTS ? (1 as int64) << (i as int64) : 0;
		if (cls == RaiserRegClass.Word) zeroWordSlots = zeroWordSlots | bit;
		if (cls == RaiserRegClass.Ref) zeroRefSlots = zeroRefSlots | bit;
		if (cls == RaiserRegClass.Dyn) {
			zeroSlots.push(dynCount as int64);
			dynCount += 1;
		} else {
			zeroSlots.push(0);
		}
	}
	return { name, depth, display, fields, fieldIds: fields.map((): int64 => 0), kinds, maybeValues: dynClasses(kinds.length), zeroSlots, zeroWordSlots, zeroRefSlots, dynCount, cyclic, uncounted, destroyFn: -1, plain, ownedCycle: false, dropRunsHook: false, tableIndex: -1, placement: packedPlacement(kinds), parts: [] };
}

// An image never removes an entry, so no cell outlives the entry its header names.
export function placeClassType(types: RaiserClassType[], t: RaiserClassType): RaiserClassType {
	if (t.tableIndex >= 0) {
		if (t.tableIndex >= types.length || types[t.tableIndex] != t) throw new Error(`internal: class type ${t.name} is placed in a second image`);
		return t;
	}
	t.tableIndex = types.length as int32;
	types.push(t);
	return t;
}

function packedPlacement(kinds: RaiserRegClass[]): VmPlacement {
	const offsets: int32[] = [];
	const mems: MemKind[] = [];
	for (let i = 0; i < kinds.length; i += 1) {
		offsets.push((i * 8) as int32);
		mems.push(MemKind.I64);
	}
	return { offsets, mems, maybePresent: noMaybeFields(kinds.length), extents: noExtents(kinds.length), held: [], size: (kinds.length * 8) as int32 };
}

function dynClasses(count: number): RaiserRegClass[] {
	const classes: RaiserRegClass[] = [];
	for (let i = 0; i < count; i += 1) classes.push(RaiserRegClass.Dyn);
	return classes;
}

// Lays the cells of `t` out as `placement` says; no cell of `t` exists yet.
export function setClassPlacement(t: RaiserClassType, placement: VmPlacement, maybeValues: RaiserRegClass[]): void {
	if (placement.offsets.length != t.fields.length || placement.mems.length != t.fields.length || placement.maybePresent.length != t.fields.length || placement.extents.length != t.fields.length || maybeValues.length != t.fields.length) throw new Error(`internal: class ${t.name} has ${t.fields.length} fields and a placement of ${placement.offsets.length}`);
	for (let i = 0; i < t.fields.length; i += 1) {
		const inline = placement.maybePresent[i] != NOT_MAYBE;
		const scalar = maybeValues[i] == RaiserRegClass.Word || maybeValues[i] == RaiserRegClass.Float || maybeValues[i] == RaiserRegClass.Bool;
		if (inline != scalar || inline && t.kinds[i] != RaiserRegClass.Dyn) throw new Error(`internal: field '${t.fields[i]}' of class ${t.name} is laid as a Maybe without a scalar value in a Dyn slot`);
		const extent = placement.extents[i];
		if (extent < 0 || extent > 0 && (inline || t.kinds[i] != RaiserRegClass.Word || placement.mems[i] != MemKind.Block || placement.offsets[i] + extent > placement.size)) throw new Error(`internal: field '${t.fields[i]}' of class ${t.name} is laid inline for ${extent} bytes at ${placement.offsets[i]}, which is not a Block field of a Word slot inside a ${placement.size} byte cell`);
	}
	for (const at of placement.held) {
		let inside = false;
		for (let i = 0; i < t.fields.length; i += 1) if (placement.extents[i] != 0 && at >= placement.offsets[i] && at + 8 <= placement.offsets[i] + placement.extents[i]) inside = true;
		if (!inside || at % 8 != 0) throw new Error(`internal: class ${t.name} holds a string handle at ${at}, which is no aligned word of an inline field`);
	}
	t.placement = placement;
	t.maybeValues = maybeValues;
	const parts: int32[] = [];
	for (let i = 0; i < t.fields.length; i += 1) {
		if (placement.extents[i] != 0) for (const at of inlineHeld(t, i)) parts.push(at);
		else if (t.kinds[i] == RaiserRegClass.Ref && !t.uncounted[i]) parts.push(placement.offsets[i]);
	}
	t.parts = parts;
	let plain = true;
	for (let i = 0; i < t.fields.length; i += 1) if (t.kinds[i] == RaiserRegClass.Ref || holdsBox(t, i)) plain = false;
	t.plain = plain;
}

export function copyMaybeField(from: int64, to: int64, t: Readonly<RaiserClassType>, i: number): void {
	const present = t.placement.maybePresent[i] as int64;
	cellSlotStore(t, to, i, cellSlotLoad(t, from, i));
	memStore(to + present, MemKind.U8, memLoad(from + present, MemKind.U8));
}

export function isInlineField(t: Readonly<RaiserClassType>, i: number): boolean {
	return t.placement.extents[i] != 0;
}

export function copyInlineField(from: int64, to: int64, t: Readonly<RaiserClassType>, i: number): void {
	copyBytes(to + (t.placement.offsets[i] as int64), from + (t.placement.offsets[i] as int64), t.placement.extents[i] as int64);
}

export function swapInlineField(a: int64, b: int64, t: Readonly<RaiserClassType>, i: number): void {
	const at = t.placement.offsets[i] as int64;
	for (let k = 0; k < t.placement.extents[i]; k += 1) {
		const byte = memLoad(a + at + (k as int64), MemKind.U8);
		memStore(a + at + (k as int64), MemKind.U8, memLoad(b + at + (k as int64), MemKind.U8));
		memStore(b + at + (k as int64), MemKind.U8, byte);
	}
}

export function inlineHeld(t: Readonly<RaiserClassType>, i: number): int32[] {
	const at: int32[] = [];
	const p = t.placement;
	if (p.extents[i] == 0) return at;
	for (const held of p.held) if (held >= p.offsets[i] && held < p.offsets[i] + p.extents[i]) at.push(held);
	return at;
}

export function holdsInlineString(t: Readonly<RaiserClassType>, offset: int32): boolean {
	return t.placement.held.indexOf(offset) >= 0;
}

function inlineFieldRefusal(t: Readonly<RaiserClassType>, i: number): string {
	return `internal: field '${t.fields[i]}' of ${t.name} is laid inline in its cell and is reached by its address, not by name or by slot`;
}

export function holdsBox(t: Readonly<RaiserClassType>, i: number): boolean {
	return t.kinds[i] == RaiserRegClass.Dyn && t.placement.maybePresent[i] == NOT_MAYBE;
}

// The word of laid slot `i` of a cell, read at its offset and width. Index based: host code and the collector come
// here, the interpreter's slot opcodes carry the placement.
export function cellSlotLoad(t: Readonly<RaiserClassType>, cell: int64, i: number): int64 {
	const p = t.placement;
	const at = cell + (p.offsets[i] as int64);
	return p.mems[i] == MemKind.I64 || p.mems[i] == MemKind.F64 ? ld64(at) : memLoad(at, p.mems[i]);
}

export function cellSlotStore(t: Readonly<RaiserClassType>, cell: int64, i: number, v: int64): void {
	const p = t.placement;
	const at = cell + (p.offsets[i] as int64);
	if (p.mems[i] == MemKind.I64 || p.mems[i] == MemKind.F64) st64(at, v);
	else memStore(at, p.mems[i], v);
}

export function classTypeAt(types: Readonly<RaiserClassType[]>, index: int64): Readonly<RaiserClassType> {
	if (index < 0 || index >= types.length) {
		if (types == NO_CLASS_TYPES) throw new Error(`internal: a cell names class type ${index} on a heap that holds no image's class types`);
		throw new Error(`internal: type index ${index} is not in the ${types.length} class types of the heap's image`);
	}
	return types[index as number];
}

export const NO_CLASS_TYPES: Readonly<RaiserClassType[]> = [];

export const ARITY_ADAPTER_LAYOUT: string = "$arityAdapter";

export const RAISER_NO_CLASS: Readonly<RaiserClassType> = createClassType("", -1, [], [], []);

export interface RaiserObjectData {
	slots: int64[];
	wordSlots: int64;   // bit i set when slot i (below TYPED_SLOTS) is a Word slot, so a typed slot opcode checks its slot in one load
	refSlots: int64;    // the same for Ref slots
	values: RaiserValue[];
	added: string[];   // the names of the fields past the layout, in insertion order
	rc: int32;
	color: int32;
	classType: Readonly<RaiserClassType>;
}

// Whether a class is, or extends, the one a module constant names: the constant packs the target's
// id and depth (id * 64 + depth), and an ancestor at the target's depth must carry its id.
export function raiserIsInstance(classType: Readonly<RaiserClassType>, key: RaiserValue): boolean {
	when (mode != "danger") { if (key.kind != RaiserValueKind.Int) throw new Error("internal: a class key must be a packed class id"); }
	const depth = (key.intVal & 63) as int32;
	return depth <= classType.depth && classType.display[depth] == (key.intVal >> 6);
}

export interface RaiserObjectHeap {
	objects: RaiserObjectData[];
	freeList: int64[];
	types: Readonly<RaiserClassType[]>;
	host: unknown;   // what the embedder that marshals its own objects into this heap keeps for their handles
}

export function createStructHeap(types: Readonly<RaiserClassType[]> = NO_CLASS_TYPES): RaiserObjectHeap {
	const objects: RaiserObjectData[] = [];
	const freeList: int64[] = [];
	return { objects, freeList, types, host: null };
}

export function heapAllocObject(heap: RaiserObjectHeap): int64 {
	if (heap.freeList.length > 0) {
		const reused = heap.freeList[heap.freeList.length - 1];
		heap.freeList.length = heap.freeList.length - 1;
		const data: Cursor<RaiserObjectData> = heap.objects[reused];
		data.slots.length = 0;
		data.wordSlots = 0;
		data.refSlots = 0;
		data.values.length = 0;
		data.added.length = 0;
		data.rc = OWNED_BY_RECEIVER_RC;
		data.color = 0;
		data.classType = RAISER_NO_CLASS;
		return makeHandle(reused, RaiserHeapKind.Object);
	}
	const idx = heap.objects.length;
	const slots: int64[] = [];
	const values: RaiserValue[] = [];
	const added: string[] = [];
	const data: RaiserObjectData = { slots, wordSlots: 0, refSlots: 0, values, added, rc: OWNED_BY_RECEIVER_RC, color: 0, classType: RAISER_NO_CLASS };
	heap.objects.push(data);
	return makeHandle(idx, RaiserHeapKind.Object);
}

function laySlot(obj: RaiserObjectData): void {
	const cls = obj.classType.kinds[obj.slots.length];
	const bit: int64 = obj.slots.length < TYPED_SLOTS ? (1 as int64) << (obj.slots.length as int64) : 0;
	if (cls == RaiserRegClass.Word) obj.wordSlots = obj.wordSlots | bit;
	if (cls == RaiserRegClass.Ref) obj.refSlots = obj.refSlots | bit;
	if (cls == RaiserRegClass.Dyn) {
		obj.slots.push(obj.values.length as int64);
		obj.values.push(raiserNil());
	} else {
		obj.slots.push(0);
	}
}

// Every slot of the object's class at its zero: zero bits, a nil handle, a nil value.
export function layOutObject(obj: RaiserObjectData, classType: Readonly<RaiserClassType>): void {
	obj.classType = classType;
	const count = classType.zeroSlots.length;
	obj.slots.length = count;
	obj.wordSlots = classType.zeroWordSlots;
	obj.refSlots = classType.zeroRefSlots;
	if (classType.dynCount > 0) {
		for (let i = 0; i < count; i += 1) obj.slots[i] = classType.zeroSlots[i];
		for (let i: int32 = 0; i < classType.dynCount; i += 1) obj.values.push(raiserNil());
	}
}

// The register class slot `index` holds, which must be laid.
@inline
export function slotKind(obj: RaiserObjectData, index: int32): RaiserRegClass {
	return obj.classType.kinds[index];
}

export function objectFieldCount(obj: RaiserObjectData): int32 {
	return (obj.slots.length + obj.added.length) as int32;
}

export function heapObjectFieldCount(heap: RaiserObjectHeap, handle: int64): int32 {
	if (isObjectCell(handle)) return objectCellClass(heap.types, handle).fields.length as int32;
	return objectFieldCount(heap.objects[handleIndex(handle)]);
}

export function heapObjectSetRc(heap: RaiserObjectHeap, handle: int64, rc: int64): void {
	if (isObjectCell(handle)) setCellRc(seqCellOf(handle), rc);
	else heap.objects[handleIndex(handle)].rc = rc as int32;
}

// The count of fields laid out by the class: all of a cell's, and the slots NewObject has laid of a heap object.
export function heapObjectLaidCount(heap: RaiserObjectHeap, handle: int64): number {
	return isObjectCell(handle) ? objectCellClass(heap.types, handle).fields.length : heap.objects[handleIndex(handle)].slots.length;
}

// A zeroed cell of class `t` on `mem` holding `rc` counts; its header names the class by its entry in the image's class types.
export function heapNewObjectCell(mem: VmMemory, t: Readonly<RaiserClassType>, rc: int64): int64 {
	when (mode != "danger") {
		if (t.kinds.length != t.fields.length) throw new Error(`internal: class ${t.name} has ${t.fields.length} fields and ${t.kinds.length} slot classes`);
		if (t.tableIndex < 0) throw new Error(`internal: a cell of class ${t.name} is made before an image placed the class`);
	}
	const cell = newCell(mem, t.placement.size as int64, 8, t.tableIndex as int64, true);
	setCellRc(cell, rc);
	setCellRootIdx(cell, 0);
	return cell;
}

// The handle of an object cell: its address with the generic cell tag.
export function objectCellHandle(cell: int64): int64 {
	return cell | (RaiserHeapKind.Seq as int64);
}

export function objectCellClass(types: Readonly<RaiserClassType[]>, handle: int64): Readonly<RaiserClassType> {
	return classTypeAt(types, cellTypeIndex(seqCellOf(handle)));
}

// The class type of an object handle, whichever heap holds it.
export function heapObjectClass(heap: RaiserObjectHeap, handle: int64): Readonly<RaiserClassType> {
	return isObjectCell(handle) ? objectCellClass(heap.types, handle) : heap.objects[handleIndex(handle)].classType;
}

// The value of laid slot `index` of an object cell, read in its slot's class.
export function objectCellFieldValue(arr: RaiserArrayHeap, handle: int64, index: number): RaiserValue {
	const t = objectCellClass(arr.types, handle);
	if (isInlineField(t, index)) throw new Error(inlineFieldRefusal(t, index));
	const cell = seqCellOf(handle);
	const present = t.placement.maybePresent[index];
	if (present != NOT_MAYBE) return memLoad(cell + (present as int64), MemKind.U8) == 0 ? raiserNil() : scalarSlotValue(t.maybeValues[index], cellSlotLoad(t, cell, index));
	const bits = cellSlotLoad(t, cell, index);
	return match (t.kinds[index]) {
		RaiserRegClass.Word => raiserInt(bits),
		RaiserRegClass.Float => raiserFloat(msBitsFloat64(bits)),
		RaiserRegClass.Bool => raiserBool(bits != 0),
		RaiserRegClass.Ref => handleValue(bits),
		RaiserRegClass.Dyn => bits == 0 ? raiserNil() : heapBoxValue(arr, bits),
	};
}

function scalarSlotValue(cls: RaiserRegClass, bits: int64): RaiserValue {
	return match (cls) {
		RaiserRegClass.Word => raiserInt(bits),
		RaiserRegClass.Float => raiserFloat(msBitsFloat64(bits)),
		RaiserRegClass.Bool => raiserBool(bits != 0),
		RaiserRegClass.Ref | RaiserRegClass.Dyn => { throw new Error(`internal: a Maybe field holds a value of class ${regClassLetter(cls)}, not a scalar`); },
	};
}

function maybeValueFits(cls: RaiserRegClass, val: RaiserValue): boolean {
	return val.kind == RaiserValueKind.Nil || slotFits(cls, val);
}

// The word in laid slot `index` of an object cell as stored: a Dyn slot reads as its box handle, 0 when it holds none.
export function objectCellRawSlot(types: Readonly<RaiserClassType[]>, handle: int64, index: number): int64 {
	return cellSlotLoad(objectCellClass(types, handle), seqCellOf(handle), index);
}

// Stores a value into laid slot `index` of an object cell without counting it: the slot takes over the caller's count.
// A Dyn slot holds its box for the cell's lifetime: the box is allocated by the first store and every later store
// writes into it, so the caller releases the old value it read before the store.
export function objectCellStoreField(arr: RaiserArrayHeap, handle: int64, index: number, val: RaiserValue): void {
	const t = objectCellClass(arr.types, handle);
	if (isInlineField(t, index)) throw new Error(inlineFieldRefusal(t, index));
	const cls = t.kinds[index];
	if (!slotFits(cls, val)) throw new Error(`internal: field '${t.fields[index]}' of ${t.name} is a ${regClassLetter(cls)} slot, got a value of kind ${val.kind}`);
	const cell = seqCellOf(handle);
	const present = t.placement.maybePresent[index];
	if (present != NOT_MAYBE) {
		const value = t.maybeValues[index];
		if (!maybeValueFits(value, val)) throw new Error(`internal: field '${t.fields[index]}' of ${t.name} holds a ${regClassLetter(value)} or null, got a value of kind ${val.kind}`);
		const absent = val.kind == RaiserValueKind.Nil;
		cellSlotStore(t, cell, index, absent ? 0 : slotWord(value, val));
		memStore(cell + (present as int64), MemKind.U8, absent ? 0 : 1);
		return;
	}
	if (cls == RaiserRegClass.Dyn) {
		const box = cellSlotLoad(t, cell, index);
		if (box == 0) { if (val.kind != RaiserValueKind.Nil) cellSlotStore(t, cell, index, heapAllocBox(arr, val)); }
		else heapBoxSetValue(box, val);
		return;
	}
	cellSlotStore(t, cell, index, slotWord(cls, val));
}

// "" when field `index` of the object can hold the value, otherwise why it cannot.
export function heapObjectFieldRefusal(heap: RaiserObjectHeap, handle: int64, index: number, val: RaiserValue): string {
	if (!isObjectCell(handle)) return fieldRefusal(heap.objects[handleIndex(handle)], index, val);
	const t = objectCellClass(heap.types, handle);
	if (isInlineField(t, index)) return inlineFieldRefusal(t, index);
	if (t.placement.maybePresent[index] != NOT_MAYBE) return maybeValueFits(t.maybeValues[index], val) ? "" : `internal: field '${t.fields[index]}' of ${t.name} holds a ${regClassLetter(t.maybeValues[index])} or null, got a value of kind ${val.kind}`;
	const cls = t.kinds[index];
	if (slotFits(cls, val)) return "";
	return `internal: field '${t.fields[index]}' of ${t.name} is a ${regClassLetter(cls)} slot, got a value of kind ${val.kind}`;
}

// The position of the field called `name`, -1 when the object has none.
export function heapObjectFieldIndex(heap: RaiserObjectHeap, handle: int64, name: string): number {
	if (isObjectCell(handle)) return objectCellClass(heap.types, handle).fields.indexOf(name);
	return fieldIndex(heap.objects[handleIndex(handle)], name);
}

// Stores a value into field `index` without counting it: the field takes over the caller's count.
export function heapObjectStoreFieldAt(arr: RaiserArrayHeap, heap: RaiserObjectHeap, handle: int64, index: number, val: RaiserValue): void {
	if (isObjectCell(handle)) objectCellStoreField(arr, handle, index, val);
	else fieldStoreAt(heap.objects[handleIndex(handle)], index, val);
}

export function heapObjectAppendField(heap: RaiserObjectHeap, handle: int64, name: string, val: RaiserValue): void {
	if (isObjectCell(handle)) throw new Error(`internal: ${objectCellClass(heap.types, handle).name} has no field '${name}' and a laid object takes none past its layout`);
	appendField(heap.objects[handleIndex(handle)], name, val);
}

export function fieldNameAt(obj: RaiserObjectData, index: number): string {
	const laid = obj.slots.length;
	return index < laid ? obj.classType.fields[index] : obj.added[index - laid];
}

export function fieldNameIs(obj: RaiserObjectData, index: number, name: string): boolean {
	const laid = obj.slots.length;
	return index < laid ? obj.classType.fields[index] == name : obj.added[index - laid] == name;
}

export function fieldIndex(obj: RaiserObjectData, name: string): number {
	const count = objectFieldCount(obj);
	for (let i = 0; i < count; i += 1) {
		if (fieldNameIs(obj, i, name)) return i;
	}
	return -1;
}

// The value a field holds, read in its slot's class.
export function fieldValueAt(obj: RaiserObjectData, index: number): RaiserValue {
	const laid = obj.slots.length;
	if (index >= laid) return obj.values[obj.values.length - obj.added.length + index - laid];
	const bits = obj.slots[index];
	return match (obj.classType.kinds[index]) {
		RaiserRegClass.Word => raiserInt(bits),
		RaiserRegClass.Float => raiserFloat(msBitsFloat64(bits)),
		RaiserRegClass.Bool => raiserBool(bits != 0),
		RaiserRegClass.Ref => handleValue(bits),
		RaiserRegClass.Dyn => obj.values[bits],
	};
}

// Whether a value fits a slot of class `cls`; an Int widens into a Float slot as it does into a Float register.
export function slotFits(cls: RaiserRegClass, val: RaiserValue): boolean {
	if (cls == RaiserRegClass.Float) return val.kind == RaiserValueKind.Float || val.kind == RaiserValueKind.Int;
	if (cls == RaiserRegClass.Dyn) return true;
	return kindFitsClass(val.kind, cls);
}

// The word a slot of class `cls` holds for a value that fits it.
export function slotWord(cls: RaiserRegClass, val: RaiserValue): int64 {
	if (cls == RaiserRegClass.Float) return val.kind == RaiserValueKind.Int ? msFloat64Bits(val.intVal as number) : msFloat64Bits(val.floatVal);
	return val.kind == RaiserValueKind.Nil ? 0 : val.intVal;
}

// "" when field `index` can hold the value, otherwise why it cannot.
export function fieldRefusal(obj: RaiserObjectData, index: number, val: RaiserValue): string {
	if (index >= obj.slots.length) return "";
	const cls = obj.classType.kinds[index];
	if (slotFits(cls, val)) return "";
	return `internal: field '${obj.classType.fields[index]}' of ${obj.classType.name != "" ? obj.classType.name : "a typed object"} is a ${regClassLetter(cls)} slot, got a value of kind ${val.kind}`;
}

// Stores a value into a field without counting: the field takes over the caller's count of it.
export function fieldStoreAt(obj: RaiserObjectData, index: number, val: RaiserValue): void {
	const laid = obj.slots.length;
	if (index >= laid) {
		obj.values[obj.values.length - obj.added.length + index - laid] = val;
		return;
	}
	const cls = obj.classType.kinds[index];
	if (cls == RaiserRegClass.Dyn) {
		obj.values[obj.slots[index]] = val;
		return;
	}
	const refused = fieldRefusal(obj, index, val);
	if (refused != "") throw new Error(refused);
	obj.slots[index] = slotWord(cls, val);
}

export function appendField(obj: RaiserObjectData, name: string, val: RaiserValue): void {
	if (obj.slots.length < obj.classType.fields.length) {
		laySlot(obj);
		fieldStoreAt(obj, obj.slots.length - 1, val);
		return;
	}
	obj.added.push(name);
	obj.values.push(val);
}

export function heapObjectFieldNameAt(heap: RaiserObjectHeap, handle: int64, index: int64): string {
	if (isObjectCell(handle)) {
		const fields = objectCellClass(heap.types, handle).fields;
		return index < 0 || index >= fields.length ? "" : fields[index as number];
	}
	const obj = heap.objects[handleIndex(handle)];
	if (index < 0 || index >= objectFieldCount(obj)) return "";
	return fieldNameAt(obj, index as number);
}

test "heapObjectFieldNameAt/ValueAt follow insertion order" {
	const heap = createStructHeap();
	const h = heapAllocObject(heap);
	heapObjectSetField(createArrayHeap(), heap, h, "kind", raiserInt(5));
	heapObjectSetField(createArrayHeap(), heap, h, "left", asciiCharString(76));
	assert heapObjectFieldNameAt(heap, h, 0) == "kind";
	assert heapObjectFieldNameAt(heap, h, 1) == "left";
	assert heapStringText(createArrayHeap(), heapObjectFieldValueAt(createArrayHeap(), heap, h, 1)) == "L";
	assert heapObjectFieldNameAt(heap, h, 2) == "";
	assert heapObjectFieldValueAt(createArrayHeap(), heap, h, 9).kind == RaiserValueKind.Nil;
}

export function heapObjectFieldValueAt(arr: RaiserArrayHeap, heap: RaiserObjectHeap, handle: int64, index: int64): RaiserValue {
	if (isObjectCell(handle)) {
		if (index < 0 || index >= objectCellClass(heap.types, handle).fields.length) return raiserNil();
		return objectCellFieldValue(arr, handle, index as number);
	}
	const obj = heap.objects[handleIndex(handle)];
	if (index < 0 || index >= objectFieldCount(obj)) return { kind: RaiserValueKind.Nil, intVal: 0, floatVal: 0.0 };
	return fieldValueAt(obj, index as number);
}

export function heapObjectGetField(arr: RaiserArrayHeap, heap: RaiserObjectHeap, handle: int64, name: string): RaiserValue {
	if (isObjectCell(handle)) {
		const at = objectCellClass(heap.types, handle).fields.indexOf(name);
		return at >= 0 ? objectCellFieldValue(arr, handle, at) : raiserNil();
	}
	const obj = heap.objects[handleIndex(handle)];
	const i = fieldIndex(obj, name);
	return i >= 0 ? fieldValueAt(obj, i) : raiserNil();
}

export function heapObjectSetField(arr: RaiserArrayHeap, heap: RaiserObjectHeap, handle: int64, name: string, val: RaiserValue): void {
	if (isObjectCell(handle)) {
		const t = objectCellClass(heap.types, handle);
		const at = t.fields.indexOf(name);
		if (at < 0) throw new Error(`internal: ${t.name} has no field '${name}' and a laid object takes none past its layout`);
		objectCellStoreField(arr, handle, at, val);
		return;
	}
	const obj = heap.objects[handleIndex(handle)];
	const i = fieldIndex(obj, name);
	if (i >= 0) fieldStoreAt(obj, i, val);
	else appendField(obj, name, val);
}

// --- ORC refcount primitives ---
// A handle names its heap, so the counters dispatch on it alone; a handle can hold
// cross-heap children, so both heaps are threaded through. Destroy is generic (the
// heap object is self-describing). Only a kind from String up holds a handle.

export function rcIncref(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, held: RaiserValue): void {
	if (holdsCount(held.kind)) rcIncrefHandle(arrHeap, objHeap, held.intVal);
}

export function rcDecref(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, held: RaiserValue): void {
	if (holdsCount(held.kind)) rcDecrefHandle(arrHeap, objHeap, held.intVal);
}

export function rcIncrefHandle(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): void {
	when (mode != "danger") { checkHeapKind(handle); }
	const index = handleIndex(handle);
	match (handleHeapKind(handle)) {
		RaiserHeapKind.Object => { const data: Cursor<RaiserObjectData> = objHeap.objects[index]; data.rc += 1; },
		RaiserHeapKind.String => { const cell = textAddress(handle); setTextRc(cell, textRc(cell) + 1); },
		RaiserHeapKind.Box => { const cell = boxCellOf(handle); setCellRc(cell, cellRc(cell) + 1); },
		RaiserHeapKind.Seq => { const cell = seqCellOf(handle); setCellRc(cell, cellRc(cell) + 1); },
		RaiserHeapKind.Future => futureIncref(arrHeap, handle),
		RaiserHeapKind.None | RaiserHeapKind.ConstString | RaiserHeapKind.Address => {},
	}
}

export function rcDecrefHandle(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): void {
	when (mode != "danger") { checkHeapKind(handle); }
	const index = handleIndex(handle);
	match (handleHeapKind(handle)) {
		RaiserHeapKind.Object => {
			const data: Cursor<RaiserObjectData> = objHeap.objects[index];
			data.rc = data.rc - 1;
			if (data.rc <= 0) { rcForgetRoot(arrHeap, objHeap, handle); rcDestroyObject(arrHeap, objHeap, index); }
		},
		RaiserHeapKind.String => {
			const cell = textAddress(handle);
			const left = textRc(cell) - 1;
			setTextRc(cell, left);
			if (left <= 0) { rcDestroyString(arrHeap, handle); }
		},
		RaiserHeapKind.Box => {
			const cell = boxCellOf(handle);
			const left = cellRc(cell) - 1;
			setCellRc(cell, left);
			if (left <= 0) { rcDestroyBox(arrHeap, objHeap, handle); }
		},
		RaiserHeapKind.Seq => {
			const cell = seqCellOf(handle);
			const left = cellRc(cell) - 1;
			setCellRc(cell, left);
			if (left <= 0) { rcDestroySeq(arrHeap, objHeap, handle); }
		},
		RaiserHeapKind.Future => futureDecref(arrHeap, handle),
		RaiserHeapKind.None | RaiserHeapKind.ConstString | RaiserHeapKind.Address => {},
	}
}

// The decrement of a counted handle that reports whether it was the last holder, leaving the destroying to the caller;
// a nil or constant handle is never last, and a future's last release queues it for the VM instead. A last release
// takes the cell out of the cycle roots at once, so a collection that runs before the caller frees it never reaches it.
export function rcDecIsLast(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): boolean {
	if (handle == 0) return false;
	when (mode != "danger") { checkHeapKind(handle); }
	const index = handleIndex(handle);
	let last = false;
	match (handleHeapKind(handle)) {
		RaiserHeapKind.Object => { const data: Cursor<RaiserObjectData> = objHeap.objects[index]; data.rc = data.rc - 1; last = data.rc <= 0; if (last) rcForgetRoot(arrHeap, objHeap, handle); },
		RaiserHeapKind.String => { const cell = textAddress(handle); setTextRc(cell, textRc(cell) - 1); last = textRc(cell) <= 0; },
		RaiserHeapKind.Box => { const cell = boxCellOf(handle); setCellRc(cell, cellRc(cell) - 1); last = cellRc(cell) <= 0; },
		RaiserHeapKind.Seq => { const cell = seqCellOf(handle); setCellRc(cell, cellRc(cell) - 1); last = cellRc(cell) <= 0; if (last) rcForgetRoot(arrHeap, objHeap, handle); },
		RaiserHeapKind.Future => futureDecref(arrHeap, handle),
		RaiserHeapKind.None | RaiserHeapKind.ConstString | RaiserHeapKind.Address => {},
	}
	return last;
}

// Frees an object cell whose last count is going when it holds nothing to release: a class of Word, Float and Bool
// slots with no destroy routine, no Unowned<T> edge pointing at it and no place among the cycle roots. Any other
// cell is left untouched for the general destroy.
export function rcFreeLastPlainCell(arrHeap: RaiserArrayHeap, handle: int64): boolean {
	if (!isObjectCell(handle)) return false;
	const cell = seqCellOf(handle);
	if (cellRc(cell) > 1) return false;
	const t = classTypeAt(arrHeap.types, cellTypeIndex(cell));
	if (!t.plain || t.destroyFn >= 0 || cellRootIdx(cell) >> ORC_ROOT_SHIFT > 0) return false;
	if (arrHeap.unowned.size > 0 && arrHeap.unowned.has(handle)) return false;
	if (!disposeCell(arrHeap.mem, cell, 8)) throw new Error(`internal: object cell ${cell} is not a live cell`);
	return true;
}

export function rcDecUnlessLast(objHeap: RaiserObjectHeap, handle: int64): boolean {
	if (handle == 0) return true;
	when (mode != "danger") { checkHeapKind(handle); }
	match (handleHeapKind(handle)) {
		RaiserHeapKind.Seq => {
			const cell = seqCellOf(handle);
			const rc = cellRc(cell);
			if (rc <= 1) return false;
			setCellRc(cell, rc - 1);
		},
		RaiserHeapKind.String => {
			const cell = textAddress(handle);
			const rc = textRc(cell);
			if (rc <= 1) return false;
			setTextRc(cell, rc - 1);
		},
		RaiserHeapKind.Object => {
			const data: Cursor<RaiserObjectData> = objHeap.objects[handleIndex(handle)];
			if (data.rc <= 1) return false;
			data.rc = data.rc - 1;
		},
		RaiserHeapKind.None | RaiserHeapKind.ConstString | RaiserHeapKind.Address => {},
		_ => { return false; },
	}
	return true;
}

// The count a cell holds: 0 for nil and for handles that are not counted.
export function rcCountOf(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): int32 {
	if (handle == 0) return 0;
	const index = handleIndex(handle);
	let count: int32 = 0;
	match (handleHeapKind(handle)) {
		RaiserHeapKind.Object => { count = objHeap.objects[index].rc; },
		RaiserHeapKind.String => { count = textRc(textAddress(handle)) as int32; },
		RaiserHeapKind.Box => { count = heapBoxRc(handle); },
		RaiserHeapKind.Seq => { count = cellRc(seqCellOf(handle)) as int32; },
		RaiserHeapKind.Future => { const counts = arrHeap.futures; if (counts != null && futureHandleLive(counts, handle)) count = counts.rc[futureSlot(handle)]; },
		RaiserHeapKind.None | RaiserHeapKind.ConstString | RaiserHeapKind.Address => {},
	}
	return count;
}

// Returns a cell's storage to its heap without touching what it held: the caller has released the contents.
export function rcFreeHandle(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): void {
	const index = handleIndex(handle);
	match (handleHeapKind(handle)) {
		RaiserHeapKind.Seq => rcFreeSeq(arrHeap, handle),
		RaiserHeapKind.Object => {
			const data: Cursor<RaiserObjectData> = objHeap.objects[index];
			data.slots.length = 0;
			data.wordSlots = 0;
			data.refSlots = 0;
			data.values.length = 0;
			data.added.length = 0;
			objHeap.freeList.push(index);
		},
		RaiserHeapKind.String => rcDestroyString(arrHeap, handle),
		RaiserHeapKind.Box => heapFreeBox(arrHeap, handle),
		RaiserHeapKind.None | RaiserHeapKind.ConstString | RaiserHeapKind.Future | RaiserHeapKind.Address => { throw new Error(`internal: handle ${handle} names no cell to free`); },
	}
}

@noinline
function rcDestroyString(arrHeap: RaiserArrayHeap, handle: int64): void {
	const held = arrHeap.stringBytes.get(handle);
	if (held != null && held != 0) {
		rcFreeSeq(arrHeap, held);
	}
	arrHeap.stringBytes.delete(handle);
	freeHeapText(arrHeap.mem, textAddress(handle));
}

function removeSeqView(arrHeap: RaiserArrayHeap, base: int64, view: int64): void {
	const held = arrHeap.seqViews.get(base);
	if (held == null) return;
	const at = held.indexOf(view);
	if (at >= 0) held.splice(at, 1);
	if (held.length == 0) arrHeap.seqViews.delete(base);
}

export const ORC_COLOR_MASK = 3;
export const ORC_ROOT_SHIFT = 2;

function futureCountsOf(arrHeap: RaiserArrayHeap): RaiserFutureCounts {
	const counts = arrHeap.futures;
	if (counts == null) throw new Error("internal: a future handle reached the cycle collector on a heap with no future table");
	return counts;
}

export function orcField(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): int32 {
	const kind = handleHeapKind(handle);
	if (kind == RaiserHeapKind.Seq) return cellRootIdx(seqCellOf(handle)) as int32;
	if (kind == RaiserHeapKind.Future) return futureCountsOf(arrHeap).color[futureSlot(handle)];
	return objHeap.objects[handleIndex(handle)].color;
}

export function setOrcField(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64, field: int32): void {
	const kind = handleHeapKind(handle);
	if (kind == RaiserHeapKind.Seq) setCellRootIdx(seqCellOf(handle), field as int64);
	else if (kind == RaiserHeapKind.Future) futureCountsOf(arrHeap).color[futureSlot(handle)] = field;
	else objHeap.objects[handleIndex(handle)].color = field;
}

// A cell whose last count is gone leaves the registered roots before it is freed, so a later collection never reaches it:
// the last root takes its slot.
export function rcForgetRoot(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): void {
	const field = orcField(arrHeap, objHeap, handle);
	if ((field >> ORC_ROOT_SHIFT) <= 0) return;
	const roots = arrHeap.orcRoots;
	const slot = (field >> ORC_ROOT_SHIFT) - 1;
	const last = roots.length - 1;
	const moved = roots[last];
	roots[slot] = moved;
	roots.length = last;
	if (moved != handle) setOrcField(arrHeap, objHeap, moved, (orcField(arrHeap, objHeap, moved) & ORC_COLOR_MASK) | ((slot + 1) << ORC_ROOT_SHIFT));
	setOrcField(arrHeap, objHeap, handle, field & ORC_COLOR_MASK);
}

@noinline
function rcDestroySeq(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): void {
	rcForgetRoot(arrHeap, objHeap, handle);
	const c = seqCellOf(handle);
	if (cellTypeIndex(c) >= 0) {
		rcDestroyObjectCell(arrHeap, objHeap, c, heapKeepsHusk(arrHeap, handle));
		return;
	}
	const base = seqBase(c);
	if (base != 0) {
		removeSeqView(arrHeap, base, handle);
	} else if (seqIsBlock(c)) {
		blockReleaseParts(arrHeap, objHeap, c, 0, seqLen(c) as int64);
	} else if (seqUnowned(c)) {
		heapUnownedElements(arrHeap, objHeap, handle, 0, false);
	} else if (!seqUncounted(c) && seqClass(c) == RaiserRegClass.Ref) {
		for (let i = 0; i < seqLen(c); i += 1) {
			const child = seqLoad(c, i);
			if (child != 0) rcDecrefHandle(arrHeap, objHeap, child);
		}
	} else if (!seqUncounted(c) && seqClass(c) == RaiserRegClass.Dyn) {
		for (let i = 0; i < seqLen(c); i += 1) {
			if ((seqDynKind(c, i) & DYN_KIND_MASK) >= (RaiserValueKind.String as int64)) rcDecrefHandle(arrHeap, objHeap, seqDynBits(c, i));
		}
	}
	rcFreeSeq(arrHeap, handle);
}

// Frees the cell of a typed array and, with a plain one, the views over it.
function rcFreeSeq(arrHeap: RaiserArrayHeap, handle: int64): void {
	const c = seqCellOf(handle);
	if (cellTypeIndex(c) >= 0) {
		const t = classTypeAt(arrHeap.types, cellTypeIndex(c));
		const kinds = t.kinds;
		for (let i = 0; i < kinds.length; i += 1) {
			if (!holdsBox(t, i)) continue;
			const box = ld64(c + (t.placement.offsets[i] as int64));
			if (box == 0) continue;
			heapFreeBox(arrHeap, box);
		}
		if (!disposeCell(arrHeap.mem, c, 8)) throw new Error(`internal: object cell ${c} is not a live cell`);
		return;
	}
	const base = seqBase(c);
	if (base != 0) {
		removeSeqView(arrHeap, base, handle);
	} else {
		const views = arrHeap.seqViews.get(handle);
		if (views != null) {
			for (const view of views) seqFree(arrHeap.mem, seqCellOf(view));
			arrHeap.seqViews.delete(handle);
		}
	}
	seqFree(arrHeap.mem, c);
}

@noinline
function rcDestroyObject(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, index: int64): void {
	const data: Cursor<RaiserObjectData> = objHeap.objects[index];
	const kinds = data.classType.kinds;
	for (let i = 0; i < data.slots.length; i += 1) {
		if (kinds[i] == RaiserRegClass.Ref && !data.classType.uncounted[i] && data.slots[i] != 0) rcDecrefHandle(arrHeap, objHeap, data.slots[i]);
	}
	for (let i = 0; i < data.values.length; i += 1) {
		if (holdsCount(data.values[i].kind)) rcDecrefHandle(arrHeap, objHeap, data.values[i].intVal);
	}
	data.slots.length = 0;
	data.wordSlots = 0;
	data.refSlots = 0;
	data.values.length = 0;
	data.added.length = 0;
	objHeap.freeList.push(index);
}

@noinline
function rcDestroyObjectCell(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, cell: int64, husk: boolean): void {
	const t = classTypeAt(arrHeap.types, cellTypeIndex(cell));
	for (let i = 0; i < t.kinds.length; i += 1) {
		const cls = t.kinds[i];
		if (t.placement.held.length > 0 && isInlineField(t, i)) {
			for (const part of inlineHeld(t, i)) {
				const string = ld64(cell + (part as int64));
				if (string == 0) continue;
				rcDecrefHandle(arrHeap, objHeap, string);
				if (husk) st64(cell + (part as int64), 0);
			}
			continue;
		}
		if (cls != RaiserRegClass.Ref && !holdsBox(t, i)) continue;
		if (cls == RaiserRegClass.Ref && t.uncounted[i]) continue;
		const at = cell + (t.placement.offsets[i] as int64);
		const held = ld64(at);
		if (held == 0) continue;
		rcDecrefHandle(arrHeap, objHeap, held);
		if (husk) st64(at, 0);
	}
	if (husk) return;
	if (!disposeCell(arrHeap.mem, cell, 8)) throw new Error(`internal: object cell ${cell} is not a live cell`);
}

@noinline
function rcDestroyBox(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): void {
	rcDecref(arrHeap, objHeap, heapBoxValue(arrHeap, handle));
	heapFreeBox(arrHeap, handle);
}

// --- Cross-heap graph copy ---
// A handle indexes the heap that allocated it, so a value crossing into
// another heap must be materialized there. The src->dst handle maps preserve
// sharing and terminate on cycles: a graph the collector exists to reclaim
// would otherwise recurse forever. Scalars carry their payload inline and
// Future handles index the VM-wide future table, so both cross unchanged.
// Reaching a node allocates its destination shell and queues a job to fill it, so a chain as long as the heap
// costs job-list space, not stack frames.

enum RaiserCopyKind { Array, Object, Plain }

interface RaiserCopyJob {
	kind: RaiserCopyKind;
	source: RaiserValue;
	dst: int64;
}

export interface RaiserCopyMap {
	arrays: Map<int64, int64>;
	objects: Map<int64, int64>;
	jobs: RaiserCopyJob[];
	viewFixups: int64[];
	sharesHeap: boolean;
	sameImage: boolean;
	toHost: boolean;
	staging: boolean;
}

export function createCopyMap(): RaiserCopyMap {
	return {
		arrays: new Map<int64, int64>(),
		objects: new Map<int64, int64>(),
		jobs: [],
		viewFixups: [],
		sharesHeap: false,
		sameImage: false,
		toHost: false,
		staging: false,
	};
}

export function copyGraph(srcArr: RaiserArrayHeap, srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, val: RaiserValue): RaiserValue {
	const map = createCopyMap();
	return copyGraphWith(srcArr, srcObj, dstArr, dstObj, val, map);
}

function disownFresh(dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, handle: int64): void {
	if (handle == 0) return;
	const index = handleIndex(handle);
	match (handleHeapKind(handle)) {
		RaiserHeapKind.Object => { dstObj.objects[index].rc = 0; },
		RaiserHeapKind.String => { setTextRc(textAddress(handle), 0); },
		RaiserHeapKind.Box => { heapBoxSetRc(handle, 0); },
		RaiserHeapKind.Seq => { setCellRc(seqCellOf(handle), 0); },
		RaiserHeapKind.None | RaiserHeapKind.ConstString | RaiserHeapKind.Future | RaiserHeapKind.Address => {},
	}
}

function copyArrayShell(srcArr: RaiserArrayHeap, dstArr: RaiserArrayHeap, val: RaiserValue, map: RaiserCopyMap): RaiserValue {
	if (map.arrays.has(val.intVal)) return raiserArray(map.arrays.get(val.intVal)!);
	if (seqBase(seqCellOf(val.intVal)) != 0) return raiserArray(copySeqViewShell(srcArr, dstArr, val.intVal, map));
	const partsType = seqIsBlock(seqCellOf(val.intVal)) ? seqBlockType(seqCellOf(val.intVal)) : 0;
	if (partsType != 0 && !map.sameImage) throw new Error(`an array of structs laid inline that hold strings cannot be passed into another program: only its program knows that layout; pass an array of plain objects`);
	const dstHandle = heapAllocArrayLike(dstArr, srcArr, val.intVal);
	heapArraySetRc(dstArr, dstHandle, 0);
	map.arrays.set(val.intVal, dstHandle);
	map.jobs.push({ kind: RaiserCopyKind.Array, source: raiserArray(val.intVal), dst: dstHandle });
	return raiserArray(dstHandle);
}

// A view of a typed array is copied as a view of the copy of the array it stands on; it points into that copy's
// payload once the copy is filled (see the fixups at the end of copyGraphWith).
function copySeqViewShell(srcArr: RaiserArrayHeap, dstArr: RaiserArrayHeap, view: int64, map: RaiserCopyMap): int64 {
	const sc = seqCellOf(view);
	const sbase = seqBase(sc);
	const baseCopy = copyArrayShell(srcArr, dstArr, raiserArray(sbase), map).intVal;
	const dstView = seqNewView(dstArr.mem, seqCellOf(baseCopy), baseCopy, 0, seqLen(sc) as int64, 0) | (RaiserHeapKind.Seq as int64);
	const held = dstArr.seqViews.get(baseCopy);
	if (held == null) {
		const list: int64[] = [dstView];
		dstArr.seqViews.set(baseCopy, list);
	} else {
		held.push(dstView);
	}
	map.arrays.set(view, dstView);
	map.viewFixups.push(dstView);
	map.viewFixups.push(seqViewOffset(sc));
	return dstView;
}

function copyObjectShell(srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, val: RaiserValue, map: RaiserCopyMap): RaiserValue {
	if (map.objects.has(val.intVal)) return raiserObject(map.objects.get(val.intVal)!);
	const t = isObjectCell(val.intVal) || handleIndex(val.intVal) < srcObj.objects.length ? heapObjectClass(srcObj, val.intVal) : RAISER_NO_CLASS;
	if (map.sharesHeap && !copiesAsValue(t)) return val;
	if (map.toHost && t.dropRunsHook) throw new Error(`a host value cannot keep ${layoutShown(t)}: its onDestroy hook runs only in its program, and the host's copy would be dropped without it; return a struct or plain object without a hook`);
	if (!map.sameImage && t.tableIndex >= 0) {
		if (!copiesAsValue(t) || t.name == ARITY_ADAPTER_LAYOUT || t.dropRunsHook) throw new Error(`${layoutShown(t)} cannot be passed into another program: ${t.name == CLOSURE_LAYOUT || t.name == ARITY_ADAPTER_LAYOUT ? "its function" : t.dropRunsHook && copiesAsValue(t) ? "its onDestroy hook" : "its class"} belongs to the program it came from; pass a struct or plain object`);
		const plain = heapAllocObject(dstObj);
		dstObj.objects[handleIndex(plain)].rc = 0;
		map.objects.set(val.intVal, plain);
		map.jobs.push({ kind: RaiserCopyKind.Plain, source: raiserObject(val.intVal), dst: plain });
		return raiserObject(plain);
	}
	if (isObjectCell(val.intVal)) {
		const cellCopy = objectCellHandle(heapNewObjectCell(dstArr.mem, t, 0));
		map.objects.set(val.intVal, cellCopy);
		map.jobs.push({ kind: RaiserCopyKind.Object, source: raiserObject(val.intVal), dst: cellCopy });
		return raiserObject(cellCopy);
	}
	if (handleIndex(val.intVal) >= srcObj.objects.length) return raiserNil();
	const dstHandle = heapAllocObject(dstObj);
	dstObj.objects[handleIndex(dstHandle)].classType = srcObj.objects[handleIndex(val.intVal)].classType;
	dstObj.objects[handleIndex(dstHandle)].rc = 0;
	map.objects.set(val.intVal, dstHandle);
	map.jobs.push({ kind: RaiserCopyKind.Object, source: raiserObject(val.intVal), dst: dstHandle });
	return raiserObject(dstHandle);
}

// The destination of one value: a scalar or an address is itself, a node is its destination shell, filled by a queued job.
function copyShell(srcArr: RaiserArrayHeap, srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, val: RaiserValue, map: RaiserCopyMap): RaiserValue {
	if (val.kind == RaiserValueKind.Array) return copyArrayShell(srcArr, dstArr, val, map);
	if (val.kind == RaiserValueKind.Object) return copyObjectShell(srcObj, dstArr, dstObj, val, map);
	if (val.kind == RaiserValueKind.String && !map.sharesHeap && (handleHeapKind(val.intVal) == RaiserHeapKind.String || handleHeapKind(val.intVal) == RaiserHeapKind.ConstString && !isFrozenConstant(val.intVal))) {
		const text = heapAllocString(dstArr, heapStringText(srcArr, val));
		disownFresh(dstArr, dstObj, text.intVal);
		return text;
	}
	if (val.kind == RaiserValueKind.BigInt && !map.sharesHeap) {
		const big = heapAllocBigInt(dstArr, heapBigIntText(srcArr, val));
		disownFresh(dstArr, dstObj, big.intVal);
		return big;
	}
	if (val.kind == RaiserValueKind.Box) {
		const inner = copyShell(srcArr, srcObj, dstArr, dstObj, heapBoxValue(srcArr, val.intVal), map);
		const copy = heapAllocBox(dstArr, inner);
		heapBoxSetRc(copy, 0);
		rcIncref(dstArr, dstObj, inner);
		return { kind: RaiserValueKind.Box, intVal: copy, floatVal: 0.0 };
	}
	return val;
}

function fillArray(srcArr: RaiserArrayHeap, srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, job: RaiserCopyJob, map: RaiserCopyMap): void {
	const sourceHandle = job.source.intVal;
	if (seqIsBlock(seqCellOf(sourceHandle))) {
		const count = seqLen(seqCellOf(sourceHandle)) as int64;
		heapArrayAppendBlocks(dstArr, job.dst, sourceHandle, 0, count);
		const parts = blockParts(dstArr.types, seqCellOf(job.dst));
		for (let i: int64 = 0; parts.length > 0 && i < count; i += 1) {
			const at = seqElemAddr(seqCellOf(job.dst), i);
			for (const part of parts) {
				const copied = copyShell(srcArr, srcObj, dstArr, dstObj, handleValue(ld64(at + (part as int64))), map);
				st64(at + (part as int64), copied.kind == RaiserValueKind.Nil ? 0 : copied.intVal);
				rcIncref(dstArr, dstObj, copied);
			}
		}
		return;
	}
	const held = arrayHeldCount(srcArr, sourceHandle);
	const uncounted = heapArrayUncounted(srcArr, sourceHandle);
	for (let i = 0; i < held; i = i + 1) {
		const copied = copyBorrowable(srcArr, srcObj, dstArr, dstObj, arrayHeldAt(srcArr, sourceHandle, i), uncounted, map);
		heapArrayPush(dstArr, job.dst, copied);
		if (!uncounted) rcIncref(dstArr, dstObj, copied);
		else if (heapArrayUnowned(srcArr, sourceHandle)) heapUnownedRc(dstArr, dstObj, copied.intVal, true);
	}
}

function copyBorrowable(srcArr: RaiserArrayHeap, srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, val: RaiserValue, uncounted: boolean, map: RaiserCopyMap): RaiserValue {
	if (uncounted && map.sharesHeap) return val;
	return copyShell(srcArr, srcObj, dstArr, dstObj, val, map);
}

export function copiesAsValue(layout: Readonly<RaiserClassType>): boolean {
	return layout.depth < 0 && layout.name != CLOSURE_LAYOUT;
}

function layoutShown(t: Readonly<RaiserClassType>): string {
	if (t.name == CLOSURE_LAYOUT || t.name == ARITY_ADAPTER_LAYOUT) return "a closure";
	if (t.depth >= 0) return `an instance of class '${t.name}'`;
	return t.name != "" ? `a value of '${t.name}'` : "a struct value";
}

function fillPlain(srcArr: RaiserArrayHeap, srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, job: RaiserCopyJob, map: RaiserCopyMap): void {
	const handle = job.source.intVal;
	const t = heapObjectClass(srcObj, handle);
	const count = heapObjectFieldCount(srcObj, handle);
	for (let i = 0; i < count; i += 1) {
		if (isObjectCell(handle) && isInlineField(t, i)) throw new Error(`${layoutShown(t)} cannot be passed into another program: its field '${t.fields[i]}' is laid inline, and only its program knows that layout; pass a plain object`);
		const copied = copyShell(srcArr, srcObj, dstArr, dstObj, heapObjectFieldValueAt(srcArr, srcObj, handle, i as int64), map);
		appendField(dstObj.objects[handleIndex(job.dst)], heapObjectFieldNameAt(srcObj, handle, i as int64), copied);
		rcIncref(dstArr, dstObj, copied);
	}
}

function fillObject(srcArr: RaiserArrayHeap, srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, job: RaiserCopyJob, map: RaiserCopyMap): void {
	if (isObjectCell(job.source.intVal)) {
		const cls = objectCellClass(srcArr.types, job.source.intVal);
		const kinds = cls.kinds;
		const from = seqCellOf(job.source.intVal);
		const to = seqCellOf(job.dst);
		for (let i = 0; i < kinds.length; i += 1) {
			if (isInlineField(cls, i)) {
				copyInlineField(from, to, cls, i);
				for (const part of inlineHeld(cls, i)) {
					const copied = copyShell(srcArr, srcObj, dstArr, dstObj, handleValue(ld64(from + (part as int64))), map);
					st64(to + (part as int64), copied.kind == RaiserValueKind.Nil ? 0 : copied.intVal);
					rcIncref(dstArr, dstObj, copied);
				}
				continue;
			}
			if (cls.placement.maybePresent[i] != NOT_MAYBE) {
				copyMaybeField(from, to, cls, i);
				continue;
			}
			if (kinds[i] == RaiserRegClass.Dyn) {
				const box = cellSlotLoad(cls, from, i);
				if (box == 0) continue;
				const inner = copyShell(srcArr, srcObj, dstArr, dstObj, heapBoxValue(srcArr, box), map);
				cellSlotStore(cls, to, i, heapAllocBox(dstArr, inner));
				rcIncref(dstArr, dstObj, inner);
				continue;
			}
			if (kinds[i] != RaiserRegClass.Ref) {
				cellSlotStore(cls, to, i, cellSlotLoad(cls, from, i));
				continue;
			}
			const copied = copyBorrowable(srcArr, srcObj, dstArr, dstObj, handleValue(cellSlotLoad(cls, from, i)), cls.uncounted[i], map);
			cellSlotStore(cls, to, i, copied.kind == RaiserValueKind.Nil ? 0 : copied.intVal);
			if (!cls.uncounted[i]) rcIncref(dstArr, dstObj, copied);
		}
		return;
	}
	const source = srcObj.objects[handleIndex(job.source.intVal)];
	const count = objectFieldCount(source);
	const uncounted = source.classType.uncounted;
	for (let i = 0; i < count; i = i + 1) {
		const borrows = i < uncounted.length && uncounted[i];
		const copied = copyBorrowable(srcArr, srcObj, dstArr, dstObj, fieldValueAt(source, i), borrows, map);
		appendField(dstObj.objects[handleIndex(job.dst)], fieldNameAt(source, i), copied);
		if (!borrows) rcIncref(dstArr, dstObj, copied);
	}
}

export function copyGraphWith(srcArr: RaiserArrayHeap, srcObj: RaiserObjectHeap, dstArr: RaiserArrayHeap, dstObj: RaiserObjectHeap, val: RaiserValue, map: RaiserCopyMap): RaiserValue {
	map.sharesHeap = srcArr == dstArr && srcObj == dstObj;
	if (dstArr.types == NO_CLASS_TYPES && srcArr.types != NO_CLASS_TYPES) {
		dstArr.types = srcArr.types;
		dstObj.types = srcArr.types;
	}
	map.sameImage = srcArr.types == dstArr.types || srcArr.types == NO_CLASS_TYPES;
	if (!map.sameImage && !map.staging) {
		// Stage in a scratch heap first: a refused part must leave the destination heap untouched.
		const scratchArr = createArrayHeap(dstArr.types);
		const scratchObj = createStructHeap(dstArr.types);
		const stage = createCopyMap();
		stage.toHost = map.toHost;
		stage.staging = true;
		const staged = copyGraphWith(srcArr, srcObj, scratchArr, scratchObj, val, stage);
		return copyGraphWith(scratchArr, scratchObj, dstArr, dstObj, staged, map);
	}
	const root = copyShell(srcArr, srcObj, dstArr, dstObj, val, map);
	while (map.jobs.length > 0) {
		const job = map.jobs.pop()!;
		match (job.kind) {
			RaiserCopyKind.Array => fillArray(srcArr, srcObj, dstArr, dstObj, job, map),
			RaiserCopyKind.Object => fillObject(srcArr, srcObj, dstArr, dstObj, job, map),
			RaiserCopyKind.Plain => fillPlain(srcArr, srcObj, dstArr, dstObj, job, map),
		}
	}
	for (let f = 0; f < map.viewFixups.length; f += 2) seqPointViewInto(seqCellOf(map.viewFixups[f]), map.viewFixups[f + 1]);
	return root;
}

test "copyGraph copies a field address as itself: it still names the source field and holds no count on it" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const owner = heapAllocObject(sObj);
	heapObjectSetField(sArr, sObj, owner, "text", heapAllocString(sArr, "source"));
	const memory = createVmMemory();
	heapObjectSetField(sArr, sObj, owner, "pointer", raiserFieldAddrAt(owner, constTextHandle(new Map<string, int64>(), memory, "text")));
	const counted = rcCountOf(sArr, sObj, owner);
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(owner));
	const pointer = heapObjectGetField(dArr, dObj, copied.intVal, "pointer");
	assert pointer.kind == RaiserValueKind.FieldAddr && pointer.intVal == owner;
	assert rcCountOf(sArr, sObj, owner) == counted;
	heapObjectSetField(sArr, sObj, pointer.intVal, fieldAddrName(pointer), heapAllocString(sArr, "written"));
	assert heapObjectGetString(sArr, sObj, owner, "text") == "written";
	assert heapObjectGetString(dArr, dObj, copied.intVal, "text") == "source";
}

test "copyGraph copies a register address as itself, so two copies still alias the one source slot" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const slot = reserveSlots(sArr.mem, 1);
	st64(slot, heapAllocString(sArr, "source").intVal);
	const owner = heapAllocArray(sArr);
	heapArrayPush(sArr, owner, raiserRegAddr(slot | 1));
	heapArrayPush(sArr, owner, raiserRegAddr(slot | 1));
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserArray(owner));
	const first = heapArrayGet(dArr, copied.intVal, 0);
	const second = heapArrayGet(dArr, copied.intVal, 1);
	assert first.kind == RaiserValueKind.RegAddr && first.intVal == (slot | 1);
	assert second.kind == RaiserValueKind.RegAddr && second.intVal == (slot | 1);
	assert heapStringText(sArr, handleValue(ld64(slot))) == "source";
}

// --- Cross-heap copy tests ---
test "copyGraph materializes a nested graph in the destination heap" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const inner = heapAllocArray(sArr);
	heapArrayPush(sArr, inner, raiserInt(7));
	const outer = heapAllocObject(sObj);
	heapObjectSetField(sArr, sObj, outer, "kids", raiserArray(inner));
	heapObjectSetField(sArr, sObj, outer, "tag", heapAllocString(sArr, "t"));

	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(outer));
	assert copied.kind == RaiserValueKind.Object;
	assert heapObjectGetString(dArr, dObj, copied.intVal, "tag") == "t";
	const kids = heapObjectGetField(dArr, dObj, copied.intVal, "kids");
	assert kids.kind == RaiserValueKind.Array;
	assert heapArrayLen(dArr, kids.intVal) == 1;
	assert heapArrayGet(dArr, kids.intVal, 0).intVal == 7;
}

test "copyGraph leaves the source heap untouched by destination writes" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const src = heapAllocObject(sObj);
	heapObjectSetField(sArr, sObj, src, "n", raiserInt(1));
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(src));
	heapObjectSetField(dArr, dObj, copied.intVal, "n", raiserInt(99));
	assert heapObjectGetInt(sArr, sObj, src, "n") == 1;
	assert heapObjectGetInt(dArr, dObj, copied.intVal, "n") == 99;
}

test "copyGraph preserves sharing instead of duplicating" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const shared = heapAllocObject(sObj);
	heapObjectSetField(sArr, sObj, shared, "v", raiserInt(5));
	const holder = heapAllocArray(sArr);
	heapArrayPush(sArr, holder, raiserObject(shared));
	heapArrayPush(sArr, holder, raiserObject(shared));

	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserArray(holder));
	const a = heapArrayGet(dArr, copied.intVal, 0);
	const b = heapArrayGet(dArr, copied.intVal, 1);
	assert a.intVal == b.intVal;
	assert dObj.objects.length == 1;
}

test "copyGraph terminates on a cycle" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const a = heapAllocObject(sObj);
	const b = heapAllocObject(sObj);
	heapObjectSetField(sArr, sObj, a, "next", raiserObject(b));
	heapObjectSetField(sArr, sObj, b, "back", raiserObject(a));

	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(a));
	assert dObj.objects.length == 2;
	const next = heapObjectGetField(dArr, dObj, copied.intVal, "next");
	const back = heapObjectGetField(dArr, dObj, next.intVal, "back");
	assert back.intVal == copied.intVal;
}

test "copyGraph passes scalars and future handles through" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	assert copyGraph(sArr, sObj, dArr, dObj, raiserInt(3)).intVal == 3;
	const text = copyGraph(sArr, sObj, dArr, dObj, heapAllocString(sArr, "s"));
	assert heapStringText(dArr, text) == "s";
	assert heapStringLive(sArr) == 1 && heapStringLive(dArr) == 1;
	const fut = copyGraph(sArr, sObj, dArr, dObj, raiserFuture(4));
	assert fut.kind == RaiserValueKind.Future;
	assert fut.intVal == 4;
	assert heapSeqHandles(dArr).length == 0;
	assert dObj.objects.length == 0;
}

test "copyGraph refcounts the destination edges" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const child = heapAllocArray(sArr);
	const parent = heapAllocArray(sArr);
	heapArrayPush(sArr, parent, raiserArray(child));
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserArray(parent));
	const kid = heapArrayGet(dArr, copied.intVal, 0);
	assert heapArrayRc(dArr, kid.intVal) == 1;
	assert heapArrayRc(dArr, copied.intVal) == 0;
}

test "copyGraph copies a linked list as long as the heap without native recursion" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const count = 200000;
	const first = heapAllocObject(sObj);
	let prev = first;
	for (let i = 1; i < count; i += 1) {
		const next = heapAllocObject(sObj);
		heapObjectSetField(sArr, sObj, prev, "next", raiserObject(next));
		prev = next;
	}
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(first));
	assert dObj.objects.length == count;
	let length = 1;
	let at = copied;
	while (true) {
		const next = heapObjectGetField(dArr, dObj, at.intVal, "next");
		if (next.kind != RaiserValueKind.Object) break;
		at = next;
		length += 1;
	}
	assert length == count;
}

test "copyGraph keeps a shared element and a cycle through an array of objects" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const shared = heapAllocObject(sObj);
	const list = heapAllocArray(sArr);
	heapArrayPush(sArr, list, raiserObject(shared));
	heapArrayPush(sArr, list, raiserObject(shared));
	heapObjectSetField(sArr, sObj, shared, "owner", raiserArray(list));
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserArray(list));
	assert dObj.objects.length == 1 && heapSeqHandles(dArr).length == 1;
	const first = heapArrayGet(dArr, copied.intVal, 0);
	const second = heapArrayGet(dArr, copied.intVal, 1);
	assert first.intVal == second.intVal;
	assert heapObjectGetField(dArr, dObj, first.intVal, "owner").intVal == copied.intVal;
}

function structOwningAndViewing(arr: RaiserArrayHeap, obj: RaiserObjectHeap): int64 {
	const instance = heapAllocObject(obj);
	layOutObject(obj.objects[handleIndex(instance)], createClassType("T", 0, [1], ["n"], [RaiserRegClass.Word]));
	const shape = createClassType("S", -1, [], ["own", "view"], [RaiserRegClass.Ref, RaiserRegClass.Ref]);
	shape.uncounted[1] = true;
	const holder = heapAllocObject(obj);
	layOutObject(obj.objects[handleIndex(holder)], shape);
	fieldStoreAt(obj.objects[handleIndex(holder)], 0, raiserObject(instance));
	fieldStoreAt(obj.objects[handleIndex(holder)], 1, raiserObject(instance));
	rcIncref(arr, obj, raiserObject(instance));
	return holder;
}

test "copyGraph within one heap copies the struct and shares the class instance it owns and views" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const holder = structOwningAndViewing(arr, obj);
	const instance = heapObjectGetField(arr, obj, holder, "own").intVal;
	const counted = rcCountOf(arr, obj, instance);
	const copied = copyGraph(arr, obj, arr, obj, raiserObject(holder));
	assert copied.intVal != holder;
	assert heapObjectGetField(arr, obj, copied.intVal, "own").intVal == instance;
	assert heapObjectGetField(arr, obj, copied.intVal, "view").intVal == instance;
	assert rcCountOf(arr, obj, instance) == counted + 1;
}

test "copyGraph across heaps counts the copy of a class instance once for the slot that owns it, not for the one that views it" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(structOwningAndViewing(sArr, sObj)));
	const own = heapObjectGetField(dArr, dObj, copied.intVal, "own").intVal;
	assert heapObjectGetField(dArr, dObj, copied.intVal, "view").intVal == own;
	assert rcCountOf(dArr, dObj, own) == 1;
}

// --- ORC refcount tests ---
test "rc incref/decref frees at zero" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const h = heapAllocArray(arr);
	const v = raiserArray(h);
	assert heapArrayRc(arr, h) == 1;
	rcIncref(arr, obj, v);
	assert heapArrayRc(arr, h) == 2;
	rcDecref(arr, obj, v);
	assert heapArrayRc(arr, h) == 1;
	assert heapSeqHandles(arr).length == 1;
	rcDecref(arr, obj, v);
	assert heapSeqHandles(arr).length == 0;
}

test "rc destroy decrefs children" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const parent = heapAllocArray(arr);
	const child = heapAllocArray(arr);
	const childVal = raiserArray(child);
	heapArrayPush(arr, parent, childVal);
	const parentVal = raiserArray(parent);
	assert heapArrayRc(arr, child) == 1;
	rcDecref(arr, obj, parentVal);
	assert heapSeqHandles(arr).length == 0;
}

test "alloc after a free holds one live array" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const h1 = heapAllocArray(arr);
	rcDecref(arr, obj, raiserArray(h1));
	heapAllocArray(arr);
	assert heapSeqHandles(arr).length == 1;
}

test "rc object destroy decrefs field refs" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const o = heapAllocObject(obj);
	const childArr = heapAllocArray(arr);
	const childVal = raiserArray(childArr);
	heapObjectSetField(createArrayHeap(), obj, o, "kids", childVal);
	const oVal = raiserObject(o);
	assert heapArrayRc(arr, childArr) == 1;
	rcDecref(arr, obj, oVal);
	assert obj.freeList.length == 1;
	assert heapSeqHandles(arr).length == 0;
}

// --- Object field convenience accessors ---
// These let the host read typed config fields from a VM result object.

export function heapObjectGetString(arr: RaiserArrayHeap, heap: RaiserObjectHeap, handle: int64, field: string): string {
	const val = heapObjectGetField(arr, heap, handle, field);
	return heapStringText(arr, val);
}

export function heapObjectGetInt(arr: RaiserArrayHeap, heap: RaiserObjectHeap, handle: int64, field: string): number {
	const val = heapObjectGetField(arr, heap, handle, field);
	return val.intVal as number;
}

export function heapObjectGetObjectHandle(arr: RaiserArrayHeap, heap: RaiserObjectHeap, handle: int64, field: string): int64 {
	const val = heapObjectGetField(arr, heap, handle, field);
	if (val.kind == RaiserValueKind.Object) return val.intVal;
	return -1;
}

// --- Heap Recycling ---
// Reset heaps to reclaim memory between @comptime evaluations.

export function clearArrayHeap(heap: RaiserArrayHeap): void {
	heap.mem = createVmMemory();
	heap.stringBytes.clear();
	heap.seqViews.clear();
	heap.orcRoots.length = 0;
	heap.orcThreshold = ORC_DEFAULT_THRESHOLD;
}

export function clearObjectHeap(heap: RaiserObjectHeap): void {
	heap.objects.length = 0;
	heap.freeList.length = 0;
}

// --- Object Heap Tests ---
test "alloc empty object" {
	const heap = createStructHeap();
	const h = heapAllocObject(heap);
	assert handleIndex(h) == 0;
	assert heapObjectFieldCount(heap, h) == 0;
}

test "set and get field" {
	const heap = createStructHeap();
	const h = heapAllocObject(heap);
	const v = raiserInt(42);
	heapObjectSetField(createArrayHeap(), heap, h, "x", v);
	assert heapObjectFieldCount(heap, h) == 1;
	assert heapObjectGetField(createArrayHeap(), heap, h, "x").intVal == 42;
}

test "multiple fields" {
	const heap = createStructHeap();
	const h = heapAllocObject(heap);
	const v1 = raiserInt(10);
	const v2 = raiserInt(20);
	heapObjectSetField(createArrayHeap(), heap, h, "x", v1);
	heapObjectSetField(createArrayHeap(), heap, h, "y", v2);
	assert heapObjectFieldCount(heap, h) == 2;
	assert heapObjectGetField(createArrayHeap(), heap, h, "x").intVal == 10;
	assert heapObjectGetField(createArrayHeap(), heap, h, "y").intVal == 20;
}

test "update existing field" {
	const heap = createStructHeap();
	const h = heapAllocObject(heap);
	const v1 = raiserInt(1);
	heapObjectSetField(createArrayHeap(), heap, h, "x", v1);
	const v2 = raiserInt(99);
	heapObjectSetField(createArrayHeap(), heap, h, "x", v2);
	assert heapObjectFieldCount(heap, h) == 1;
	assert heapObjectGetField(createArrayHeap(), heap, h, "x").intVal == 99;
}

test "get missing field returns nil" {
	const heap = createStructHeap();
	const h = heapAllocObject(heap);
	const val = heapObjectGetField(createArrayHeap(), heap, h, "missing");
	assert val.kind == RaiserValueKind.Nil;
}

test "object value kind" {
	const v = raiserObject(5);
	assert v.kind == RaiserValueKind.Object;
	assert v.intVal == 5;
	assert raiserToBool(createArrayHeap(), v);
}

test "clearArrayHeap resets storage" {
	const heap = createArrayHeap();
	const h = heapAllocArray(heap);
	const v = raiserInt(1);
	heapArrayPush(heap, h, v);
	assert heapSeqHandles(heap).length == 1;
	clearArrayHeap(heap);
	assert heapSeqHandles(heap).length == 0;
	const h2 = heapAllocArray(heap);
	assert heapArrayLen(heap, h2) == 0;
}

test "clearArrayHeap forgets the views of the arrays it drops, so an array placed at their reused address owns no view" {
	const heap = createArrayHeap();
	const base = heapAllocArray(heap);
	heapArrayPush(heap, base, raiserInt(1));
	heapAllocView(heap, raiserArray(base), 0, 1);
	heapAllocView(heap, raiserArray(base), 0, 1);
	clearArrayHeap(heap);
	const again = heapAllocArray(heap);
	assert again == base, `${again} ${base}`;
	assert heap.seqViews.get(again) == null;
}

test "a closure pair's env slot is cyclic and its fn slot and every other layout's slots are not" {
	const pair = createClassType(CLOSURE_LAYOUT, -1, [], ["fn", "env"], [RaiserRegClass.Word, RaiserRegClass.Ref]);
	assert !pair.cyclic[0] && pair.cyclic[1];
	const plain = createClassType("Holder", -1, [], ["fn", "env"], [RaiserRegClass.Word, RaiserRegClass.Ref]);
	assert !plain.cyclic[0] && !plain.cyclic[1];
}

test "clearObjectHeap resets storage" {
	const heap = createStructHeap();
	const h = heapAllocObject(heap);
	const v = raiserInt(42);
	heapObjectSetField(createArrayHeap(), heap, h, "x", v);
	assert heap.objects.length == 1;
	clearObjectHeap(heap);
	assert heap.objects.length == 0;
	// Re-allocate works after clear
	const h2 = heapAllocObject(heap);
	assert handleIndex(h2) == 0;
}

test "a kind below String holds no handle the counters touch" {
	const arrays = createArrayHeap();
	const objects = createStructHeap();
	const array = heapAllocArray(arrays);
	const object = heapAllocObject(objects);
	heapArraySetRc(arrays, array, 1);
	objects.objects[0].rc = 1;
	for (let k = 0; k < (RaiserValueKind.String as number); k++) rcIncref(arrays, objects, { kind: k as RaiserValueKind, intVal: array, floatVal: 0.0 });
	for (let k = 0; k < (RaiserValueKind.String as number); k++) rcIncref(arrays, objects, { kind: k as RaiserValueKind, intVal: object, floatVal: 0.0 });
	assert heapArrayRc(arrays, array) == 1 && objects.objects[0].rc == 1;
	for (let k = 0; k < (RaiserValueKind.String as number); k++) rcDecref(arrays, objects, { kind: k as RaiserValueKind, intVal: array, floatVal: 0.0 });
	assert heapArrayRc(arrays, array) == 1 && objects.objects[0].rc == 1 && heapSeqHandles(arrays).length == 1;
}

// --- String heap tests ---
test "a string frees at rc zero and its slot is reused" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const s = heapAllocString(arr, "abc");
	rcIncref(arr, obj, s);
	rcDecref(arr, obj, s);
	assert heapStringLive(arr) == 1;
	rcDecref(arr, obj, s);
	assert heapStringLive(arr) == 0;
	const again = heapAllocString(arr, "xyz");
	assert again.intVal == s.intVal;
	assert heapStringText(arr, again) == "xyz";
}

test "a string is an msString in VM memory: the length, then a payload that opens with its capacity and ends in a zero byte" {
	const arr = createArrayHeap();
	const v = heapAllocString(arr, "g\u00e9");
	const at = textAddress(v.intVal);
	assert ld64(at) == 3 && ld64(ld64(at + 8)) >= 3 && ldByte(ld64(at + 8) + 8 + 3) == 0 && isHeapBlock(arr.mem, ld64(at + 8));
	assert heapStringHandles(arr).length == 1 && heapStringHandles(arr)[0] == v.intVal;
	const memory = createVmMemory();
	const konst = testConstant(new Map<string, int64>(), memory, "kept");
	const constAt = textAddress(konst.intVal);
	assert ld64(constAt) == 4 && (ld64(ld64(constAt + 8)) & 4611686018427387904) != 0 && isConstMemory(memory, constAt) && !isHeapBlock(memory, ld64(constAt + 8));
}

test "a constant string reads the same from every heap and holds no count" {
	const a = createArrayHeap();
	const b = createArrayHeap();
	const obj = createStructHeap();
	const index = new Map<string, int64>();
	const memory = createVmMemory();
	const c = testConstant(index, memory, "shared");
	assert handleHeapKind(c.intVal) == RaiserHeapKind.ConstString && testConstant(index, memory, "shared").intVal == c.intVal;
	rcIncref(a, obj, c);
	rcDecref(a, obj, c);
	assert heapStringText(a, c) == "shared" && heapStringText(b, c) == "shared";
	assert heapStringLive(a) == 0;
}

test "a string whose bytes are not a whole UTF-8 sequence is stored, not taken for empty" {
	const heap = createArrayHeap();
	for (const text of ["é".byteSlice(0, 1), "é".byteSlice(1, 2), "a€".byteSlice(1, 3)]) {
		const v = heapAllocString(heap, text);
		assert v.intVal >= 0;
		assert heapStringText(heap, v).byteLength == text.byteLength;
	}
	assert heapAllocString(heap, "").intVal == emptyTextHandle();
}

test "destroying a container releases its strings" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const holder = heapAllocArray(arr);
	const s = heapAllocString(arr, "kept");
	heapArrayPush(arr, holder, s);
	assert heapStringHandles(arr).length == 1;
	rcDecref(arr, obj, raiserArray(holder));
	assert heapStringHandles(arr).length == 0;
}

test "a non-string reads as empty text" {
	assert heapStringText(createArrayHeap(), raiserInt(5)) == "";
}

// --- Handle tests ---
test "a handle names its heap kind: the kind recomputed from the handle equals the value's tag, for every heap" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const strand = heapAllocString(arr, "strand text");
	const memory = createVmMemory();
	const constant = testConstant(new Map<string, int64>(), memory, "constant text");
	const array = raiserArray(heapAllocArray(arr));
	const object = raiserObject(heapAllocObject(obj));
	const future = raiserFuture(makeHandle(3, RaiserHeapKind.Future));
	const box: RaiserValue = { kind: RaiserValueKind.Box, intVal: heapAllocBox(arr, raiserInt(5)), floatVal: 0.0 };
	const big = heapAllocBigInt(arr, "-ff");
	for (const v of [strand, constant, array, object, future, box, big]) {
		assert v.intVal != 0;
		assert handleKind(v.intVal) == v.kind, `${v.kind}`;
		assert handleAgrees(v.kind, v.intVal);
	}
	assert handleHeapKind(strand.intVal) == RaiserHeapKind.String && textRc(textAddress(strand.intVal)) == OWNED_BY_RECEIVER_RC;
	assert handleHeapKind(constant.intVal) == RaiserHeapKind.ConstString;
	assert handleKind(0) == RaiserValueKind.Nil && handleAgrees(RaiserValueKind.Nil, 0);
	assert handleKind(heapAllocString(arr, "").intVal) == RaiserValueKind.String;
}

test "a bigint cell is its own kind: never equal to the string of its text, equal to a bigint of the same value" {
	const arr = createArrayHeap();
	const big = heapAllocBigInt(arr, "-ff");
	const text = heapAllocString(arr, "-ff");
	assert big.kind == RaiserValueKind.BigInt && handleKind(text.intVal) == RaiserValueKind.String;
	assert !handleAgrees(RaiserValueKind.String, big.intVal) && !handleAgrees(RaiserValueKind.BigInt, text.intVal);
	assert !raiserEqual(arr, big, text) && raiserEqual(arr, big, heapAllocBigInt(arr, "-ff")) && !raiserEqual(arr, big, heapAllocBigInt(arr, "ff"));
	assert raiserToString(arr, big) == "-255" && raiserToBool(arr, big) && !raiserToBool(arr, heapAllocBigInt(arr, "0"));
	assert heapStringText(arr, big) == "";
}

test "a handle that names a different heap than the value's kind disagrees" {
	const arr = createArrayHeap();
	const array = heapAllocArray(arr);
	assert !handleAgrees(RaiserValueKind.Object, array);
	assert !handleAgrees(RaiserValueKind.String, array);
	assert !handleAgrees(RaiserValueKind.Nil, array);
	assert handleAgrees(RaiserValueKind.ElemAddr, array);
	assert !handleAgrees(RaiserValueKind.FieldAddr, array);
	assert handleAgrees(RaiserValueKind.Int, 12345);
}

test "a graph copy into another heap keeps each value's kind and the handle that names it" {
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const holder = heapAllocObject(sObj);
	heapObjectSetField(sArr, sObj, holder, "text", heapAllocString(sArr, "heap"));
	const memory = createVmMemory();
	heapObjectSetField(sArr, sObj, holder, "kept", testConstant(new Map<string, int64>(), memory, "const"));
	heapObjectSetField(sArr, sObj, holder, "list", raiserArray(heapAllocArray(sArr)));
	heapObjectSetField(sArr, sObj, holder, "box", { kind: RaiserValueKind.Box, intVal: heapAllocBox(sArr, heapAllocString(sArr, "boxed")), floatVal: 0.0 });
	heapObjectSetField(sArr, sObj, holder, "big", heapAllocBigInt(sArr, "1f"));
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserObject(holder));
	assert copied.kind == RaiserValueKind.Object && handleKind(copied.intVal) == RaiserValueKind.Object;
	assert heapBigIntText(dArr, heapObjectGetField(dArr, dObj, copied.intVal, "big")) == "1f";
	for (const name of ["text", "kept", "list", "box", "big"]) {
		const field = heapObjectGetField(dArr, dObj, copied.intVal, name);
		assert handleKind(field.intVal) == field.kind, name;
	}
	assert heapStringText(dArr, heapObjectGetField(dArr, dObj, copied.intVal, "text")) == "heap";
	assert heapStringText(dArr, heapBoxValue(dArr, heapObjectGetField(dArr, dObj, copied.intVal, "box").intVal)) == "boxed";
	assert heapBoxLive(dArr) == 1 && heapBoxLive(sArr) == 1;
}

test "a graph copy into another heap copies an image's constant as a heap string and passes a frozen one, so the copy outlives the image" {
	const index = new Map<string, int64>();
	const memory = createVmMemory();
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const konst = testConstant(index, memory, "kept by the copy");
	const copied = copyGraph(sArr, sObj, dArr, dObj, konst);
	assert handleHeapKind(copied.intVal) == RaiserHeapKind.String && heapStringText(dArr, copied) == "kept by the copy";
	const holder = heapAllocArray(sArr);
	heapArrayPush(sArr, holder, konst);
	const list = copyGraph(sArr, sObj, dArr, dObj, raiserArray(holder));
	assert handleHeapKind(heapArrayGet(dArr, list.intVal, 0).intVal) == RaiserHeapKind.String;
	for (const text of ["", "a"]) {
		const frozen = testConstant(index, memory, text);
		assert copyGraph(sArr, sObj, dArr, dObj, frozen).intVal == frozen.intVal, text;
	}
	assert copyGraph(sArr, sObj, sArr, sObj, konst).intVal == konst.intVal;
}

test "a box shares through its handle and frees its held value when its last holder lets go" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const text = heapAllocString(arr, "inside");
	const handle = heapAllocBox(arr, text);
	const box: RaiserValue = { kind: RaiserValueKind.Box, intVal: handle, floatVal: 0.0 };
	rcIncref(arr, obj, box);
	assert heapBoxLive(arr) == 1 && heapStringLive(arr) == 1;
	rcDecref(arr, obj, box);
	assert heapBoxLive(arr) == 1 && heapStringLive(arr) == 1;
	rcDecref(arr, obj, box);
	assert heapBoxLive(arr) == 0 && heapStringLive(arr) == 0;
	assert heapAllocBox(arr, raiserInt(1)) == handle;
}

test "readDyn reads through a box and passes anything else through" {
	const arr = createArrayHeap();
	const box: RaiserValue = { kind: RaiserValueKind.Box, intVal: heapAllocBox(arr, raiserInt(9)), floatVal: 0.0 };
	assert readDyn(arr, box).intVal == 9 && readDyn(arr, box).kind == RaiserValueKind.Int;
	assert readDyn(arr, raiserFloat(1.5)).floatVal == 1.5;
	assert raiserToBool(arr, box) && raiserToString(arr, box) == "9";
	assert raiserEqual(arr, box, raiserInt(9));
}

test "an address handle is a reference-domain value that copies as itself and fits no integer register" {
	const handle = addressHandle(4096);
	const held = handleValue(handle);
	assert held.kind == RaiserValueKind.Address && held.intVal == handle && addressOfHandle(held.intVal) == 4096;
	assert kindFitsClass(RaiserValueKind.Address, RaiserRegClass.Ref) && !kindFitsClass(RaiserValueKind.Address, RaiserRegClass.Word);
	assert !kindFitsClass(RaiserValueKind.Int, RaiserRegClass.Ref);
	assert !holdsCount(RaiserValueKind.Address) && handleAgrees(RaiserValueKind.Address, handle);
	assert raiserEqual(createArrayHeap(), held, raiserAddress(4096)) && !raiserEqual(createArrayHeap(), held, raiserAddress(4104));
	assert raiserAddress(0).kind == RaiserValueKind.Nil;
	const sArr = createArrayHeap();
	const sObj = createStructHeap();
	const dArr = createArrayHeap();
	const dObj = createStructHeap();
	const owner = heapAllocArray(sArr);
	heapArrayPush(sArr, owner, held);
	const copied = copyGraph(sArr, sObj, dArr, dObj, raiserArray(owner));
	const got = heapArrayGet(dArr, copied.intVal, 0);
	assert got.kind == RaiserValueKind.Address && got.intVal == handle;
}

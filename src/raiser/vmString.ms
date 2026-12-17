import {
	VmMemory, createVmMemory, allocConst, heapAllocUninit, heapDealloc, newCell, disposeCell, cellRc, setCellRc, st64, ld64, ldByte, stByte, copyBytes, liveCellBlocks,
} from "./memory";

extern function msStringLength(s: string): int64;
extern function msStringCharCodeAt(s: string, idx: int64): int64;
extern function msStringCompare(a: string, b: string): int32;
extern function msStringSlice(s: string, start: int64, end: int64): string;
extern function msStringSliceEquals(s: string, start: int64, end: int64, t: string): boolean;
extern function msStringIsAscii(s: string): boolean;
extern function memcpy(dst: Ptr<void>, src: Readonly<Ptr<uint8>>, n: uint64): Ptr<void>;
extern function msStringNew(data: cstring, length: int64): string;
@include("stdlib.h")
extern function calloc(count: uint64, size: uint64): Ptr<void>;

// The Raiser keeps strings in VM memory with the msString layout at host addresses, so the string runtime reads them in place.
@inline
function textAt(at: int64): Ptr<string> {
	return at as Ptr<string>;
}

const STRLIT_FLAG: int64 = 4611686018427387904;
const CAP_FLAGS: int64 = 8070450532247928832;
const PAYLOAD_DATA = 8;
const STRING_VALUE_SIZE = 16;
const ASCII_CHECKED: int64 = 2305843009213693952;
const ASCII_FLAG: int64 = 1152921504606846976;
const MIN_CAP: int64 = 4;

function payloadBytes(cap: int64): int64 {
	return PAYLOAD_DATA + cap + 1;
}

function fillText(at: int64, payload: int64, len: int64, text: string, flags: int64): void {
	st64(at, len);
	st64(at + 8, payload);
	if (len == 0) return;
	st64(payload, len | flags);
	memcpy((payload + PAYLOAD_DATA) as Ptr<void>, text.asBytes() as Readonly<Ptr<uint8>>, len as uint64);
	stByte(payload + PAYLOAD_DATA + len, 0);
}

export function allocConstText(memory: VmMemory, text: string): int64 {
	const len = text.byteLength as int64;
	const at = allocConst(memory, STRING_VALUE_SIZE, 8);
	fillText(at, len == 0 ? 0 : allocConst(memory, payloadBytes(len), 8), len, text, STRLIT_FLAG);
	return at;
}

const ASCII_TEXT_STRIDE: int64 = 32;

function allocAsciiTexts(): int64 {
	if (STRING_VALUE_SIZE + payloadBytes(1) > ASCII_TEXT_STRIDE) throw new Error("internal: a one-character text does not fit its slot in the ASCII block");
	const block = calloc(1, (129 * ASCII_TEXT_STRIDE) as uint64) as int64;
	if (block == 0) throw new Error("internal: the host refused the block of one-character texts");
	for (let byte: int64 = 0; byte < 0x80; byte += 1) {
		const at = block + byte * ASCII_TEXT_STRIDE;
		fillText(at, at + STRING_VALUE_SIZE, 1, String.fromCharCode(byte as int32), STRLIT_FLAG);
	}
	fillText(block + 128 * ASCII_TEXT_STRIDE, 0, 0, "", STRLIT_FLAG);
	return block;
}

const ASCII_TEXTS: int64 = allocAsciiTexts();

export const EMPTY_TEXT: int64 = ASCII_TEXTS + 128 * ASCII_TEXT_STRIDE;

@inline
export function asciiText(byte: int64): int64 {
	return ASCII_TEXTS + byte * ASCII_TEXT_STRIDE;
}

export function isFrozenText(at: int64): boolean {
	return at >= ASCII_TEXTS && at <= EMPTY_TEXT;
}

export const TEXT_TYPE_INDEX: int64 = -1;

export function allocHeapText(mem: VmMemory, text: string, rc: int64, typeIndex: int64 = TEXT_TYPE_INDEX): int64 {
	const len = text.byteLength as int64;
	const cell = newCell(mem, STRING_VALUE_SIZE, 8, typeIndex, false);
	setCellRc(cell, rc);
	fillText(cell, len == 0 ? 0 : heapAllocUninit(mem, payloadBytes(len)), len, text, 0);
	return cell;
}

export function allocHeapTextToFill(mem: VmMemory, len: int64, rc: int64): int64 {
	const cell = newCell(mem, STRING_VALUE_SIZE, 8, TEXT_TYPE_INDEX, false);
	setCellRc(cell, rc);
	st64(cell, len);
	st64(cell + 8, 0);
	if (len == 0) return cell;
	const payload = heapAllocUninit(mem, payloadBytes(len));
	st64(payload, len);
	stByte(payload + PAYLOAD_DATA + len, 0);
	st64(cell + 8, payload);
	return cell;
}

// Never null, as seqDataAt.
@inline
export function textDataAt(at: int64): int64 {
	const p = ld64(at + 8);
	return p == 0 ? at : p + PAYLOAD_DATA;
}

function isLiteralPayload(payload: int64): boolean {
	return (ld64(payload) & STRLIT_FLAG) != 0;
}

export function freeHeapText(mem: VmMemory, cell: int64): void {
	const payload = ld64(cell + 8);
	if (payload != 0 && !isLiteralPayload(payload)) heapDealloc(mem, payload);
	disposeCell(mem, cell, 8);
}

@inline
export function textRc(cell: int64): int64 {
	return cellRc(cell);
}

@inline
export function setTextRc(cell: int64, rc: int64): void {
	setCellRc(cell, rc);
}

@inline
export function textLoad(at: int64): string {
	const len = ld64(at);
	if (len == 0) return "";
	return msStringNew(((ld64(at + 8) + PAYLOAD_DATA) as Ptr<uint8>) as cstring, len);
}

@inline
export function textByteLength(at: int64): int64 {
	return ld64(at);
}

@inline
export function textLength(at: int64): int64 {
	return msStringLength(textAt(at)[0]);
}

@inline
export function textEquals(a: int64, b: int64): boolean {
	return textAt(a)[0] == textAt(b)[0];
}

export function textLess(a: int64, b: int64): boolean {
	return msStringCompare(textAt(a)[0], textAt(b)[0]) < 0;
}

export function textLessEq(a: int64, b: int64): boolean {
	return msStringCompare(textAt(a)[0], textAt(b)[0]) <= 0;
}

export function textSlice(at: int64, start: int64, end: int64): string {
	return msStringSlice(textAt(at)[0], start, end);
}

@inline
export function textSliceEquals(at: int64, start: int64, end: int64, other: int64): boolean {
	return msStringSliceEquals(textAt(at)[0], start, end, textAt(other)[0]);
}

export function textCharCodeAt(at: int64, idx: int64): int64 {
	if (idx < 0) return -1;
	return msStringCharCodeAt(textAt(at)[0], idx);
}

export function textByteAt(at: int64, idx: int64): int64 {
	if (idx < 0 || idx >= ld64(at)) return -1;
	return ldByte(ld64(at + 8) + PAYLOAD_DATA + idx);
}

export function textConcat(mem: VmMemory, a: int64, b: int64, rc: int64): int64 {
	const la = ld64(a);
	const lb = ld64(b);
	const cell = newCell(mem, STRING_VALUE_SIZE, 8, -1, false);
	setCellRc(cell, rc);
	st64(cell, la + lb);
	st64(cell + 8, 0);
	if (la + lb == 0) return cell;
	const payload = heapAllocUninit(mem, payloadBytes(la + lb));
	st64(payload, la + lb);
	copyBytes(payload + PAYLOAD_DATA, ld64(a + 8) + PAYLOAD_DATA, la);
	copyBytes(payload + PAYLOAD_DATA + la, ld64(b + 8) + PAYLOAD_DATA, lb);
	stByte(payload + PAYLOAD_DATA + la + lb, 0);
	st64(cell + 8, payload);
	return cell;
}

// The in-place append for a destination the VM owns: false when the payload has to grow, is shared or is a literal.
function tryAppendInPlace(dst: int64, src: int64): boolean {
	const added = ld64(src);
	if (added == 0) return true;
	const payload = ld64(dst + 8);
	const from = ld64(src + 8);
	if (payload == 0 || payload == from) return false;
	msStringIsAscii(textAt(src)[0]);
	const cap = ld64(payload);
	const srcCap = ld64(from);
	const len = ld64(dst);
	if ((cap & STRLIT_FLAG) != 0 || len + added > (cap & ~CAP_FLAGS)) return false;
	copyBytes(payload + PAYLOAD_DATA + len, from + PAYLOAD_DATA, added);
	st64(dst, len + added);
	stByte(payload + PAYLOAD_DATA + len + added, 0);
	if ((srcCap & ASCII_FLAG) == 0) st64(payload, (cap | ASCII_CHECKED) & ~ASCII_FLAG);
	return true;
}

export function textAppend(mem: VmMemory, dst: int64, src: int64): void {
	if (tryAppendInPlace(dst, src)) return;
	const len = ld64(dst);
	const added = ld64(src);
	const newLen = len + added;
	const old = ld64(dst + 8);
	const reusable = old != 0 && !isLiteralPayload(old);
	let cap = Math.max(newLen, MIN_CAP);
	if (reusable) cap = Math.max(cap, ((ld64(old) & ~CAP_FLAGS) * 3) / 2);
	const payload = heapAllocUninit(mem, payloadBytes(cap));
	st64(payload, cap);
	if (len > 0) copyBytes(payload + PAYLOAD_DATA, old + PAYLOAD_DATA, len);
	copyBytes(payload + PAYLOAD_DATA + len, ld64(src + 8) + PAYLOAD_DATA, added);
	stByte(payload + PAYLOAD_DATA + newLen, 0);
	if (reusable) heapDealloc(mem, old);
	st64(dst + 8, payload);
	st64(dst, newLen);
}

test "a heap string stores its bytes in VM memory and the string runtime reads it in place" {
	const mem = createVmMemory();
	const s = allocHeapText(mem, "aé€😀", 1);
	assert textByteLength(s) == 10 && textLength(s) == 5 && textLoad(s) == "aé€😀" && textRc(s) == 1;
	assert textSlice(s, 1, 3) == "é€" && textCharCodeAt(s, 0) == 97 && textCharCodeAt(s, 9) == -1 && textByteAt(s, 1) == 195 && textByteAt(s, 10) == -1;
	const other = allocHeapText(mem, "aé€😁", 1);
	assert !textEquals(s, other) && textLess(s, other) && textLessEq(s, s) && textEquals(s, allocHeapText(mem, "aé€😀", 1));
	assert textLoad(EMPTY_TEXT) == "" && textLength(EMPTY_TEXT) == 0 && textLoad(allocConstText(mem, "kept")) == "kept";
}

test "each ASCII byte has its one-character text in the frozen block, the empty text after them" {
	for (let byte: int64 = 0; byte < 0x80; byte += 1) {
		const at = asciiText(byte);
		assert textByteLength(at) == 1 && textByteAt(at, 0) == byte && textLoad(at) == String.fromCharCode(byte as int32);
	}
	assert EMPTY_TEXT == asciiText(128) && textByteLength(EMPTY_TEXT) == 0;
	assert isFrozenText(asciiText(0)) && isFrozenText(EMPTY_TEXT) && !isFrozenText(allocConstText(createVmMemory(), "ab"));
}

test "an append stays in the payload while it fits, grows it by half and frees the old one, and a literal is copied first" {
	const mem = createVmMemory();
	const literal = allocConstText(mem, "ab");
	const dst = allocHeapText(mem, "x", 1);
	textAppend(mem, dst, literal);
	const first = ld64(dst + 8);
	assert textLoad(dst) == "xab" && ld64(first) == 4;
	const tail = allocHeapText(mem, "cdefgh", 1);
	textAppend(mem, dst, tail);
	const grown = ld64(dst + 8);
	assert textLoad(dst) == "xabcdefgh" && grown != first && ld64(grown) == 9;
	textAppend(mem, dst, EMPTY_TEXT);
	assert ld64(dst + 8) == grown;
	const fromLiteral = allocHeapText(mem, "", 1);
	textAppend(mem, fromLiteral, literal);
	assert textLoad(fromLiteral) == "ab" && textLoad(literal) == "ab" && ld64(fromLiteral + 8) != ld64(literal + 8);
	const joined = textConcat(mem, dst, literal, 1);
	assert textLoad(joined) == "xabcdefghab";
	freeHeapText(mem, dst);
	freeHeapText(mem, tail);
	freeHeapText(mem, fromLiteral);
	freeHeapText(mem, joined);
	assert liveCellBlocks(mem).length == 0;
}

import { VmMemory, createVmMemory, heapAllocUninit, heapDealloc, newCell, disposeCell, setCellRc, setCellRootIdx, ld64, st64, copyBytes, zeroRange } from "./memory";
import { RaiserRegClass, ElemWidth } from "./bytecode";

@include("runtime/core/hashBits.h")
extern function msBitsFloat64(u: int64): float64;
extern function msFloat64Bits(d: float64): int64;

// A typed array cell: `{len, p, meta, base}` after the reference header. `p` is the payload `{cap, elements}`
// and `base` is the handle of the array a view stands on (0 for a plain array). A view's `p` points into its
// base's payload, so an element is read the same way from both.
export const SEQ_CELL_SIZE: int64 = 32;
export const SEQ_TYPE_INDEX: int64 = -2;

const PAYLOAD_DATA: int64 = 8;
const MIN_CAP: int64 = 4;
const CLASS_MASK: int64 = 7;
const WIDTH_SHIFT: int64 = 3;
const CYCLIC_BIT: int64 = 64;
const UNCOUNTED_BIT: int64 = 128;
const UNOWNED_BIT: int64 = 2048;
const SHIFT_SHIFT: int64 = 8;
const DYN_SHIFT: int64 = 4;

// A block array holds structs inline: every element is `stride` bytes of the struct's C layout, addressed by
// the element's index times the stride. Its class code is BLOCK_CLASS, which no register has, so no typed
// load, store or push of the register classes can reach it; the stride sits above the other meta fields.
export const BLOCK_CLASS: int64 = 5;
const STRIDE_SHIFT: int64 = 16;
const STRIDE_MASK: int64 = 65535;
const PARTS_SHIFT: int64 = 32;

function widthShift(width: ElemWidth): int64 {
	return match (width) {
		ElemWidth.Wide => 3,
		ElemWidth.I32 | ElemWidth.U32 | ElemWidth.F32 => 2,
		ElemWidth.I16 | ElemWidth.U16 => 1,
		ElemWidth.I8 | ElemWidth.U8 => 0,
	};
}

export function seqNew(mem: VmMemory, cls: RaiserRegClass, width: ElemWidth, cyclic: boolean, uncounted: boolean, rc: int64): int64 {
	const cell = newCell(mem, SEQ_CELL_SIZE, 8, SEQ_TYPE_INDEX, true);
	setCellRc(cell, rc);
	setCellRootIdx(cell, 0);
	const meta: int64 = (cls as int64) | ((width as int64) << WIDTH_SHIFT) | (cyclic ? CYCLIC_BIT : 0) | (uncounted ? UNCOUNTED_BIT : 0) | ((cls == RaiserRegClass.Dyn ? DYN_SHIFT : widthShift(width)) << SHIFT_SHIFT);
	st64(cell + 16, meta);
	return cell;
}

// A block array of `stride`-byte elements; the elements are zero-initialised memory the caller writes through addresses.
// `partsType` is 1 + the class table index of the element struct whose string parts each element holds, 0 for an element of scalars.
export function seqNewBlock(mem: VmMemory, stride: int64, rc: int64, partsType: int64 = 0): int64 {
	if (stride <= 0 || stride > STRIDE_MASK) throw new Error(`internal: a block array of ${stride}-byte elements`);
	const cell = newCell(mem, SEQ_CELL_SIZE, 8, SEQ_TYPE_INDEX, true);
	setCellRc(cell, rc);
	setCellRootIdx(cell, 0);
	st64(cell + 16, BLOCK_CLASS | (stride << STRIDE_SHIFT) | (partsType << PARTS_SHIFT));
	return cell;
}

@inline
export function seqIsBlock(c: int64): boolean {
	return (ld64(c + 16) & CLASS_MASK) == BLOCK_CLASS;
}

export function seqStride(c: int64): int64 {
	return (ld64(c + 16) >> STRIDE_SHIFT) & STRIDE_MASK;
}

// 1 + the class table index of the struct a block array's elements hold string parts of, 0 when they hold none.
export function seqBlockType(c: int64): int64 {
	return ld64(c + 16) >> PARTS_SHIFT;
}

// The bytes `n` elements take: `n` times the stride of a block array, otherwise `n` shifted by the element width.
@inline
function bytesOf(meta: int64, n: int64): int64 {
	return (meta & CLASS_MASK) == BLOCK_CLASS ? n * ((meta >> STRIDE_SHIFT) & STRIDE_MASK) : n << ((meta >> SHIFT_SHIFT) & 7);
}

// The address of element `i` of a block array; the index is the caller's to have checked.
export function seqElemAddr(c: int64, i: int64): int64 {
	return ld64(c + 8) + PAYLOAD_DATA + i * seqStride(c);
}

@inline
export function seqLen(c: int64): number {
	return ld64(c) as number;
}

@inline
export function seqClass(c: int64): RaiserRegClass {
	const code = ld64(c + 16) & CLASS_MASK;
	return code == BLOCK_CLASS ? RaiserRegClass.Word : code as RaiserRegClass;
}

// Never null: C's memcpy and the hash kernels take a null source as undefined even for zero bytes.
@inline
export function seqDataAt(c: int64): int64 {
	const p = ld64(c + 8);
	return p == 0 ? c : p + PAYLOAD_DATA;
}

export function seqWidth(c: int64): ElemWidth {
	return ((ld64(c + 16) >> WIDTH_SHIFT) & 7) as ElemWidth;
}

export function seqCyclic(c: int64): boolean {
	return (ld64(c + 16) & CYCLIC_BIT) != 0;
}

export function seqUncounted(c: int64): boolean {
	return (ld64(c + 16) & UNCOUNTED_BIT) != 0;
}

export function seqUnowned(c: int64): boolean {
	return (ld64(c + 16) & UNOWNED_BIT) != 0;
}

export function seqSetFlags(c: int64, cyclic: boolean, uncounted: boolean, unowned: boolean): void {
	st64(c + 16, (ld64(c + 16) & ~(CYCLIC_BIT | UNCOUNTED_BIT | UNOWNED_BIT)) | (cyclic ? CYCLIC_BIT : 0) | (uncounted ? UNCOUNTED_BIT : 0) | (unowned ? UNOWNED_BIT : 0));
}

@inline
export function seqCount(c: int64): int64 {
	return ld64(c);
}

@inline
export function seqClassWidth(c: int64): int64 {
	return ld64(c + 16) & (CLASS_MASK | (7 << WIDTH_SHIFT));
}

@inline
export function seqLoadWide(c: int64, i: int64): int64 {
	return ld64(ld64(c + 8) + PAYLOAD_DATA + (i << 3));
}

@inline
export function seqPushWideInPlace(c: int64, v: int64): boolean {
	const p = ld64(c + 8);
	const n = ld64(c);
	if (p == 0 || n >= ld64(p)) return false;
	st64(p + PAYLOAD_DATA + (n << 3), v);
	st64(c, n + 1);
	return true;
}

@inline
export function seqBase(c: int64): int64 {
	return ld64(c + 24);
}

function narrowLoad(at: int64, width: ElemWidth): int64 {
	return match (width) {
		ElemWidth.I32 => (at as Ptr<int32>)[0] as int64,
		ElemWidth.I16 => (at as Ptr<int16>)[0] as int64,
		ElemWidth.I8 => (at as Ptr<int8>)[0] as int64,
		ElemWidth.U32 => (at as Ptr<uint32>)[0] as int64,
		ElemWidth.U16 => (at as Ptr<uint16>)[0] as int64,
		ElemWidth.U8 => (at as Ptr<uint8>)[0] as int64,
		ElemWidth.F32 => msFloat64Bits((at as Ptr<float32>)[0] as float64),
		ElemWidth.Wide => (at as Ptr<int64>)[0],
	};
}

function narrowStore(at: int64, width: ElemWidth, v: int64): void {
	match (width) {
		ElemWidth.I32 | ElemWidth.U32 => { (at as Ptr<uint32>)[0] = (v & 0xFFFFFFFF) as uint32; },
		ElemWidth.I16 | ElemWidth.U16 => { (at as Ptr<uint16>)[0] = (v & 0xFFFF) as uint16; },
		ElemWidth.I8 | ElemWidth.U8 => { (at as Ptr<uint8>)[0] = (v & 0xFF) as uint8; },
		ElemWidth.F32 => { (at as Ptr<float32>)[0] = msBitsFloat64(v) as float32; },
		ElemWidth.Wide => { (at as Ptr<int64>)[0] = v; },
	}
}

@inline
function elemAt(c: int64, meta: int64, i: number): int64 {
	return ld64(c + 8) + PAYLOAD_DATA + ((i as int64) << ((meta >> SHIFT_SHIFT) & 7));
}

// The element at `i` as the word its register class holds; the index is the caller's to have checked.
@inline
export function seqLoad(c: int64, i: number): int64 {
	const meta = ld64(c + 16);
	const at = elemAt(c, meta, i);
	const width = (meta >> WIDTH_SHIFT) & 7;
	if (width == 0) return ld64(at);
	return narrowLoad(at, width as ElemWidth);
}

@inline
export function seqStore(c: int64, i: number, v: int64): void {
	const meta = ld64(c + 16);
	const at = elemAt(c, meta, i);
	const width = (meta >> WIDTH_SHIFT) & 7;
	if (width == 0) {
		st64(at, v);
		return;
	}
	narrowStore(at, width as ElemWidth, v);
}

// A Dyn array's element is 16 bytes: the value's kind, then its payload bits (a float's bits, otherwise the integer word).
export function seqDynKind(c: int64, i: number): int64 {
	return ld64(elemAt(c, ld64(c + 16), i));
}

export function seqDynBits(c: int64, i: number): int64 {
	return ld64(elemAt(c, ld64(c + 16), i) + 8);
}

export function seqDynStore(c: int64, i: number, kind: int64, bits: int64): void {
	const at = elemAt(c, ld64(c + 16), i);
	st64(at, kind);
	st64(at + 8, bits);
}

function reserve(mem: VmMemory, c: int64, newLen: int64): void {
	const p = ld64(c + 8);
	const cap = p == 0 ? 0 : ld64(p);
	if (newLen <= cap) return;
	const meta = ld64(c + 16);
	const grown = Math.max(Math.max(newLen, MIN_CAP), cap * 3 / 2);
	const fresh = heapAllocUninit(mem, PAYLOAD_DATA + bytesOf(meta, grown));
	st64(fresh, grown);
	if (p != 0) {
		copyBytes(fresh + PAYLOAD_DATA, p + PAYLOAD_DATA, bytesOf(meta, ld64(c)));
		heapDealloc(mem, p);
	}
	st64(c + 8, fresh);
}

export function seqPushDyn(mem: VmMemory, c: int64, kind: int64, bits: int64): void {
	const n = ld64(c);
	reserve(mem, c, n + 1);
	st64(c, n + 1);
	seqDynStore(c, n as number, kind, bits);
}

export function seqPush(mem: VmMemory, c: int64, v: int64): void {
	const n = ld64(c);
	reserve(mem, c, n + 1);
	st64(c, n + 1);
	seqStore(c, n as number, v);
}

// Truncates, or extends with zeros (the zero of every element class is the all-zero word).
export function seqSetLen(mem: VmMemory, c: int64, n: int64): void {
	const len = ld64(c);
	if (n > len) {
		reserve(mem, c, n);
		const meta = ld64(c + 16);
		zeroRange(ld64(c + 8) + PAYLOAD_DATA + bytesOf(meta, len), bytesOf(meta, n - len));
	}
	st64(c, n);
}

export function seqSetLenUnfilled(mem: VmMemory, c: int64, n: int64): void {
	reserve(mem, c, n);
	st64(c, n);
}

export function seqRemove(c: int64, start: number, count: number): void {
	const len = ld64(c);
	const meta = ld64(c + 16);
	const data = ld64(c + 8) + PAYLOAD_DATA;
	copyBytes(data + bytesOf(meta, start as int64), data + bytesOf(meta, (start + count) as int64), bytesOf(meta, len - ((start + count) as int64)));
	st64(c, len - (count as int64));
}

// Opens a zeroed element of a block array at `index` (the length appends) and gives its address.
export function seqOpen(mem: VmMemory, c: int64, index: number): int64 {
	const len = ld64(c);
	reserve(mem, c, len + 1);
	const meta = ld64(c + 16);
	const data = ld64(c + 8) + PAYLOAD_DATA;
	copyBytes(data + bytesOf(meta, (index + 1) as int64), data + bytesOf(meta, index as int64), bytesOf(meta, len - (index as int64)));
	st64(c, len + 1);
	const at = data + bytesOf(meta, index as int64);
	zeroRange(at, bytesOf(meta, 1));
	return at;
}

export function seqInsert(mem: VmMemory, c: int64, index: number, v: int64): void {
	if (seqIsBlock(c)) throw new Error("internal: a block array takes an element through seqOpen");
	const len = ld64(c);
	reserve(mem, c, len + 1);
	const shift = (ld64(c + 16) >> SHIFT_SHIFT) & 7;
	const data = ld64(c + 8) + PAYLOAD_DATA;
	copyBytes(data + (((index + 1) as int64) << shift), data + ((index as int64) << shift), (len - (index as int64)) << shift);
	st64(c, len + 1);
	seqStore(c, index, v);
}

export function seqInsertDyn(mem: VmMemory, c: int64, index: number, kind: int64, bits: int64): void {
	const len = ld64(c);
	reserve(mem, c, len + 1);
	const data = ld64(c + 8) + PAYLOAD_DATA;
	copyBytes(data + (((index + 1) as int64) << DYN_SHIFT), data + ((index as int64) << DYN_SHIFT), (len - (index as int64)) << DYN_SHIFT);
	st64(c, len + 1);
	seqDynStore(c, index, kind, bits);
}

export function seqReverse(c: int64): void {
	if (seqIsBlock(c)) {
		const stride = seqStride(c);
		let k: int64 = seqCount(c) - 1;
		for (let i: int64 = 0; i < k; i += 1) {
			const lo = seqElemAddr(c, i) as Ptr<uint8>;
			const hi = seqElemAddr(c, k) as Ptr<uint8>;
			for (let b: int64 = 0; b < stride; b += 1) {
				const kept = lo[b];
				lo[b] = hi[b];
				hi[b] = kept;
			}
			k -= 1;
		}
		return;
	}
	if (seqClass(c) == RaiserRegClass.Dyn) {
		let k = seqLen(c) - 1;
		for (let i = 0; i < k; i += 1) {
			const kind = seqDynKind(c, i);
			const bits = seqDynBits(c, i);
			seqDynStore(c, i, seqDynKind(c, k), seqDynBits(c, k));
			seqDynStore(c, k, kind, bits);
			k -= 1;
		}
		return;
	}
	let j = seqLen(c) - 1;
	for (let i = 0; i < j; i += 1) {
		const kept = seqLoad(c, i);
		seqStore(c, i, seqLoad(c, j));
		seqStore(c, j, kept);
		j -= 1;
	}
}

// A view over `len` elements of the plain array `base` from `off`.
export function seqNewView(mem: VmMemory, base: int64, baseHandle: int64, off: int64, len: int64, rc: int64): int64 {
	const meta = ld64(base + 16);
	const view = newCell(mem, SEQ_CELL_SIZE, 8, SEQ_TYPE_INDEX, true);
	setCellRc(view, rc);
	setCellRootIdx(view, 0);
	st64(view + 16, meta);
	st64(view, len);
	const p = ld64(base + 8);
	st64(view + 8, p == 0 ? 0 : p + bytesOf(meta, off));
	st64(view + 24, baseHandle);
	return view;
}

// A view of a byte array's payload as elements of another class and width: `byteOff` is a multiple of the
// element size, so the view's own shift turns its offset back into elements when the base moves its payload.
export function seqNewViewAs(mem: VmMemory, base: int64, baseHandle: int64, byteOff: int64, len: int64, rc: int64, cls: RaiserRegClass, width: ElemWidth): int64 {
	const view = newCell(mem, SEQ_CELL_SIZE, 8, SEQ_TYPE_INDEX, true);
	setCellRc(view, rc);
	setCellRootIdx(view, 0);
	st64(view + 16, (cls as int64) | ((width as int64) << WIDTH_SHIFT) | (widthShift(width) << SHIFT_SHIFT));
	st64(view, len);
	const p = ld64(base + 8);
	st64(view + 8, p == 0 ? 0 : p + byteOff);
	st64(view + 24, baseHandle);
	return view;
}

export function elemWidthBytes(width: ElemWidth): int64 {
	return 1 << widthShift(width);
}

// How many elements into its base's payload a view starts.
export function seqViewOffset(view: int64): int64 {
	const base = (ld64(view + 24) >> 3) << 3;
	const p = ld64(view + 8);
	if (p == 0) return 0;
	const meta = ld64(view + 16);
	return (meta & CLASS_MASK) == BLOCK_CLASS ? (p - ld64(base + 8)) / ((meta >> STRIDE_SHIFT) & STRIDE_MASK) : (p - ld64(base + 8)) >> ((meta >> SHIFT_SHIFT) & 7);
}

// Points a view at `off` elements into the payload its base has now.
export function seqPointViewInto(view: int64, off: int64): void {
	const base = (ld64(view + 24) >> 3) << 3;
	const p = ld64(base + 8);
	st64(view + 8, p == 0 ? 0 : p + bytesOf(ld64(view + 16), off));
}

export function seqSwapContents(a: int64, b: int64): void {
	for (let off = 0; off < SEQ_CELL_SIZE; off += 8) {
		const kept = ld64(a + off);
		st64(a + off, ld64(b + off));
		st64(b + off, kept);
	}
}

// Returns the cell and, for a plain array, its payload to the heap.
export function seqFree(mem: VmMemory, c: int64): void {
	const p = ld64(c + 8);
	if (ld64(c + 24) == 0 && p != 0) heapDealloc(mem, p);
	disposeCell(mem, c, 8);
}

test "a typed sequence stores each width, grows, removes, inserts and reverses" {
	const mem = createVmMemory();
	const a = seqNew(mem, RaiserRegClass.Word, ElemWidth.I32, false, false, 1);
	for (let i = 0; i < 100; i += 1) seqPush(mem, a, i * 3 - 50);
	assert seqLen(a) == 100 && seqLoad(a, 0) == -50 && seqLoad(a, 99) == 247;
	seqStore(a, 5, 4294967295 + 2);
	assert seqLoad(a, 5) == 1;
	seqRemove(a, 0, 10);
	assert seqLen(a) == 90 && seqLoad(a, 0) == -20 && seqLoad(a, 89) == 247;
	seqInsert(mem, a, 2, -7);
	assert seqLen(a) == 91 && seqLoad(a, 2) == -7 && seqLoad(a, 3) == -14;
	seqReverse(a);
	assert seqLoad(a, 0) == 247 && seqLoad(a, 90) == -20;
	seqSetLen(mem, a, 3);
	seqSetLen(mem, a, 6);
	assert seqLen(a) == 6 && seqLoad(a, 3) == 0 && seqLoad(a, 5) == 0;
	const u = seqNew(mem, RaiserRegClass.Word, ElemWidth.U8, false, false, 1);
	seqPush(mem, u, 300);
	seqPush(mem, u, -1);
	assert seqLoad(u, 0) == 44 && seqLoad(u, 1) == 255;
	const f = seqNew(mem, RaiserRegClass.Float, ElemWidth.F32, false, false, 1);
	seqPush(mem, f, msFloat64Bits(0.5));
	assert msBitsFloat64(seqLoad(f, 0)) == 0.5;
	const view = seqNewView(mem, a, 0, 1, 2, 1);
	assert seqLen(view) == 2 && seqLoad(view, 0) == seqLoad(a, 1);
}

test "a block array holds elements of any stride in place, opens, removes, reverses and views them" {
	try {
		const mem = createVmMemory();
		const a = seqNewBlock(mem, 12, 1);
		assert seqIsBlock(a) && seqStride(a) == 12 && seqLen(a) == 0;
		for (let i = 0; i < 50; i += 1) {
			const at = seqOpen(mem, a, seqLen(a));
			assert (at as Ptr<int32>)[0] == 0 && (at as Ptr<int32>)[2] == 0;
			(at as Ptr<int32>)[0] = i;
			(at as Ptr<int32>)[2] = i * 2;
		}
		assert seqLen(a) == 50 && (seqElemAddr(a, 49) as Ptr<int32>)[2] == 98 && (seqElemAddr(a, 7) as Ptr<int32>)[0] == 7;
		const mid = seqOpen(mem, a, 3);
		assert (mid as Ptr<int32>)[0] == 0 && (mid as Ptr<int32>)[1] == 0 && (mid as Ptr<int32>)[2] == 0;
		(mid as Ptr<int32>)[0] = 1000;
		assert seqLen(a) == 51 && (seqElemAddr(a, 3) as Ptr<int32>)[0] == 1000 && (seqElemAddr(a, 4) as Ptr<int32>)[0] == 3 && (seqElemAddr(a, 50) as Ptr<int32>)[2] == 98;
		seqRemove(a, 3, 2);
		assert seqLen(a) == 49 && (seqElemAddr(a, 3) as Ptr<int32>)[0] == 4 && (seqElemAddr(a, 3) as Ptr<int32>)[2] == 8;
		seqReverse(a);
		assert (seqElemAddr(a, 0) as Ptr<int32>)[0] == 49 && (seqElemAddr(a, 0) as Ptr<int32>)[2] == 98 && (seqElemAddr(a, 48) as Ptr<int32>)[0] == 0;
		seqSetLen(mem, a, 2);
		seqSetLen(mem, a, 4);
		assert seqLen(a) == 4 && (seqElemAddr(a, 3) as Ptr<int32>)[0] == 0 && (seqElemAddr(a, 3) as Ptr<int32>)[2] == 0 && (seqElemAddr(a, 1) as Ptr<int32>)[0] == 48;
		const view = seqNewView(mem, a, a, 1, 2, 1);
		assert seqLen(view) == 2 && seqElemAddr(view, 0) == seqElemAddr(a, 1) && seqViewOffset(view) == 1;
		seqPointViewInto(view, 2);
		assert seqElemAddr(view, 0) == seqElemAddr(a, 2);

	} catch (e) {
		assert false, (e as Error).message;
	}
}

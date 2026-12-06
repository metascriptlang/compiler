// The typed arrays of every backend. On C and the engine: one owned byte payload per ArrayBuffer,
// and views that share it; a view reads and writes its elements as a Span of its element type over
// the payload, so the subscripts, `set` and `join` are one body for every element type. On JS each
// `@jsHost` class is the host's class of its name and its members the host's, so a value crosses to
// a JS API with no copy.

import { Math, ceil, floor, round } from "../math";

when (c) {
	extern function cMemset(p: Ptr<uint8>, value: int32, size: uint64): Ptr<uint8> from "memset";

	@inline
	function viewData(payload: Span<uint8>, byteStart: int64): Ptr<uint8> {
		const first = (payload as Ptr<void>) as Ptr<uint8>;
		return payload.length == 0 ? first : first + byteStart;
	}
}

// A `fill` loop counts in int64: with a number index clang emits a store per element instead of
// memset, 64x slower on a 16 KB Buffer (M1, 2026-11-13).
@inline
function relativeIndex(index: number, length: number): number {
	if (index > -9007199254740992 && index < 9007199254740992) {
		const whole = index as int64;
		const size = length as int64;
		if (whole < 0) return (whole + size < 0 ? 0 : whole + size) as number;
		return (whole > size ? size : whole) as number;
	}
	if (index != index) return 0;
	const whole = index < 0 ? Math.ceil(index) : Math.floor(index);
	if (whole < 0) return whole + length < 0 ? 0 : whole + length;
	return whole > length ? length : whole;
}

function invalidLength(name: string, value: number): RangeError {
	return new RangeError(`Invalid ${name}: ${value}`);
}

@inline
function wholeLength(value: number, name: string): number {
	const whole = value < 0 ? Math.ceil(value) : Math.floor(value);
	if (whole < 0 || whole > 9007199254740991) throw invalidLength(name, value);
	return whole > 0 ? whole : 0;
}

function viewStart(buffer: ArrayBuffer, byteOffset: number, per: number, name: string): number {
	const offset = wholeLength(byteOffset, "typed array offset");
	if (offset % per != 0) throw new RangeError(`start offset of ${name} should be a multiple of ${per}`);
	if (offset > buffer.byteLength) throw new RangeError(`Start offset ${offset} is outside the bounds of the buffer`);
	return offset;
}

function viewLength(buffer: ArrayBuffer, offset: number, length: number, per: number, name: string): number {
	if (length < 0) {
		if (buffer.byteLength % per != 0) throw new RangeError(`byte length of ${name} should be a multiple of ${per}`);
		return (buffer.byteLength - offset) / per;
	}
	const count = wholeLength(length, "typed array length");
	if (offset + count * per > buffer.byteLength) throw new RangeError(`Invalid typed array length: ${count}`);
	return count;
}

function checkViewBounds(payload: number, offset: number, length: number, per: number): void {
	if (!(offset >= 0 && offset <= payload && Math.floor(offset) == offset)) throw new RangeError(`Start offset ${offset} is outside the bounds of the buffer`);
	if (offset % per != 0) throw new RangeError(`start offset of TypedArray should be a multiple of ${per}`);
	if (!(length >= 0 && Math.floor(length) == length && offset + length * per <= payload)) throw invalidLength("typed array length", length);
}

function wrapModulo(value: number, modulus: number): number {
	if (value > -9007199254740992 && value < 9007199254740992) {
		const wrapped = (value as int64) % (modulus as int64);
		return (wrapped < 0 ? wrapped + (modulus as int64) : wrapped) as number;
	}
	if (!(value - value == 0)) return 0;
	const whole = value < 0 ? Math.ceil(value) : Math.floor(value);
	const wrapped = whole % modulus;
	return wrapped < 0 ? wrapped + modulus : wrapped;
}

@noinline
function relativeFar(index: number, size: int64): int64 {
	const back = -index;
	if (back >= 1 && back <= 9007199254740991) {
		const below = back as int64;
		if (below < 0 || size < below) return 0;
		return size - below;
	}
	return index > 0 ? size : 0;
}

@inline
function relativeWhole(index: number, size: int64): int64 {
	if (index >= 0 && index <= 9007199254740991) {
		const whole = index as int64;
		return whole > size ? size : whole;
	}
	return relativeFar(index, size);
}

@noinline
function wrapUint8Far(value: number): uint8 {
	if (value < 0 && value >= -9007199254740991) return ((value as int64) & 255) as uint8;
	return wrapModulo(value, 256) as uint8;
}

@inline
function wrapUint8(value: number): uint8 {
	if (value >= 0 && value <= 9007199254740991) return ((value as int64) & 255) as uint8;
	return wrapUint8Far(value);
}

function signedWrap(value: number, modulus: number): number {
	const wrapped = wrapModulo(value, modulus);
	return wrapped >= modulus / 2 ? wrapped - modulus : wrapped;
}

// ToUint8Clamp: NaN to 0, out of range to the nearest end, a tie to the even neighbour.
export function clampUint8(value: number): uint8 {
	if (!(value > 0)) return 0;
	if (value >= 255) return 255;
	const nearest = Math.round(value);
	return (nearest - value == 0.5 && nearest % 2 != 0 ? nearest - 1 : nearest) as uint8;
}

export struct BufferPayload {
	private bytes: Vec<uint8>;
}

@jsHost
export class ArrayBuffer {
	readonly payload: BufferPayload;

	constructor(byteLength: number = 0) {
		this.payload = { bytes: new Array<uint8>(wholeLength(byteLength, "array buffer length")) };
	}

	get byteLength(): number { return this.payload.bytes.length; }

	slice(begin: number = 0, end: number = this.payload.bytes.length): ArrayBuffer {
		const from = relativeIndex(begin, this.payload.bytes.length);
		const to = relativeIndex(end, this.payload.bytes.length);
		let out: Vec<uint8> = new Array<uint8>(to > from ? to - from : 0);
		for (let i = 0; i < out.length; i++) out[i] = this.payload.bytes[from + i];
		return adoptBytes(move out);
	}
}

/** An ArrayBuffer over bytes a routine produced, without a copy. */
export function adoptBytes(sink bytes: Vec<uint8>): ArrayBuffer {
	return { payload: { bytes: move bytes } };
}

function joinElements<T>(elements: Readonly<Span<T>>, separator: string): string {
	let out = "";
	for (let i = 0; i < elements.length; i++) {
		if (i > 0) out += separator;
		out += (elements[i] as number).toString();
	}
	return out;
}

export struct ViewStorage {
	private own: Vec<uint8>;
	private store: ArrayBuffer | null;
}

// A view made by length holds its bytes itself (`own`): one object and one payload. The first time it is
// shared (`buffer`, `subarray`) the bytes move into an ArrayBuffer (`store`) that every view of them reads,
// so `buffer` answers the same object each time. `data` is the address of the view's first byte: the move
// keeps the payload where it is, and only this module reaches a payload, so nothing moves it under a view.
@builtin("TypedArray")
@jsHost
export class TypedArray<T> {
	readonly storage: ViewStorage;
	readonly byteStart: int64;
	readonly count: int64;
	private readonly data: Ptr<uint8>;

	@inline
	constructor(sink own: Vec<uint8>, store: ArrayBuffer | null, byteOffset: number, length: number) {
		const held = store;
		checkViewBounds(held == null ? own.length : held.byteLength, byteOffset, length, (sizeof T) as number);
		this.storage = { own: own, store: store };
		this.byteStart = byteOffset as int64;
		this.count = length as int64;
		when (raiser) {
		} else {
			when (c) {
				if (held == null) this.data = viewData(this.storage.own, this.byteStart);
				else this.data = viewData(held.payload.bytes, this.byteStart);
			}
		}
	}

	get byteOffset(): number { return this.byteStart as number; }

	get length(): number { return this.count as number; }

	get buffer(): ArrayBuffer {
		const held = this.storage.store;
		if (held != null) return held;
		const made = adoptBytes(move this.storage.own);
		this.storage.store = made;
		return made;
	}

	set(source: Readonly<Span<T>>, offset: number = 0): void {
		const at = wholeLength(offset, "offset");
		if (at + source.length > this.length) throw new RangeError("offset is out of bounds");
		const into: Span<T> = this;
		for (let i = 0; i < source.length; i++) into[at + i] = source[i];
	}

}

when (c) {
	extern function heldCount(p: Ptr<void>): int64 from "msHeldCount";

	export struct LeavingPayload {
		first: uint64;
		size: int64;
		shared: boolean;
	}

	/** The payload a copy of `view` that leaves the program reads: its address and byte length, or `shared` when
	 * another view or object holds the view's ArrayBuffer, so the copy would stop sharing it. */
	export function leavingPayload<T>(view: TypedArray<T>): LeavingPayload {
		if (view.storage.store == null) return { first: viewData(view.storage.own, 0) as uint64, size: view.storage.own.length as int64, shared: false };
		if (heldCount(view.storage.store! as Ptr<void>) != 0) return { first: 0, size: 0, shared: true };
		return { first: viewData(view.storage.store!.payload.bytes, 0) as uint64, size: view.storage.store!.payload.bytes.length as int64, shared: false };
	}
}

@jsHost
export class Int8Array extends TypedArray<int8> {
	static readonly BYTES_PER_ELEMENT: number = 1;

	join(separator: string = ","): string { return joinElements<int8>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<int8[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<int8[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 1), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 1, "Int8Array");
			super([], source, offset, viewLength(source, offset, length, 1, "Int8Array"));
		} else {
			super(new Array<uint8>(source.length * 1), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<int8>>): Int8Array {
		const out = new Int8Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 1; }

	subarray(begin: number = 0, end: number = this.length): Int8Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Int8Array(this.buffer, this.byteOffset + from * 1, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Int8Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Int8Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Int8Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<int8> = this;
		const element = signedWrap(value, 256) as int8;
		for (let i = from; i < to; i++) into[i] = element;
		return this;
	}
}

@jsHost
export class Uint8Array extends TypedArray<uint8> {
	static readonly BYTES_PER_ELEMENT: number = 1;

	join(separator: string = ","): string { return joinElements<uint8>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<uint8[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<uint8[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 1), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 1, "Uint8Array");
			super([], source, offset, viewLength(source, offset, length, 1, "Uint8Array"));
		} else {
			super(new Array<uint8>(source.length * 1), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<uint8>>): Uint8Array {
		const out = new Uint8Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 1; }

	subarray(begin: number = 0, end: number = this.length): Uint8Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Uint8Array(this.buffer, this.byteOffset + from * 1, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Uint8Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Uint8Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Uint8Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		if (from >= 0 && from < to) {
			const into: Span<uint8> = this;
			const element = wrapUint8(value);
			when (raiser) {
				for (let i = from; i < to; i++) into[i] = element;
			} else {
				when (c) {
					cMemset(((into as Ptr<void>) as Ptr<uint8>) + from, element as int32, (to - from) as uint64);
				} else {
					for (let i = from; i < to; i++) into[i] = element;
				}
			}
		}
		return this;
	}
}

@jsHost
export class Uint8ClampedArray extends TypedArray<uint8> {
	static readonly BYTES_PER_ELEMENT: number = 1;

	join(separator: string = ","): string { return joinElements<uint8>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<number[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<number[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 1), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 1, "Uint8ClampedArray");
			super([], source, offset, viewLength(source, offset, length, 1, "Uint8ClampedArray"));
		} else {
			super(new Array<uint8>(source.length * 1), null, 0, source.length);
			const into: Span<uint8> = this;
			for (let i = 0; i < source.length; i++) into[i] = clampUint8(source[i]);
		}
	}

	static from(source: Readonly<Span<number>>): Uint8ClampedArray {
		const out = new Uint8ClampedArray(source.length);
		const into: Span<uint8> = out;
		for (let i = 0; i < source.length; i++) into[i] = clampUint8(source[i]);
		return out;
	}

	get byteLength(): number { return this.length * 1; }

	subarray(begin: number = 0, end: number = this.length): Uint8ClampedArray {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Uint8ClampedArray(this.buffer, this.byteOffset + from * 1, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Uint8ClampedArray {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Uint8ClampedArray(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Uint8ClampedArray {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<uint8> = this;
		const element = clampUint8(value);
		for (let i = from; i < to; i++) into[i] = element;
		return this;
	}
}

@jsHost
export class Int16Array extends TypedArray<int16> {
	static readonly BYTES_PER_ELEMENT: number = 2;

	join(separator: string = ","): string { return joinElements<int16>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<int16[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<int16[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 2), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 2, "Int16Array");
			super([], source, offset, viewLength(source, offset, length, 2, "Int16Array"));
		} else {
			super(new Array<uint8>(source.length * 2), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<int16>>): Int16Array {
		const out = new Int16Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 2; }

	subarray(begin: number = 0, end: number = this.length): Int16Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Int16Array(this.buffer, this.byteOffset + from * 2, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Int16Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Int16Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Int16Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<int16> = this;
		const element = signedWrap(value, 65536) as int16;
		for (let i = from; i < to; i++) into[i] = element;
		return this;
	}
}

@jsHost
export class Uint16Array extends TypedArray<uint16> {
	static readonly BYTES_PER_ELEMENT: number = 2;

	join(separator: string = ","): string { return joinElements<uint16>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<uint16[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<uint16[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 2), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 2, "Uint16Array");
			super([], source, offset, viewLength(source, offset, length, 2, "Uint16Array"));
		} else {
			super(new Array<uint8>(source.length * 2), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<uint16>>): Uint16Array {
		const out = new Uint16Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 2; }

	subarray(begin: number = 0, end: number = this.length): Uint16Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Uint16Array(this.buffer, this.byteOffset + from * 2, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Uint16Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Uint16Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Uint16Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<uint16> = this;
		const element = wrapModulo(value, 65536) as uint16;
		for (let i = from; i < to; i++) into[i] = element;
		return this;
	}
}

@jsHost
export class Int32Array extends TypedArray<int32> {
	static readonly BYTES_PER_ELEMENT: number = 4;

	join(separator: string = ","): string { return joinElements<int32>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<int32[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<int32[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 4), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 4, "Int32Array");
			super([], source, offset, viewLength(source, offset, length, 4, "Int32Array"));
		} else {
			super(new Array<uint8>(source.length * 4), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<int32>>): Int32Array {
		const out = new Int32Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 4; }

	subarray(begin: number = 0, end: number = this.length): Int32Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Int32Array(this.buffer, this.byteOffset + from * 4, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Int32Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Int32Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Int32Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<int32> = this;
		const element = signedWrap(value, 4294967296) as int32;
		for (let i = from; i < to; i++) into[i] = element;
		return this;
	}
}

@jsHost
export class Uint32Array extends TypedArray<uint32> {
	static readonly BYTES_PER_ELEMENT: number = 4;

	join(separator: string = ","): string { return joinElements<uint32>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<uint32[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<uint32[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 4), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 4, "Uint32Array");
			super([], source, offset, viewLength(source, offset, length, 4, "Uint32Array"));
		} else {
			super(new Array<uint8>(source.length * 4), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<uint32>>): Uint32Array {
		const out = new Uint32Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 4; }

	subarray(begin: number = 0, end: number = this.length): Uint32Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Uint32Array(this.buffer, this.byteOffset + from * 4, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Uint32Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Uint32Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Uint32Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<uint32> = this;
		const element = wrapModulo(value, 4294967296) as uint32;
		for (let i = from; i < to; i++) into[i] = element;
		return this;
	}
}

@jsHost
export class Float32Array extends TypedArray<float32> {
	static readonly BYTES_PER_ELEMENT: number = 4;

	join(separator: string = ","): string { return joinElements<float32>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<float32[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<float32[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 4), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 4, "Float32Array");
			super([], source, offset, viewLength(source, offset, length, 4, "Float32Array"));
		} else {
			super(new Array<uint8>(source.length * 4), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<float32>>): Float32Array {
		const out = new Float32Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 4; }

	subarray(begin: number = 0, end: number = this.length): Float32Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Float32Array(this.buffer, this.byteOffset + from * 4, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Float32Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Float32Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Float32Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<float32> = this;
		const element = value as float32;
		for (let i = from; i < to; i++) into[i] = element;
		return this;
	}
}

@jsHost
export class Float64Array extends TypedArray<float64> {
	static readonly BYTES_PER_ELEMENT: number = 8;

	join(separator: string = ","): string { return joinElements<float64>(this, separator); }

	toString(): string { return this.join(","); }

	constructor();
	constructor(length: number);
	constructor(source: Readonly<float64[]>);
	constructor(buffer: ArrayBuffer);
	constructor(buffer: ArrayBuffer, byteOffset: number);
	constructor(buffer: ArrayBuffer, byteOffset: number, length: number);
	@inline
	constructor(source: number | Readonly<float64[]> | ArrayBuffer = 0, byteOffset: number = 0, length: number = -1) {
		if (typeof source == "number") {
			const count = wholeLength(source, "typed array length");
			super(new Array<uint8>(count * 8), null, 0, count);
		} else if (source instanceof ArrayBuffer) {
			const offset = viewStart(source, byteOffset, 8, "Float64Array");
			super([], source, offset, viewLength(source, offset, length, 8, "Float64Array"));
		} else {
			super(new Array<uint8>(source.length * 8), null, 0, source.length);
			this.set(source);
		}
	}

	static from(source: Readonly<Span<float64>>): Float64Array {
		const out = new Float64Array(source.length);
		out.set(source);
		return out;
	}

	get byteLength(): number { return this.length * 8; }

	subarray(begin: number = 0, end: number = this.length): Float64Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		return new Float64Array(this.buffer, this.byteOffset + from * 8, to > from ? to - from : 0);
	}

	slice(begin: number = 0, end: number = this.length): Float64Array {
		const from = relativeIndex(begin, this.length);
		const to = relativeIndex(end, this.length);
		const out = new Float64Array(to > from ? to - from : 0);
		out.set(this.subarray(from, to));
		return out;
	}

	@inline
	fill(value: float64, begin: number = 0, end: number = this.length): Float64Array {
		const from = relativeWhole(begin, this.count);
		const to = relativeWhole(end, this.count);
		const into: Span<float64> = this;
		for (let i = from; i < to; i++) into[i] = value;
		return this;
	}
}

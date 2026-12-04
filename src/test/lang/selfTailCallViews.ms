// A self tail call whose argument views a local of the frame
//
// Symptom:    `return total(half, half, depth - 1)` with `half` a Span over a
//             local array read the array after the iteration destroyed it (C
//             printed garbage, JS 19); an array passed for a Span parameter
//             did not compile on C.
// Root cause: the tail-call loop carries the view across the iteration's scope
//             exit, and the carried temp was typed by the argument (an array)
//             instead of the parameter.
// Fix:        a tail call whose view argument may read a frame local stays
//             recursive, and the temp takes the parameter's type
//             (transform/lowering/tailCallLower.ms).

function total(values: Readonly<Span<uint64>>, owned: Span<uint64>, depth: int32): uint64 {
	if (depth == 0) {
		let sum: uint64 = 0;
		for (let i: int32 = 0; i < values.length; i++) sum += values[i];
		return sum + (owned.length as uint64);
	}
	const half: Span<uint64> = new Array<uint64>(values.length + 1);
	for (let i: int32 = 0; i < values.length; i++) half[i] = values[i] / 2;
	return total(half, half, depth - 1);
}

function totalArray(values: Readonly<Span<uint64>>, owned: Span<uint64>, depth: int32): uint64 {
	if (depth == 0) {
		let sum: uint64 = 0;
		for (let i: int32 = 0; i < values.length; i++) sum += values[i];
		return sum + (owned.length as uint64);
	}
	const half = new Array<uint64>(values.length + 1);
	for (let i: int32 = 0; i < values.length; i++) half[i] = values[i] / 2;
	return totalArray(half, half, depth - 1);
}

function viaParamArray(arr: uint64[], values: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return (values.length as uint64) + values[0];
	return viaParamArray(arr, arr, depth - 1);
}

function dropFirst(values: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return values[0];
	return dropFirst(values[1..values.length], depth - 1);
}

function dropWhileCounting(values: Readonly<Span<uint64>>, count: int32): int32 {
	if (values.length == 0) return count;
	return dropWhileCounting(values[1..values.length], count + 1);
}

test "a tail call passing a Span over a local array reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert total(start, start, 2) == 19;
}

test "a tail call passing an array for Span parameters reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert totalArray(start, start, 2) == 19;
}

test "a tail call passing an array parameter for a Span parameter compiles and reads it" {
	const start: uint64[] = [8, 16, 32];
	assert viaParamArray(start, start, 3) == 11;
}

test "a tail call passing a slice of a view parameter still runs in constant stack" {
	const big: uint64[] = new Array<uint64>(300000);
	for (let i: int32 = 0; i < big.length; i++) big[i] = (i as uint64);
	assert dropFirst(big, 250000) == 250000;
	assert dropWhileCounting(big, 0) == 300000;
}

function sumOf(v: Readonly<Span<uint64>>, extra: int32): uint64 {
	let s: uint64 = 0;
	for (let i: int32 = 0; i < v.length; i++) s += v[i];
	return s + (extra as uint64);
}

function walk(a: uint64[], v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, a.length);
	const next: uint64[] = new Array<uint64>(a.length + 1);
	for (let i: int32 = 0; i < a.length; i++) next[i] = a[i] / 2;
	return walk(next, a, depth - 1);
}

class Box {
	items: uint64[];
	constructor(items: uint64[]) { this.items = items; }
}

function walkField(b: Box, v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, b.items.length);
	const next: uint64[] = new Array<uint64>(b.items.length + 1);
	for (let i: int32 = 0; i < b.items.length; i++) next[i] = b.items[i] / 2;
	return walkField(new Box(next), b.items, depth - 1);
}

function walkSink(sink a: uint64[], v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, a.length);
	const next: uint64[] = new Array<uint64>(a.length + 1);
	for (let i: int32 = 0; i < a.length; i++) next[i] = a[i] / 2;
	return walkSink(next, a, depth - 1);
}

function walkLocalView(a: uint64[], v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, a.length);
	const next: uint64[] = new Array<uint64>(a.length + 1);
	for (let i: int32 = 0; i < a.length; i++) next[i] = a[i] / 2;
	const w: Readonly<Span<uint64>> = a;
	return walkLocalView(next, w, depth - 1);
}

function walkKeepView(a: uint64[], v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, a.length);
	const next: uint64[] = new Array<uint64>(a.length + 1);
	for (let i: int32 = 0; i < a.length; i++) next[i] = a[i] / 2;
	return walkKeepView(next, v, depth - 1);
}

function keepOwner(a: uint64[], v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, a.length);
	return keepOwner(a, a, depth - 1);
}

test "a tail call passing a view of an owner parameter the call replaces reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert walk(start, start, 3) == 20;
}

test "a tail call passing a view of a field of an owner parameter the call replaces reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert walkField(new Box(start), start, 3) == 20;
}

test "a tail call passing a view of a sink parameter the call replaces reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert walkSink(start.slice(), start, 3) == 20;
}

test "a tail call passing a view local initialised from an owner parameter the call replaces reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert walkLocalView(start, start, 3) == 20;
}

test "a tail call keeping its view parameter while the owner parameter is replaced reads the caller's array" {
	const start: uint64[] = [8, 16, 32];
	assert walkKeepView(start.slice(), start, 3) == 62;
}

test "a tail call passing an owner parameter as itself with a view of it still runs in constant stack" {
	const big: uint64[] = new Array<uint64>(4);
	assert keepOwner(big, big, 200000) == 4;
}

function assignedViewParam(v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, v.length);
	const half: uint64[] = new Array<uint64>(v.length + 1);
	for (let i: int32 = 0; i < v.length; i++) half[i] = v[i] / 2 + 1;
	v = half;
	return assignedViewParam(v, depth - 1);
}
function assignedViewParamControl(v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, v.length);
	const half: uint64[] = new Array<uint64>(v.length + 1);
	for (let i: int32 = 0; i < v.length; i++) half[i] = v[i] / 2 + 1;
	v = half;
	const r = assignedViewParamControl(v, depth - 1);
	return r;
}
function assignedSliceParam(v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, v.length);
	const half: uint64[] = new Array<uint64>(v.length + 1);
	for (let i: int32 = 0; i < v.length; i++) half[i] = v[i] / 2 + 1;
	v = half[0..half.length];
	return assignedSliceParam(v, depth - 1);
}
function assignedSliceParamControl(v: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return sumOf(v, v.length);
	const half: uint64[] = new Array<uint64>(v.length + 1);
	for (let i: int32 = 0; i < v.length; i++) half[i] = v[i] / 2 + 1;
	v = half[0..half.length];
	const r = assignedSliceParamControl(v, depth - 1);
	return r;
}

struct Chunk { data: Readonly<Span<uint64>>; n: int32 }
function chunkSum(c: Chunk): uint64 {
	let s: uint64 = 0;
	for (let i: int32 = 0; i < c.data.length; i++) s += c.data[i];
	return s + (c.n as uint64);
}
function chunkTail(c: Chunk, depth: int32): uint64 {
	if (depth == 0) return chunkSum(c);
	const half: uint64[] = new Array<uint64>(c.data.length + 1);
	for (let i: int32 = 0; i < c.data.length; i++) half[i] = c.data[i] / 2 + 1;
	return chunkTail({ data: half, n: c.n + 1 }, depth - 1);
}
function chunkControl(c: Chunk, depth: int32): uint64 {
	if (depth == 0) return chunkSum(c);
	const half: uint64[] = new Array<uint64>(c.data.length + 1);
	for (let i: int32 = 0; i < c.data.length; i++) half[i] = c.data[i] / 2 + 1;
	const r = chunkControl({ data: half, n: c.n + 1 }, depth - 1);
	return r;
}

class Hopper {
	items: uint64[];
	next: Hopper | null = null;
	constructor(items: uint64[]) { this.items = items; }
	sum(v: Readonly<Span<uint64>>): uint64 {
		let s: uint64 = 0;
		for (let i: int32 = 0; i < v.length; i++) s += v[i];
		return s + (v.length as uint64);
	}
	walk(v: Readonly<Span<uint64>>, depth: int32): uint64 {
		if (depth == 0) return this.sum(v);
		const half: uint64[] = new Array<uint64>(v.length + 1);
		for (let i: int32 = 0; i < v.length; i++) half[i] = v[i] / 2 + 1;
		return this.walk(half, depth - 1);
	}
	walkControl(v: Readonly<Span<uint64>>, depth: int32): uint64 {
		if (depth == 0) return this.sum(v);
		const half: uint64[] = new Array<uint64>(v.length + 1);
		for (let i: int32 = 0; i < v.length; i++) half[i] = v[i] / 2 + 1;
		const r = this.walkControl(half, depth - 1);
		return r;
	}
	hop(depth: int32): uint64 {
		if (depth == 0) return this.sum(this.items);
		const w = new Hopper(new Array<uint64>(this.items.length + 1));
		for (let i: int32 = 0; i < this.items.length; i++) w.items[i] = this.items[i] / 2 + 1;
		return w.hop(depth - 1);
	}
	hopControl(depth: int32): uint64 {
		if (depth == 0) return this.sum(this.items);
		const w = new Hopper(new Array<uint64>(this.items.length + 1));
		for (let i: int32 = 0; i < this.items.length; i++) w.items[i] = this.items[i] / 2 + 1;
		const r = w.hopControl(depth - 1);
		return r;
	}
	viaNext(v: Readonly<Span<uint64>>, depth: int32): uint64 {
		if (depth == 0) return this.sum(v);
		const nx = new Hopper(new Array<uint64>(this.items.length + 1));
		for (let i: int32 = 0; i < this.items.length; i++) nx.items[i] = this.items[i] / 2 + 1;
		this.next = nx;
		return this.next!.viaNext(this.items, depth - 1);
	}
	viaNextControl(v: Readonly<Span<uint64>>, depth: int32): uint64 {
		if (depth == 0) return this.sum(v);
		const nx = new Hopper(new Array<uint64>(this.items.length + 1));
		for (let i: int32 = 0; i < this.items.length; i++) nx.items[i] = this.items[i] / 2 + 1;
		this.next = nx;
		const r = this.next!.viaNextControl(this.items, depth - 1);
		return r;
	}
}

test "a tail call passing a view parameter the body reassigned to a local array reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert assignedViewParam(start, 3) == assignedViewParamControl(start, 3);
	assert assignedViewParam(start, 3) == 18;
	assert assignedSliceParam(start, 3) == assignedSliceParamControl(start, 3);
	assert assignedSliceParam(start, 3) == 18;
}

test "a tail call passing a struct that holds a view of a local array reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert chunkTail({ data: start, n: 0 }, 3) == chunkControl({ data: start, n: 0 }, 3);
	assert chunkTail({ data: start, n: 0 }, 3) == 15;
}

test "a tail call on this passes a view of the receiver's own storage" {
	const start: uint64[] = [8, 16, 32];
	const w = new Hopper(start);
	assert w.walk(start, 3) == w.walkControl(start, 3);
	assert w.walk(start, 3) == 18;
	assert w.hop(3) == w.hopControl(3);
	assert w.hop(3) == 18;
	assert w.viaNext(start, 3) == w.viaNextControl(start, 3);
	assert w.viaNext(start, 3) == 23;
}

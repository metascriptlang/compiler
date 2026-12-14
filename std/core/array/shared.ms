export function toString<T>(this arr: Vec<T>): string {
	let out = "";
	for (let i = 0; i < arr.length; i += 1) {
		if (i > 0) out += ",";
		const item = arr[i];
		if (item != null) out += `${item}`;
	}
	return out;
}

export function lastIndexOf<T>(this arr: Vec<T>, value: T, fromIndex: int32 = -1): number {
	let i = fromIndex < 0 ? arr.length + fromIndex : fromIndex;
	if (i >= arr.length) i = arr.length - 1;
	while (i >= 0) {
		if (arr[i] == value) return i;
		i = i - 1;
	}
	return -1;
}

// TS hands the find family's callback `undefined` for an index the callback removed; no `T` holds it (NIM-REF TR-42).

@inline
export function findIndex<T>(this arr: Vec<T>, fn: (x: T, i: number) => boolean): number {
	const n = arr.length;
	for (let i = 0; i < n; i += 1) {
		if (i >= arr.length) unreachable("the length of the array changed while iterating over it");
		const x = arr[i];
		if (fn(x, i)) return i;
	}
	return -1;
}

@inline
export function findLastIndex<T>(this arr: Vec<T>, fn: (x: T, i: number) => boolean): number {
	for (let i = arr.length - 1; i >= 0; i -= 1) {
		if (i >= arr.length) unreachable("the length of the array changed while iterating over it");
		if (fn(arr[i], i)) return i;
	}
	return -1;
}

@inline
export function filter<T>(this arr: Vec<T>, fn: (x: T, i: number) => boolean): T[] {
	const out: T[] = [];
	const n = arr.length as int64;
	let i: int64 = 0;
	while (i < n) {
		if (i < (arr.length as int64)) {
			const x = arr[i];
			if (fn(x, i as number)) out.push(x);
		}
		i += 1;
	}
	return out;
}

@inline
export function flatMap<T, U>(this arr: Vec<T>, fn: (x: T, i: number) => U[]): U[] {
	const out: U[] = [];
	const n = arr.length;
	for (let i = 0; i < n && i < arr.length; i += 1) {
		const x = arr[i];
		const inner = fn(x, i);
		for (let j = 0; j < inner.length; j += 1) out.push(inner[j]);
	}
	return out;
}

export function flat<T>(this arr: Vec<T[]>): T[] {
	return arr.flatMap((x: T[]): T[] => x);
}

@inline
export function some<T>(this arr: Vec<T>, fn: (x: T, i: number) => boolean): boolean {
	const n = arr.length;
	for (let i = 0; i < n && i < arr.length; i += 1) {
		const x = arr[i];
		if (fn(x, i)) return true;
	}
	return false;
}

@inline
export function find<T>(this arr: Vec<T>, fn: (x: T, i: number) => boolean): T | null {
	const n = arr.length;
	for (let i = 0; i < n; i += 1) {
		if (i >= arr.length) unreachable("the length of the array changed while iterating over it");
		const x = arr[i];
		if (fn(x, i)) return x;
	}
	return null;
}

@inline
export function findLast<T>(this arr: Vec<T>, fn: (x: T, i: number) => boolean): T | null {
	for (let i = arr.length - 1; i >= 0; i -= 1) {
		if (i >= arr.length) unreachable("the length of the array changed while iterating over it");
		const x = arr[i];
		if (fn(x, i)) return x;
	}
	return null;
}

export function spliceStart(start: number, n: int64): int64 {
	if (start != start || start <= -(n as number)) return 0;
	if (start >= (n as number)) return n;
	const s = start as int64;
	return s < 0 ? s + n : s;
}

export function spliceCount(deleteCount: number, room: int64): int64 {
	if (deleteCount != deleteCount || deleteCount <= 0) return 0;
	if (deleteCount >= (room as number)) return room;
	return deleteCount as int64;
}

@inline
export function every<T>(this arr: Vec<T>, fn: (x: T, i: number) => boolean): boolean {
	const n = arr.length;
	for (let i = 0; i < n && i < arr.length; i += 1) {
		const x = arr[i];
		if (!fn(x, i)) return false;
	}
	return true;
}

@inline
export function reduce<T, U>(this arr: Vec<T>, fn: (acc: U, x: T, i: number) => U, init: U): U {
	const n = arr.length;
	let acc = init;
	for (let i = 0; i < n && i < arr.length; i += 1) {
		const x = arr[i];
		acc = fn(acc, x, i);
	}
	return acc;
}

@inline
export function reduce<T>(this arr: Vec<T>, fn: (acc: T, x: T, i: number) => T): T {
	const n = arr.length;
	if (n == 0) throw new TypeError("Reduce of empty array with no initial value");
	let acc = arr[0];
	for (let i = 1; i < n && i < arr.length; i += 1) {
		const x = arr[i];
		acc = fn(acc, x, i);
	}
	return acc;
}

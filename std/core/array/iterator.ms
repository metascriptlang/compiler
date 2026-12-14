import { lessThan, ReturningIterator } from "./iteratorBase";

function closeSource<T>(it: Iterator<T>): void {
	if (it.return != null) it.return();
}

function limitError(limit: number): Error | null {
	if (limit != limit || limit <= -1) return new RangeError(`${limit} must be positive`);
	return null;
}

// The yields of an iterator that finishes with a value, as the Iterator<T> an Iterator<T> slot takes: R is ignored,
// and closing it closes the source, as closing the generator itself does.
when (msSteppedIteratorHelper) {
	@iteratorHelper
	export function* yields<T, R>(this it: ReturningIterator<T, R>): Iterator<T> {
		for (const x of it) yield x;
	}
} else {
	export function* yields<T, R>(this it: ReturningIterator<T, R>): Iterator<T> {
		for (const x of it) yield x;
	}
}

@iteratorHelper
export function* map<T, U>(this it: Iterator<T>, fn: (x: T, i: number) => U): Iterator<U> {
	let i: number = 0;
	for (const x of it) {
		yield fn(x, i);
		i += 1;
	}
}

@iteratorHelper
export function* filter<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): Iterator<T> {
	let i: number = 0;
	for (const x of it) {
		const keep = fn(x, i);
		i += 1;
		if (keep) yield x;
	}
}

@iteratorHelper
function* takeLazy<T>(it: Iterator<T>, limit: number): Iterator<T> {
	let left = limit;
	if (left < 1) {
		closeSource(it);
		return;
	}
	for (const x of it) {
		yield x;
		left -= 1;
		if (left < 1) return;
	}
}

export function take<T>(this it: Iterator<T>, limit: number): Iterator<T> {
	const bad = limitError(limit);
	if (bad != null) {
		closeSource(it);
		throw bad;
	}
	return takeLazy(it, limit);
}

@iteratorHelper
function* dropLazy<T>(it: Iterator<T>, limit: number): Iterator<T> {
	let left = limit;
	for (const x of it) {
		if (left >= 1) {
			left -= 1;
			continue;
		}
		yield x;
	}
}

export function drop<T>(this it: Iterator<T>, limit: number): Iterator<T> {
	const bad = limitError(limit);
	if (bad != null) {
		closeSource(it);
		throw bad;
	}
	return dropLazy(it, limit);
}

@iteratorHelper
export function* flatMap<T, U>(
	this it: Iterator<T>,
	fn: (x: T, i: number) => Iterator<U>,
): Iterator<U> {
	let i: number = 0;
	for (const x of it) {
		const inner = fn(x, i);
		i += 1;
		for (const y of inner) yield y;
	}
}

@iteratorHelper
export function* flatMap<T, U>(this it: Iterator<T>, fn: (x: T, i: number) => U[]): Iterator<U> {
	let i: number = 0;
	for (const x of it) {
		const inner = fn(x, i);
		i += 1;
		for (const y of inner) yield y;
	}
}

export function reduce<T, U>(
	this it: Iterator<T>,
	fn: (acc: U, x: T, i: number) => U,
	init: U,
): U {
	let acc = init;
	let i: number = 0;
	for (const x of it) {
		acc = fn(acc, x, i);
		i += 1;
	}
	return acc;
}

export function reduce<T>(this it: Iterator<T>, fn: (acc: T, x: T, i: number) => T): T {
	let acc: T | null = null;
	let first = true;
	let i: number = 0;
	for (const x of it) {
		if (first) {
			acc = x;
			first = false;
		} else {
			acc = fn(acc as T, x, i);
		}
		i += 1;
	}
	if (first) throw new TypeError("Reduce of a done iterator with no initial value");
	return acc as T;
}

export function toArray<T>(this it: Iterator<T>): T[] {
	const out: T[] = [];
	for (const x of it) out.push(x);
	return out;
}

export function forEach<T>(this it: Iterator<T>, fn: (x: T, i: number) => void): void {
	let i: number = 0;
	for (const x of it) {
		fn(x, i);
		i += 1;
	}
}

export function some<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): boolean {
	let i: number = 0;
	for (const x of it) {
		if (fn(x, i)) return true;
		i += 1;
	}
	return false;
}

export function every<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): boolean {
	let i: number = 0;
	for (const x of it) {
		if (!fn(x, i)) return false;
		i += 1;
	}
	return true;
}

export function find<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): T | null {
	let i: number = 0;
	for (const x of it) {
		if (fn(x, i)) return x;
		i += 1;
	}
	return null;
}

export type Undersized = "only-full" | "allow-partial";

function sizeError(size: number, name: string): Error | null {
	if (size % 1 != 0) return new RangeError(`${name} must be an integer`);
	if (size < 1 || size > 4294967295) return new RangeError(`${name} must be between 1 and 4294967295`);
	return null;
}

@iteratorHelper
function* chunksLazy<T>(it: Iterator<T>, size: number): Iterator<T[]> {
	let buffer: T[] = [];
	for (const x of it) {
		buffer.push(x);
		if (buffer.length == size) {
			yield buffer;
			buffer = [];
		}
	}
	if (buffer.length > 0) yield buffer;
}

export function chunks<T>(this it: Iterator<T>, size: number): Iterator<T[]> {
	const bad = sizeError(size, "chunkSize");
	if (bad != null) {
		closeSource(it);
		throw bad;
	}
	return chunksLazy(it, size);
}

@iteratorHelper
function* windowsLazy<T>(it: Iterator<T>, size: number, partial: boolean): Iterator<T[]> {
	const buffer: T[] = [];
	for (const x of it) {
		if (buffer.length == size) buffer.shift();
		buffer.push(x);
		if (buffer.length == size) yield buffer.slice(0);
	}
	if (partial && buffer.length > 0 && buffer.length < size) yield buffer.slice(0);
}

export function windows<T>(
	this it: Iterator<T>,
	size: number,
	undersized?: Undersized,
): Iterator<T[]> {
	const bad = sizeError(size, "windowSize");
	if (bad != null) {
		closeSource(it);
		throw bad;
	}
	return windowsLazy(it, size, undersized == "allow-partial");
}

@iteratorHelper
function* cycleLazy<T>(it: Iterator<T>): Iterator<T> {
	const seen: T[] = [];
	for (const x of it) {
		seen.push(x);
		yield x;
	}
	if (seen.length == 0) return;
	while (true) {
		for (let i = 0; i < seen.length; i++) yield seen[i];
	}
}

export function cycle<T>(this it: Iterator<T>): Iterator<T> {
	return cycleLazy(it);
}

@iteratorHelper
function* stepByLazy<T>(it: Iterator<T>, step: number): Iterator<T> {
	let skipped = 0;
	for (const x of it) {
		if (skipped == 0) yield x;
		skipped = skipped + 1 == step ? 0 : skipped + 1;
	}
}

export function stepBy<T>(this it: Iterator<T>, step: number): Iterator<T> {
	const bad = sizeError(step, "step");
	if (bad != null) {
		closeSource(it);
		throw bad;
	}
	return stepByLazy(it, step);
}

@iteratorHelper
function* scanLazy<T, U>(it: Iterator<T>, fn: (acc: U, x: T, i: number) => U, init: U): Iterator<U> {
	let acc = init;
	let i: number = 0;
	for (const x of it) {
		acc = fn(acc, x, i);
		i += 1;
		yield acc;
	}
}

export function scan<T, U>(
	this it: Iterator<T>,
	fn: (acc: U, x: T, i: number) => U,
	init: U,
): Iterator<U> {
	return scanLazy(it, fn, init);
}

export function sum(this it: Iterator<number>): number {
	let total: number = 0;
	for (const x of it) total += x;
	return total;
}

export function sum(this it: Iterator<int32>): int32 {
	let total: int32 = 0;
	for (const x of it) total += x;
	return total;
}

export function product(this it: Iterator<number>): number {
	let total: number = 1;
	for (const x of it) total *= x;
	return total;
}

export function product(this it: Iterator<int32>): int32 {
	let total: int32 = 1;
	for (const x of it) total *= x;
	return total;
}

export function count<T>(this it: Iterator<T>): number {
	let n: number = 0;
	for (const x of it) n += 1;
	return n;
}

export function last<T>(this it: Iterator<T>): T | null {
	let out: T | null = null;
	for (const x of it) out = x;
	return out;
}

export function nth<T>(this it: Iterator<T>, index: number): T | null {
	const bad = limitError(index);
	if (bad != null) {
		closeSource(it);
		throw bad;
	}
	let left = index;
	for (const x of it) {
		if (left < 1) return x;
		left -= 1;
	}
	return null;
}

export function findIndex<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): number {
	let i: number = 0;
	for (const x of it) {
		if (fn(x, i)) return i;
		i += 1;
	}
	return -1;
}

export function findMap<T, U>(this it: Iterator<T>, fn: (x: T, i: number) => U | null): U | null {
	let i: number = 0;
	for (const x of it) {
		const found = fn(x, i);
		i += 1;
		if (found != null) return found;
	}
	return null;
}

export function partition<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): [T[], T[]] {
	const yes: T[] = [];
	const no: T[] = [];
	let i: number = 0;
	for (const x of it) {
		if (fn(x, i)) yes.push(x);
		else no.push(x);
		i += 1;
	}
	return [yes, no];
}

export function unzip<A, B>(this it: Iterator<[A, B]>): [A[], B[]] {
	const left: A[] = [];
	const right: B[] = [];
	for (const [a, b] of it) {
		left.push(a);
		right.push(b);
	}
	return [left, right];
}

export function maxBy<T>(this it: Iterator<T>, compare: (a: T, b: T) => number): T | null {
	let best: T | null = null;
	let first = true;
	for (const x of it) {
		if (first) {
			best = x;
			first = false;
		} else {
			const order = compare(best as T, x);
			if (order <= 0) best = x;
		}
	}
	return best;
}

export function minBy<T>(this it: Iterator<T>, compare: (a: T, b: T) => number): T | null {
	let best: T | null = null;
	let first = true;
	for (const x of it) {
		if (first) {
			best = x;
			first = false;
		} else {
			const order = compare(best as T, x);
			if (order > 0) best = x;
		}
	}
	return best;
}

export function maxByKey<T, K>(this it: Iterator<T>, key: (x: T) => K): T | null {
	let best: T | null = null;
	let bestKey: K | null = null;
	let first = true;
	for (const x of it) {
		const k = key(x);
		if (first || !lessThan(k, bestKey as K)) {
			best = x;
			bestKey = k;
			first = false;
		}
	}
	return best;
}

export function minByKey<T, K>(this it: Iterator<T>, key: (x: T) => K): T | null {
	let best: T | null = null;
	let bestKey: K | null = null;
	let first = true;
	for (const x of it) {
		const k = key(x);
		if (first || lessThan(k, bestKey as K)) {
			best = x;
			bestKey = k;
			first = false;
		}
	}
	return best;
}

export function isSorted<T>(this it: Iterator<T>): boolean {
	let prev: T | null = null;
	let first = true;
	for (const x of it) {
		if (!first && lessThan(x, prev as T)) return false;
		prev = x;
		first = false;
	}
	return true;
}

export function eq<T>(this it: Iterator<T>, other: Iterator<T>): boolean {
	for (const x of it) {
		const r = other.next();
		if (r.done) return false;
		if (x != r.value) {
			closeSource(other);
			return false;
		}
	}
	const rest = other.next();
	if (rest.done) return true;
	closeSource(other);
	return false;
}

export function cmp<T>(this it: Iterator<T>, other: Iterator<T>): number {
	for (const x of it) {
		const r = other.next();
		if (r.done) return 1;
		if (lessThan(x, r.value)) {
			closeSource(other);
			return -1;
		}
		if (lessThan(r.value, x)) {
			closeSource(other);
			return 1;
		}
	}
	const rest = other.next();
	if (rest.done) return 0;
	closeSource(other);
	return -1;
}

@iteratorHelper
export function* takeWhile<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): Iterator<T> {
	let i: number = 0;
	for (const x of it) {
		const keep = fn(x, i);
		i += 1;
		if (!keep) return;
		yield x;
	}
}

@iteratorHelper
export function* dropWhile<T>(this it: Iterator<T>, fn: (x: T, i: number) => boolean): Iterator<T> {
	let i: number = 0;
	let dropping = true;
	for (const x of it) {
		if (dropping) {
			const skip = fn(x, i);
			i += 1;
			if (skip) continue;
			dropping = false;
		}
		yield x;
	}
}

@iteratorHelper
export function* filterMap<T, U>(this it: Iterator<T>, fn: (x: T, i: number) => U | null): Iterator<U> {
	let i: number = 0;
	for (const x of it) {
		const mapped = fn(x, i);
		i += 1;
		if (mapped != null) yield mapped;
	}
}

@iteratorHelper
export function* mapWhile<T, U>(this it: Iterator<T>, fn: (x: T, i: number) => U | null): Iterator<U> {
	let i: number = 0;
	for (const x of it) {
		const mapped = fn(x, i);
		i += 1;
		if (mapped == null) return;
		yield mapped;
	}
}

@iteratorHelper
export function* inspect<T>(this it: Iterator<T>, fn: (x: T, i: number) => void): Iterator<T> {
	let i: number = 0;
	for (const x of it) {
		fn(x, i);
		i += 1;
		yield x;
	}
}

@iteratorHelper
export function* entries<T>(this it: Iterator<T>): Iterator<[number, T]> {
	let i: number = 0;
	for (const x of it) {
		yield [i, x];
		i += 1;
	}
}

@iteratorHelper
export function* flat<T>(this it: Iterator<Iterator<T>>): Iterator<T> {
	for (const inner of it) {
		for (const y of inner) yield y;
	}
}

@iteratorHelper
export function* flat<T>(this it: Iterator<T[]>): Iterator<T> {
	for (const inner of it) {
		for (const y of inner) yield y;
	}
}

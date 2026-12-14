when (msIteratorResultBuiltin) {
	@builtin("IteratorResult")
	export struct IteratorResult<T> {
		value: T;
		done: boolean;
	}
} else {
	export struct IteratorResult<T> {
		value: T;
		done: boolean;
	}
}

@builtin("Iterator")
export struct Iterator<T> {
	next: () => IteratorResult<T>;
	return: (() => IteratorResult<T>) | null;
}

export struct IteratorYieldResult<T> {
	done: false;
	value: T;
}
export struct IteratorReturnResult<R> {
	done: true;
	value: R;
}
export struct ReturningIterator<T, R> {
	next: () => IteratorYieldResult<T> | IteratorReturnResult<R>;
	return: (() => IteratorYieldResult<T> | IteratorReturnResult<R>) | null;
}
export struct SendingReturningIterator<T, R, TNext> {
	next: (value: TNext) => IteratorYieldResult<T> | IteratorReturnResult<R>;
	return: (() => IteratorYieldResult<T> | IteratorReturnResult<R>) | null;
}

export function* concat<T>(this typeof Iterator, ...items: Iterator<T>[]): Iterator<T> {
	for (const it of items) {
		for (const x of it) yield x;
	}
}

export type ZipMode = "shortest" | "longest" | "strict";

export interface ZipOptions<T> {
	mode?: ZipMode;
	padding?: T[];
}

function closeAll<T>(iters: Iterator<T>[], open: boolean[], swallow: boolean): void {
	let failure: Error | null = null;
	for (let i = iters.length - 1; i >= 0; i--) {
		if (!open[i]) continue;
		open[i] = false;
		const it = iters[i];
		if (it.return != null) {
			try {
				it.return();
			} catch (e) {
				if (failure == null) failure = e;
			}
		}
	}
	if (!swallow && failure != null) throw failure;
}

function advance<T>(iters: Iterator<T>[], open: boolean[], i: number, out: T[]): boolean {
	try {
		const r = iters[i].next();
		if (!r.done) out.push(r.value);
		return r.done;
	} catch (e) {
		open[i] = false;
		closeAll(iters, open, true);
		throw e;
	}
}

when (c) {
	extern function reserve<T>(this arr: T[], n: int64): void from "&msGenericArrayReserve";
	extern function msHeldCount(p: Ptr<void>): int64;
	function isUnique<T>(arr: Array<T>): boolean {
		return msHeldCount(arr as Ptr<void>) == 0;
	}
}
when (!js) {
	function pairBuffer<T>(count: int64): Array<T> {
		const buffer = new Array<T>();
		buffer.reserve(count);
		return buffer;
	}
}
when (js) {
	function pairBuffer<T>(count: int64): Array<T> {
		@emit("return [];");
		unreachable;
	}
}
when (!c) {
	function reserve<T>(this arr: T[], n: int64): void {}
	function isUnique<T>(arr: Array<T>): boolean {
		return false;
	}
}

function* zipLazy<T>(iters: Iterator<T>[], mode: ZipMode, padding: T[]): Iterator<T[]> {
	const count = iters.length;
	if (count == 0) return;
	const open: boolean[] = [];
	for (let i = 0; i < count; i++) open.push(true);
	let live = count;
	let results = pairBuffer<T>(count);
	try {
		while (true) {
			for (let i = 0; i < count; i++) {
				if (!open[i]) {
					results.push(padding[i]);
					continue;
				}
				if (!advance(iters, open, i, results)) continue;
				open[i] = false;
				live -= 1;
				match (mode) {
					"shortest" => {
						return;
					}
					"strict" => {
						if (i != 0) {
							closeAll(iters, open, true);
							throw new TypeError("zip: iterators have different lengths");
						}
						const spare: T[] = [];
						for (let k = 1; k < count; k++) {
							if (!advance(iters, open, k, spare)) {
								closeAll(iters, open, true);
								throw new TypeError("zip: iterators have different lengths");
							}
							open[k] = false;
						}
						return;
					}
					_ => {
						if (live == 0) return;
						results.push(padding[i]);
					}
				}
			}
			yield results;
			if (isUnique(results)) {
				results.length = 0;
			} else {
				results = pairBuffer<T>(count);
			}
		}
	} finally {
		closeAll(iters, open, false);
	}
}

export function zip<T>(
	this typeof Iterator,
	items: Iterator<T>[],
	options?: ZipOptions<T>,
): Iterator<T[]> {
	const mode: ZipMode = options != null && options.mode != null ? options.mode : "shortest";
	let padding: T[] = [];
	if (mode == "longest") {
		if (options == null || options.padding == null || options.padding.length < items.length) {
			const open: boolean[] = [];
			for (let i = 0; i < items.length; i++) open.push(true);
			closeAll(items, open, true);
			throw new Error("zip: mode longest needs one padding value per iterator");
		}
		padding = options.padding;
	}
	return zipLazy(items, mode, padding);
}

export struct Peekable<T> extends Iterator<T> {
	peek: () => T | null;
}

export function toItems<T>(this p: Peekable<T>): Iterator<T> {
	return { next: p.next, return: p.return };
}

// Drain iterator to array. Uses while+next() (not for...of — would be circular).
export function toItems<T>(this iter: Iterator<T>): T[] {
	const result: T[] = [];
	let r = iter.next();
	while (!r.done) {
		result.push(r.value);
		r = iter.next();
	}
	return result;
}

export function peekable<T>(this it: Iterator<T>): Peekable<T> {
	const slot: T[] = [];
	const tail: T[] = [];
	let ended = false;
	const finish = (last: T): void => {
		if (ended) return;
		ended = true;
		tail.push(last);
	};
	const fill = (): boolean => {
		if (slot.length > 0) return true;
		if (ended) return false;
		const r = it.next();
		if (r.done) {
			finish(r.value);
			return false;
		}
		slot.push(r.value);
		return true;
	};
	const close = () => {
		while (slot.length > 0) slot.pop();
		if (it.return == null) throw new Error("peekable: the source has no return");
		const r = it.return();
		finish(r.value);
		return r;
	};
	return {
		next: () => {
			if (slot.length > 0) return { value: slot.pop(), done: false };
			if (ended) return { value: tail[0], done: true };
			const r = it.next();
			if (r.done) finish(r.value);
			return r;
		},
		return: it.return == null ? null : close,
		peek: () => (fill() ? slot[0] : null),
	};
}

export function lessThan<T>(a: T, b: T): boolean {
	return a < b;
}

export function min<T>(this it: Iterator<T>): T | null {
	let best: T | null = null;
	let first = true;
	for (const x of it) {
		if (first || lessThan(x, best as T)) {
			best = x;
			first = false;
		}
	}
	return best;
}

export function max<T>(this it: Iterator<T>): T | null {
	let best: T | null = null;
	let first = true;
	for (const x of it) {
		if (first || !lessThan(x, best as T)) {
			best = x;
			first = false;
		}
	}
	return best;
}

export interface RangeOptions {
	step?: number;
	inclusive?: boolean;
}

const rangeTripCap: int64 = 4611686018427387904;

function rangePast(value: number, end: number, increasing: boolean, inclusive: boolean): boolean {
	if (increasing) return inclusive ? value > end : value >= end;
	return inclusive ? value < end : value <= end;
}

function rangeFirstPast(
	start: number,
	end: number,
	step: number,
	increasing: boolean,
	inclusive: boolean,
	seed: int64,
): int64 {
	let lo: int64 = 0;
	let hi: int64 = rangeTripCap;
	if (rangePast(start + step * (seed as number), end, increasing, inclusive)) {
		hi = seed;
		let width: int64 = 1;
		while (hi > 0) {
			const probe = hi - width < 0 ? 0 : hi - width;
			if (!rangePast(start + step * (probe as number), end, increasing, inclusive)) {
				lo = probe + 1;
				break;
			}
			hi = probe;
			width *= 2;
		}
	} else {
		lo = seed + 1;
		let width: int64 = 1;
		while (lo < hi) {
			const probe = lo - 1 + width >= hi ? hi - 1 : lo - 1 + width;
			if (rangePast(start + step * (probe as number), end, increasing, inclusive)) {
				hi = probe;
				break;
			}
			lo = probe + 1;
			width *= 2;
		}
	}
	while (lo < hi) {
		const mid = lo + (hi - lo) / 2;
		if (rangePast(start + step * (mid as number), end, increasing, inclusive)) hi = mid;
		else lo = mid + 1;
	}
	return lo;
}

function rangeTripCount(
	start: number,
	end: number,
	step: number,
	increasing: boolean,
	inclusive: boolean,
): int64 {
	const guess = (end - start) / step;
	let seed: int64 = 0;
	if (guess >= (rangeTripCap as number)) seed = rangeTripCap - 1;
	else if (guess > 0) seed = guess as int64;
	const reach = rangeFirstPast(start, end, step, increasing, false, seed);
	if (!inclusive) return reach;
	const beyond = rangeFirstPast(start, end, step, increasing, true, seed);
	return reach < beyond ? reach + 1 : beyond;
}

function* rangeLazy(start: number, end: number, step: number, inclusive: boolean): Iterator<number> {
	const increasing = end == Infinity || (end != -Infinity && end > start);
	if (increasing != step > 0) return;
	if (end == Infinity || end == -Infinity) {
		for (let k: int64 = 0; true; k++) yield start + step * (k as number);
	}
	const n = rangeTripCount(start, end, step, increasing, inclusive);
	for (let k: int64 = 0; k < n; k++) yield start + step * (k as number);
}

function checkedRange(start: number, end: number, step: number | null, inclusive: boolean): Iterator<number> {
	if (start != start) throw new RangeError("start must not be NaN");
	if (end != end) throw new RangeError("end must not be NaN");
	if (start == Infinity || start == -Infinity) throw new RangeError("start must be finite");
	const increasing = end == Infinity || (end != -Infinity && end > start);
	let by: number = increasing ? 1 : -1;
	if (step != null) by = step;
	if (by != by) throw new RangeError("step must not be NaN");
	if (by == Infinity || by == -Infinity) throw new RangeError("step must be finite");
	if (by == 0 && start != end) throw new RangeError("step must not be zero");
	return rangeLazy(start, end, by, inclusive);
}

export function range(this typeof Iterator, start: number, end: number): Iterator<number> {
	return checkedRange(start, end, null, false);
}

export function range(this typeof Iterator, start: number, end: number, step: number): Iterator<number> {
	return checkedRange(start, end, step, false);
}

export function range(
	this typeof Iterator,
	start: number,
	end: number,
	options: RangeOptions,
): Iterator<number> {
	return checkedRange(start, end, options.step ?? null, options.inclusive ?? false);
}

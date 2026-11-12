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

function lessThan<T>(a: T, b: T): boolean {
	return a < b;
}

export function min<T>(this it: Iterator<T>): T | null {
	const first = it.next();
	if (first.done) return null;
	let best = first.value;
	for (const x of it) {
		if (lessThan(x, best)) best = x;
	}
	return best;
}

export function max<T>(this it: Iterator<T>): T | null {
	const first = it.next();
	if (first.done) return null;
	let best = first.value;
	for (const x of it) {
		if (!lessThan(x, best)) best = x;
	}
	return best;
}

export interface RangeOptions {
	step?: number;
	inclusive?: boolean;
}

function* rangeLazy(start: number, end: number, step: number, inclusive: boolean): Iterator<number> {
	const increasing = end == Infinity || (end != -Infinity && end > start);
	if (increasing != step > 0) return;
	for (let count = 0; true; count++) {
		const value = start + step * count;
		if (increasing) {
			if (end != Infinity && (inclusive ? value > end : value >= end)) return;
		} else if (end != -Infinity && (inclusive ? value < end : value <= end)) {
			return;
		}
		yield value;
		if (value == end) return;
	}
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

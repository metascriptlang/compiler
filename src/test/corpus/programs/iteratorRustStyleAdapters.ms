// The Rust-style iterator adapters and consumers (count, last, nth, findIndex, findMap, partition, unzip,
// maxBy, minBy, maxByKey, minByKey, isSorted, eq, cmp, product, takeWhile, dropWhile, filterMap, mapWhile,
// inspect, entries, flat, and min and max) give what a hand-written loop over the same array
// gives, on an empty source and on an early exit, and a consumer or adapter that stops closes its source
// once; every line prints what its hand-written twin computed.
// @stdout: values ok
// @stdout: empty ok
// @stdout: closes ok
// @stdout: eager ok
import { count, last, nth, findIndex, findMap, partition, unzip, maxBy, minBy, maxByKey, minByKey, isSorted, eq, cmp, product, takeWhile, dropWhile, filterMap, mapWhile, inspect, entries, flat } from "std/core/array/iterator";

const data: int32[] = [3, 1, 4, 1, 5, 9, 2, 6];
const none: int32[] = [];

let returns: int32 = 0;
function source(items: int32[]): Iterator<int32> {
	let k: int32 = 0;
	return {
		next: () => {
			if (k >= items.length) return { value: 0, done: true };
			k += 1;
			return { value: items[k - 1], done: false };
		},
		return: () => {
			returns += 1;
			return { value: 0, done: true };
		},
	};
}

function* gen(items: int32[]): Iterator<int32> {
	try {
		for (const x of items) yield x;
	} finally {
		returns += 1;
	}
}

const bad: string[] = [];
function same(name: string, got: string, want: string): void {
	if (got != want) bad.push(`${name}: got ${got} want ${want}`);
}

function closedOnce(name: string, expected: int32): void {
	if (returns != expected) bad.push(`${name}: source closed ${returns} times, expected ${expected}`);
	returns = 0;
}

function show(a: int32[]): string {
	return a.join(",");
}

function showNull(x: int32 | null): string {
	return x == null ? "null" : `${x}`;
}

function wantLast(a: int32[]): int32 | null {
	let r: int32 | null = null;
	for (const x of a) r = x;
	return r;
}

function wantNth(a: int32[], n: int32): int32 | null {
	for (let i = 0; i < a.length; i++) {
		if (i == n) return a[i];
	}
	return null;
}

function wantFindIndex(a: int32[], limit: int32): number {
	for (let i = 0; i < a.length; i++) {
		if (a[i] > limit) return i;
	}
	return -1;
}

function wantTakeWhile(a: int32[], limit: int32): int32[] {
	const out: int32[] = [];
	for (const x of a) {
		if (!(x < limit)) break;
		out.push(x);
	}
	return out;
}

function wantDropWhile(a: int32[], limit: int32): int32[] {
	const out: int32[] = [];
	let dropping = true;
	for (const x of a) {
		if (dropping && x < limit) continue;
		dropping = false;
		out.push(x);
	}
	return out;
}

function wantFilterMap(a: int32[]): int32[] {
	const out: int32[] = [];
	for (const x of a) {
		if (x % 2 == 0) out.push(x * 10);
	}
	return out;
}

function wantMapWhile(a: int32[], limit: int32): int32[] {
	const out: int32[] = [];
	for (const x of a) {
		if (!(x < limit)) break;
		out.push(x + 1);
	}
	return out;
}

function wantMax(a: int32[]): int32 | null {
	let best: int32 | null = null;
	for (const x of a) {
		if (best == null || x >= best) best = x;
	}
	return best;
}

function wantMin(a: int32[]): int32 | null {
	let best: int32 | null = null;
	for (const x of a) {
		if (best == null || x < best) best = x;
	}
	return best;
}

function wantMaxByKey(a: int32[]): int32 | null {
	let best: int32 | null = null;
	for (const x of a) {
		if (best == null || x % 4 >= best % 4) best = x;
	}
	return best;
}

function wantMinByKey(a: int32[]): int32 | null {
	let best: int32 | null = null;
	for (const x of a) {
		if (best == null || x % 4 < best % 4) best = x;
	}
	return best;
}

function wantSorted(a: int32[]): boolean {
	for (let i = 1; i < a.length; i++) {
		if (a[i] < a[i - 1]) return false;
	}
	return true;
}

function wantCmp(a: int32[], b: int32[]): number {
	for (let i = 0; i < a.length && i < b.length; i++) {
		if (a[i] < b[i]) return -1;
		if (a[i] > b[i]) return 1;
	}
	return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
}

function checkValues(): void {
	same("count", `${source(data).count()}`, `${data.length}`);
	same("last", showNull(source(data).last()), showNull(wantLast(data)));
	same("nth 2", showNull(source(data).nth(2)), showNull(wantNth(data, 2)));
	same("nth 0", showNull(source(data).nth(0)), showNull(wantNth(data, 0)));
	same("nth past", showNull(source(data).nth(20)), showNull(wantNth(data, 20)));
	same("findIndex", `${source(data).findIndex((x) => x > 4)}`, `${wantFindIndex(data, 4)}`);
	same("findIndex miss", `${source(data).findIndex((x) => x > 40)}`, `${wantFindIndex(data, 40)}`);
	same("findMap", showNull(source(data).findMap((x) => (x > 4 ? x * 2 : null))), "10");
	same("product", `${source(data).product()}`, "6480");
	same("takeWhile", show(source(data).takeWhile((x) => x < 5).toArray()), show(wantTakeWhile(data, 5)));
	same("dropWhile", show(source(data).dropWhile((x) => x < 5).toArray()), show(wantDropWhile(data, 5)));
	same("filterMap", show(source(data).filterMap((x) => (x % 2 == 0 ? x * 10 : null)).toArray()), show(wantFilterMap(data)));
	same("mapWhile", show(source(data).mapWhile((x) => (x < 9 ? x + 1 : null)).toArray()), show(wantMapWhile(data, 9)));
	same("max", showNull(source(data).max()), showNull(wantMax(data)));
	same("min", showNull(source(data).min()), showNull(wantMin(data)));
	same("maxBy", showNull(source(data).maxBy((a, b) => a - b)), showNull(wantMax(data)));
	same("minBy", showNull(source(data).minBy((a, b) => a - b)), showNull(wantMin(data)));
	same("maxByKey", showNull(source(data).maxByKey((x) => x % 4)), showNull(wantMaxByKey(data)));
	same("minByKey", showNull(source(data).minByKey((x) => x % 4)), showNull(wantMinByKey(data)));
	same("isSorted", `${source(data).isSorted()}`, `${wantSorted(data)}`);
	same("isSorted yes", `${source([1, 2, 2, 5]).isSorted()}`, "true");
	same("eq", `${source(data).eq(source(data))}`, "true");
	same("eq differs", `${source(data).eq(source([3, 1, 4]))}`, "false");
	same("cmp", `${source(data).cmp(source([3, 1, 5]))} ${source([3, 1]).cmp(source(data))} ${source(data).cmp(source(data))}`, `${wantCmp(data, [3, 1, 5])} ${wantCmp([3, 1], data)} ${wantCmp(data, data)}`);
	const [even, odd] = source(data).partition((x) => x % 2 == 0);
	same("partition", `${show(even)}|${show(odd)}`, "4,2,6|3,1,1,5,9");
	let weighted: number = 0;
	for (const [i, x] of source(data).entries()) weighted += i * x;
	same("entries", `${weighted}`, "131");
	same("flat arrays", show(source(data).map((x) => [x, x]).flat().toArray()), "3,3,1,1,4,4,1,1,5,5,9,9,2,2,6,6");
	same("flat iterators", show(source([1, 2]).map((x) => source([x, x + 10])).flat().toArray()), "1,11,2,12");
	const [left, right] = source(data).entries().map((e) => [e[0] as int32, e[1]] as [int32, int32]).unzip();
	same("unzip", `${show(left)}|${show(right)}`, "0,1,2,3,4,5,6,7|3,1,4,1,5,9,2,6");
	let seen: number = 0;
	same("inspect", show(source(data).inspect((x) => { seen += x; }).toArray()), show(data));
	same("inspect effect", `${seen}`, "31");
	console.log(`values ${bad.length == 0 ? "ok" : bad.join("; ")}`);
	bad.length = 0;
}

function checkEmpty(): void {
	same("count", `${source(none).count()}`, "0");
	same("last", showNull(source(none).last()), "null");
	same("nth", showNull(source(none).nth(0)), "null");
	same("findIndex", `${source(none).findIndex((x) => true)}`, "-1");
	same("findMap", showNull(source(none).findMap((x) => x)), "null");
	same("product", `${source(none).product()}`, "1");
	same("takeWhile", show(source(none).takeWhile((x) => true).toArray()), "");
	same("dropWhile", show(source(none).dropWhile((x) => true).toArray()), "");
	same("filterMap", show(source(none).filterMap((x) => x).toArray()), "");
	same("mapWhile", show(source(none).mapWhile((x) => x).toArray()), "");
	same("max", showNull(source(none).max()), "null");
	same("min", showNull(source(none).min()), "null");
	same("maxBy", showNull(source(none).maxBy((a, b) => a - b)), "null");
	same("minByKey", showNull(source(none).minByKey((x) => x)), "null");
	same("isSorted", `${source(none).isSorted()}`, "true");
	same("eq", `${source(none).eq(source(none))} ${source(none).eq(source(data))}`, "true false");
	same("cmp", `${source(none).cmp(source(none))} ${source(none).cmp(source(data))} ${source(data).cmp(source(none))}`, "0 -1 1");
	const [yes, no] = source(none).partition((x) => true);
	same("partition", `${yes.length} ${no.length}`, "0 0");
	same("entries", `${source(none).entries().toArray().length}`, "0");
	same("flat", show(source(none).map((x) => [x]).flat().toArray()), "");
	same("flat of empties", show(source(data).map((x) => none).flat().toArray()), "");
	console.log(`empty ${bad.length == 0 ? "ok" : bad.join("; ")}`);
	bad.length = 0;
}

function checkCloses(): void {
	returns = 0;
	source(data).nth(2);
	closedOnce("nth", 1);
	source(data).findIndex((x) => x == 4);
	closedOnce("findIndex", 1);
	source(data).findMap((x) => (x == 4 ? x : null));
	closedOnce("findMap", 1);
	source(data).isSorted();
	closedOnce("isSorted early", 1);
	source([1, 2]).isSorted();
	closedOnce("isSorted to the end", 0);
	source(data).count();
	closedOnce("count", 0);
	source(data).takeWhile((x) => x < 4).toArray();
	closedOnce("takeWhile", 1);
	source(data).mapWhile((x) => (x < 4 ? x : null)).toArray();
	closedOnce("mapWhile", 1);
	for (const x of source(data).dropWhile((x) => x < 2).filterMap((x) => x)) {
		if (x == 4) break;
	}
	closedOnce("break through dropWhile", 1);
	for (const [i, x] of source(data).entries()) {
		if (i == 2) break;
	}
	closedOnce("break through entries", 1);
	source(data).inspect((x) => { }).nth(1);
	closedOnce("nth through inspect", 1);
	source(data).eq(source([3, 1, 5]));
	closedOnce("eq mismatch closes both", 2);
	source([3, 1]).eq(source([3, 1]));
	closedOnce("eq equal closes none", 0);
	source(data).cmp(source([3, 0]));
	closedOnce("cmp closes both", 2);
	for (const x of source([1, 2]).map((x) => [x, x]).flat()) {
		if (x == 1) break;
	}
	closedOnce("break through flat", 1);
	for (const x of gen(data).takeWhile((x) => x < 4)) {
		if (x == 1) break;
	}
	closedOnce("a generator source, break through takeWhile", 1);
	try {
		source(data).nth(-1);
		bad.push("nth(-1) did not throw");
	} catch (e) {
		same("nth(-1)", e.name, "RangeError");
	}
	closedOnce("nth(-1) closes the source", 1);
	console.log(`closes ${bad.length == 0 ? "ok" : bad.join("; ")}`);
	bad.length = 0;
}

function checkEager(): void {
	let calls: int32 = 0;
	const it = source(data).inspect((x) => { calls += 1; });
	same("inspect is lazy", `${calls}`, "0");
	it.next();
	same("inspect runs per pull", `${calls}`, "1");
	const t = source(data).takeWhile((x) => { calls += 1; return x < 4; });
	t.next();
	t.next();
	t.next();
	t.next();
	t.next();
	const r = t.next();
	same("takeWhile ends once", `${r.done}`, "true");
	same("takeWhile stops calling", `${calls}`, "4");
	console.log(`eager ${bad.length == 0 ? "ok" : bad.join("; ")}`);
}

checkValues();
checkEmpty();
checkCloses();
checkEager();

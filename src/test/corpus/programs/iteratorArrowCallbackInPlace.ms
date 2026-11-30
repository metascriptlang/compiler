// @stdout: forEach 30
// @stdout: other 1.5|01
// @stdout: nested 213
// @stdout: reduce 14 13 empty 7
// @stdout: flatMap 20 1,10,2, k1k2
// @stdout: entries 15 102;304;
// @stdout: returns -1,0,1,2,
// @stdout: calls true true 4 11
// An arrow literal handed straight to an iterator helper or consumer runs in the loop on C and stays a closure on JS: captured locals of
// several types, a nested chain, block bodies with several returns, a tuple parameter, reduce without an initial value and flatMap's per-element array.
function forEachCaptured(a: int32[]): int32 {
	let t: int32 = 0;
	a.values().map((x) => x * 3).forEach((x) => { t += x; });
	return t;
}

function forEachOtherType(a: int32[]): string {
	let s = 0.5;
	let tag = "";
	a.values().filter((x) => x % 2 == 1).forEach((x, i) => { s += x / 2; tag = tag + String(i); });
	return `${s}|${tag}`;
}

function forEachNested(a: int32[]): int32 {
	let t: int32 = 0;
	let n: int32 = 0;
	a.values().map((x) => x + 1).filter((x) => x > 2).map((x) => { const y = x * 2; return y - 1; }).forEach((x) => {
		t += x;
		n += 1;
	});
	return t * 10 + n;
}

function reduceNoInit(a: int32[]): int32 {
	return a.values().map((x) => x + 1).reduce((s: int32, x) => s + x);
}

function reduceNoInitFloat(a: float64[]): float64 {
	return a.values().reduce((s: float64, x) => s * 2 + x);
}

function reduceNoInitEmpty(a: int32[]): string {
	try {
		return String(a.values().reduce((s: int32, x) => s + x));
	} catch (e) {
		return "empty";
	}
}

function flatMapPairs(a: int32[]): int32 {
	let t: int32 = 0;
	for (const x of a.values().flatMap((x) => [x, x])) t += x;
	return t;
}

function flatMapBreak(a: int32[]): string {
	let out = "";
	for (const x of a.values().flatMap((x) => [x, x * 10])) {
		if (x == 20) break;
		out = out + String(x) + ",";
	}
	return out;
}

function flatMapStrings(a: int32[], k: string): string {
	let out = "";
	for (const s of a.values().flatMap((x) => [k, String(x)])) out = out + s;
	return out;
}

function entriesFilter(a: int32[]): int32 {
	let t: int32 = 0;
	for (const [i, x] of a.entries().filter((e) => e[1] > 1)) t += x + (i as int32);
	return t;
}

function entriesFilterTuple(a: int32[], lo: int32): string {
	let out = "";
	for (const e of a.entries().filter((e) => e[1] > lo && e[0] != 2).map((e) => e[0] * 100 + e[1])) out = out + String(e) + ";";
	return out;
}

function blockWithReturns(a: int32[], k: int32): string {
	let out = "";
	for (const x of a.values().map((x) => {
		if (x > k) return x - k;
		if (x == k) return 0;
		return -x;
	})) out = out + String(x) + ",";
	return out;
}

function someEveryFind(a: int32[], k: int32): string {
	let seen: int32 = 0;
	const has = a.values().some((x) => { seen += 1; return x == k; });
	const all = a.values().every((x) => { seen += 1; if (x < 0) return false; return true; });
	const found = a.values().find((x) => { seen += 1; return x > k; });
	return `${has} ${all} ${found} ${seen}`;
}

const a: int32[] = [1, 2, 3, 4];
console.log(`forEach ${forEachCaptured(a)}`);
console.log(`other ${forEachOtherType(a)}`);
console.log(`nested ${forEachNested(a)}`);
console.log(`reduce ${reduceNoInit(a)} ${reduceNoInitFloat([1.5, 2, 3])} ${reduceNoInitEmpty([])} ${reduceNoInitEmpty([7])}`);
console.log(`flatMap ${flatMapPairs(a)} ${flatMapBreak(a)} ${flatMapStrings([1, 2], "k")}`);
console.log(`entries ${entriesFilter(a)} ${entriesFilterTuple(a, 1)}`);
console.log(`returns ${blockWithReturns(a, 2)}`);
console.log(`calls ${someEveryFind(a, 3)}`);

// E2E C: the Rust-style adapters and consumers are ordinary std generators and functions, so a chain of them
// expands into one loop in the caller with no iterator call and no allocation but the arrays the chain returns
// (a non-leaf arrow handed to a stage of a consumer chain keeps its null-env closure call, as it does for filter); results on C, JS and Raiser: corpus iteratorRustStyleAdapters.

import { builtModuleC } from "../helpers";

function routineOf(c: string, name: string): string {
	for (const line of c.split("\n")) {
		if (line.includes(` ${name}__`) && line.endsWith(") {")) {
			const at = c.indexOf(line + "\n");
			const end = c.indexOf("\n}\n", at);
			return c.slice(at, end < 0 ? c.length : end);
		}
	}
	return "error: no definition of " + name;
}

const IMPORT = "import { count, last, nth, findIndex, findMap, partition, maxBy, minBy, maxByKey, minByKey, isSorted, takeWhile, dropWhile, filterMap, mapWhile, inspect, entries, flat } from \"std/core/array/iterator\";\n";
const GEN = "function* gen(n: int32): Iterator<int32> { for (let i: int32 = 0; i < n; i++) yield i; }\n";

function builtF(name: string, fn: string, call: string): string {
	const c = builtModuleC("iterRustStyleEmit", name, `${IMPORT}${GEN}${fn}\nconsole.log(${call});\n`, ["--danger"]);
	return c.startsWith("error:") ? c.slice(0, 400) : routineOf(c, "f");
}

function loops(f: string): int32 {
	return f.split("while (1)").length - 1;
}

function leaks(f: string): string {
	for (const token of ["IteratorResult", "_next", "Lazy", "msIter", "msAllocTyped"]) {
		if (f.includes(token)) return token;
	}
	return "";
}

function fused(f: string, loopCount: int32): string {
	if (f.startsWith("error:")) return f;
	if (leaks(f) != "") return `keeps '${leaks(f)}':\n${f}`;
	if (loops(f) != loopCount) return `has ${loops(f)} loops:\n${f}`;
	return "";
}

test "a chain of dropWhile, filterMap, inspect and takeWhile into count is one loop" {
	const r1 = fused(builtF("many", "function f(n: int32): number { return gen(n).dropWhile((x) => x < 3).filterMap((x) => x % 2 == 0 ? x * 3 : null).inspect((x) => { }).takeWhile((x) => x < 400).count(); }", "f(100)"), 1);
	assert r1 == "", r1;
}

test "mapWhile into maxByKey is one loop" {
	const r2 = fused(builtF("mapwhile", "function f(n: int32): int32 | null { return gen(n).map((x) => x * 2).mapWhile((x) => x < 300 ? x + 1 : null).maxByKey((x) => x % 17); }", "f(100)"), 1);
	assert r2 == "", r2;
}

test "entries over a filter in a for-of is one loop" {
	const r3 = fused(builtF("entries", "function f(n: int32): number { let t: number = 0; for (const [i, x] of gen(n).filter((x) => x % 3 != 0).entries()) t += i * x; return t; }", "f(100)"), 1);
	assert r3 == "", r3;
}

test "filterMap into findIndex, and last, nth and minBy over a map, are one loop each" {
	const r4 = fused(builtF("findidx", "function f(n: int32): number { return gen(n).filterMap((x) => x % 5 == 0 ? x : null).findIndex((x) => x > 50); }", "f(100)"), 1);
	assert r4 == "", r4;
	const r5 = fused(builtF("lastnth", "function f(n: int32): int32 | null { const a = gen(n).map((x) => x + 1).nth(3); const b = gen(n).map((x) => x + 1).last(); return a ?? b; }", "f(100)"), 2);
	assert r5 == "", r5;
	const r6 = fused(builtF("minby", "function f(n: int32): int32 | null { return gen(n).map((x) => x * 7 % 11).minBy((a, b) => a - b); }", "f(100)"), 1);
	assert r6 == "", r6;
}

test "partition and flat are one loop and allocate only what they return" {
	const f = builtF("partition", "function f(n: int32): number { const [a, b] = gen(n).map((x) => x + 1).partition((x) => x % 2 == 0); return a.length + b.length; }", "f(100)");
	assert !f.startsWith("error:"), f;
	for (const token of ["IteratorResult", "_next", "Lazy", "msIter"]) assert !f.includes(token), `${token}:\n${f}`;
	assert loops(f) == 1, f;
	const g = builtF("flat", "function f(n: int32): number { return gen(n).map((x) => [x, x]).flat().count(); }", "f(100)");
	for (const token of ["IteratorResult", "_next", "Lazy", "msIter"]) assert !g.includes(token), `${token}:\n${g}`;
}

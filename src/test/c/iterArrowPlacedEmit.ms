// E2E C: an arrow handed to a stage of a fused chain is placed in the loop whatever its body, so the chain has no
// closure value and no call through one.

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

const IMPORT = "import { filterMap, mapWhile, inspect, takeWhile } from \"std/core/array/iterator\";\n";
const GEN = "function* gen(n: int32): Iterator<int32> { for (let i: int32 = 0; i < n; i++) yield i; }\n";

function builtF(name: string, fn: string): string {
	const c = builtModuleC("iterArrowPlacedEmit", name, `${IMPORT}${GEN}${fn}\nconsole.log(f(100, 3));\n`, ["--danger"]);
	return c.startsWith("error:") ? c.slice(0, 400) : routineOf(c, "f");
}

function placed(f: string, loopCount: int32): string {
	if (f.startsWith("error:")) return f;
	for (const token of ["msClosure", "IteratorResult", "_next", "Lazy", "msAllocTyped"]) {
		if (f.includes(token)) return `keeps '${token}':\n${f}`;
	}
	const loops = f.split("while (1)").length - 1;
	return loops == loopCount ? "" : `has ${loops} loops:\n${f}`;
}

test "a filter with a block arrow into count is one loop with no closure" {
	const r = placed(builtF("filterblock", "function f(n: int32, k: int32): number { return gen(n).filter((x) => { if (x % k == 0) return false; return x > 4; }).count(); }"), 1);
	assert r == "", r;
}

test "a filterMap returning U | null into count is one loop with no closure" {
	const r = placed(builtF("filtermap", "function f(n: int32, k: int32): number { return gen(n).filterMap((x) => x > k ? x * 2 : null).count(); }"), 1);
	assert r == "", r;
}

test "an inspect with a block body that writes a captured local is one loop with no closure" {
	const r = placed(builtF("inspect", "function f(n: int32, k: int32): number { let t: number = 0; const r = gen(n).inspect((x) => { t += x; }).count(); return r + t; }"), 1);
	assert r == "", r;
}

test "two block arrows in a chain of two stages, one writing a captured local, are one loop with no closure" {
	const r = placed(builtF("captured", "function f(n: int32, k: int32): number { let c: number = 0; const r = gen(n).filterMap((x) => { c += 1; return x > k ? x * k : null; }).takeWhile((x) => { if (x > 250) return false; return true; }).count(); return r + c; }"), 1);
	assert r == "", r;
}

test "a mapWhile into a filter with a block arrow is one loop with no closure" {
	const r = placed(builtF("mapwhile", "function f(n: int32, k: int32): number { return gen(n).mapWhile((x) => x < 50 + k ? x + 1 : null).filter((x) => { return x % 2 == 0; }).count(); }"), 1);
	assert r == "", r;
}

test "a for-of over a filter with a block arrow is one loop with no closure" {
	const r = placed(builtF("forof", "function f(n: int32, k: int32): number { let t: number = 0; for (const x of gen(n).filter((x) => { if (x % k == 0) return false; return x > 4; })) t += x; return t; }"), 1);
	assert r == "", r;
}

test "a maxBy comparator block returning int32 into a number result is placed in the loop" {
	const r = placed(builtF("widenblock", "function f(n: int32, k: int32): number { const m = gen(n).map((x) => x * 7 % 11).maxBy((a, b) => { return a - b; }); return m == null ? -1 : m; }"), 1);
	assert r == "", r;
}

test "a maxBy comparator expression returning int32 into a number result is placed in the loop" {
	const r = placed(builtF("widenexpr", "function f(n: int32, k: int32): number { const m = gen(n).maxBy((a, b) => a - b); return m == null ? -1 : m; }"), 1);
	assert r == "", r;
}

test "a map arrow returning int32 into a float64 stage is placed in the loop" {
	const r = placed(builtF("widenmap", "function f(n: int32, k: int32): number { return gen(n).map<int32, float64>((x) => x * k).filter((x) => { return x > 3; }).count(); }"), 1);
	assert r == "", r;
}

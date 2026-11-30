// E2E C: an arrow literal handed straight to an iterator helper or consumer runs in the loop, not through its closure;
// results on C and JS: corpus iteratorArrowCallbackInPlace.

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

function builtF(name: string, fn: string, call: string): string {
	const c = builtModuleC("iterArrowEmit", name, `${fn}\nconsole.log(${call});\n`, ["--danger"]);
	return c.startsWith("error:") ? c.slice(0, 400) : routineOf(c, "f");
}

const INDIRECT = ".fn)(";

test "arrow callbacks: a block arrow that writes a captured local runs in the forEach loop" {
	const f = builtF("foreach", "function f(a: int32[]): int32 { let t: int32 = 0; a.values().map((x) => x * 3).forEach((x) => { t += x; }); return t; }", "f([1, 2, 3])");
	assert !f.startsWith("error:"), f;
	assert !f.includes(INDIRECT), f;
}

test "arrow callbacks: captured locals of another type and a nested chain run in the loop" {
	const f = builtF("foreachnested", "function f(a: int32[]): float64 { let s = 0.5; a.values().map((x) => x + 1).filter((x) => x > 2).forEach((x, i) => { s += x / 2; }); return s; }", "f([1, 2, 3])");
	assert !f.startsWith("error:"), f;
	assert !f.includes(INDIRECT), f;
}

test "arrow callbacks: reduce without an initial value runs its arrow in the loop" {
	const f = builtF("reduce", "function f(a: int32[]): int32 { return a.values().map((x) => x + 1).reduce((s: int32, x) => s + x); }", "f([1, 2, 3])");
	assert !f.startsWith("error:"), f;
	assert !f.includes(INDIRECT), f;
	const g = builtF("reducefloat", "function f(a: float64[]): float64 { return a.values().reduce((s: float64, x) => s * 2 + x); }", "f([1.5, 2])");
	assert !g.includes(INDIRECT), g;
}

test "arrow callbacks: flatMap's arrow runs in the loop and its array is still built per element" {
	const f = builtF("flatmap", "function f(a: int32[]): int32 { let t: int32 = 0; for (const x of a.values().flatMap((x) => [x, x])) t += x; return t; }", "f([1, 2, 3])");
	assert !f.startsWith("error:"), f;
	assert !f.includes(INDIRECT), f;
	assert f.includes("msArrayPayloadNew"), f;
	const g = builtF("flatmapstr", "function f(a: int32[]): number { let n = 0; for (const s of a.values().flatMap((x) => [String(x), \"k\"])) n += s.length; return n; }", "f([1, 2, 3])");
	assert !g.includes(INDIRECT), g;
}

test "arrow callbacks: a filter arrow over a tuple parameter runs in the loop" {
	const f = builtF("entries", "function f(a: int32[]): int32 { let t: int32 = 0; for (const [i, x] of a.entries().filter((e) => e[1] > 1)) t += x + (i as int32); return t; }", "f([1, 2, 3])");
	assert !f.startsWith("error:"), f;
	assert !f.includes(INDIRECT), f;
	const g = builtF("entriesmap", "function f(a: int32[], lo: int32): int32 { let t: int32 = 0; for (const e of a.entries().filter((e) => e[1] > lo).map((e) => e[0] * 100 + e[1])) t += e; return t; }", "f([1, 2, 3], 1)");
	assert !g.includes(INDIRECT), g;
}

test "arrow callbacks: an arrow that escapes stays a closure call" {
	const f = builtF("escapes", "function f(a: int32[]): int32 { let t: int32 = 0; const g = (x: int32): void => { t += x; }; a.values().forEach(g); g(1); return t; }", "f([1, 2, 3])");
	assert !f.startsWith("error:"), f;
	assert f.includes(INDIRECT), f;
}

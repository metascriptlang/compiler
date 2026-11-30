// Emitted C of a range check on a const number converted from an integer; src/test/corpus/programs/exactIntegerNumber*.ms run them.

import { builtModuleC } from "../helpers";

function built(name: string, body: string): string {
	return builtModuleC("exactIntegerNumber", name, `${body}\nconsole.log(f([1, 2, 3], 1));\n`, ["--release"]);
}

test "E2E C: a key of keys() indexes through its integer" {
	const c = built("keys", "function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const k of xs.keys()) t += xs[k]; return t; }");
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert c.contains("msExactI64__"), c.slice(0, 400);
	assert !c.split("\n").some((line: string): boolean => line.contains("xs_p0") && line.contains("msCheckRangeI64__")), "a key is converted back from its double";
}

test "E2E C: a key of entries() narrows through its integer" {
	const c = built("entries", "function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const [k, x] of xs.entries()) t += x + ((k as int32) & 1); return t; }");
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert c.contains("static inline int32_t msCheckRangeExactI32__"), c.slice(0, 400);
	assert !c.contains("msCheckRangeExact_("), c.slice(0, 400);
}

test "E2E C: a const number of an int32 indexes and narrows through its integer" {
	const c = built("user", "function f(xs: int32[], n: int32): int32 { const k: number = n; const w: int32 = n + 1; const m: number = w; return xs[k] + (m as int8); }");
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert c.contains("msExactI64__") && c.contains("msCheckRangeExactI8__"), c.slice(0, 400);
}

test "E2E C: a const number a closure reads, a let and a number from a float keep the double index check" {
	const cases: string[] = [
		"function f(xs: int32[], n: int32): int32 { const k: number = n; const g = (): int32 => xs[k]; return g(); }",
		"function f(xs: int32[], n: int32): int32 { let k: number = n; k = k + 0.5; return xs[k]; }",
		"function f(xs: int32[], n: int32): int32 { const k: number = n * 0.5; return xs[k]; }",
	];
	for (const src of cases) {
		const c = built("double", src);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert c.contains("msCheckIndexI64__"), src;
		assert !c.contains("msExactI64__"), src;
	}
}

function builtDanger(name: string, body: string): string {
	return builtModuleC("exactIntegerNumber", name, `${body}\nconsole.log(f([1, 2, 3], 1));\n`, ["--danger"]);
}

test "E2E C: danger indexes and narrows an int-sourced const number through its integer" {
	const cases: string[] = [
		"function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const k of xs.keys()) t += xs[k]; return t; }",
		"function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const [i, x] of xs.entries()) t += xs[i] + x; return t; }",
		"function f(xs: int32[], n: int32): int32 { const k: number = n; return xs[k]; }",
	];
	for (const src of cases) {
		const c = builtDanger("danger", src);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert !c.contains("msExactI64Unchecked__"), src;
		assert !c.contains("(int64_t)(i_1_)") && !c.contains("(int64_t)(k_1_)"), src;
	}
	const wide = builtDanger("dangerwide", "function f(xs: int32[], n: int32): int32 { const k: number = n; return (k as int64) as int32; }");
	assert !wide.startsWith("error:"), wide.slice(0, 400);
	assert wide.contains("msExactI64Unchecked__"), wide.slice(0, 400);
	const narrow = builtDanger("dangernarrow", "function f(xs: int32[], n: int32): int32 { const k: number = n; return (k as int8); }");
	assert !narrow.startsWith("error:"), narrow.slice(0, 400);
	assert !narrow.contains("(int8_t)(k_1_)"), narrow.slice(0, 400);
}

test "E2E C: danger keeps the double conversion of a number that holds a fraction" {
	const c = builtDanger("dangerfrac", "function f(xs: int32[], n: int32): int32 { const k: number = n * 0.5; return xs[k]; }");
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert c.contains("(int64_t)(k"), c.slice(0, 400);
}

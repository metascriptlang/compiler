// Emitted C of guarded block reductions; src/test/corpus/programs/blockReduce*.ms and blockSum*.ms run them.

import { compileToC, builtModuleC } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

function emitted(src: string): string {
	const c = compileToC(src, hostTargetInfo(), false, true);
	if (!c.ok) throw new Error(`${src}: ${c.error}`);
	return c.value;
}

const int32Fits = "MS_FALSE, -2147483648LL, 2147483647LL)";
const int64Fits = "(-9223372036854775807LL - 1LL), 9223372036854775807LL)";

test "E2E C: a checked reduction over an array runs in guarded blocks, a sum in one fused pass" {
	const cases: string[][] = [
		[int32Fits, "function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) s += x; return s; }"],
		["MS_TRUE, -2147483648LL, 2147483647LL)", "function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) s -= x; return s; }"],
		[int32Fits, "function f(xs: int32[]): int32 { let s: int32 = 0; for (let i = 0; i < xs.length; i++) s += xs[i]; return s; }"],
		[int32Fits, "function f(xs: int32[]): int32 { let s: int32 = 0; for (let i = 2; i < xs.length; ++i) { s += xs[i]; } return s; }"],
		["MS_FALSE, -128LL, 127LL)", "function f(xs: int8[]): int8 { let s: int8 = 0; for (const x of xs) s += x; return s; }"],
		["MS_FALSE, -32768LL, 32767LL)", "function f(xs: int16[]): int16 { let s: int16 = 0; for (const x of xs) s += x; return s; }"],
		[int64Fits, "function f(xs: int64[]): int64 { let s: int64 = 0; for (let i: int64 = 0; i < xs.length; i++) s += xs[i]; return s; }"],
		[int64Fits, "function f(xs: int32[]): int64 { let s: int64 = 0; for (const x of xs) s += x; return s; }"],
		[int32Fits, "function f(a: int32[], b: int32[]): int32 { let s: int32 = 0; for (let k = 0; k < a.length; k++) s += a[k] * b[k]; return s; }"],
		["MS_TRUE, -32768LL, 32767LL)", "function f(a: int16[], b: int16[]): int16 { let s: int16 = 0; for (let k = 0; k < b.length; k++) s -= a[k] * b[k]; return s; }"],
		["msStickyMulI64(", "function f(a: int64[]): int64 { let s: int64 = 0; for (let k = 0; k < a.length; k++) s += a[k] * a[k]; return s; }"],
	];
	for (const c of cases) {
		const out = emitted(c[1]);
		assert out.contains("msBlockEndOf(") && out.contains("msBlockRangeFits(") && out.contains(c[0]), c[1];
	}
}

test "E2E C: a reduction runs in guarded blocks wherever lowering put its statements, with any term and any signed accumulator" {
	const cases: string[][] = [
		[int32Fits, "function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) { const y: int32 = x; s += y; } return s; }"],
		[int32Fits, "function f(xs: int32[]): int32 { let s: int32 = 0; let i = 0; while (i < xs.length) { const x = xs[i]; i++; s += x; } return s; }"],
		[int64Fits, "function f(xs: int32[]): int64 { let s: int64 = 0; for (const x of xs) { const y = x; s -= y; } return s; }"],
		[int32Fits, "function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) s += x * 2; return s; }"],
		[int64Fits, "function f(a: int32[], b: int32[]): int64 { let s: int64 = 0; for (let k = 0; k < a.length; k++) s += a[k] * b[k]; return s; }"],
	];
	for (const c of cases) {
		const out = emitted(c[1]);
		assert out.contains("msBlockEndOf(") && out.contains("msBlockRangeFits(") && out.contains(c[0]), c[1];
	}
}

test "E2E C: a narrow loop index takes a whole block only when the block ends inside its range" {
	assert emitted("function f(xs: int32[]): int32 { let s: int32 = 0; for (let i = 0; i < xs.length; i++) s += xs[i]; return s; }").contains(" > 2147483647LL)");
	assert !emitted("function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) s += x; return s; }").contains(" > 2147483647LL)");
	assert !emitted("function f(xs: int32[], n: int32): int32 { let s: int32 = 0; for (let i = 0; i < n; i++) s += xs[i]; return s; }").contains(" > 2147483647LL)");
}

test "E2E C: a loop outside the recognized reduction keeps the checked loop alone" {
	const cases: string[] = [
		"function g(x: int32): int32 { return x; } function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) s += g(x); return s; }",
		"function f(xs: int32[]): int32 { let s: int32 = 0; for (let i = 0; i < xs.length; i++) { s += xs[i]; xs[i] = 0; } return s; }",
		"function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) { if (x == 0) break; s += x; } return s; }",
		"function f(xs: int32[]): int32 { let s: int32 = 0; let t: int32 = 0; for (const x of xs) { s += x; t += x; } return s + t; }",
		"function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs) s *= x; return s; }",
		"function f(xs: uint32[]): uint32 { let s: uint32 = 0; for (const x of xs) s += x; return s; }",
		"function f(xs: number[]): number { let s: number = 0; for (const x of xs) s += x; return s; }",
		"function f(xs: int32[]): int32 { let s: int32 = 0; for (let i = 0; i < xs.length; i += 2) s += xs[i]; return s; }",
		"function f(xs: int32[]): int32 { let s: int32 = 0; const g = (): void => { for (const x of xs) s += x; }; g(); return s; }",
	];
	for (const c of cases) assert !emitted(c).contains("msBlockEndOf("), c;
}

test "E2E C: the fused loop of values() reduces in guarded blocks, and one that also writes the array does not" {
	const sums = builtModuleC("blockReduce", "valuessum", "function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs.values()) s += x; return s; }\nconsole.log(f([1, 2, 3]));\n", ["--release"]);
	assert sums.contains("msBlockRangeFits("), sums.slice(0, 400);
	const writes = builtModuleC("blockReduce", "valueswrite", "function f(xs: int32[]): int32 { let s: int32 = 0; for (const x of xs.values()) { s += x; xs[0] = 1; } return s; }\nconsole.log(f([1, 2, 3]));\n", ["--release"]);
	assert !writes.startsWith("error:"), writes.slice(0, 400);
	assert !writes.contains("msBlockEndOf("), "a values() loop that writes its array was versioned";
}

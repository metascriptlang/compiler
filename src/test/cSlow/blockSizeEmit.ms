// Emitted C of a checked reduction run in sticky blocks: a narrow term takes its block length from msBlockSizeOf.

import { builtModuleC } from "../helpers";

const upTo = "function* upTo(n: int32): Iterator<int32> { for (let i: int32 = 0; i < n; i++) yield i; }\n";

function built(fn: string): string {
	return builtModuleC("blockSize", "size", `${upTo}${fn}\nconsole.log(f([1, 2, 3], 3));\n`, ["--release"]);
}

test "E2E C: a narrow-term sum takes its block length from msBlockSizeOf, a term bounded by an element's magnitude does not" {
	const sized: string[] = [
		"function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const x of upTo(n)) t += (x ^ n) & 1023; return t; }",
		"function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const x of upTo(65536)) t -= (x & 1023) - 512; return t; }",
		"function f(xs: int32[], n: int32): int32 { let i: int32 = -3; let t: int32 = 0; while (i < n) { const v: int32 = i * 3; t += v & 255; i++; } return t; }",
		"function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const [x, y] of Iterator.zip([xs.values(), xs.values()])) t += (x * y) & 1023; return t; }",
	];
	for (const fn of sized) {
		const c = built(fn);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert c.contains("msBlockSizeOf("), fn;
		assert c.contains("msBlockRangeFits("), fn;
	}
	const plain: string[] = [
		"function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const k of xs.keys()) t += xs[k]; return t; }",
		"function f(xs: int32[], n: int32): int32 { let t: int32 = 0; for (const [k, x] of xs.entries()) t += x + ((k as int32) & 1); return t; }",
	];
	for (const fn of plain) {
		const c = built(fn);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert c.contains("msBlockRangeFits("), fn;
		assert !c.contains("msBlockSizeOf("), fn;
	}
}

import { compileToJSBare } from "../helpers";

test "an array element read is checked" {
	const result = compileToJSBare("function f(a: int32[], i: int32): int32 { return a[i]; }");
	assert result.ok;
	assert result.value.contains("a[(((i >= 0) && (i < a.length)) ? i : msIndexFail(i, a.length))]");
}

test "a for-of element read is not checked, the length guard after each element stays" {
	const result = compileToJSBare("function f(xs: int32[]): int32 { let t: int32 = 0; for (const x of xs) { t = t ^ x; } return t; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
	assert result.value.contains("the length of the array changed while iterating over it"), result.value;
}

test "a for-of element read of a span keeps the view offset and drops only the check" {
	const result = compileToJSBare("function f(xs: Span<int32>): int32 { let t: int32 = 0; for (const x of xs) { t = t ^ x; } return t; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
	assert result.value.contains("xs.base[(xs.off + "), result.value;
}

test "a for-of over a string has no length guard" {
	const result = compileToJSBare("function f(s: string): int32 { let t: int32 = 0; for (const c of s) { t = t ^ c.charCodeAt(0); } return t; }");
	assert result.ok;
	assert !result.value.contains("the length of the string changed"), result.value;
}

test "a sized array element read is checked" {
	const result = compileToJSBare("function f(i: int32): int32 { const a: int32[3] = [1, 2, 3]; return a[i]; }");
	assert result.ok;
	assert result.value.contains("a[(((i >= 0) && (i < a.length)) ? i : msIndexFail(i, a.length))]");
}

test "a constant index into a sized array is not checked, on a read and on a write" {
	const result = compileToJSBare("function f(): int32 { let a: int32[3] = [1, 2, 3]; a[1] = 5; return a[2]; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
	assert result.value.contains("a[1] = 5"), result.value;
	assert result.value.contains("return a[2]"), result.value;
}

test "a constant index into a growable array is checked" {
	const result = compileToJSBare("function f(a: int32[]): int32 { return a[2]; }");
	assert result.ok;
	assert result.value.contains("msIndexFail(2, a.length)"), result.value;
}

test "a uint8 index into a sized array of 256 is not checked" {
	const result = compileToJSBare("function f(t: uint32[256], b: uint8): uint32 { return t[b]; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
	assert result.value.contains("return t[b]"), result.value;
}

test "a uint8 index into a sized array of 255 is checked" {
	const result = compileToJSBare("function f(t: uint32[255], b: uint8): uint32 { return t[b]; }");
	assert result.ok;
	assert result.value.contains("msIndexFail(b, t.length)"), result.value;
}

test "an index masked by a constant inside a sized array is not checked, with the mask on either side" {
	const result = compileToJSBare("function f(i: int32, u: uint32): uint32 { let w: uint32[16] = [1]; w[(i + 9) & 15] = 1; return w[i & 15] ^ w[15 & (i + 1)] ^ w[u & 7]; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
	assert result.value.contains("w[(i & 15)]"), result.value;
}

test "an index masked by a constant that reaches the length of the sized array is checked" {
	const result = compileToJSBare("function f(w: uint32[16], i: int32): uint32 { return w[i & 16]; }");
	assert result.ok;
	assert result.value.contains("msIndexFail"), result.value;
}

test "a mask of a value that is itself inside the sized array is not checked" {
	const result = compileToJSBare("function f(i: int32, m: int32): uint32 { let w: uint32[16] = [1]; return w[(i & 15) & m]; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
}

test "an index masked by a negative constant or by a variable is checked" {
	const result = compileToJSBare("function f(w: uint32[16], i: int32, m: int32): uint32 { return w[i & -1] ^ w[i & m]; }");
	assert result.ok;
	assert result.value.split("msIndexFail").length == 3, result.value;
}

test "an int8 index into a sized array of 256 is checked" {
	const result = compileToJSBare("function f(t: uint32[256], b: int8): uint32 { return t[b]; }");
	assert result.ok;
	assert result.value.contains("msIndexFail(b, t.length)"), result.value;
}

test "a span element read is checked through the view" {
	const result = compileToJSBare("function f(xs: Span<int32>, i: int32): int32 { return xs[i]; }");
	assert result.ok;
	assert result.value.contains("xs.base[(xs.off + (((i >= 0) && (i < xs.len)) ? i : msIndexFail(i, xs.len)))]");
}

test "a span element write lands in the view's base" {
	const result = compileToJSBare("function f(xs: Span<int32>, i: int32): void { xs[i] = 5; }");
	assert result.ok;
	assert result.value.contains("xs.base[(xs.off + (((i >= 0) && (i < xs.len)) ? i : msIndexFail(i, xs.len)))] = 5");
}

test "a span length reads the view" {
	const result = compileToJSBare("function f(xs: Span<int32>): int32 { return xs.length; }");
	assert result.ok;
	assert result.value.contains("xs.len");
}

test "an array passed as a span becomes a view" {
	const result = compileToJSBare("function f(xs: Span<int32>): int32 { return xs.length; } function g(a: int32[]): int32 { return f(a); }");
	assert result.ok;
	assert result.value.contains("msSpanOf(a)");
}

test "an array slice is a checked view" {
	const result = compileToJSBare("function f(xs: Span<int32>): int32 { return xs.length; } function g(a: int32[], s: int32, e: int32): int32 { return f(a[s..e]); }");
	assert result.ok;
	assert result.value.contains("msSliceOf(a, s, e)");
}

test "an inclusive slice passes the end past the last element" {
	const result = compileToJSBare("function f(xs: Span<int32>): int32 { return xs.length; } function g(a: int32[], s: int32, e: int32): int32 { return f(a[s...e]); }");
	assert result.ok;
	assert result.value.contains("msSliceOf(a, s, ((($int_0 = (e + 1)) === ($int_0 | 0)) ? $int_0 : msOverflowI32($int_0)))");
}

test "a slice of a span rebases the view" {
	const result = compileToJSBare("function f(xs: Span<int32>): int32 { return xs.length; } function g(v: Span<int32>): int32 { return f(v[1..2]); }");
	assert result.ok;
	assert result.value.contains("msSliceSpan(v, 1, 2)");
}

test "an element write checks the index against the array it writes" {
	const result = compileToJSBare("function f(a: int32[], i: int32): void { a[i] = 5; }");
	assert result.ok;
	assert result.value.contains("a[(((i >= 0) && (i < a.length)) ? i : msIndexFail(i, a.length))] = 5");
}

test "an element update checks the index" {
	const result = compileToJSBare("function f(a: int32[], i: int32): void { a[i]++; }");
	assert result.ok;
	assert result.value.contains("a[(((i >= 0) && (i < a.length)) ? i : msIndexFail(i, a.length))] = ((($int_0 = (a[(((i >= 0) && (i < a.length)) ? i : msIndexFail(i, a.length))] + 1)) === ($int_0 | 0)) ? $int_0 : msOverflowI32($int_0))");
}

test "a write into a computed array checks through the array once" {
	const result = compileToJSBare("function g(): int32[] { return [1]; } function f(i: int32): void { g()[i] = 5; }");
	assert result.ok;
	assert result.value.contains("[i] = 5");
	assert result.value.contains("msChkArray(");
}

test "a write with a computed array and a computed index holds the array in a temporary" {
	const result = compileToJSBare("function g(): int32[] { return [1]; } function h(): int32 { return 0; } function f(): void { g()[h()] = 5; g()[h()] += 1; g()[h()]++; }");
	assert result.ok;
	const at = result.value.indexOf("var $place_") + 4;
	assert at >= 4;
	const place = result.value.slice(at, result.value.indexOf(" ", at));
	assert result.value.contains("(" + place + " = g");
	assert result.value.contains(place + ".length))] = 5");
	assert !result.value.contains("msArrayAt(");
}

test "a read with a computed array and a computed index holds the array in a temporary" {
	const result = compileToJSBare("function g(): int32[] { return [1]; } function h(): int32 { return 0; } function f(): int32 { return g()[h()]; }");
	assert result.ok;
	const at = result.value.indexOf("var $place_") + 4;
	assert at >= 4, result.value;
	const place = result.value.slice(at, result.value.indexOf(" ", at));
	assert result.value.contains("(" + place + " = g"), result.value;
	assert !result.value.contains("msArrayAt("), result.value;
}

test "a number index read through a computed array is checked as the truncated double, not a BigInt" {
	const result = compileToJSBare("function g(): int32[] { return [1]; } function f(k: number): int32 { return g()[k as int64]; }");
	assert result.ok;
	assert result.value.contains("Math.trunc(msCheckRangeI64(k))"), result.value;
	assert !result.value.contains("BigInt("), result.value;
	assert !result.value.contains("msArrayAt("), result.value;
}

test "a value struct read through the read helper is copied" {
	const result = compileToJSBare("struct P { n: int32; } function g(): P[] { return [{ n: 1 }]; } function h(): int32 { return 0; } function f(): P { const p = g()[h()]; return p; }");
	assert result.ok;
	assert result.value.contains("msValCopy_");
}

test "a span element passed to an out parameter is a checked cell of the view's base" {
	const result = compileToJSBare("function set(out v: int32): void { v = 1; } function f(xs: Span<int32>, i: int32): void { set(xs[i]); }");
	assert result.ok;
	assert result.value.contains("msSpanCell(xs, i)");
}

test "an array element passed to an out parameter is a checked cell" {
	const result = compileToJSBare("function set(out v: int32): void { v = 1; } function f(xs: int32[], i: int32): void { set(xs[i]); }");
	assert result.ok;
	assert result.value.contains("msArrayCell(xs, i)");
}

test "a spread span copies the view's elements" {
	const result = compileToJSBare("function f(xs: Span<int32>): int32[] { return [...xs]; }");
	assert result.ok;
	assert result.value.contains("...msSpanValues(xs)");
}

test "a string passed as a span is its byte view" {
	const result = compileToJSBare("function n(xs: Readonly<Span<char>>): int32 { return xs.length; } function f(s: string): int32 { return n(s) + n(s[1..2]); }");
	assert result.ok;
	assert result.value.contains("msSliceSpan(asBytes(s), 1, 2)");
	assert !result.value.contains("msSpanOf(asBytes(");
}

test "a computed index is held once in a temporary assigned inside the test" {
	const result = compileToJSBare("function f(a: int32[], i: int32): int32 { return a[i + 1]; }");
	assert result.ok;
	assert result.value.contains("var $idx_");
	assert result.value.contains(" = ((($int_0 = (i + 1)) === ($int_0 | 0)) ? $int_0 : msOverflowI32($int_0))) >= 0)");
	assert !result.value.contains("msChkIndex(");
}

test "a 64-bit index is narrowed to a number only on the in-range path" {
	const result = compileToJSBare("function f(a: int32[], j: int64): int32 { return a[j]; }");
	assert result.ok;
	assert result.value.contains("? globalThis.Number(j) : msIndexFail(j, a.length))");
}

test "an int32 sum is range-tested inline and only a value out of range calls msOverflowI32" {
	const result = compileToJSBare("function f(a: int32, b: int32): int32 { return a + b; }");
	assert result.ok;
	assert result.value.contains("return ((($int_0 = (a + b)) === ($int_0 | 0)) ? $int_0 : msOverflowI32($int_0));"), result.value;
}

test "under a for with literal bounds a counter index that stays inside a sized array has no index or overflow check" {
	const result = compileToJSBare("function f(w: uint32[64]): uint32 { let t: uint32 = 0; for (let i = 16; i < 64; i++) { t = t ^ w[i - 15] ^ w[i] ^ w[i * 1 + 0]; } return t; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
	assert !result.value.contains("msOverflowI32"), result.value;
	assert result.value.contains("w[(i - 15)]"), result.value;
}

test "a counter index that can pass the end of the sized array is checked" {
	const result = compileToJSBare("function f(w: uint32[64]): uint32 { let t: uint32 = 0; for (let i = 0; i < 65; i++) { t = t ^ w[i]; } return t; }");
	assert result.ok;
	assert result.value.contains("msIndexFail(i, w.length)"), result.value;
}

test "a counter index that can go below zero is checked" {
	const result = compileToJSBare("function f(w: uint32[64]): uint32 { let t: uint32 = 0; for (let i = 16; i < 64; i++) { t = t ^ w[i - 17]; } return t; }");
	assert result.ok;
	assert result.value.contains("msIndexFail"), result.value;
}

test "a counter the body writes proves nothing" {
	const result = compileToJSBare("function f(w: uint32[64]): uint32 { let t: uint32 = 0; for (let i = 0; i < 64; i++) { i = i + 1; t = t ^ w[i]; } return t; }");
	assert result.ok;
	assert result.value.contains("msIndexFail"), result.value;
}

test "a bound that is not a literal proves nothing" {
	const result = compileToJSBare("function f(w: uint32[64], n: int32): uint32 { let t: uint32 = 0; for (let i = 0; i < n; i++) { t = t ^ w[i]; } return t; }");
	assert result.ok;
	assert result.value.contains("msIndexFail(i, w.length)"), result.value;
}

test "a closure in the loop body keeps its check" {
	const result = compileToJSBare("function f(w: uint32[64]): uint32 { let t: uint32 = 0; for (let i = 0; i < 64; i++) { const g = (): uint32 => w[i]; t = t ^ g(); } return t; }");
	assert result.ok;
	assert result.value.contains("msChkIndex(i, w.length)"), result.value;
}

test "counter arithmetic that can leave int32 keeps its overflow check" {
	const result = compileToJSBare("function f(): int32 { let t: int32 = 0; for (let i = 0; i < 64; i++) { t = i * 100000000; } return t; }");
	assert result.ok;
	assert result.value.contains("msOverflowI32"), result.value;
}

test "two nested counters prove an index built from both" {
	const result = compileToJSBare("function f(w: uint32[64]): uint32 { let t: uint32 = 0; for (let i = 0; i < 8; i++) { for (let j = 0; j < 8; j++) { t = t ^ w[i * 8 + j]; } } return t; }");
	assert result.ok;
	assert !result.value.contains("msIndexFail"), result.value;
	assert !result.value.contains("msOverflowI32"), result.value;
}

test "an index converted from a number to int64 is checked as the truncated double, not a BigInt" {
	const result = compileToJSBare("function f(xs: int32[], k: number): int32 { return xs[k as int64]; }");
	assert result.ok;
	assert result.value.contains("Math.trunc(msCheckRangeI64(k))"), result.value;
	assert !result.value.contains("BigInt("), result.value;
}

test "a number index stops unless it is a whole int64, written plain or as arithmetic" {
	for (const body of [
		"function f(xs: int32[], k: number): int32 { return xs[k]; }",
		"function f(xs: int32[], k: number): int32 { return xs[k + 0.5]; }",
	]) {
		const result = compileToJSBare(body);
		assert result.ok, body;
		assert result.value.contains("msCheckIndexI64("), result.value;
		assert !result.value.contains("msCheckRangeI64("), result.value;
	}
}

test "a number index of a string stops unless it is a whole int64 and reaches charAt as a number, not a BigInt" {
	const result = compileToJSBare("function f(s: string, k: number): string { return s[k]; }");
	assert result.ok;
	assert result.value.contains("msCheckIndexI64(k)"), result.value;
	assert !result.value.contains("BigInt("), result.value;
}

function guardedSpan(body: string): string {
	const result = compileToJSBare(`function f(s: Readonly<Span<uint8>>, t: Readonly<Span<uint8>>, at: int32): int32 { ${body} }`);
	return result.ok ? result.value : "";
}

test "a span index a guard keeps inside the span's length is read without the index or the overflow check" {
	const js = guardedSpan("if (at < 0 || at + 4 > s.length) return -1; return (s[at] as int32) ^ (s[at + 3] as int32);");
	assert js != "" && !js.contains("msIndexFail"), js;
	assert js.split("msOverflowI32").length == 2, "only the guard's own at + 4 keeps its overflow check";
}

test "a span index the guard does not cover keeps its check" {
	for (const body of [
		"if (at < 0 || at + 4 > s.length) return -1; return s[at + 4] as int32;",
		"if (at + 4 > s.length) return -1; return s[at] as int32;",
		"if (at < 0 || at + 4 > t.length) return -1; return s[at] as int32;",
		"if (at < 0 || at + 4 > s.length) return -1; at = at + 1; return s[at + 3] as int32;",
		"if (at < 0 || at + 4 > s.length) { at = 0; } return s[at + 3] as int32;",
	]) {
		const js = guardedSpan(body);
		assert js != "" && js.contains("msIndexFail"), body;
	}
}

test "a guard that stops with unreachable proves a span index as a return does" {
	const js = guardedSpan("if (at < 0 || at + 4 > s.length) unreachable(\"short\"); return s[at + 3] as int32;");
	assert js != "" && !js.contains("msIndexFail"), js;
}

test "a guard proves nothing about a symbol a closure can write or an address was taken of" {
	for (const body of [
		"let k = at; const bump = (): void => { k = k + 1; }; if (k < 0 || k + 4 > s.length) return -1; bump(); return s[k + 3] as int32;",
	]) {
		const js = guardedSpan(body);
		assert js != "" && js.contains("msIndexFail"), body;
	}
}

test "a loop condition and the left of && prove a span index on JS, and a bound of another span does not" {
	const both = guardedSpan("return at >= 0 && at + 4 <= s.length && s[at + 3] == 1 ? 1 : 0;");
	assert both != "" && !both.contains("msIndexFail"), both;
	const other = guardedSpan("return at >= 0 && at + 4 <= t.length && s[at + 3] == 1 ? 1 : 0;");
	assert other != "" && other.contains("msIndexFail"), other;
	const proven = guardedSpan("let t = 0; while (at >= 0 && at + 4 <= s.length) { t = t + (s[at + 3] as int32); at = at + 4; } return t;");
	assert proven != "" && !proven.contains("msIndexFail"), proven;
	const written = guardedSpan("let t = 0; while (at >= 0 && at + 4 <= s.length) { at = at + 1; t = t + (s[at + 3] as int32); } return t;");
	assert written != "" && written.contains("msIndexFail"), written;
	const branch = guardedSpan("let k = 0; let r = 0; if (at >= 0 && at + 4 <= s.length) while (k < 3) { r = r + (s[at + 3] as int32); at = at + 1; k = k + 1; } return r;");
	assert branch != "" && branch.contains("msIndexFail"), "a loop that is the whole branch writes at on its second turn";
}

test "a guard proves nothing about a module variable or a captured local, which a call can write" {
	for (const source of [
		"let g: int32 = 0;\nfunction bump(): void { g = 100; }\nfunction f(s: Readonly<Span<uint8>>): int32 { if (g < 0 || g + 4 > s.length) return -1; bump(); return s[g + 3] as int32; }",
		"function outer(arr: uint8[], start: int32): int32 {\n\tlet at = start;\n\tconst bump = (): void => { at = 100; };\n\tconst inner = (s: Readonly<Span<uint8>>): int32 => { if (at < 0 || at + 4 > s.length) return -1; bump(); return s[at + 3] as int32; };\n\treturn inner(arr);\n}",
	]) {
		const result = compileToJSBare(source);
		assert result.ok && result.value.contains("msIndexFail"), source;
	}
}

test "an int64 span index a guard keeps inside the length is read as a number without its check" {
	const result = compileToJSBare("function f(s: Readonly<Span<uint8>>, at: int64): int64 { if (at < 0 || at + 4 > s.length) return -1; return s[at + 3] as int64; }");
	assert result.ok && !result.value.contains("msIndexFail") && result.value.contains("Number("), result.ok ? result.value : "";
}

test "a counting loop proves its own int32 step and the difference of its bound and its counter on JS, and not past what the condition gives" {
	const proven = compileToJSBare("function f(width: int32): int32 { let sum: int32 = 0; for (let i: int32 = 0; i < width; i++) { sum = sum ^ (width - 1 - i); } return sum; }");
	assert proven.ok && !proven.value.contains("msOverflowI32"), proven.ok ? proven.value : "";
	for (const loop of [
		"for (let i: int32 = 0; i <= width; i++) { sum = sum ^ (width - i); }",
		"for (let i: int32 = start; i < width; i++) { sum = sum ^ (width - i); }",
		"for (let i: int32 = 0; i < width; i++) { sum = sum ^ (width - i); width = width - 1; }",
	]) {
		const kept = compileToJSBare(`function f(width: int32, start: int32): int32 { let sum: int32 = 0; ${loop} return sum; }`);
		assert kept.ok && kept.value.contains("msOverflowI32"), loop;
	}
}

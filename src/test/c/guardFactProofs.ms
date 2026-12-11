// A fact a dominating guard, a loop condition, a branch or the left of `&&` gives drops the check it proves
// can never fire, on C as on JS (js/accessCheck.ms holds the JS side): a span index, a signed sum, a step
// of a counter and an integer conversion. A neighbour the fact does not reach keeps its check.

import { compileToC } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

function emitted(source: string): string {
	const c = compileToC(source, hostTargetInfo(), false, true);
	return c.ok ? c.value : "";
}

function count(text: string, token: string): int32 {
	return text.split(token).length - 1;
}

function span32(body: string): string {
	return emitted(`function f(s: Readonly<Span<uint8>>, t: Readonly<Span<uint8>>, at: int32): int32 { ${body} }\nfunction main(): void { const a: uint8[] = [1, 2, 3, 4, 5]; console.log(f(a, a, 1)); }`);
}

function span64(body: string): string {
	return emitted(`function f(s: Readonly<Span<uint8>>, t: Readonly<Span<uint8>>, at: int64): int64 { ${body} }\nfunction main(): void { const a: uint8[] = [1, 2, 3, 4, 5]; console.log(f(a, a, 1)); }`);
}

test "an int32 span index and sum a guard keeps inside the length have no check, only the guard's own sum stays" {
	const c = span32("if (at < 0 || at + 4 > s.length) return -1; return (s[at] as int32) ^ (s[at + 3] as int32) ^ (at + 3);");
	assert c != "";
	assert !c.contains("msSpanAccess("), c;
	assert count(c, "msAddI32(") == 1, c;
}

test "an int64 span index and sum a guard keeps inside the length have no check, only the guard's own sum stays" {
	const c = span64("if (at < 0 || at + 4 > s.length) return -1; return (s[at] as int64) ^ (s[at + 3] as int64) ^ (at + 3);");
	assert c != "";
	assert !c.contains("msSpanAccess("), c;
	assert count(c, "msAddI64(") == 1, c;
}

test "a fact the guard does not give keeps the check, on int32 and int64" {
	for (const body of [
		"if (at < 0 || at + 4 > s.length) return -1; return s[at + 4] as int32;",
		"if (at + 4 > s.length) return -1; return s[at] as int32;",
		"if (at < 0 || at + 4 > t.length) return -1; return s[at] as int32;",
		"if (at < 0 || at + 4 > s.length) return -1; at = at + 1; return s[at + 3] as int32;",
		"if (at < 0 || at + 4 > s.length) { at = 0; } return s[at + 3] as int32;",
		"if (at < 0 || at + 4 >= s.length) return -1; return s[at + 5] as int32;",
	]) {
		const c = span32(body);
		assert c != "" && c.contains("msSpanAccess("), body;
		const wide = span64(body.replace("as int32", "as int64"));
		assert wide != "" && wide.contains("msSpanAccess("), body;
	}
}

test "a sum past what the guard added keeps its overflow check" {
	assert count(span32("if (at < 0 || at + 4 > s.length) return -1; return at + 5;"), "msAddI32(") == 2;
	assert count(span64("if (at < 0 || at + 4 > s.length) return -1; return at + 5;"), "msAddI64(") == 2;
	assert count(span32("if (at + 4 > s.length) return -1; return at - 1;"), "msSubI32(") == 1;
}

test "a loop condition proves the sums and the step of its body until the body writes the counter" {
	const proven = emitted(`
function f(s: Readonly<Span<uint8>>, n: int64): int64 {
	let i: int64 = 0;
	let t: int64 = 0;
	while (i + 6 <= n) { t = t ^ (s[i + 1] as int64) ^ (s[i + 5] as int64); i += 6; }
	return t;
}
function main(): void { const a: uint8[] = [1, 2, 3, 4, 5, 6, 7, 8]; console.log(f(a, 8)); }`);
	assert proven != "";
	assert proven.contains("(i_1_ + 1LL)") && proven.contains("(i_1_ + 5LL)"), proven;
	assert !proven.contains("msAddAssign("), proven;
	const written = emitted(`
function f(s: Readonly<Span<uint8>>, n: int64): int64 {
	let i: int64 = 0;
	let t: int64 = 0;
	while (i + 6 <= n) { i += 1; t = t ^ (s[i + 5] as int64); i += 6; }
	return t;
}
function main(): void { const a: uint8[] = [1, 2, 3, 4, 5, 6, 7, 8]; console.log(f(a, 8)); }`);
	assert written != "";
	assert written.contains("msAddI64(i_1_, 5LL)") && written.contains("msAddAssign(i_1_, 6LL)"), written;
	assert !written.contains("msAddAssign(i_1_, 1LL)"), "the step before any write still has the loop condition's fact";
}

test "the right of && reads the facts of its left" {
	const c = span32("return at >= 0 && at + 4 <= s.length && s[at + 3] == 1 ? 1 : 0;");
	assert c != "";
	assert !c.contains("msSpanAccess("), c;
	const other = span32("return at >= 0 && at + 4 <= t.length && s[at + 3] == 1 ? 1 : 0;");
	assert other != "" && other.contains("msSpanAccess("), other;
}

test "an integer conversion the facts keep inside the target has no range check" {
	const c = emitted(`
function toI32(x: int64): int32 { if (x < 0 || x > 2147483647) return -1; return x as int32; }
function toI32Float(x: number): int32 { if (!(x >= 0 && x <= 1000)) return -1; return x as int32; }
function toI64Float(x: number): int64 { if (!(x >= 0 && x <= 4000000000)) return -1; return x as int64; }
function toI64Safe(x: number): int64 { if (!(x >= -9007199254740991 && x <= 9007199254740991)) return -1; return x as int64; }
function main(): void { console.log(toI32(5), toI32Float(5), toI64Float(5), toI64Safe(5)); }`);
	assert c != "";
	assert !c.contains("msCheckRange"), c;
}

test "a conversion the facts do not keep inside the target keeps its range check" {
	for (const [body, check] of [
		["function f(x: int64): int32 { if (x < 0 || x > 2147483648) return -1; return x as int32; }", "msCheckRangeIntI32__"],
		["function f(x: int64): int32 { if (x < 0) return -1; return x as int32; }", "msCheckRangeIntI32__"],
		["function f(x: int64): int32 { if (x < 0 || x > 5) { x = 1; } return x as int32; }", "msCheckRangeIntI32__"],
		["function f(x: number): int32 { if (x < 0 || x > 1000) return -1; return x as int32; }", "msCheckRangeI32__"],
		["function f(x: number): int64 { if (!(x >= 0)) return -1; return x as int64; }", "msCheckRangeI64__"],
		["function f(x: number): int64 { if (!(x >= 0 && x <= 9007199254740992)) return -1; return x as int64; }", "msCheckRangeI64__"],
	]) {
		const c = emitted(body + "\nfunction main(): void { console.log(f(5)); }");
		assert c != "" && c.contains(check), body;
	}
}

test "an index read from a number keeps its whole-number check whatever range the facts give it" {
	const c = emitted(`
function f(xs: int32[], k: number): int32 { if (!(k >= 0 && k <= 3)) return -1; return xs[k]; }
function main(): void { console.log(f([1, 2, 3, 4], 2)); }`);
	assert c != "" && c.contains("msCheckIndexI64__"), c;
}

test "a branch that is not a block keeps the facts it does not write and drops those it writes" {
	const kept = span32("if (at >= 0 && at + 4 <= s.length) return s[at + 3] as int32; return -1;");
	assert kept != "" && !kept.contains("msSpanAccess("), kept;
	for (const body of [
		"let k = 0; let r = 0; if (at >= 0 && at + 4 <= s.length) while (k < 3) { r = r + (s[at + 3] as int32); at = at + 1; k = k + 1; } return r;",
		"return at >= 0 && at + 4 <= s.length && (at++) + (s[at + 3] as int32) > 0 ? 1 : 0;",
	]) {
		const c = span32(body);
		assert c != "" && c.contains("msSpanAccess("), body;
	}
}

test "a guard proves nothing about a module variable or a captured local, which a call can write" {
	const global = emitted(`
let g: int32 = 0;
function bump(): void { g = 100; }
function f(s: Readonly<Span<uint8>>): int32 { if (g < 0 || g + 4 > s.length) return -1; bump(); return s[g + 3] as int32; }
function main(): void { const a: uint8[] = [1, 2, 3, 4, 5]; console.log(f(a)); }`);
	assert global != "" && global.contains("msSpanAccess("), global;
	const captured = emitted(`
function outer(arr: uint8[], start: int64): int64 {
	let at = start;
	const bump = (): void => { at = 100; };
	const inner = (s: Readonly<Span<uint8>>): int64 => { if (at < 0 || at + 4 > s.length) return -1; bump(); return s[at + 3] as int64; };
	return inner(arr);
}
function main(): void { const a: uint8[] = [1, 2, 3, 4, 5]; console.log(outer(a, 1)); }`);
	assert captured != "" && captured.contains("msSpanAccess("), captured;
}

function counting(body: string): string {
	return emitted(`function f(width: int64): int64 { let sum: int64 = 0; ${body} return sum; }\nfunction main(): void { console.log(f(5)); }`);
}

test "a counting loop proves its own step and a difference its counter keeps under the bound" {
	const c = emitted(`
function rev64(width: int64): int64 { let sum: int64 = 0; for (let i: int64 = 0; i < width; i++) { sum = sum ^ (width - 1 - i); } return sum; }
function rev32(width: int32): int32 { let sum: int32 = 0; for (let i: int32 = 0; i < width; i++) { sum = sum ^ (width - 1 - i); } return sum; }
function main(): void { console.log(rev64(5), rev32(5)); }`);
	assert c != "";
	assert !c.contains("msSubI64(") && !c.contains("msSubI32(") && !c.contains("msAddAssign("), c;
}

test "a counting loop keeps the checks its counter or its bound does not prove" {
	for (const [body, subs, step] of [
		["for (let i: int64 = 0; i < width; i++) { sum = sum ^ (width - 1 - i); width = width - 1; }", 3, true],
		["for (let i: int64 = -5; i < width; i++) { sum = sum ^ (width - i); }", 1, false],
		["for (let i: int64 = 0; i < width; i++) { sum = sum ^ (width - i); i = i + 1; }", 1, true],
		["for (let i: int64 = 0; i < width; i++) { const back = (): void => { i = -10; }; back(); sum = sum ^ (width - i); }", 1, true],
		["for (let i: int64 = 0; i <= width; i++) { sum = sum ^ (width - i); }", 1, true],
	] as [string, int32, boolean][]) {
		const c = counting(body);
		assert c != "" && count(c, "msSubI64(") == subs && c.contains("msAddAssign(") == step, body;
	}
	const down = counting("for (let i: int64 = 0; i < width; i--) { sum = sum ^ (width - i); }");
	assert down != "" && count(down, "msSubI64(") == 1, down;
}

test "a descending counter held at or above zero proves its own step, and a counter its condition or body leaves open keeps the check" {
	const proven = emitted(`
function down64(width: int64): int64 { let sum: int64 = 0; for (let i: int64 = width; i >= 0; i -= 1) { sum = sum ^ i; } return sum; }
function down32(width: int32): int32 { let sum: int32 = 0; for (let i: int32 = width; i > 0; i--) { sum = sum ^ i; } return sum; }
function main(): void { console.log(down64(5), down32(5)); }`);
	assert proven != "" && !proven.contains("msSubAssign(") && !proven.contains("msSubI64(") && !proven.contains("msSubI32("), proven;
	for (const body of [
		"for (let i: int64 = width; i != 0; i -= 1) { sum = sum ^ i; }",
		"for (let i: int64 = width; i >= 0; i -= 1) { sum = sum ^ i; i = i - 3; }",
		"for (let i: int64 = width; i >= -width; i -= 1) { sum = sum ^ i; }",
	]) {
		const c = counting(body);
		assert c != "" && c.contains("msSubAssign("), body;
	}
}

// Integer division on the JS backend — docs/JS-NUMERIC.md.
//
// `/` is one operator over two meanings in MS: integer division when both
// operands are integer-typed, float division otherwise. Only the resolved type
// distinguishes them, so these compile real sources rather than fixtures.
//
// Runtime coverage for the values: corpus/programs/016-jsIntegerModel.ms.

import { compileToJS, compileToJSWithStd, compileToJSBare } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

test "int32 division by a literal truncates" {
	const result = compileToJS("function f(a: int32): int32 { return a / 3; }");
	assert result.ok;
	assert result.value.contains("| 0");
}

test "int32 division by a variable calls the checked division" {
	const result = compileToJS("function f(a: int32, b: int32): int32 { return a / b; }");
	assert result.ok;
	assert result.value.contains("msDivI32(");
}

test "int32 division by the literal -1 calls the checked division" {
	const result = compileToJS("function f(a: int32): int32 { return a / -1; }");
	assert result.ok;
	assert result.value.contains("msDivI32(");
}

test "uint32 division by a literal shifts unsigned" {
	const result = compileToJS("function f(a: uint32): uint32 { return a / 3; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint32 division by a variable calls the checked division" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a / b; }");
	assert result.ok;
	assert result.value.contains("msDivU32(");
}

test "uint8 division masks to a byte" {
	const result = compileToJS("function f(a: uint8, b: uint8): uint8 { return a / b; }");
	assert result.ok;
	assert result.value.contains("& 255");
}

test "int64 division by a variable calls the checked division" {
	const result = compileToJS("function f(a: int64, b: int64): int64 { return a / b; }");
	assert result.ok;
	assert result.value.contains("msDivI64(");
}

test "int32 power calls the integer power" {
	const result = compileToJS("function f(a: int32, b: int32): int32 { return a ** b; }");
	assert result.ok;
	assert result.value.contains("msPowI32");
}

test "float power stays the operator" {
	const result = compileToJS("function f(a: float64, b: float64): float64 { return a ** b; }");
	assert result.ok;
	assert !result.value.contains("msPow");
}

test "float division is left alone" {
	const result = compileToJS("function f(a: float64, b: float64): float64 { return a / b; }");
	assert result.ok;
	assert !result.value.contains("| 0");
}

// Nim wraps `%` in Math.trunc; measured, that is a no-op once both operands are
// genuinely integral, and MS deliberately emits nothing. NIM-REF CG-9 carries
// the row. This test is what makes that divergence a decision rather than drift.
test "remainder by a literal is left alone" {
	const result = compileToJS("function f(a: int32): int32 { return a % 3; }");
	assert result.ok;
	assert !result.value.contains("| 0");
}

test "remainder by a variable calls the checked remainder" {
	const result = compileToJS("function f(a: int32, b: int32): int32 { return a % b; }");
	assert result.ok;
	assert result.value.contains("msModI32(");
}

test "compound divide on an identifier calls the checked division and loses the compound form" {
	const result = compileToJS("function f(b: int32): int32 { let a: int32 = 10; a /= b; return a; }");
	assert result.ok;
	assert result.value.contains("msDivI32(");
	assert !result.value.contains("/=");
}

test "compound divide on a float is left alone" {
	const result = compileToJS("function f(b: float64): float64 { let a: float64 = 10.0; a /= b; return a; }");
	assert result.ok;
	assert result.value.contains("/=");
}

// ===== uint32 wrap =====
//
// Signed 32- and 64-bit overflow traps on C-debug rather than producing a value;
// uint32 wraps mod 2^32 and the 8/16-bit widths wrap at their own width.

test "a boolean picked as 1 or 0 is its bit, without a branch" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a < b ? 1 : 0; }");
	assert result.ok;
	assert result.value.contains("(a < b) | 0") && !result.value.contains("? 1 : 0");
}

test "a number picked as 1 or 0 keeps the branch, since its truth is not its value" {
	const result = compileToJS("function f(a: uint32): uint32 { return a ? 1 : 0; }");
	assert result.ok;
	assert result.value.contains("? 1 : 0");
}

test "a 64-bit 1 or 0 keeps the branch" {
	const result = compileToJS("function f(a: uint32, b: uint32): int64 { return a < b ? 1 : 0; }");
	assert result.ok;
	assert !result.value.contains("| 0)");
}

test "uint32 addition wraps" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a + b; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint32 subtraction wraps" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a - b; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint32 bitwise and wraps its result representation" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a & b; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint32 bitwise or wraps its result representation" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a | b; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint32 bitwise xor wraps its result representation" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a ^ b; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint32 complement wraps its result representation" {
	const result = compileToJS("function f(a: uint32): uint32 { return ~a; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint32 left shift wraps" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a << b; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

// A trailing mask cannot repair an arithmetic shift of the int32 view, so the
// operator itself is substituted. Asserting the absence of the signed form is
// the point: `(a >> b) >>> 0` would satisfy a naive ">>>" check while still
// returning 0xC0000000 for 0x80000000 >> 1.
test "uint32 right shift substitutes the unsigned operator" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a >> b; }");
	assert result.ok;
	assert result.value.contains(">>>");
	assert !result.value.contains(" >> ");
}

// The reference emits `(a * b) >>> 0` here and is measurably wrong against its
// own C backend once the product passes 2^53. NIM-REF CG-13 carries the row.
test "uint32 multiplication uses an exact 32-bit multiply" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a * b; }");
	assert result.ok;
	assert result.value.contains("Math.imul");
}

test "uint32 compound add wraps and loses the compound form" {
	const result = compileToJS("function f(b: uint32): uint32 { let a: uint32 = 1; a += b; return a; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
	assert !result.value.contains("+=");
}

test "a uint32 operand a bitwise or shift consumer reduces again carries no trim of its own" {
	const result = compileToJS("function f(x: uint32, n: uint32): uint32 { return (x << n) | (x >> (32 - n)); }");
	assert result.ok;
	assert result.value.contains("(((x << n) | (x >>> (32 - n))) >>> 0)"), result.value;
}

test "a wrapped uint32 sum inside a trimmed sum carries no trim of its own" {
	const result = compileToJS("function f(a: uint32, b: uint32, c: uint32): uint32 { return (a + b) + (c << 3); }");
	assert result.ok;
	assert result.value.contains("(((a + b) + (c << 3)) >>> 0)"), result.value;
}

test "a uint32 sum a comparison reads keeps its trim" {
	const result = compileToJS("function f(a: uint32, b: uint32, c: uint32): boolean { return a + b < c; }");
	assert result.ok;
	assert result.value.contains("(((a + b) >>> 0) < c)"), result.value;
}

test "uint32 remainder is left alone" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { return a % b; }");
	assert result.ok;
	assert !result.value.contains(">>> 0");
}

test "int32 addition is checked, not wrapped, in the default build" {
	const result = compileToJSBare("function f(a: int32, b: int32): int32 { return a + b; }");
	assert result.ok;
	assert !result.value.contains("((a + b) | 0)"), result.value;
	assert result.value.contains("msOverflowI32"), result.value;
}

test "uint8 addition wraps at a byte" {
	const result = compileToJS("function f(a: uint8, b: uint8): uint8 { return a + b; }");
	assert result.ok;
	assert result.value.contains("& 255");
}

test "int8 addition stops past its width instead of wrapping" {
	const result = compileToJSBare("function f(a: int8, b: int8): int8 { return a + b; }");
	assert result.ok;
	assert result.value.contains("msOverflowI8");
	assert !result.value.contains("<< 24");
}

test "int16 negation stops past its width instead of wrapping" {
	const result = compileToJSBare("function f(a: int16): int16 { return -a; }");
	assert result.ok;
	assert result.value.contains("msOverflowI16");
	assert !result.value.contains("<< 16");
}

test "uint8 shift masks its count to the byte width" {
	const result = compileToJS("function f(a: uint8, n: uint8): uint8 { return a << n; }");
	assert result.ok;
	assert result.value.contains("& 7");
}

test "int8 unsigned shift reads the byte unsigned" {
	const result = compileToJS("function f(a: int8, n: int8): uint8 { return a >>> n; }");
	assert result.ok;
	assert result.value.contains("& 255");
}

test "int8 widened to uint32 keeps the unsigned view" {
	const result = compileToJS("function f(a: int8): uint32 { return a as uint32; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
	assert !result.value.contains("<< 24");
}

test "a shift after a widening cast masks its count to the cast width" {
	const result = compileToJS("function f(a: uint8, n: uint32): uint32 { return (a as uint32) << n; }");
	assert result.ok;
	assert !result.value.contains("& 7");
	assert !result.value.contains("& 255");
}

test "an indexed operand widened to uint32 shifts at the cast width" {
	const result = compileToJSWithStd("function f(d: uint8[], i: int32): uint32 { return (d[i] as uint32) << 8; }");
	assert result.ok;
	assert !result.value.contains("& 7");
}

test "int16 widened to uint32 shifts right unsigned at the cast width" {
	const result = compileToJS("function f(a: int16, n: uint32): uint32 { return (a as uint32) >> n; }");
	assert result.ok;
	assert result.value.contains(">>>");
	assert !result.value.contains("<< 16");
	assert !result.value.contains("& 15");
}

test "uint8 postfix increment wraps and reads back the value before it" {
	const result = compileToJS("function f(a: uint8): uint8 { let x = a; const b = x++; return b + x; }");
	assert result.ok;
	assert result.value.contains("& 255");
	assert !result.value.contains("x++");
}

test "uint32 prefix decrement wraps" {
	const result = compileToJS("function f(a: uint32): uint32 { let x = a; --x; return x; }");
	assert result.ok;
	assert result.value.contains(">>> 0");
}

test "uint64 compound subtract wraps and loses the compound form" {
	const result = compileToJS("function f(b: uint64): uint64 { let a: uint64 = 1; a -= b; return a; }");
	assert result.ok;
	assert result.value.contains("asUintN(64");
	assert !result.value.contains("-=");
}

test "uint64 compound multiply on a field wraps" {
	const result = compileToJS("class B { v: uint64 = 0; } function f(o: B, n: uint32): void { o.v *= n; }");
	assert result.ok;
	assert result.value.contains("asUintN(64");
	assert !result.value.contains("*=");
}

test "uint64 postfix decrement wraps and reads back the value before it" {
	const result = compileToJS("function f(a: uint64): uint64 { let x = a; const b = x--; return b + x; }");
	assert result.ok;
	assert result.value.contains("asUintN(64");
	assert !result.value.contains("x--");
}

test "int64 compound add stores the checked BigInt sum" {
	const result = compileToJSBare("function f(b: int64): int64 { let a: int64 = 1; a += b; return a; }");
	assert result.ok;
	assert result.value.contains("msOverflowI64");
	assert !result.value.contains("+=");
}

test "uint8 step on a call-indexed element hoists the index and wraps" {
	const result = compileToJSWithStd("let n: int32 = 0; function at(): int32 { n += 1; return 0; } function f(a: uint8[]): void { a[at()]++; }");
	assert result.ok;
	assert result.value.contains("& 255");
}

test "int32 increment stores the checked step" {
	const result = compileToJSBare("function f(a: int32): int32 { let x = a; x++; return x; }");
	assert result.ok;
	assert result.value.contains("msOverflowI32");
	assert !result.value.contains("x++");
}

test "the counter of a for-of over an array steps without an overflow check, and a for-of over a string is the host's" {
	const array = compileToJSBare("function f(xs: int32[]): void { for (const x of xs) console.log(x); }");
	assert array.ok;
	assert !array.value.contains("msOverflowI32"), array.value;
	assert array.value.contains(" + 1)"), array.value;
	const text = compileToJSBare("function f(s: string): void { for (const c of s) console.log(c); }");
	assert text.ok;
	assert !text.value.contains("msOverflowI32"), text.value;
	assert text.value.contains("for (const c of s)"), text.value;
}

test "the step of an int32 counter below an int32 bound wraps instead of checking overflow" {
	for (const step of ["i++", "i += 1", "i = i + 1"]) {
		const result = compileToJSBare(`function f(xs: int32[]): int32 { let t: int32 = 0; for (let i: int32 = 0; i < xs.length; ${step}) { t = t ^ xs[i]; } return t; }`);
		assert result.ok, step;
		assert !result.value.contains("msOverflowI32"), result.value;
	}
}

test "the step of a counter keeps its overflow check when the body writes it or the bound is not int32" {
	const sources = [
		"function f(xs: int32[]): int32 { let t: int32 = 0; for (let i: int32 = 0; i < xs.length; i++) { t = t ^ xs[i]; if (t == 3) i = 0; } return t; }",
		"function f(xs: int32[], n: int64): int32 { let t: int32 = 0; for (let i: int32 = 0; i < n; i++) { t = t ^ i; } return t; }",
		"function f(xs: int32[]): int32 { let t: int32 = 0; for (let i: int32 = 0; i <= xs.length; i++) { t = t ^ i; } return t; }",
	];
	for (const src of sources) {
		const result = compileToJSBare(src);
		assert result.ok, src;
		assert result.value.contains("msOverflowI32"), src;
	}
}

test "a char step stores the checked step, prefix and postfix" {
	for (const step of ["c++", "++c", "c--", "--c"]) {
		const result = compileToJSBare(`function f(c: char): char { ${step}; return c; }`);
		assert result.ok, step;
		assert result.value.contains("msOverflowChar"), step;
	}
}

test "int32 step on a call-indexed element hoists the index and stops on overflow" {
	const result = compileToJSBare("let n: int32 = 0; function at(): int32 { n += 1; return 0; } function f(a: int32[]): void { a[at()]++; a[at()] *= 2; }");
	assert result.ok;
	assert result.value.contains("msOverflowI32");
}

// ===== bitwise compound assignment =====

test "an int32 or number unsigned right shift is the uint32 JS computes" {
	const binary = compileToJS("function f(a: int32, b: int32): uint32 { return a >>> b; }");
	assert binary.ok;
	assert binary.value.contains("a >>> b");
	assert !binary.value.contains("(a >>> b) | 0");
	const stored = compileToJS("function f(a: number, b: int32): number { a >>>= b; return a; }");
	assert stored.ok;
	assert stored.value.contains("a >>>= b");
}

test "uint32 compound or wraps and loses the compound form" {
	const result = compileToJS("function f(b: uint32): uint32 { let a: uint32 = 1; a |= b; return a; }");
	assert result.ok;
	assert result.value.contains("(a | b) >>> 0");
	assert !result.value.contains("|=");
}

test "uint32 compound right shift substitutes the unsigned operator" {
	const result = compileToJS("function f(b: uint32): uint32 { let a: uint32 = 1; a >>= b; return a; }");
	assert result.ok;
	assert result.value.contains("a >>>= b");
}

test "uint8 compound left shift masks its count and wraps at a byte" {
	const result = compileToJS("function f(b: uint8): uint8 { let a: uint8 = 1; a <<= b; return a; }");
	assert result.ok;
	assert result.value.contains("(a << (b & 7)) & 255");
	assert !result.value.contains("<<=");
}

test "int32 compound or and left shift are left alone" {
	const result = compileToJS("function f(b: int32): int32 { let a: int32 = 1; a |= b; a <<= b; return a; }");
	assert result.ok;
	assert result.value.contains("a |= b");
	assert result.value.contains("a <<= b");
}

test "uint64 compound left shift masks its count and wraps at 64 bits" {
	const result = compileToJS("function f(b: uint64): uint64 { let a: uint64 = 1; a <<= b; return a; }");
	assert result.ok;
	assert result.value.contains("BigInt.asUintN(64, (a << (b & 63n)))");
}

// ===== --danger: signed overflow wraps as C does =====
//
// The default build keeps every msOverflow* check; --danger drops them for the
// wrap C prints (`| 0`, Math.imul, BigInt.asIntN).

test "default build checks int32 and int64 add and mul" {
	for (const src of ["function f(a: int32, b: int32): int32 { return a + b; }", "function f(a: int32, b: int32): int32 { return a * b; }"]) {
		const r = compileToJSBare(src);
		assert r.ok, src;
		assert r.value.contains("msOverflowI32"), src;
	}
	for (const src of ["function f(a: int64, b: int64): int64 { return a + b; }", "function f(a: int64, b: int64): int64 { return a * b; }"]) {
		const r = compileToJSBare(src);
		assert r.ok, src;
		assert r.value.contains("msOverflowI64"), src;
	}
}

test "danger int32 add wraps with | 0 and keeps no check" {
	const r = compileToJSBare("function f(a: int32, b: int32): int32 { return a + b; }", hostTargetInfo(), true);
	assert r.ok;
	assert !r.value.contains("msOverflow");
	assert r.value.contains("| 0");
}

test "danger int32 mul is an exact 32-bit multiply" {
	const r = compileToJSBare("function f(a: int32, b: int32): int32 { return a * b; }", hostTargetInfo(), true);
	assert r.ok;
	assert !r.value.contains("msOverflow");
	assert r.value.contains("Math.imul");
}

test "danger int64 add and mul wrap at 64 bits" {
	for (const src of ["function f(a: int64, b: int64): int64 { return a + b; }", "function f(a: int64, b: int64): int64 { return a * b; }"]) {
		const r = compileToJSBare(src, hostTargetInfo(), true);
		assert r.ok, src;
		assert !r.value.contains("msOverflow"), src;
		assert r.value.contains("BigInt.asIntN(64"), src;
	}
}

test "danger int32 step, compound assignment and negation wrap" {
	for (const src of ["function f(a: int32): int32 { let x = a; x++; return x; }", "function f(b: int32): int32 { let a: int32 = 1; a += b; return a; }", "function f(a: int32): int32 { return -a; }"]) {
		const r = compileToJSBare(src, hostTargetInfo(), true);
		assert r.ok, src;
		assert !r.value.contains("msOverflow"), src;
		assert r.value.contains("| 0"), src;
	}
}

test "danger int32 power calls the wrapping power" {
	const r = compileToJSBare("function f(a: int32, b: int32): int32 { return a ** b; }", hostTargetInfo(), true);
	assert r.ok;
	assert r.value.contains("msPowWrapI32");
}

test "danger keeps the division-by-zero check" {
	const r = compileToJSBare("function f(a: int32, b: int32): int32 { return a / b; }", hostTargetInfo(), true);
	assert r.ok;
	assert r.value.contains("msDivI32(");
}

// E2E C: `@noInit let x: T;` leaves a local's storage unwritten, so no zero store is emitted for it, and a local
// that owns memory is refused because it could be released before its first store.

import { compileToC } from "../helpers";

function refusal(source: string): string {
	const c = compileToC(source);
	return c.ok ? "" : c.error;
}

function emit(source: string): string {
	const c = compileToC(source);
	return c.ok ? c.value : "compile failed: " + c.error;
}

function useBody(c: string): string {
	const from = c.indexOf("(int32_t n_p0) {");
	return from < 0 ? c : c.slice(from, c.indexOf("\n}\n", from));
}

const SHAPES = "struct Q { a: int64; b: int64; }\n@noinline function use(n: int32): int64 {\n";
const TAIL = "for (let i = 0; i < n; i += 1) buf[i] = 1;\nreturn buf[3] + q.a + k;\n}\nconsole.log(use(4));\n";

test "C: a local let with no initializer is zero-filled" {
	const c = useBody(emit(SHAPES + "let buf: uint8[128] = [];\nlet q: Q;\nlet k: int64;\nq = { a: 1, b: 2 };\nk = 4;\n" + TAIL));
	assert c.contains("(msSizedArray_uint8_t_128){0}"), c;
	assert c.contains("q_1_ = (Q__"), c;
	assert c.contains("k_1_ = 0;"), c;
}

test "C: a @noInit local is declared with no zero store" {
	const c = useBody(emit(SHAPES + "@noInit let buf: uint8[128];\n@noInit let q: Q;\n@noInit let k: int64;\nq.a = 1;\nk = 4;\n" + TAIL));
	assert c.contains("msSizedArray_uint8_t_128 buf_1_;"), c;
	assert c.contains(" q_1_;"), c;
	assert c.contains(" k_1_;"), c;
	assert !c.contains("){0}"), c;
	assert !c.contains("k_1_ = 0;"), c;
	assert !c.contains("memset"), c;
}

test "C: @noInit refuses a local that owns memory" {
	const e = refusal("function use(): int32 {\n@noInit let s: string;\ns = \"a\";\nreturn s.length;\n}\nconsole.log(use());\n");
	assert e.contains("@noInit and cannot hold"), e;
}

test "C: @noInit refuses an initializer and a module-level let" {
	assert refusal("function use(): int32 {\n@noInit let k: int32 = 1;\nreturn k;\n}\nconsole.log(use());\n").contains("no initializer");
	assert refusal("@noInit let k: int32;\nconsole.log(k);\n").contains("applies to a local let");
}

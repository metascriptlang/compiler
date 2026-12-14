import { assertFmtContains, assertFmtPreservesAst } from "../roundtrip";

test "fmt: an object literal method shorthand prints as written" {
	const src = "const o = {\n\tf(n: int32): int32 {\n\t\treturn n;\n\t},\n\tasync g(): Promise<int32> {\n\t\treturn 1;\n\t},\n\th() {\n\t\treturn 2;\n\t},\n};";
	assert assertFmtPreservesAst(src);
	assert assertFmtContains(src, "f(n: int32): int32 {");
	assert assertFmtContains(src, "async g(): Promise<int32> {");
	assert assertFmtContains(src, "h() {");
}

test "fmt: a function expression property stays a property beside a method shorthand" {
	const src = "const o = {\n\tf: function (): int32 {\n\t\treturn 1;\n\t},\n\tg(): int32 {\n\t\treturn 2;\n\t},\n};";
	assert assertFmtContains(src, "f: function (): int32 {");
	assert assertFmtContains(src, "g(): int32 {");
}

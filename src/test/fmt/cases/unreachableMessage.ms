// `unreachable("message")` keeps its message; every UnreachableStmt printed as `unreachable;` before.

import { assertFmtContains, assertFmtIdempotent, assertFmtLossless } from "../roundtrip";

test "fmt: unreachable keeps its message as written" {
	assert assertFmtContains("function g(): void {\n\tunreachable(\"bad\");\n}", "unreachable(\"bad\");");
	assert assertFmtLossless("function g(): void {\n\tunreachable( 'with \\\"quote\\\"' );\n}");
	assert assertFmtIdempotent("function g(): void {\n\tunreachable( 'with \\\"quote\\\"' );\n}");
	assert assertFmtLossless("function g(f: () => boolean): void {\n\tif (!f()) unreachable(\"bad\");\n\t{\n\t\tunreachable(\"inner\");\n\t}\n}");
}

test "fmt: an empty message is kept and a bare unreachable stays bare" {
	assert assertFmtContains("function g(): void {\n\tunreachable(\"\");\n}", "unreachable(\"\");");
	assert assertFmtContains("function g(): void {\n\tunreachable;\n}", "unreachable;");
}

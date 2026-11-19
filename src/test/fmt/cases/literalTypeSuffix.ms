// A string or number literal type followed by `[]` or `?`: the parser kept only the literal leaf and stretched its span
// over the suffix, so the printer read `"vertex"[]` as one string token and threw.

import { assertFmtContains, assertFmtLossless } from "../roundtrip";

test "fmt: a string literal type keeps its array suffix" {
	assert assertFmtContains("const only: \"vertex\"[] = [\"vertex\"];", "const only: \"vertex\"[] = [\"vertex\"];");
	assert assertFmtContains("const grid: \"a\"[][] = [];", "const grid: \"a\"[][] = [];");
}

test "fmt: a number literal type keeps its array suffix" {
	assert assertFmtLossless("const ones: 1[] = [1];\nconst minus: -1[] = [-1];\nconst wrapped: (\"a\")[] = [\"a\"];");
}

test "fmt: a string literal type keeps its optional marker" {
	assert assertFmtContains("const maybe: \"a\"? = null;", "const maybe: \"a\"? = null;");
}

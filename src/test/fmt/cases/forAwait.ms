// A `for await` loop is printed as written.
//
// Symptom: the loop's await was dropped from the printed text, so formatting turned `for await (const x of y)` into a plain for-of.

import { assertFmtLossless, assertFmtPreservesAst } from "../roundtrip";

test "fmt: for await keeps the await" {
	assert assertFmtLossless("async function f(xs: Promise<int32>[]): Promise<void> {\n\tfor await (const x of xs) {\n\t\tconsole.log(x);\n\t}\n}\n");
}

test "fmt: a labelled for await keeps the label and the await" {
	assert assertFmtLossless("async function f(xs: Promise<int32>[]): Promise<void> {\n\tout: for await (const x of xs) {\n\t\tif (x > 1) break out;\n\t}\n}\n");
}

test "fmt: a for await over a pattern keeps the await" {
	assert assertFmtLossless("async function f(xs: Promise<int32[]>[]): Promise<void> {\n\tfor await (const [a, b] of xs) {\n\t\tconsole.log(a + b);\n\t}\n}\n");
}

test "fmt: a plain for-of stays without await" {
	assert assertFmtLossless("function f(xs: int32[]): void {\n\tfor (const x of xs) {\n\t\tconsole.log(x);\n\t}\n}\n");
}

test "fmt: a for await with a comment in its header keeps the await" {
	assert assertFmtLossless("async function f(xs: Promise<int32>[]): Promise<void> {\n\tfor await (const x of xs /* each */) {\n\t\tconsole.log(x);\n\t}\n}\n");
}

test "fmt: for await keeps its AST" {
	assert assertFmtPreservesAst("async function f(xs: Promise<int32>[]): Promise<void> { for await (const x of xs) { console.log(x); } }\n");
}

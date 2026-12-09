// Checker — an array pattern over an iterator types each binding from the yield type

import { strictErrorCount, hasError } from "./helpers";

const GEN = "function* gen() { yield 7; yield 8; }\n";

test "a declaration pattern over a generator binds the yield type and a rest binds an array of it" {
	assert strictErrorCount(GEN + "const [a, b, ...rest] = gen();\nconst x: int32 = a;\nconst y: int32 = b;") == 0;
	assert strictErrorCount(GEN + "const [...all] = gen();\nconst n: int32 = all.length;") == 0;
	assert strictErrorCount(GEN + "const [a] = gen();\nconst wrong: string = a;") > 0;
}

test "a default over an iterator element takes the yield type" {
	assert strictErrorCount(GEN + "const [a, b = 5] = gen();\nconst x: int32 = b;") == 0;
}

test "a pattern over a Set reaches the same iterator a for-of gets" {
	assert strictErrorCount("function f(s: Set<int32>): int32 {\n\tconst [a, b] = s;\n\treturn a + b;\n}") == 0;
}

test "an assignment pattern from an iterator checks each target against the yield type" {
	assert strictErrorCount(GEN + "let a = 0;\nlet b = 0;\n[a, b] = gen();") == 0;
	assert hasError(GEN + "let a = \"\";\nlet b = 0;\n[a, b] = gen();", "Type 'int32' is not assignable to type 'string'");
}

test "an assignment pattern from an iterator takes a nested array pattern and checks its targets against the element" {
	const ROWS = "function* rows(): Iterator<int32[]> { yield [1]; yield [2, 3]; }\n";
	assert strictErrorCount(ROWS + "let a: int32[] = [];\nlet b = 0;\nlet c = 0;\n[a, [b, c]] = rows();") == 0;
	assert hasError(ROWS + "let a: int32[] = [];\nlet b = \"\";\n[a, [b]] = rows();", "Type 'int32' is not assignable to type 'string'");
	assert hasError(ROWS + "let a: int32[] = [];\nlet b = 0;\n[a, { b }] = rows();", "an object pattern nested in a destructuring assignment from an iterator is not supported");
}

test "a string is not taken apart by position" {
	assert hasError("const [a, b] = \"xy\";", "an array pattern cannot take a string apart by position");
}

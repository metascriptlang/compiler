// Checker — a generator typed Generator<T, void, N> yields its resume's value as N, takes next(value) of N, and is no for-of source; a plain generator's yield value is null

import { hasError, strictErrorCount } from "./helpers";

const SENDING = "function* g(): Generator<int32, void, int32> { const x: int32 = yield 1; }\n";

test "a yield in a generator typed with a TNext reads as that TNext and next takes it" {
	assert strictErrorCount(SENDING + "const it = g();\nit.next(5);\n") == 0;
	assert strictErrorCount("function* g(): Generator<string, void, string> { const a: string = yield \"p\"; yield a; }") == 0;
	assert strictErrorCount("function* g(): Generator<int32, void, int32 | null> { const a: int32 | null = yield 1; }\nconst it = g();\nit.next(null);\n") == 0;
}

test "the yield's value is refused where it is not the TNext" {
	assert hasError("function* g(): Generator<int32, void, int32> { const x: string = yield 1; }", "Type 'int32' is not assignable to type 'string'");
	assert hasError("function* g(): Generator<string, void, string> { const x: int32 = yield \"p\"; }", "Type 'string' is not assignable to type 'int32'");
}

test "next of a sending generator needs a value of its TNext" {
	assert hasError(SENDING + "const it = g();\nit.next();\n", "Too few arguments");
	assert hasError(SENDING + "const it = g();\nit.next(\"s\");\n", "Argument type mismatch in 'next' arg 0: got string, expected int32");
}

test "a sending generator is not a for-of source, because for-of sends nothing" {
	assert hasError(SENDING + "for (const v of g()) console.log(v);\n", "Property 'toItems' does not exist on type 'SendingIterator<int32, int32>'");
}

test "a TNext of null, void or none is a plain iterator whose yield value is null" {
	assert strictErrorCount("function* g(): Generator<int32, void, null> { const x = yield 1; }\nfor (const v of g()) console.log(v);\n") == 0;
	assert strictErrorCount("function* g(): Generator<int32, void, void> { const x = yield 1; }\nfor (const v of g()) console.log(v);\n") == 0;
	assert strictErrorCount("function* g(): Generator<int32> { const x = yield 1; }\nfor (const v of g()) console.log(v);\n") == 0;
	assert hasError("function* g(): Iterator<int32> { const x = yield 1; const n: int32 = x; }", "Type 'null' is not assignable to type 'int32'");
}

test "yield* hands the outer next's value to a delegate, so the two TNext must agree, and the delegate's value is not readable" {
	const inner = "function* inner(): Generator<int32, void, int32> { const x: int32 = yield 1; }\n";
	assert strictErrorCount(inner + "function* outer(): Generator<int32, void, int32> { yield* inner(); }") == 0;
	assert hasError(inner + "function* outer(): Generator<int32, void, string> { yield* inner(); }", "'yield*' hands each value the outer next() sends to a delegate that takes 'int32'");
	assert hasError(inner + "function* outer(): Iterator<int32> { yield* inner(); }", "'yield*' hands each value the outer next() sends to a delegate that takes 'int32'");
	assert hasError(inner + "function* outer(): Generator<int32, void, int32> { const r = yield* inner(); }", "the value of 'yield*' cannot be read");
}

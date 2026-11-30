// Checker — a yield* delegate's element type is checked against the generator's declared element type, as a plain yield is

import { strictErrorCount, hasError } from "./helpers";

const NOT_STRING = "Type 'int32' is not assignable to type 'string'";

test "a yield* delegate whose elements do not fit the declared element type is refused" {
	assert hasError("function* f(): Iterator<string> { yield* [1, 2]; }", NOT_STRING);
	assert hasError("function* g(): Iterator<int32> { yield 1; }\nfunction* f(): Iterator<string> { yield* g(); }", NOT_STRING);
	assert hasError("function* f(): Iterator<int32> { yield* \"ab\"; }", "is not assignable to type 'int32'");
}

test "a yield* delegate whose elements fit the declared element type is accepted" {
	assert strictErrorCount("function* f(): Iterator<int32> { yield* [1, 2]; }") == 0;
	assert strictErrorCount("function* g(): Iterator<string> { yield \"a\"; }\nfunction* f(): Iterator<string> { yield* g(); yield* [\"b\"]; }") == 0;
	assert strictErrorCount("function* f(): Iterator<string> { yield* \"ab\"; }") == 0;
}

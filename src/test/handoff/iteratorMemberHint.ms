// Checker — a member an iterator lacks but the array of its yield type has says to collect first

import { hasError } from "./helpers";

const HINT = "collect it first with .toArray()";
const GEN = "function* gen() { yield \"a\"; yield \"b\"; }\nconst it = gen();\n";
const ROWS = "function* rows(): Iterator<int32[]> { yield [1]; }\nconst it = rows();\n";

test "a method the array has is refused on an iterator with the collect hint" {
	assert hasError(GEN + "console.log(it.join(\",\"));", "Property 'join' does not exist on type 'Iterator<string>'");
	assert hasError(GEN + "console.log(it.join(\",\"));", HINT);
	assert hasError(ROWS + "console.log(it.indexOf([1]));", HINT);
}

test "a property read the array has is refused on an iterator with the collect hint" {
	assert hasError(GEN + "console.log(it.length);", HINT);
}

test "an index into an iterator is refused with the collect hint" {
	assert hasError(GEN + "console.log(it[0]);", "has no '[]' operator; " + HINT);
}

test "a member the array lacks gets no hint" {
	assert hasError(GEN + "console.log(it.nope);", "Property 'nope' does not exist on type 'Iterator<string>'");
	assert !hasError(GEN + "console.log(it.nope);", HINT);
}

// Route 15k: Checker - a type parameter default refers only to parameters before it, and no required parameter follows an optional one

import { strictErrorCount, hasError } from "./helpers";

test "a default naming a later parameter is rejected" {
	assert hasError("type Bad<T = U, U = string> = { a: T; b: U };", "Type parameter defaults can only reference previously declared type parameters");
	assert hasError("function bad<T = U, U = string>(a: T): void {}", "Type parameter defaults can only reference previously declared type parameters");
}

test "a default naming its own parameter is rejected" {
	assert hasError("interface Bad<T = T> { value: T; }", "Type parameter defaults can only reference previously declared type parameters");
}

test "a required parameter after an optional one is rejected" {
	assert hasError("type Bad<T = int32, U> = { a: T; b: U };", "Required type parameters may not follow optional type parameters");
	assert hasError("function bad<T = int32, U>(u: U): void {}", "Required type parameters may not follow optional type parameters");
}

test "a default that breaks its constraint is rejected" {
	assert hasError("interface Bad<T extends number = string> { value: T; }", "Type parameter default does not satisfy its constraint");
}

test "type arguments outside the fewest and the most are rejected" {
	const decl = "type Pair<T, E = string> = { a: T; b: E };\n";
	assert hasError(decl + "const p: Pair = { a: 1, b: \"x\" };", "generic type 'Pair' requires between 1 and 2 type argument(s)");
	assert hasError(decl + "const p: Pair<int32, string, int32> = { a: 1, b: \"x\" };", "generic type 'Pair' requires between 1 and 2 type argument(s)");
	const fn = "function emptyOf<T, U = T[]>(first: T): U[] { return []; }\n";
	assert hasError(fn + "emptyOf<int32, string, int32>(1);", "Wrong number of type arguments to 'emptyOf': expected 1 to 2, got 3");
}

test "a default taking an earlier parameter is legal" {
	assert strictErrorCount("type Chain<T, U = T[]> = { head: T; rest: U };\nconst c: Chain<int32> = { head: 1, rest: [2] };") == 0;
	assert strictErrorCount("function emptyOf<T, U = T[]>(first: T): U[] { return []; }\nconst e = emptyOf<int32>(1);") == 0;
}

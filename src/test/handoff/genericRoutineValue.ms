// Checker — a generic function or static method used as a value has no concrete type until a
// function-typed slot instantiates it; bound to a name without one it is refused, never emitted
// with its type parameters open. The instantiated value's run-time result is pinned by corpus
// genericFunctionValue.

import { strictErrorCount, hasError } from "./helpers";

const DECLS = "function show<T>(value: T): string { return `${value}`; }\nclass K { static show<T>(value: T): string { return `${value}`; } }\n";

test "a generic function or static method with a function-typed slot is accepted" {
	assert strictErrorCount(DECLS + "const a: (value: int32) => string = show;\nconst b: (value: int32) => string = K.show;\nconst c: (value: int32[]) => string = JSON.stringify;") == 0;
}

test "a generic function bound to a name without a function type is refused" {
	assert hasError(DECLS + "const f = show;", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give 'f' a function type with them written out (its signature is '(value: T) => string')");
}

test "a generic static method bound to a name without a function type is refused" {
	assert hasError(DECLS + "const f = K.show;", "'K.show' is generic, so as a value it has no concrete type");
	assert hasError("const f = JSON.stringify;\nconsole.log(f([1]));", "'JSON.stringify' is generic, so as a value it has no concrete type");
}

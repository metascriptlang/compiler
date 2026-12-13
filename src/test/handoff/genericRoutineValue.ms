// Checker — a generic function or static method used as a value has no concrete type until a
// function-typed slot instantiates it; in a slot without one (a name, an array element, a field,
// a return, an argument taking any value) it is refused, never emitted with its type parameters
// open. An overloaded static extension used as a value takes the overload its slot selects. The
// instantiated value's run-time result is pinned by corpus genericFunctionValue.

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

test "a generic function in an array or object literal with a function-typed slot is accepted" {
	assert strictErrorCount(DECLS + "const a: ((value: int32) => string)[] = [show];\nconst o: { f: (value: int32) => string } = { f: show };\nconst c = 1 > 0;\nconst t: (value: int32) => string = c ? show : K.show;") == 0;
}

test "a generic function in an array literal without an element type is refused" {
	assert hasError(DECLS + "const fs = [show];", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give the array's elements a function type");
}

test "a generic function in an object literal without a field type is refused" {
	assert hasError(DECLS + "const o = { f: show };", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give field 'f' a function type");
}

test "a generic function in a conditional bound to a name without a function type is refused" {
	assert hasError(DECLS + "const c = 1 > 0;\nconst t = c ? show : K.show;", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give 't' a function type");
}

test "an overloaded static extension used as a value picks the overload its slot selects" {
	assert strictErrorCount("const g: (a: int32, b: int32) => int32 = Math.max;\nconst h: (...values: float64[]) => float64 = Math.max;") == 0;
}

test "an overloaded static extension used as a value without a fitting function type is refused" {
	assert hasError("const g = Math.max;", "'Math.max' is overloaded, so using it as a value needs a function type to pick one");
	assert hasError("const g: (s: string) => boolean = Math.max;", "no overload of 'Math.max' fits '(s: string) => boolean'");
}

test "a generic function initializing a class field without a type is refused" {
	assert hasError(DECLS + "class C { f = show; }", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give field 'f' a function type");
	assert strictErrorCount(DECLS + "class C { f: (value: int32) => string = show; }") == 0;
}

test "a generic function returned from a function or arrow without a return type is refused" {
	assert hasError(DECLS + "function p() { return show; }", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give the return type of 'p' a function type");
	assert hasError(DECLS + "const k = () => show;", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give the arrow's return type a function type");
	assert strictErrorCount(DECLS + "function p(): (value: int32) => string { return show; }\nconst k: () => (value: int32) => string = () => show;") == 0;
}

test "a generic function passed to an unknown parameter is refused" {
	assert hasError(DECLS + "function keep(v: unknown): void {}\nkeep(show);", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give the argument a function type");
}

test "a generic function as the default of an untyped parameter is refused" {
	assert hasError(DECLS + "function q(g = show): string { return g(1); }", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give parameter 'g' a function type");
	assert strictErrorCount(DECLS + "function q(g: (value: int32) => string = show): string { return g(1); }") == 0;
}

test "a generic function logged to the console is refused" {
	assert hasError(DECLS + "console.log(show);", "'show' is generic, so as a value it has no concrete type until its type parameters are known: give the argument a function type");
}

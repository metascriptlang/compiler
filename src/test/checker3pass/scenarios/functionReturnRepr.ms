import { checkOnly } from "../helpers";

const SRC_NULLABLE_SLOT = `
function take(f: () => number | null): void { }
function g(): number { return 42; }
take(g);
`;

const SRC_VOID_SLOT = `
function run(f: () => void): void { f(); }
function k(): number { return 1; }
run(k);
`;

const SRC_TWO_ARGS = `
function each(n: int32, f: (i: int32) => void): void { f(n); }
function twice(i: int32): int32 { return i * 2; }
each(3, twice);
`;

const SRC_ASSIGNED = `
function g(): number { return 42; }
const h: () => number | null = g;
`;

const SRC_LAMBDA_UNION = `
function f(g: () => Promise<number> | number): string { return "f"; }
const s = f((): number => 2);
`;

const SRC_EXPLICIT_TYPE_ARG = `
function memo<T>(compute: (prev: T | null) => Promise<T> | T): string { return "memo"; }
function two(prev: number | null): number { return 2; }
const s = memo<number>(two);
`;

const SRC_NULL_LAMBDA = `
function take(f: () => number | null): void { }
take((): null => null);
`;

const SRC_NULL_NAMED = `
function take(f: () => string | null): void { }
function nothing(): null { return null; }
take(nothing);
`;

const SRC_NULL_ASSIGNED = `
class Holder { cb: (() => number | null) | null = null; }
function nothing(): null { return null; }
const h = new Holder();
h.cb = nothing;
const q: () => number | null = (): null => null;
`;

const SRC_NULL_PARAM_NARROW = `
function take(f: (x: number | null) => void): void { }
function wants(x: null): void { }
take(wants);
`;

const SRC_NULL_PARAM_WIDE = `
function take(f: (x: null) => void): void { }
function wants(x: number | null): void { }
take(wants);
`;

const SRC_NULL_ACCEPTED = `
function take(f: () => number | null): void { }
function takeParam(f: (x: number | null) => void): void { }
function none(): number | null { return null; }
function wants(x: number | null): void { }
take(none);
take((): number | null => null);
take(() => null);
takeParam(wants);
takeParam((x: number | null): void => { });
`;

const SRC_WRAPPED = `
function take(f: () => number | null): void { }
function run(f: () => void): void { f(); }
function g(): number { return 42; }
take(() => g());
run(() => g());
function widened(): number | null { return 42; }
take(widened);
take((): number | null => 2);
take(() => 2);
`;

const SRC_CSTRING_RESULT = `
extern function niX(name: cstring, arg: cstring): cstring from "niX";
type Cmd = (name: string, arg: string) => string;
function owned(native: Cmd): Cmd { return native; }
const c: Cmd = owned(niX);
const d: Cmd = (name: string, arg: string): cstring => niX(name, arg);
`;

const SRC_UNION_GENERIC_CALL = `
type Cleanup = () => void;
interface Bundle<T> { effect: (v: T, p: T | null) => Cleanup | null; }
function run<T>(x: T, effect: ((v: T, p: T | null) => Cleanup | null) | Bundle<T>): void { }
run<int32>(7, (v: int32): null => null);
`;

const SRC_UNION_STORED = `
type Cleanup = () => void;
interface Bundle { n: int32; }
function nothing(v: int32): null { return null; }
const e: ((v: int32) => Cleanup | null) | Bundle = nothing;
`;

const SRC_UNION_ACCEPTED = `
type Cleanup = () => void;
interface Bundle<T> { effect: (v: T, p: T | null) => Cleanup | null; }
function run<T>(x: T, effect: ((v: T, p: T | null) => Cleanup | null) | Bundle<T>): void { }
function named(v: int32): Cleanup | null { return null; }
run<int32>(7, (v: int32): Cleanup | null => null);
run(7 as int32, (v: int32, p: int32 | null): Cleanup | null => null);
run<int32>(7, (v: int32) => null);
run<int32>(7, named);
const e: ((v: int32) => Cleanup | null) | Bundle<int32> = named;
`;

function errorsOf(source: string): string {
	return checkOnly(source).errors.join("\n");
}

test "a function into a nullable-return slot names both returns and the lambda" {
	const text = errorsOf(SRC_NULLABLE_SLOT);
	assert text.contains("a function returning 'number' cannot fill a slot returning 'number | null': the result would need a conversion. Pass a lambda (() => g()) or declare g's return type as the union"), "take(g) must explain the wrap: " + text;
}

test "a function into a void-return slot names both returns and the lambda" {
	const text = errorsOf(SRC_VOID_SLOT);
	assert text.contains("a function returning 'number' cannot fill a slot returning 'void': its result would have to be dropped. Pass a lambda (() => k())"), "run(k) must explain the wrap: " + text;
}

test "a function with a parameter among several arguments gets a lambda with that parameter" {
	const text = errorsOf(SRC_TWO_ARGS);
	assert text.contains("a function returning 'int32' cannot fill a slot returning 'void': its result would have to be dropped. Pass a lambda ((a0) => twice(a0))"), "each(3, twice) must explain the wrap: " + text;
}

test "a function assigned to a nullable-return slot names both returns" {
	const text = errorsOf(SRC_ASSIGNED);
	assert text.contains("a function returning 'number' cannot fill a slot returning 'number | null': the result would need a conversion. Pass a lambda (() => g()) or declare g's return type as the union"), "the assignment must explain the wrap: " + text;
}

test "a lambda with a written member return type is told to drop or widen it" {
	const text = errorsOf(SRC_LAMBDA_UNION);
	assert text.contains("a function returning 'number' cannot fill a slot returning 'Promise<number> | number': the result would need a conversion. Leave out the lambda's return type, or declare it as the union"), "the lambda must get both fixes: " + text;
}

test "a function passed under an explicit type argument gets both fixes" {
	const text = errorsOf(SRC_EXPLICIT_TYPE_ARG);
	assert text.contains("a function returning 'number' cannot fill a slot returning 'Promise<number> | number': the result would need a conversion. Pass a lambda ((a0) => two(a0)) or declare two's return type as the union"), "memo<number>(two) must get both fixes: " + text;
}

test "the wrapping lambda and a return type declared as the union check" {
	const result = checkOnly(SRC_WRAPPED);
	assert result.errors.length == 0, "the lambdas must check: " + result.errors.join("\n");
}

test "a function returning cstring into a string-returning slot names the copying lambda" {
	const text = errorsOf(SRC_CSTRING_RESULT);
	assert text.contains("a function returning 'cstring' cannot fill a slot returning 'string': the C buffer has to be copied where the call returns. Pass a lambda ((a0, a1) => niX(a0, a1) as string)"), "owned(niX) must name the copying lambda: " + text;
}

test "a lambda returning cstring into a string-returning slot is told to write as string" {
	const text = errorsOf(SRC_CSTRING_RESULT);
	assert text.contains("the C buffer has to be copied where the call returns. Write 'as string' on the lambda's result"), "the cstring lambda must be told to copy: " + text;
}

test "a null-returning lambda in a value nullable-return slot is refused with both fixes" {
	const text = errorsOf(SRC_NULL_LAMBDA);
	assert text.contains("a function returning 'null' cannot fill a slot returning 'number | null': the result would need a conversion. Leave out the lambda's return type, or declare it as the union"), "the lambda must get both fixes: " + text;
}

test "a null-returning function in a value nullable-return slot names the lambda" {
	const text = errorsOf(SRC_NULL_NAMED);
	assert text.contains("a function returning 'null' cannot fill a slot returning 'string | null': the result would need a conversion. Pass a lambda (() => nothing()) or declare nothing's return type as the union"), "take(nothing) must explain the wrap: " + text;
}

test "a null-returning function stored in a field or a variable is refused" {
	const text = errorsOf(SRC_NULL_ASSIGNED);
	assert text.contains("cannot fill a slot returning 'number | null'"), "the stores must be refused: " + text;
	assert text.split("is not assignable to type").length >= 3, "both the field and the variable must be refused: " + text;
}

test "a null parameter and a nullable parameter are different slots in either direction" {
	assert errorsOf(SRC_NULL_PARAM_NARROW).length > 0, "(x: null) must not fill (x: number | null)";
	assert errorsOf(SRC_NULL_PARAM_WIDE).length > 0, "(x: number | null) must not fill (x: null)";
}

test "a nullable-return and nullable-parameter function fills the same slot" {
	const result = checkOnly(SRC_NULL_ACCEPTED);
	assert result.errors.length == 0, "the same-representation functions must check: " + result.errors.join("\n");
}

test "a null-returning lambda passed through a generic union of a function and an object is refused" {
	const text = errorsOf(SRC_UNION_GENERIC_CALL);
	assert text.contains("a function returning 'null' cannot fill a slot returning 'function | null'"), "run<int32>(7, (v): null => null) must be refused with the wrap: " + text;
}

test "a null-returning function stored in a union of a function and an object is refused" {
	const text = errorsOf(SRC_UNION_STORED);
	assert text.contains("a function returning 'null' cannot fill a slot returning 'function | null': the result would need a conversion. Pass a lambda ((a0) => nothing(a0))"), "the store must be refused with the wrap: " + text;
}

test "a function whose return is the slot's union fills a union of a function and an object" {
	const result = checkOnly(SRC_UNION_ACCEPTED);
	assert result.errors.length == 0, "the same-representation functions must check: " + result.errors.join("\n");
}

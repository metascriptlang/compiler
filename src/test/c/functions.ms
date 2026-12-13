// E2E: Functions → C output
// Functions are called from top-level so DCE keeps them.

import { compileToC } from "../helpers";


test "E2E C: function with call" {
	const src = "function add(a: number, b: number): number { return a + b; }\nconst r = add(1, 2);";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("double");
	assert c.value.contains("add__");
	assert c.value.contains("return");
}

test "E2E C: console.warn and console.error call their stderr writers" {
	const c = compileToC("console.warn(\"w\", 1);\nconsole.error(\"e\");\nconsole.log(\"l\");");
	assert c.ok;
	assert c.value.contains("msWarnln(");
	assert c.value.contains("msEprintln(");
	assert c.value.contains("msPrintln(");
}

test "E2E C: recursive function" {
	const src = "function fib(n: number): number {\n  if (n <= 1) { return n; }\n  return fib(n - 1) + fib(n - 2);\n}\nconst r = fib(10);";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("double");
	assert c.value.contains("fib__");
}

test "E2E C: void function" {
	const src = "function noop(): void { }\nnoop();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("void noop__");
}

test "E2E C: a function named main is module-qualified like any other" {
	const c = compileToC("function main(): void { }\nmain();");
	assert c.ok;
	assert c.value.contains("void main__");
	assert !c.value.contains("void main_(");
}

test "E2E C: function returns expression" {
	const src = "function square(x: number): number { return x * x; }\nconst r = square(5);";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("square__");
	assert c.value.contains("x_p0 * x_p0");
}

test "E2E C: string param function" {
	const src = "function greet(name: string): string { return \"hi\"; }\nconst r = greet(\"world\");";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("msString");
}

test "E2E C: array param passed by pointer" {
	const src = "function count(arr: string[]): number { return arr.length; }\nconst a: string[] = [];\ncount(a);";
	const c = compileToC(src);
	assert c.ok;
	// Array params must be pointers (msStringArray*) so callee mutations are visible to caller
	assert c.value.contains("msStringArray*");
}

test "E2E C: an array is returned as its reference" {
	const src = "function getItems(): string[] { return []; }\nconst a = getItems();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("msStringArray* getItems__");
}

test "E2E C: an extern's rest arguments are passed to C one by one" {
	const src = "extern function printf(fmt: cstring, ...args: unknown[]): int32;\n" +
		"function f(c: cstring): void { printf(\"%s %d\", c, 5 as int32); }\nf(\"a\");";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("printf(");
	assert !c.value.contains("msGenericArrayPush");
}

test "E2E C: a spread of an array into an extern's rest is refused by its type, since C takes those arguments one by one" {
	const src = "extern function printf(fmt: cstring, ...args: unknown[]): int32;\n" +
		"const xs: int32[] = [1, 2];\nprintf(\"%d %d\", ...xs);";
	const c = compileToC(src);
	assert !c.ok;
	assert c.error.contains("a spread of 'int32[]' cannot fill the variadic parameter of the C function 'printf'");
}

function echoSpreadError(decls: string, spread: string): string {
	const c = compileToC(decls + "\nconsole.log(..." + spread + ");");
	return c.ok ? "" : c.error;
}

test "E2E C: console.log refuses a spread whose elements need the text conversion a direct argument gets" {
	assert echoSpreadError("struct P { x: int32; }\nconst ps: P[] = [{ x: 1 }];", "ps").contains("console.log cannot print the elements of a spread of 'P[]'");
	assert echoSpreadError("const xss: int32[][] = [[1]];", "xss").contains("an element of type 'int32[]' needs the text conversion");
	assert echoSpreadError("const us: (int32 | string)[] = [1, \"a\"];", "us").contains("console.log cannot print the elements of a spread of");
}

test "E2E C: console.log takes a spread of scalars, enums and bigints" {
	assert echoSpreadError("enum E { A, B }\nconst es: E[] = [E.A];\nconst bs: bigint[] = [5n];", "es, ...bs") == "";
}

test "E2E C: a tuple spread into an extern's rest passes each element" {
	const src = "extern function printf(fmt: cstring, ...args: unknown[]): int32;\n" +
		"const t: [int32, int32] = [1, 2];\nprintf(\"%d %d\", ...t);";
	const c = compileToC(src);
	assert c.ok, c.error;
	assert !c.value.contains("SpreadExpr");
}

test "E2E C: the refusal names the previous declaration with no call" {
	const src = "function pick(a: int32): int32 { return a; }\nfunction pick(a: int32): string { return \"s\"; }";
	const c = compileToC(src);
	assert !c.ok;
	assert c.error.contains("overloaded 'pick' leads to ambiguous calls");
	assert c.error.contains("previous declaration at line 1");
}

test "E2E C: overload tier-1 signatures and their implementation still register" {
	const src = "enum K { A }\nfunction take(k: K.A): string;\nfunction take(k: K): string { return \"r\"; }\nconst r = take(K.A);";
	const c = compileToC(src);
	assert c.ok, c.error;
}


test "E2E C: overloads differing by parameter type still register" {
	const src = "function pick(a: int32): int32 { return a; }\nfunction pick(a: string): string { return a; }\nconst r = pick(\"x\");";
	const c = compileToC(src);
	assert c.ok, c.error;
}

test "E2E C: a second body without a return annotation is a redefinition, not an ambiguity" {
	const src = "function pick(a: int32): int32 { return a; }\nfunction pick(a: int32) { return a; }";
	const c = compileToC(src);
	assert !c.ok;
	assert c.error.contains("redefinition of 'pick' — previous declaration with the same parameters at line 1");
	assert !c.error.contains("leads to ambiguous calls");
}

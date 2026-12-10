import { compileToC } from "../helpers";
import { hasError } from "./helpers";

const lossy = "implicit number → int32 conversion may drop a fractional part or fall outside its range — write an explicit 'as int32'";
const boom = "function boom(): number { return 2.5; }\n";

function ok(body: string): boolean {
	return compileToC(body).ok;
}

test "destructuring default: a lossy default is refused in an array pattern over an array" {
	assert hasError(boom + "const xs: int32[] = [7];\nconst [a, b = boom()] = xs;\nconsole.log(a, b);\n", lossy);
}

test "destructuring default: a lossy default is refused in an array pattern over a tuple" {
	assert hasError(boom + "const t: [int32, int32] = [7, 8];\nconst [a, b = boom()] = t;\nconsole.log(a, b);\n", lossy);
}

test "destructuring default: a lossy default is refused in an array pattern over an iterator" {
	assert hasError(boom + "function* g(): Generator<int32> { yield 7; }\nconst [a, b = boom()] = g();\nconsole.log(a, b);\n", lossy);
}

test "destructuring default: a lossy default is refused in an object pattern" {
	assert hasError(boom + "const o: { a: int32, b?: int32 } = { a: 1 };\nconst { a, b = boom() } = o;\nconsole.log(a, b);\n", lossy);
}

test "destructuring default: a lossy default is refused in a for-of pattern and a nested pattern" {
	assert hasError(boom + "const xss: int32[][] = [[1]];\nfor (const [a, b = boom()] of xss) console.log(a, b);\n", lossy);
	assert hasError(boom + "const o: { p: int32[] } = { p: [1] };\nconst { p: [a, b = boom()] } = o;\nconsole.log(a, b);\n", lossy);
}

test "destructuring default: a lossy default is refused in a parameter pattern" {
	assert hasError(boom + "function take([a, b = boom()]: int32[]): int32 { return a + b; }\nconsole.log(take([1]));\n", lossy);
	assert hasError(boom + "function take({ a, b = boom() }: { a: int32, b?: int32 }): int32 { return a + b; }\nconsole.log(take({ a: 1 }));\n", lossy);
}

test "destructuring default: a constant that drops its fraction names the cast" {
	assert hasError("const xs: int32[] = [7];\nconst [a, b = 2.5] = xs;\nconsole.log(a, b);\n", "drops the fractional part of 2.5");
}

test "destructuring default: an assignment pattern takes no default" {
	assert !compileToC(boom + "let a: int32 = 0;\nlet b: int32 = 0;\n({ a, b = boom() } = { a: 1, b: 2 });\nconsole.log(a, b);\n").ok;
}

test "destructuring default: an int32 default widens into a number element" {
	assert ok("const i: int32 = 3;\nconst xs: number[] = [7];\nconst [a, b = i] = xs;\nconsole.log(a, b);\n");
	assert ok("const o: { a: number, b?: number } = { a: 1 };\nconst k: int32 = 2;\nconst { a, b = k } = o;\nconsole.log(a, b);\n");
}

test "destructuring default: a written cast and a fitting constant are accepted" {
	assert ok(boom + "const xs: int32[] = [7];\nconst [a, b = boom() as int32] = xs;\nconsole.log(a, b);\n");
	assert ok("const xs: int32[] = [7];\nconst [a, b = 5] = xs;\nconsole.log(a, b);\n");
}

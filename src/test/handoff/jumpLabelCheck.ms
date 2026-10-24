// Checker - a break or continue label must name an enclosing loop of the same function

import { compileToC, compileToJS, compileToCWithStd, compileToJSWithStd, refusedOnEveryBackend } from "../helpers";

const breakMessage = "A 'break' statement can only jump to a label of an enclosing statement";
const continueMessage = "A 'continue' statement can only jump to a label of an enclosing iteration statement";
const crossMessage = "Jump target cannot cross function boundary";

test "an unknown break label inside a function is refused as crossing the function boundary" {
	assert refusedOnEveryBackend("function f(): void {\n\twhile (true) { break nope; }\n}", crossMessage) == "";
	assert refusedOnEveryBackend("function f(): void {\n\ta: while (true) { break b; }\n}", crossMessage) == "";
}

test "an unknown continue label inside a function is refused as crossing the function boundary" {
	assert refusedOnEveryBackend("function f(): void {\n\twhile (true) { continue nope; }\n}", crossMessage) == "";
	assert refusedOnEveryBackend("function f(): void {\n\ta: for (const x of [1]) { continue b; }\n}", crossMessage) == "";
}

test "an unknown label at module level names the enclosing statement" {
	assert refusedOnEveryBackend("while (true) { break nope; }", breakMessage) == "";
	assert refusedOnEveryBackend("while (true) { continue nope; }", continueMessage) == "";
}

test "a label that closed with its loop is no longer in scope" {
	assert refusedOnEveryBackend("function f(): void {\n\ta: while (true) { break; }\n\twhile (true) { break a; }\n}", crossMessage) == "";
	assert refusedOnEveryBackend("a: while (true) { break; }\nwhile (true) { break a; }", breakMessage) == "";
}

test "a jump may not cross a function boundary to reach its label" {
	assert refusedOnEveryBackend("function f(): void {\n\touter: while (true) {\n\t\tconst g = (): void => { break outer; };\n\t\tg();\n\t}\n}", crossMessage) == "";
	assert refusedOnEveryBackend("function f(): void {\n\touter: while (true) {\n\t\tfunction g(): void { continue outer; }\n\t\tg();\n\t}\n}", crossMessage) == "";
}

test "a label may be reused by a loop inside a nested function" {
	const src = "function f(): void {\n\ta: while (true) {\n\t\tconst g = (): void => { a: while (true) { break a; } };\n\t\tg();\n\t\tbreak a;\n\t}\n}";
	assert compileToC(src).ok;
	assert compileToJS(src).ok;
}

test "labels of enclosing loops, a switch and a sibling label are accepted" {
	const src = "function f(): int32 {\n\tlet n: int32 = 0;\n\touter: for (let i = 0; i < 3; i++) {\n\t\tinner: for (let j = 0; j < 3; j++) {\n\t\t\tif (j == 1) continue outer;\n\t\t\tif (i == 2) break outer;\n\t\t\tswitch (j) { case 0: break; default: break inner; }\n\t\t\tn += 1;\n\t\t}\n\t}\n\tdo { n += 1; } while (n < 0);\n\tdone: while (true) { break done; }\n\treturn n;\n}";
	assert compileToCWithStd(src).ok;
	assert compileToJSWithStd(src).ok;
}

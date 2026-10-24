// Checker - a break or continue label must name an enclosing loop of the same function

import { compileToC, compileToJS, compileToCWithStd, compileToJSWithStd, refusedOnEveryBackend } from "../helpers";

const breakMessage = "A 'break' statement can only jump to a label of an enclosing statement";
const continueMessage = "A 'continue' statement can only jump to a label of an enclosing iteration statement";
const crossMessage = "Jump target cannot cross function boundary";

test "a break label no statement carries is refused on every backend" {
	assert refusedOnEveryBackend("function f(): void {\n\twhile (true) { break nope; }\n}", breakMessage) == "";
	assert refusedOnEveryBackend("function f(): void {\n\ta: while (true) { break b; }\n}", breakMessage) == "";
}

test "a continue label no statement carries is refused on every backend" {
	assert refusedOnEveryBackend("function f(): void {\n\twhile (true) { continue nope; }\n}", continueMessage) == "";
	assert refusedOnEveryBackend("function f(): void {\n\ta: for (const x of [1]) { continue b; }\n}", continueMessage) == "";
}

test "a label that closed with its loop is no longer in scope" {
	assert refusedOnEveryBackend("function f(): void {\n\ta: while (true) { break; }\n\twhile (true) { break a; }\n}", breakMessage) == "";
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

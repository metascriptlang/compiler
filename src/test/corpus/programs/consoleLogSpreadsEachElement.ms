// @stdout: 1 2 3
// @stdout: head 1 2 3 tail
// @stdout: a b
// @stdout: only
// @stdout: only
// @stdout: a b 1 2 3 a b
// @stdout: x y h i t 7
// @stdout: true false 1.5
// @stdout: 1 2 12
// note: console.log prints every element of a spread argument as one argument, one space between items, as TypeScript does (node 24 prints these lines, with an empty line for `console.log(...none)`); an empty spread adds nothing, and the arguments are evaluated before the line prints. Spreads of an array, an empty array, a string, a Set, a tuple and a call result. On C the line used to reach the analyzer as an unhandled SpreadExpr (and C codegen under --mm=manual), and JS printed `<object>`.
const xs: int32[] = [1, 2, 3];
const none: int32[] = [];
const words: string[] = ["a", "b"];
const st = new Set<string>();
st.add("x");
st.add("y");
const t: [string, int32] = ["t", 7];
let calls = "";
function mark(s: string): int32[] {
	calls += s;
	return [calls.length];
}
console.log(...xs);
console.log("head", ...xs, "tail");
console.log(...none);
console.log("a", ...none, "b");
console.log(...none, "only");
console.log("only", ...none);
console.log(...words, ...xs, ...none, ...words);
console.log(...st, ..."hi", ...t);
console.log(...[true, false], ...[1.5]);
console.log(...mark("1"), ...mark("2"), calls);

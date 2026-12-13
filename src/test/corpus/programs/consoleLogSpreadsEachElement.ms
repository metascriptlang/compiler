// @stdout: [ 1 2 3 ]
// @stdout: [ ]
// @stdout: p q
// @stdout: <lead
// @stdout: trail>
// @stdout: w a b 1 2 3 a b w
// @stdout: s x y h i t 7 s
// @stdout: b true false 1.5 b
// @stdout: m 1 2 12
// @stdout: n 5n 6n 7n
// @stdout: z 1 null z
// @stdout: e A B e
// note: console.log prints every element of a spread argument as one argument, one space between items, as TypeScript does (node 24 prints these lines); an empty spread adds nothing, and the arguments are evaluated before the line prints. Spreads of an array, an empty array, a string, a Set, a tuple, a call result, bigints and a nullable element. An enum element prints as the same enum passed directly. Each line is bracketed so its pin matches only that line. On C the line used to reach the analyzer as an unhandled SpreadExpr (and C codegen under --mm=manual), JS printed `<object>`, and the Raiser stopped on an internal error.
enum E { A, B }
const xs: int32[] = [1, 2, 3];
const none: int32[] = [];
const words: string[] = ["a", "b"];
const st = new Set<string>();
st.add("x");
st.add("y");
const t: [string, int32] = ["t", 7];
const bs: bigint[] = [6n, 7n];
const maybe: (int32 | null)[] = [1, null];
const es: E[] = [E.A, E.B];
let calls = "";
function mark(s: string): int32[] {
	calls += s;
	return [calls.length];
}
console.log("[", ...xs, "]");
console.log("[", ...none, "]");
console.log("p", ...none, ...none, "q");
console.log(...none, "<lead");
console.log("trail>", ...none);
console.log("w", ...words, ...xs, ...none, ...words, "w");
console.log("s", ...st, ..."hi", ...t, "s");
console.log("b", ...[true, false], ...[1.5], "b");
console.log("m", ...mark("1"), ...mark("2"), calls);
console.log("n", 5n, ...bs);
console.log("z", ...maybe, "z");
console.log("e", ...es, "e");
console.log("e", es[0], es[1], "e");

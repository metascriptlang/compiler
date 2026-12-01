// @columns: mixed
// @stdout: threw a JS function was called while 'bump' holds a copy of its Span, so a JS write to the array would be lost: take a Vec in 'bump', or call it from a function without a Span
// @stdout: 2,2
// @stdout: threw a JS function was called while 'add' holds a copy of its ref parameter 'sum', so JS would see the variable as it was before the call and a write to it would be lost: call it from a function without ref or out parameters
// @stdout: 3 /path
// @stdout: /path
import { URL } from "./jsObjectMemberGuardsApi";
import { bump, add, fine } from "./jsObjectMemberGuardsWasm";

function attempt(run: () => void): string {
	try {
		run();
		return "returned";
	} catch (e) {
		return "threw " + e.message;
	}
}

const u = new URL("https://a.example/path");
let ns: Vec<int32> = [1, 2];
console.log(attempt((): void => {
	bump(ns, u);
}));
console.log(ns.join(","));
let sum: int32 = 2;
console.log(attempt((): void => {
	add(sum, u);
}));
console.log(`${sum} ${u.pathname}`);
console.log(fine(u));

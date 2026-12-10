// @modes: dev, release
// danger drops the argument checks of foreign callers and JS calls by contract, so this prints something else there
// @columns: mixed
// @stdout: threw a JS function was called while 'bump' holds a copy of its Span, so a JS write to the array would be lost: take a Vec in 'bump', or call it from a function without a Span
// @stdout: 2,2
// @stdout: threw a JS function was called while 'add' holds a copy of its ref parameter 'sum', so JS would see the variable as it was before the call and a write to it would be lost: call it from a function without ref or out parameters
// @stdout: 5
// @stdout: 1
// @stdout: threw jsHalf: result expected int32, got 1.5
// @stdout: 2
// @stdout: threw jsLabel: result expected string, found number
// @stdout: one
// @stdout: threw jsMaybe: result expected int32, found string
// @stdout: -1 -1
import { bump, add, tick, half, labelled, maybe } from "./jsCallGuardsWasm";

function attempt(run: () => void): string {
	try {
		run();
		return "returned";
	} catch (e) {
		return "threw " + e.message;
	}
}

let ns: Vec<int32> = [1, 2];
console.log(attempt((): void => {
	bump(ns);
}));
console.log(ns.join(","));
let sum: int32 = 2;
console.log(attempt((): void => {
	add(sum, 3);
}));
console.log(`${sum}`);
console.log(`${tick()}`);
console.log(attempt((): void => {
	half(3);
}));
console.log(`${half(4)}`);
console.log(attempt((): void => {
	labelled(2);
}));
console.log(labelled(1));
console.log(attempt((): void => {
	maybe(2);
}));
console.log(`${maybe(1)} ${maybe(0)}`);

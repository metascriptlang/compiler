// @columns: mixed
// @stdout: 2,2
// @foreign-stdout: kept: Error: a kept callback was called while 'bump' holds a copy of its Span, so a JS write to the array would be lost: take a Vec in 'bump', or call the callback from a function without a Span
// @foreign-stdout: 2,2
// @foreign-stdout: forgotten: ok undefined
// @foreign-stdout: 3,2
import { double } from "./keptCallbackDuringSpanWasm";
export { listen, bump, forget } from "./keptCallbackDuringSpanWasm";

let ns: Vec<int32> = [1, 2];
double(ns);
console.log(ns.join(","));

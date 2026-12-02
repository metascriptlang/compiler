// @error: 'jsTake' parameter 'f' is a JsFunction, which JS keeps beyond this call: pass JsFunction.from(…) of it and keep that owner for as long as JS may call it
// @error: a JsFunction is handed to a JS function, not called: keep the closure in a variable of its own if the program also calls it
// @error: a JsFunction is compared only against null: keep the owner under a key of your own (an id, or the closure's own variable) and compare that
import { JsFunction } from "std/ffi";

extern function jsTake(f: JsFunction<(n: int32) => void>): void from "((f) => f)(#)";

const owner = JsFunction.from((n: int32): void => {});
const other = JsFunction.from((n: int32): void => {});

jsTake((n: int32): void => {});
owner(1);
console.log(`${owner == other}`);

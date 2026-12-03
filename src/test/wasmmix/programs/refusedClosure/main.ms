// @columns: js, mixed
// @mixed-error: 'jsNull' in ~> parameter 1 of this JS function, which wasm-placed code calls, has type ~> and a closure lent to a JS function cannot be null
// @mixed-error: 'jsMode' in ~> parameter 1 of closure parameter 1 of this JS function, which wasm-placed code calls, is 'ref int32', and a closure lent to a JS function cannot write a variable
// @mixed-error: 'jsMore' in ~> parameter 1 of closure parameter 1 of this JS function, which wasm-placed code calls, has type ~> and a closure lent to a JS function takes only bool, integer, float and string parameters, each also nullable
// @mixed-error: 'jsSpan' in ~> and a closure lent to a JS function takes only bool, integer, float and string parameters, each also nullable
// @mixed-error: 'jsVec' in ~> and a closure lent to a JS function takes only bool, integer, float and string parameters, each also nullable
// @mixed-error: 'jsStruct' in ~> and a closure lent to a JS function takes only bool, integer, float and string parameters, each also nullable
// @mixed-error: 'jsHandle' in ~> has type 'Handle<Gauge>', and Handle<T> as a callback parameter or result is not supported: pass the values it holds as parameters, or return them
// @mixed-error: 'jsAsync' in ~> a closure lent to a JS function returns void, bool, integer, float or string
// @mixed-error: 'jsReturns' in ~> and a closure lent to a JS function returns only void, bool, integer, float and string
// @mixed-error: 'jsAwaited' in ~> returns a Promise, and a JS function that returns a Promise takes no closure parameter
// @stdout: 1
import { nulled } from "./refusedClosureWasm";

console.log(`${nulled()}`);

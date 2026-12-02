// @columns: js
// @mixed-error: 'jsNull' in ~> has type 'JsFunction<function> | null', and a function wasm owns for JS cannot be null: pass the owner, or declare a second extern function without it
// @mixed-error: 'jsReturns' in ~> and a JsFunction is handed to a JS function and never comes back: JS owns the functions it makes, so take the function as a parameter, or return a value it computes
// @mixed-error: 'jsLentIn' in ~> and a closure lent to a JS function cannot take a JsFunction, which only a JS function receives as a parameter of its own: declare the extern function with the JsFunction parameter and pass the owner there
// @mixed-error: 'jsKeptIn' in ~> and a function a JS function keeps cannot take a JsFunction, which only a JS function receives as a parameter of its own: declare the extern function with the JsFunction parameter and pass the owner there
// @mixed-error: 'jsAsyncKept' in ~> is async, and a function a JS function keeps returns void, bool, integer, float or string, each but void also nullable: the owner returns before the Promise settles: return void, bool, integer, float or string, each but void also nullable
// @mixed-error: 'Holder.fn' cannot cross the JS/wasm boundary: it stores a JsFunction in a JS field, which is not supported yet: declare an extern method that takes it until field writes are designed
// @mixed-error: 'Holder.fn' in ~> and a JsFunction is handed to a JS function and never comes back: JS owns the functions it makes, so take the function as a parameter, or return a value it computes
// @mixed-error: 'taking' in ~> parameter 'f' has type 'JsFunction<function>', and a JsFunction is made by wasm code and handed to a JS function; it is not a parameter or result of an exported function: pass the function it wraps, borrowed for the call, or keep the owner in the wasm half
// @mixed-error: 'giving' in ~> the result has type 'JsFunction<function>', and a JsFunction is made by wasm code and handed to a JS function; it is not a parameter or result of an exported function: pass the function it wraps, borrowed for the call, or keep the owner in the wasm half
// @stdout: 1
import { nulled } from "./refusedJsFunctionWasm";

console.log(`${nulled()}`);

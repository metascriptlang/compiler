// @columns: js, mixed
// @mixed-error: 'jsJoin' in ~> cannot cross the JS/wasm boundary: parameter 1 of this JS function, which wasm-placed code calls, has type ~> and a JS function called from wasm takes only bool, integer, float and string parameters, each also nullable, and Span-of-number parameters
// @mixed-error: 'jsTitle' in ~> the result of this JS function, which wasm-placed code calls, has type 'Vec<int32>', and a JS function called from wasm returns only void, bool, integer, float and string, each but void also nullable
// @mixed-error: 'jsSide' in ~> wasm-placed code uses it, and its 'when' declares it for JS only, where wasm calls only an extern function: declare it for the wasm half in the same 'when' chain, or use it from JS-side code
// @mixed-error: 'jsMode' in ~> wasm-placed code calls it, and it takes or returns 'Mode': an enum does not cross to a JS function called from wasm; declare the integer type and cast at the call
// @stdout: 4
// @stdout: 1
// @stdout: 1
// @stdout: 2
import { joined, titled, sided, moded } from "./refusedJsCallWasm";

console.log(`${joined(1)}`);
console.log(`${titled(42)}`);
console.log(`${sided()}`);
console.log(`${moded()}`);

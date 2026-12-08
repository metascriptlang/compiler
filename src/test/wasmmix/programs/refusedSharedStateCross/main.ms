// @error: wasm-placed function 'make' uses the module variable 'count' through 'C.constructor' at
// @error: which belongs to another module
import { make } from "./refusedSharedStateCrossWasm";
import { read } from "./refusedSharedStateCrossState";

console.log(`${make()} ${read()}`);

// @error: the module variable 'count' is used by wasm-placed function 'sum' through '+' and also by 'peek'
// @error: reach it only through @wasm functions
import { sum, peek } from "./refusedSharedStateOperatorWasm";

console.log(`${sum()} ${peek()}`);

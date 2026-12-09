// @error: the module variable 'count' is used by wasm-placed function 'make' through 'C.constructor' and also by 'peek'
// @error: reach it only through @wasm functions
import { make, peek } from "./refusedSharedStateConstructWasm";

console.log(`${make()} ${peek()}`);

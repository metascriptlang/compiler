// @error: the module variable 'count' is used by wasm-placed function 'make' through 'G.constructor' and also by 'peek'
// @error: reach it only through @wasm functions
import { make, peek } from "./refusedSharedStateGenericNewWasm";

console.log(`${make()} ${peek()}`);

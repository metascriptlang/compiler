// @error: the module variable 'count' is used by wasm-placed function 'make' through 'tick' and also by 'peek'
// @error: reach it only through @wasm functions
import { make, peek } from "./refusedSharedStateConstructFieldWasm";

console.log(`${make()} ${peek()}`);

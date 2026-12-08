// @error: 'bump' uses module state that only wasm-placed code may use, and top-level code at
// @error: builds a 'A' on the JS side
import { make, inst } from "./refusedSharedStateEscapeConstWasm";

console.log(`${make()} ${inst.bump()}`);

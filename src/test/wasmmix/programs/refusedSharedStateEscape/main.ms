// @error: 'bump' uses module state that only wasm-placed code may use, and 'mk' at
// @error: builds a 'A' on the JS side
import { make, mk } from "./refusedSharedStateEscapeWasm";

console.log(`${make()} ${mk().bump()}`);

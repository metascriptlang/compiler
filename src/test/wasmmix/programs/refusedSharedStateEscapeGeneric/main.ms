// @error: 'bump' uses module state that only wasm-placed code may use, and 'mk' at
// @error: builds a 'A' on the JS side
import { make, mk } from "./refusedSharedStateEscapeGenericWasm";

console.log(`${make()} ${mk<int32>(1).bump()}`);

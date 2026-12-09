// @error: the module variable 'count' is used by wasm-placed function 'make' and also by 'g' at 2:37
// @error: reach it only through @wasm functions
import { make, g } from "./refusedSharedStateGenericJsWasm";

console.log(`${make()} ${g<int32>(1)}`);

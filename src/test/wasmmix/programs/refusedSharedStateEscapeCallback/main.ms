// @error: 'bump' uses module state that only wasm-placed code may use, and 'each' at
// @error: builds a 'A' on the JS side
import { make, each } from "./refusedSharedStateEscapeCallbackWasm";

each((a) => {
	console.log(`${make()} ${a.bump()}`);
});

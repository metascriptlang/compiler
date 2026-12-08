// @error: 'bump' uses module state that only wasm-placed code may use, and 'B', which inherits it from 'A', is exported
// @error: keep 'B' unexported
import { make, B } from "./refusedSharedStateInheritedStaticWasm";

console.log(`${make()} ${B.bump()}`);

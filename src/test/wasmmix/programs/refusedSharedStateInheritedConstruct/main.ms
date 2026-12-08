// @error: 'A.constructor' uses module state that only wasm-placed code may use, and 'B', which runs it when built, is exported
// @error: keep 'B' unexported
import { make, B } from "./refusedSharedStateInheritedConstructWasm";

new B();
console.log(make());

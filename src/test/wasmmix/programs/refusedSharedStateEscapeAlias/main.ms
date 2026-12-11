// @error: 'bump' uses module state that only wasm-placed code may use, and 'A', which declares it, is named by an exported type alias
// @error: keep the exported type alias of 'A' unexported
import { make, T } from "./refusedSharedStateEscapeAliasWasm";

console.log(`${make()} ${new T().bump()}`);

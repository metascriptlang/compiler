// @error: the module variable 'count' is used by 'bump' at 11:2, which runs on the JS side, beside wasm-placed function 'hit' that uses the module variable 'hits'
// @error: keep module state only JS-side code uses in a module without @wasm functions
import { hit, bump } from "./refusedSharedStateBesideWasm";

console.log(`${hit()} ${bump()}`);

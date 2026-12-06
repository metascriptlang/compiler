// @error: 'add' uses module state that only wasm-placed code may use, and 'jsAdd' at 14:12 calls it on the JS side
import { f, jsAdd } from "./closureConstJsCallWasm";

console.log(`${f()} ${jsAdd()}`);

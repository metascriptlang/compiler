// @error: 'add' uses module state that only wasm-placed code may use, and it is exported
import { f } from "./closureConstExportedWasm";

console.log(`${f()}`);

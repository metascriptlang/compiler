// @error: the module variable 'base' is used by top-level code at 2:32, which runs on the JS side, beside wasm-placed function 'f' that uses the module variable 'add'
import { f, peek } from "./closureConstLetWasm";

console.log(`${f()} ${peek()}`);

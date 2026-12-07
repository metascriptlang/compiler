// @error: the module variable 'base' is used by wasm-placed function 'f'
import { f, peek } from "./closureConstLetWasm";

console.log(`${f()} ${peek()}`);

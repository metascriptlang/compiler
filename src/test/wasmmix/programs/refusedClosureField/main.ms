// @columns: mixed
// @mixed-error: 'Button.onclick' cannot cross the JS/wasm boundary: it stores a function in a JS field, and a closure is lent to a JS function for the call only
import { wire } from "./refusedClosureFieldWasm";

console.log(`${wire()}`);

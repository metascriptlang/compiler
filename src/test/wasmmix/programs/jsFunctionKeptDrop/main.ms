// @columns: mixed
// @stdout: tally 1 got 5
// @stdout: called
// @stdout: tally 1 released
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
// @stdout: tally 2 got 5
// @stdout: called
// @stdout: tally 2 released
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
// @stdout: tally 3 released
// @stdout: scope ended
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
import { makeVariable, dropVariable, makeField, dropField, scoped } from "./jsFunctionKeptDropWasm";
import { jsTry } from "./jsFunctionKeptDropApi";

makeVariable();
console.log(jsTry("v", 5));
dropVariable();
console.log(jsTry("v", 6));
makeField();
console.log(jsTry("f", 5));
dropField();
console.log(jsTry("f", 6));
scoped();
console.log(jsTry("s", 7));

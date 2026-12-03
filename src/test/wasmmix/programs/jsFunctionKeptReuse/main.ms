// @columns: mixed
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
// @stdout: tally 2 got 1
// @stdout: called
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
// @stdout: tally 3 got 1
// @stdout: called
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
import { replaceOwner, dropOwner } from "./jsFunctionKeptReuseWasm";
import { jsTry } from "./jsFunctionKeptReuseApi";

replaceOwner("old", 1);
dropOwner();
replaceOwner("new", 2);
console.log(jsTry("old", 1));
console.log(jsTry("new", 1));
dropOwner();
replaceOwner("newer", 3);
console.log(jsTry("new", 1));
console.log(jsTry("newer", 1));
dropOwner();
console.log(jsTry("newer", 2));
console.log(jsTry("old", 2));

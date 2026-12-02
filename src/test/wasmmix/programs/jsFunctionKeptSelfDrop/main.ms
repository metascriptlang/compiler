// @columns: mixed
// @ledger-balanced: Tally
// @stdout: in call
// @stdout: after clear 4
// @stdout: tally 1 released
// @stdout: called
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
import { install } from "./jsFunctionKeptSelfDropWasm";
import { jsTry } from "./jsFunctionKeptSelfDropApi";

install();
console.log(jsTry("self", 4));
console.log(jsTry("self", 5));

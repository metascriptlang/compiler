// @columns: mixed
// @ledger-balanced: Tally
// @stdout: tally 1 got 1
// @stdout: called
// @stdout: 800
// @stdout: tally 1 got 2
// @stdout: called
// @stdout: tally 2 got 1, owner true
// @stdout: called
// @stdout: tally 2 released
// @stdout: 800
// @stdout: 'jsRecord' used a function after wasm dropped its last reference to it
// @stdout: 800
// @stdout: tally 1 got 3
// @stdout: called
// @stdout: tally 1 released
import { keepHeld, dropHeld, selfReferencing, cycles } from "./jsFunctionKeptCollectorWasm";
import { jsTry } from "./jsFunctionKeptCollectorApi";

keepHeld();
console.log(jsTry("held", 1));
console.log(`${cycles(400)}`);
console.log(jsTry("held", 2));
selfReferencing();
console.log(jsTry("cycle", 1));
console.log(`${cycles(400)}`);
console.log(jsTry("cycle", 2));
console.log(`${cycles(400)}`);
console.log(jsTry("held", 3));
dropHeld();

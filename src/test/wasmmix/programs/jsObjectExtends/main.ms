// @columns: js, mixed
// @stdout: true true false false true true true
// @stdout: true false
// @stdout: true
// @stdout: true true
import { AbortController } from "./jsObjectExtendsApi";
import { walk, down, aborted, viaBase } from "./jsObjectExtendsWasm";

console.log(walk());
console.log(down());
const c = new AbortController();
c.abort();
console.log(aborted(c.signal));
console.log(viaBase(c.signal));

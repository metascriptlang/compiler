// @serial
// @stdout: across n=3
// note: the call mode of a void actor method is decided at each call site, also when the actor is declared in another module
import { Counter } from "./counter";

const c = new Counter();
await c.bump();
await c.bump();
c.bump();
console.log(`across n=${await c.get()}`);

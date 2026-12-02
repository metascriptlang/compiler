// @stdout: false true true
// @stdout: true false 2
// note: Promise.all of booleans in two modules of one program: each module gets its own result-array instance and the link has no duplicate symbol.
import { fromA } from "./a";
import { fromB } from "./b";
console.log(await fromA());
console.log(await fromB());

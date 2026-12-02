// @columns: js, mixed
// @stdout: js caught boom 1
// @stdout: js caught outer
// @stdout: wasm caught outer
// @stdout: none
// @stdout: js caught boom 2
import { install } from "./jsFunctionKeptThrowWasm";
import { jsCatch } from "./jsFunctionKeptThrowApi";

install();
console.log(jsCatch("own", 1));
console.log(jsCatch("thru", 1));
console.log(jsCatch("guarded", 1));
console.log(jsCatch("own", 2));

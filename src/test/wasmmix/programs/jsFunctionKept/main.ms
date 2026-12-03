// @columns: js, mixed
// @stdout: tally 1
// @stdout: tally 3
// @stdout: 4950
// @stdout: tally 6
import { install, churn } from "./jsFunctionKeptWasm";
import { jsFire } from "./jsFunctionKeptApi";

install();
jsFire(1);
jsFire(2);
console.log(`${churn(100)}`);
jsFire(3);

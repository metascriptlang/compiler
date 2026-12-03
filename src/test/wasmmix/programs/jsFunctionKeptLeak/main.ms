// @columns: js, mixed
// @stdout: total 2
// @stdout: total 5
import { keep } from "./jsFunctionKeptLeakWasm";
import { jsFire } from "./jsFunctionKeptLeakApi";

keep();
jsFire(2);
jsFire(3);

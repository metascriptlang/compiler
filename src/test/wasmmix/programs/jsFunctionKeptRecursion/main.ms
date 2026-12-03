// @columns: js, mixed
// @stdout: depth 3
// @stdout: depth 2
// @stdout: depth 1
// @stdout: depth 0
// @stdout: depth 1
// @stdout: depth 0
import { install } from "./jsFunctionKeptRecursionWasm";
import { jsFire } from "./jsFunctionKeptRecursionApi";

install();
jsFire(3);
jsFire(1);

// @columns: js, mixed
// @stdout: void 3
// @stdout: item obj
// @stdout: undefined | false/true | 42 | 3 | <ab> | null/x! | null/14 | null/true/false | undefined
import { install } from "./jsFunctionKeptKindsWasm";
import { jsCallAll } from "./jsFunctionKeptKindsApi";

install();
console.log(jsCallAll());

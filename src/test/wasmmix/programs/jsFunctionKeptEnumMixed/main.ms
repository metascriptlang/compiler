// @columns: js, mixed
// @stdout: 2,6
import { install } from "./jsFunctionKeptEnumMixedWasm";
import { jsCallBoth } from "./jsFunctionKeptEnumMixedApi";

install();
console.log(jsCallBoth());

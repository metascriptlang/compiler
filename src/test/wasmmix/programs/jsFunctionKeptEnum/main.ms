// @columns: js, mixed
// @stdout: 0,1
import { install } from "./jsFunctionKeptEnumWasm";
import { jsCallEnums } from "./jsFunctionKeptEnumApi";

install();
console.log(jsCallEnums());

// @columns: js, mixed
// @stdout: 0,1,300,null
import { install } from "./jsFunctionKeptEnumTwoWasm";
import { jsCallEnums } from "./jsFunctionKeptEnumTwoApi";

install();
console.log(jsCallEnums());

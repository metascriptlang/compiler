// @columns: mixed
// @stdout: RangeError: jsKeepPaint: argument 1 of closure 'f' expected Color, got 9
// @stdout: TypeError: jsKeepPaint: argument 1 of closure 'f' expected Color, found string
// @stdout: RangeError: jsKeepPaint: argument 2 of closure 'f' expected Color, got 7
import { install } from "./jsFunctionKeptEnumWrongWasm";
import { jsBadEnums } from "./jsFunctionKeptEnumWrongApi";

install();
console.log(jsBadEnums());

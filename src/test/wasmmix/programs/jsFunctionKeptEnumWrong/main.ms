// @modes: dev, release
// danger drops the argument checks of foreign callers and JS calls by contract, so this prints something else there
// @columns: mixed
// @stdout: RangeError: jsKeepPaint: argument 1 of closure 'f' expected Color, got 9
// @stdout: TypeError: jsKeepPaint: argument 1 of closure 'f' expected Color, found string
// @stdout: RangeError: jsKeepPaint: argument 2 of closure 'f' expected Color, got 7
import { install } from "./jsFunctionKeptEnumWrongWasm";
import { jsBadEnums } from "./jsFunctionKeptEnumWrongApi";

install();
console.log(jsBadEnums());

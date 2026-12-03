// @columns: mixed
// @stdout: TypeError: jsKeepMisuse: argument 1 of closure 'f' expected string, found number
// @stdout: RangeError: jsKeepMisuse: argument 2 of closure 'f' expected int32, got 1.5
// @stdout: TypeError: jsKeepMisuse: argument 2 of closure 'f' expected int32, found string
// @stdout: TypeError: jsKeepMisuse: argument 3 of closure 'f' expected Item, found null
// @stdout: ok
import { install } from "./jsFunctionKeptWrongWasm";
import { jsMisuse } from "./jsFunctionKeptWrongApi";

install();
console.log(jsMisuse());

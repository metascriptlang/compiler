// @modes: dev, release
// danger drops the argument checks of foreign callers and JS calls by contract, so this prints something else there
// @columns: mixed
// @stdout: TypeError: jsMisuse: argument 1 of closure 'f' expected string, found number
// @stdout: RangeError: jsMisuse: argument 2 of closure 'f' expected Color, got 9
// @stdout: TypeError: jsMisuse: argument 2 of closure 'f' expected Color, found string
// @stdout: TypeError: jsMisuse: argument 3 of closure 'f' expected Item, found null
// @stdout: ok
import { misuse } from "./closureLentWrongWasm";

console.log(misuse());

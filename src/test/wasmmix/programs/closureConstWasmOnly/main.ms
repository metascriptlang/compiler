// @stdout: 42 91
import { direct, asValue } from "./closureConstWasmOnlyWasm";

console.log(`${direct()} ${asValue(22)}`);

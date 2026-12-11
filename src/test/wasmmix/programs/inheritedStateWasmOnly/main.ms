// @stdout: 1 0 7 2
import { make, B, mkC } from "./inheritedStateWasmOnlyWasm";

console.log(`${make()} ${new B().bump()} ${mkC().v} ${make()}`);

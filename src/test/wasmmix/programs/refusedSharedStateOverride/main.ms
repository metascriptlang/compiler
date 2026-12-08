// @error: the module variable 'count' is used by wasm-placed function 'run' through 'B.m' and also by 'peek'
// @error: reach it only through @wasm functions
import { run, peek } from "./refusedSharedStateOverrideWasm";

console.log(`${run()} ${peek()}`);

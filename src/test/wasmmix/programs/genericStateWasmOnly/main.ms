// @stdout: 127 575
import { make } from "./genericStateWasmOnlyWasm";

const first = make();
console.log(`${first} ${make()}`);

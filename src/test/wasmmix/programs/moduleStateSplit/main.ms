// @stdout: 2 3
import { hit } from "./moduleStateSplitWasm";
import { bump } from "./moduleStateSplitJs";

console.log(`${hit()} ${bump()}`);

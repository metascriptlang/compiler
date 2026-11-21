// @stdout: ir glsl
// @exit: 0
// note: each macro body holds a routine that passes `fields[i].type` (a `number` index, so a checked index call) before a fresh `[]` in one call, reading a class of another module whose objects no compile-time run has made. Keeping that operand's order asked for the class's destroy hook, which the compile-time engine had never lifted; the throw came back through the macro expansion as a null node and the checker segfaulted (exit 139).

import { stage, stageArrow } from "./lib";

console.log(stage("ir") + " " + stageArrow("glsl"));

// @stdout: 8 8
// note: a module re-exports another with `export *` while a cycle runs through both, entered by a module whose import closes it. Each importer sees the hub's complete exports whatever order the cycle was entered in, with the cycle three modules long and four.
import { go } from "./a0";
import { f4 } from "./a1";
import { goLong } from "./b0";
import { g5 } from "./b1";

console.log(`${go() + f4()} ${goLong() + g5()}`);

// @stdout: 1 1
// note: an `Error` subclass declared in a module of an import cycle and thrown from another module of it, and the same with the cycle one module longer. The subclass already derives from `Error` when the thrower is checked, whatever order the cycle was entered in.
import { run } from "./a0";
import { runLong } from "./b0";

console.log(`${run()} ${runLong()}`);

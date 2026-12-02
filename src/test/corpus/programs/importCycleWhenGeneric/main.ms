// @stdout: 2 2
// note: a generic function whose `when` asks a type trait, instantiated by a module of the import cycle that reaches its module, and the same with the cycle one module longer. The trait is read in the declaring module's scope, which is bound before any module of the cycle is checked.
import { run } from "./a0";
import { runLong } from "./b0";

console.log(`${run()} ${runLong()}`);

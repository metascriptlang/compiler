// @stdout: 3 5
// note: a `@comptime` function calls a helper of its own module and is called at comptime by another module of the import cycle that reaches its module, and the same with the cycle one module longer. The function body is compiled in the declaring module's scope, which is bound before any module of the cycle is checked.
import { run } from "./a0";
import { runLong } from "./b0";

console.log(`${run()} ${runLong()}`);

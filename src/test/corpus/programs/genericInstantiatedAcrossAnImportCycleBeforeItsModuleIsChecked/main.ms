// @stdout: ok 2tag:7 deep 6 inferred
// note: a generic of a module in an import cycle, instantiated by the cycle's other module, which is checked first,
// reads its own module's imports: a function, a type, and a function its import imports, and a type argument inferred from the call.
import { run } from "./a";

console.log(run());

// @stdout: ok 2tag:7 deep 6 inferred
// note: the generics of a module in an import cycle reach the cycle's other module, which is checked first, through a third module that re-exports them,
// so that module reads them while the one that defines them has not been bound yet.
import { run } from "./a";

console.log(run());

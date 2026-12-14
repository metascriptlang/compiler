// @stdout: a reads 2 items
// @stdout: main 2 items
// note: an import whose bindings name only a type is elided, yet the importer still runs code of that module through it: `a` imports only the struct `Tally` and calls its extension `label`, which reads `tally`'s module const `unit`. `tally` initializes before `a`, because a module whose code another module's top level runs is evaluated before it even when the import naming it is gone.
import { first } from "./a";
console.log(`main ${first}`);

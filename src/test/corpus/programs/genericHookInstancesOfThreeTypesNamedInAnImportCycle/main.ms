// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: result 29 drops 3
// note: a member of an import cycle names three instances of one generic class with a generic onDestroy: over int32, over string and over a function type. Each instance gets its own hook and each object's hook runs once.
import { dropped } from "./box";
import { run } from "./user";

const result = run(4);
console.log(`result ${result} drops ${dropped()}`);

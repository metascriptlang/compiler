// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: result 5 drops 1
// note: a generic struct whose only lifecycle is a generic onDestroy is returned by a function of one member of an import cycle, and the other member holds the value in a local it never spells the type of. The local's hook runs when its scope ends.
import { dropped } from "./tok";
import { run } from "./user";

const result = run(4);
console.log(`result ${result} drops ${dropped()}`);

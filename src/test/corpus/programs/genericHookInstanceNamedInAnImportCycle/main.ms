// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: result 5 drops 1
// note: two modules import each other and one names an instance of a generic class with a generic onDestroy in a function signature. The instance's hook is made once, by a module of the program, and runs when the object dies. Before, the declarations of a cycle member were first resolved in a context that was thrown away, the hook instance made there stayed registered, and the compiler stopped with "an Unowned<Node> edge was read after its Node was destroyed".
import { dropped } from "./box";
import { run } from "./user";

const result = run(4);
console.log(`result ${result} drops ${dropped()}`);

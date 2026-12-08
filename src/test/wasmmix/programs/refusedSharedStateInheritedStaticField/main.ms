// @error: the static field 'A.n' at
// @error: which 'B' inherits from 'A' and is exported
import { make, B } from "./refusedSharedStateInheritedStaticFieldWasm";

console.log(`${make()} ${B.n}`);

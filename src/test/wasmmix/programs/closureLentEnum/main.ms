// @columns: js, mixed
// @stdout: 0,1
// @stdout: 300,-1
// @stdout: 1 null
// @stdout: 6
import { painted, widened, maybeColor, plain } from "./closureLentEnumWasm";

console.log(painted());
console.log(widened());
console.log(maybeColor());
console.log(plain());

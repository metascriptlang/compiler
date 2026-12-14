// @stdout: {"message":"boom","name":"Error"}
// @stdout: {"x":1,"y":2}
// @stdout: [{"x":1,"y":2},{"x":3,"y":4}]
// note: valueDump of a class value instantiates the inspect macro with the class as a reference inside its own declaration's slot; a reference is accepted there, while a reference into another declaration's value slot is refused (referenceIntoValue).
import { valueDump } from "std/core/value";
class Pt { x: int32; y: int32; constructor(x: int32, y: int32) { this.x = x; this.y = y; } }
const e = new Error("boom");
console.log(valueDump(e, false));
console.log(valueDump(new Pt(1, 2), false));
const pts: Pt[] = [new Pt(1, 2), new Pt(3, 4)];
console.log(valueDump(pts, false));

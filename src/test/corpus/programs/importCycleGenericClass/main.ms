// @stdout: 4 6
// note: a generic class instantiated by a module of the import cycle that reaches the class's module, and the same with the cycle one module longer. The method body is checked in the declaring module's scope, which is bound before any module of the cycle is checked.
import { Box } from "./a1";
import { Cell } from "./b1";

const box = new Box<uint8>(3);
const cell = new Cell<uint8>(5);
console.log(`${box.v + 1} ${cell.v + 1}`);

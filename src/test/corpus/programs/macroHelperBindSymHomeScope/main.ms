// @stdout: 7 7 9 2 found
// @exit: 0
// note: a literal bindSym in a routine a macro calls names the symbol in the scope where that routine is declared, as one in the macro body does; the file that expands the macro imports none of target, farTarget or local. Before, the helper's literal resolved at the expansion site and answered null.

import { viaHelper, viaGeneric, viaRelay, viaLocal, probeTwoDeep } from "./mac";

console.log(String(viaHelper(0)) + " " + String(viaGeneric(0)) + " " + String(viaRelay(0)) + " " + String(viaLocal(1)) + " " + probeTwoDeep(0));

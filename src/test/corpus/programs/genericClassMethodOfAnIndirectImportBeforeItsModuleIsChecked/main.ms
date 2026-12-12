// @stdout: 4
// note: a generic method of a generic class that an import of an import defines, instantiated by the module checked first,
// reads the class and its type parameters from a module that has not been bound yet.
import { useIt } from "./b";

console.log(useIt());

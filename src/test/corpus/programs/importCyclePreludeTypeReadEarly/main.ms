// @stdout: ada/none/2
// note: a field and a function return typed by a prelude class, declared in a module of an import cycle and read by the module of the cycle checked first, are read with their declared types.
import { Roster } from "./roster";
import { firstName, lastName, count } from "./reader";

const r = new Roster();
console.log(`${firstName(r)}/${lastName(r)}/${count()}`);

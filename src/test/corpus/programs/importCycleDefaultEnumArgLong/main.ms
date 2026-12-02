// @stdout: 2 2
// note: a function exported with a default argument that names an enum member of its own module is called without that argument by a module of the import cycle, with the cycle entered at the enum's module, with the cycle one module longer than importCycleDefaultEnumArg. The default is checked in the enum module's scope, so the call site emits the enum constant.
import { px } from "./p";

export enum ReadNeed { Value, Items, Text, Slot }

export function served(d: number, need: ReadNeed = ReadNeed.Items): number {
	return match (need) { ReadNeed.Items => 2, ReadNeed.Text => 3, _ => d + px() };
}

import { check } from "./x";
import { callR } from "./r";
console.log(check(0), callR(5));

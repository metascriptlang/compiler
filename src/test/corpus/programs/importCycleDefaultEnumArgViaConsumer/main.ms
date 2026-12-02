// @stdout: 2 2
// note: the cycle of importCycleDefaultEnumArg entered at the module that calls the function without its enum default.
import { served } from "./enum";
import { callR } from "./r";

export function check(n: number): number { return served(n) + (n < 0 ? callR(n) : 0); }

console.log(check(0), callR(5));

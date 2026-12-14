import { served } from "./main";
import { callR } from "./r";

export function check(n: number): number { return served(n) + (n < 0 ? callR(n) : 0); }

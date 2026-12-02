import { check } from "./x";
import { served } from "./main";

export function callR(n: number): number { return n == 5 ? served(1) : check(1); }

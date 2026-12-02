import { check } from "./main";
import { served } from "./enum";

export function callR(n: number): number { return n == 5 ? served(1) : check(1); }

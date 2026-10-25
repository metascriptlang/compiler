import { mid } from "./b1";

function helper<T>(x: T, n: number): number { return n + [x, x].length; }

@comptime
export function ct(n: number): number { return helper(n, n + 1); }

export function runLong(): number { return mid(); }

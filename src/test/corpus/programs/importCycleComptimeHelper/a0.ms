import { other } from "./a2";

function helper(n: number): number { return n + 1; }

@comptime
export function ct(n: number): number { return helper(n); }

export function run(): number { return other(); }

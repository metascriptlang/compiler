// @stdout: 6 6 9 b 6 | 5
// @exit: 1
// @xfail(danger): --danger drops range checks, so the fractional index is truncated there, not an index error
// note: a number index reads its element when the number is whole, on every receiver and written as arithmetic;
// a fractional one stops with the index error on every backend, where TS reads undefined and C used to truncate.
import { argv } from "std/process";

function viaArith(xs: int32[], k: number, z: number): int32 { return xs[k + z]; }
function viaPlain(xs: int32[], k: number): int32 { return xs[k]; }
function viaTyped(u: Uint8Array, k: number): number { return u[k]; }
function viaString(s: string, k: number): string { return s[k]; }
function viaSpan(xs: int32[], k: number): int32 { const sp = xs[0..3]; return sp[k]; }

const xs: int32[] = [5, 6, 7];
const u = new Uint8Array(4);
u[1] = 9;
const one = argv.length > 99 ? 2.0 : 1.0;
const half = one * 0.5;
console.log(`${viaArith(xs, one, 0)} ${viaPlain(xs, one)} ${viaTyped(u, one)} ${viaString("abcd", one)} ${viaSpan(xs, one)} | ${viaArith(xs, half - 0.5, 0)}`);
console.log(`unreachable ${viaArith(xs, one, half - 0.25)}`);

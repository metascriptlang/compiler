// @stdout: 0 3 0 0
// @exit: 1
// @xfail(danger): --danger drops range checks, so the fractional index is truncated there, not an index error
// note: a typed array written through a whole number index stores the element; a fractional one stops with the
// index error on every backend, where TS drops the write and C used to store into the truncated element.
import { argv } from "std/process";

function put(u: Uint8Array, k: number, v: uint8): void { u[k] = v; }

const u = new Uint8Array(4);
const one = argv.length > 99 ? 2.0 : 1.0;
put(u, one, 3);
console.log(`${u[0]} ${u[1]} ${u[2]} ${u[3]}`);
put(u, one + 0.5, 7);
console.log(`unreachable ${u[1]}`);

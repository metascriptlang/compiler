// @stdout: bytes 3 0,7,0 sum 7
// @stdout: buffer 2 171,205 true
// @stdout: view 2 4 8 300,-2
// @stdout: written 9,7,0 1
// @exit: 0
// @xfail(c): the constructor the result calls is @inline and C codegen finds no declaration of it to copy into this module (internal error); not traced yet
// @xfail(danger): the constructor the result calls is @inline and C codegen finds no declaration of it to copy into this module (internal error); not traced yet
// @xfail(san): the constructor the result calls is @inline and C codegen finds no declaration of it to copy into this module (internal error); not traced yet
// @xfail(esm): Int16Array's length getter is emitted twice into std/core/typed/core.js (SyntaxError), also on main's compiler
// @xfail(raiser): exits 1 with no output, also on main's compiler; not traced yet

// A typed array a @comptime block returns is the same typed array at run time: its class, its bytes, and
// for a view its offset and its buffer's length, and it reads and writes like one built at run time.

import { Buffer } from "std/core/buffer";

function sum(xs: Readonly<Span<uint8>>): number {
	let total = 0;
	for (let i = 0; i < xs.length; i++) total += xs[i];
	return total;
}

const bytes = @comptime {
	const made = new Uint8Array(3);
	made[1] = 7;
	return made;
};
console.log(`bytes ${bytes.length} ${bytes.join(",")} sum ${sum(bytes)}`);

const decoded = @comptime { return Buffer.fromString("abcd", "hex"); };
console.log(`buffer ${decoded.length} ${decoded.join(",")} ${decoded instanceof Buffer}`);

const view = @comptime {
	const whole = new Int16Array(4);
	whole[2] = 300;
	whole[3] = -2;
	return whole.subarray(2);
};
console.log(`view ${view.length} ${view.byteOffset} ${view.buffer.byteLength} ${view.join(",")}`);

bytes[0] = 9;
const again = bytes.subarray(1);
console.log(`written ${bytes.join(",")} ${again.byteOffset}`);

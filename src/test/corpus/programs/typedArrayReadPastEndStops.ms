// @exit: 1
// @stdout: 7 9 4
// @xfail(danger): --danger drops bound checks, so the out-of-range index is undefined behaviour there, not an index error
// note: an element read of a Uint8Array or a Buffer inside the view gives its value, and a read past the end stops with the index error, as an array read does.

import { Buffer } from "std/core/buffer";

function at(bytes: Uint8Array, i: int32): number {
	return bytes[i];
}

function sumOf(buf: Buffer): number {
	let s = 0;
	for (let i = 0; i < buf.length; i++) s += buf[i];
	return s;
}

const bytes = new Uint8Array(4);
bytes[1] = 7;
bytes[3] = 2;
const buf = Buffer.alloc(4);
buf[0] = 4;
buf[2] = 5;
console.log(`${at(bytes, 1)} ${sumOf(buf)} ${bytes.length}`);
console.log(at(bytes, 4));

// @stdout: own 1,2,3,4,5,6,7,8 sum 36
// @stdout: shared 10 10 8 true sum 45
// @stdout: subarray 30,4,5,6 parent 30 offset 2 sum 45
// @stdout: width 2 1 2 floats 1.5
// @stdout: moved 0,0,9,0,0,0 true 1
// @stdout: slice 1,20,3,4 2 sum 23
// @stdout: over 0,0,0,0,7,0 3 2
// @stdout: copied 7,0 5 7
// @stdout: filled 10,9,9,4 set 10,1,2,4
// @stdout: empty 0 0 0 8 0 0 0
// @stdout: iterated 1
// @exit: 0

// A typed array keeps reading and writing the same bytes through every change of where they live: made by
// length it holds them itself; `buffer`, `subarray` and Buffer's `slice` share them through one ArrayBuffer;
// a view built over an ArrayBuffer, at an offset or of another element width reads that buffer; a copied
// ArrayBuffer is its own; and an empty view, made empty or cut at the end, reads nothing.

import { Buffer } from "std/core/buffer";

function sum(xs: Readonly<Span<uint8>>): number {
	let total = 0;
	for (let i = 0; i < xs.length; i++) total += xs[i];
	return total;
}

const u = new Uint8Array(8);
for (let i = 0; i < 8; i++) u[i] = (i + 1) as uint8;
console.log(`own ${u.join(",")} sum ${sum(u)}`);

const ab = u.buffer;
u[0] = 10;
console.log(`shared ${u[0]} ${new Uint8Array(ab)[0]} ${ab.byteLength} ${u.buffer === ab} sum ${sum(u)}`);

const tail = u.subarray(2, 6);
tail[0] = 30;
console.log(`subarray ${tail.join(",")} parent ${u[2]} offset ${tail.byteOffset} sum ${sum(tail)}`);

const words = new Uint16Array(ab, 4, 2);
words[0] = 0x0102;
const floats = new Float64Array(new ArrayBuffer(16), 8, 1);
floats[0] = 1.5;
console.log(`width ${u[4]} ${u[5]} ${words.length} floats ${new Float64Array(floats.buffer)[1]}`);

const fresh = new Uint8Array(6);
const part = fresh.subarray(1, 3);
part[1] = 9;
console.log(`moved ${fresh.join(",")} ${fresh.buffer === part.buffer} ${part.byteOffset}`);

const b = Buffer.from([1, 2, 3, 4]);
const s = b.slice(1, 3);
s[0] = 20;
console.log(`slice ${b.join(",")} ${s.length} sum ${sum(s)}`);

const store = new ArrayBuffer(6);
const over = new Buffer(store, 2, 3);
over[2] = 7;
console.log(`over ${new Uint8Array(store).join(",")} ${over.length} ${over.byteOffset}`);

const copy = store.slice(4);
new Uint8Array(store)[5] = 5;
console.log(`copied ${new Uint8Array(copy).join(",")} ${new Uint8Array(store)[5]} ${sum(new Uint8Array(copy))}`);

const head = u.subarray(0, 4);
head.fill(9, 1, 3);
const into = new Uint8Array(4);
into.set(head);
into.set([1, 2], 1);
console.log(`filled ${head.join(",")} set ${into.join(",")}`);

const empty = new Uint8Array(0);
const atEnd = u.subarray(8);
const onEmpty = new Uint8Array(new ArrayBuffer(0));
console.log(`empty ${sum(empty)} ${empty.buffer.byteLength} ${atEnd.length} ${atEnd.byteOffset} ${sum(atEnd)} ${onEmpty.length} ${sum(onEmpty)}`);

let seen = 0;
for (const x of tail) seen += x;
for (const x of new Uint8Array(ab, 6)) seen -= x;
console.log(`iterated ${seen}`);

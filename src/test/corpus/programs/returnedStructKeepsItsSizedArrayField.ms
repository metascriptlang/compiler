// @stdout: loop 0,1,2,3
// @stdout: index 0,9,0,0
// @stdout: int32 5 6
// @stdout: nested 7 0,0,4,0
// @stdout: twice 0,0,0,9
// @stdout: stored 0,5,0,0
// @stdout: local 1,2,3,4
// @stdout: field 3,3,3,3
// @stdout: sha ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
// @exit: 0

import { sha256 } from "std/crypto/sha256";

struct Digest { bytes: uint8[4]; }
struct Pair { v: int32[2]; }
struct Outer { inner: Digest; tag: int32; }
class Holder { digest: Digest; constructor() { this.digest = { bytes: [3, 3, 3, 3] }; } }

function text(d: Digest): string {
	return `${d.bytes[0]},${d.bytes[1]},${d.bytes[2]},${d.bytes[3]}`;
}

function byLoop(): Digest {
	let d: Digest = { bytes: [0, 0, 0, 0] };
	for (let i = 0; i < 4; i++) { d.bytes[i] = i as uint8; }
	return d;
}

function byIndex(at: int32): Digest {
	let d: Digest = { bytes: [0, 0, 0, 0] };
	d.bytes[at] = 9;
	return d;
}

function pair(at: int32): Pair {
	let p: Pair = { v: [0, 0] };
	p.v[at] = 5;
	p.v[1 - at] = 6;
	return p;
}

function nested(at: int32): Outer {
	let o: Outer = { inner: { bytes: [0, 0, 0, 0] }, tag: 7 };
	o.inner.bytes[at] = 4;
	return o;
}

function again(at: int32): Digest {
	return byIndex(at);
}

function kept(): string {
	const d: Digest = { bytes: [1, 2, 3, 4] };
	return text(d);
}

console.log(`loop ${text(byLoop())}`);
console.log(`index ${text(byIndex(1))}`);
const p = pair(0);
console.log(`int32 ${p.v[0]} ${p.v[1]}`);
const o = nested(2);
console.log(`nested ${o.tag} ${text(o.inner)}`);
console.log(`twice ${text(again(3))}`);
const stored: Digest[] = [];
stored.push(byIndex(1));
stored[0].bytes[1] = 5;
console.log(`stored ${text(stored[0])}`);
console.log(`local ${kept()}`);
const h = new Holder();
console.log(`field ${text(h.digest)}`);
console.log(`sha ${sha256("abc".asBytes()).toHex()}`);

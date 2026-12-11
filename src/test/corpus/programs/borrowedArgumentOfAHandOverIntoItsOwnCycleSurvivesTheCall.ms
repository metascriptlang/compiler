// @stdout: u1 freed 0 seen 7
// @stdout: u1 after a later collection freed 1
// @stdout: u4 freed 0 seen 7
// @stdout: u4 after a later collection freed 2
// @skip-js: onDestroy does not run on JS
// note: a callee that takes a cyclic value as a `sink` parameter and stores it in a graph a borrowed argument reaches keeps the value until it returns, so a collection inside the call does not free the cycle under the borrow: before, C and the Raiser freed it inside the call (`freed 1` at the first print) and the read of `x.tag` was a heap-use-after-free under SAN. u1 is `link(b, b)` after b was registered as a cycle root, u4 reaches the borrowed argument only through the cycle. NIM-REF AN-47.

import { collectCycles } from "std/runtime";

let freed = 0;
let seen = 0;
class Bag {
	items: Bag[] = [];
	tag: int32 = 7;
	onDestroy(): void { freed = freed + 1; }
}
class Holder { b: Bag | null = null; }

function link(x: Bag, sink y: Bag): void { x.items.push(y); collectCycles(); seen += x.tag; }
function register(h: Holder, b: Bag): void { h.b = b; h.b = null; }
function u1(): void { const b = new Bag(); const h = new Holder(); register(h, b); link(b, b); }
function u4(): void { const a = new Bag(); const b = new Bag(); const h = new Holder(); register(h, b); b.items.push(a); link(b.items[0], b); }

u1();
console.log(`u1 freed ${freed} seen ${seen}`);
collectCycles();
console.log(`u1 after a later collection freed ${freed}`);
freed = 0;
seen = 0;
u4();
console.log(`u4 freed ${freed} seen ${seen}`);
collectCycles();
console.log(`u4 after a later collection freed ${freed}`);

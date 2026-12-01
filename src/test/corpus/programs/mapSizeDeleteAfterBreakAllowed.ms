// @stdout: delete after break ok 2 left
// @stdout: set delete after break ok 1 left
// @stdout: hash delete after break ok 1 left
// note: a break leaves the loop before the size check, so a delete made on the way out is allowed, as in the reference where the check follows the yield

import { HashMap } from "std/core/struct";

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
m.set("c", 3);
for (const [k, _v] of m) {
	m.delete(k);
	break;
}
console.log(`delete after break ok ${m.size} left`);

const s = new Set<int32>();
s.add(1);
s.add(2);
for (const x of s) {
	s.delete(x);
	break;
}
console.log(`set delete after break ok ${s.size} left`);

const h = new HashMap<string, int32>();
h.set("a", 1);
h.set("b", 2);
for (const [k, _v] of h) {
	h.delete(k);
	break;
}
console.log(`hash delete after break ok ${h.size} left`);

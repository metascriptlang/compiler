// @stdout: pairs a=2 b=3 c=4
// @stdout: set 1 2 3
// @stdout: hash a=11
// @stdout: re-add 1 2 3
// note: setting the value of an existing key, or adding a member the set already holds, keeps the size, so the walk goes on, as the reference allows

import { HashMap } from "std/core/struct";

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
m.set("c", 3);
let line = "pairs";
for (const [k, v] of m) {
	m.set(k, v + 1);
	line = `${line} ${k}=${m.get(k)}`;
}
console.log(line);

const s = new Set<int32>();
s.add(1); s.add(2); s.add(3);
let seen = "set";
for (const x of s) {
	seen = `${seen} ${x}`;
}
console.log(seen);

const h = new HashMap<string, int32>();
h.set("a", 1);
for (const [k, v] of h) {
	h.set(k, v + 10);
	console.log(`hash ${k}=${h.get(k)}`);
}

let again = "re-add";
for (const x of s) {
	s.add(x);
	again = `${again} ${x}`;
}
console.log(again);

// @exit: 1
// @stdout: visited a
// @stdout: Error: unreachable: the size of the map changed while iterating over it
// note: deleting a key while a for-of walks a HashMap stops the program

import { HashMap } from "std/core/struct";

const h = new HashMap<string, int32>();
h.set("a", 1);
h.set("b", 2);
for (const [k, _v] of h) {
	console.log(`visited ${k}`);
	h.delete("b");
}
console.log("SHOULD-NOT-REACH");

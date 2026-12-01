// @exit: 1
// @stdout: visited 1
// @stdout: Error: unreachable: the size of the set changed while iterating over it
// note: adding a member while a for-of walks a HashSet stops the program

import { HashSet } from "std/core/struct";

const h = new HashSet<int32>();
h.add(1);
for (const x of h) {
	console.log(`visited ${x}`);
	h.add(x + 10);
}
console.log("SHOULD-NOT-REACH");

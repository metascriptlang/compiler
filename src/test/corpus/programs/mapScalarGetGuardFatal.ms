// @maxrss: 30
// @stdout: scalar-get-guard armed
// @exit: 2
// @skip-js: C-only by design, not a backend gap: the `writing` flag is the C and Raiser map's guard state; js binds Map to the native global, which has no such field.
// note: A get of a scalar-keyed Map runs natively after the std wrapper's guard, so a forced `writing` must still end in `fatal error: concurrent map read and map write` and exit 2, as on C.

import { Map } from "std/core/struct";

function main(): void {
	const m = new Map<int64, int64>();
	m.set(1, 10);
	console.log("scalar-get-guard armed");
	m.writing = true;
	const v = m.get(1);
	console.log(`SHOULD-NOT-REACH ${v}`);
}
main();

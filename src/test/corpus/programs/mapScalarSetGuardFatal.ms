// @maxrss: 30
// @stdout: scalar-set-guard armed
// @exit: 2
// @skip-js: C-only by design, not a backend gap: the `writing` flag is the C and Raiser map's guard state; js binds Map to the native global, which has no such field.
// note: The Raiser sets an existing scalar-keyed entry in one native call, which declines while `writing` is set so the std body raises the guard. A set of an existing key under a forced `writing` must still end in `fatal error: concurrent map writes` and exit 2, as on C.

import { Map } from "std/core/struct";

function main(): void {
	const m = new Map<int64, int64>();
	m.set(1, 10);
	console.log("scalar-set-guard armed");
	m.writing = true;
	m.set(1, 20);
	console.log("SHOULD-NOT-REACH");
}
main();

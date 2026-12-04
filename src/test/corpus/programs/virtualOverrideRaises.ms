// @exit: 1
// @stdout: ok 3
// @stdout: caught boom from Deep
// @stdout: Error: unhandled exception: boom from Deep
// @skip-js: node reports the uncaught error with its own stack trace on stderr, and parity compares merged stdout+stderr (sibling of 872)
// note: an override that raises through a call on the base type reports the same error text and ends the program with the same exit on C and on the Raiser, after a catch in the caller saw the same error first.
class Base {
	run(n: int32): int32 { return n; }
}
class Plain extends Base {
	run(n: int32): int32 { return n + 1; }
}
class Deep extends Base {
	run(n: int32): int32 {
		if (n > 1) throw new Error("boom from Deep");
		return n;
	}
}
function viaBase(b: Base, n: int32): int32 {
	return b.run(n);
}
console.log("ok", viaBase(new Plain(), 2));
try {
	viaBase(new Deep(), 2);
} catch (e) {
	console.log("caught", (e as Error).message);
}
viaBase(new Deep(), 5);

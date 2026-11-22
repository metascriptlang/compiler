// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: capture 21 42
// @stdout: field 14 14
// @stdout: hook 1 destroyed 0
// @stdout: hook 2 destroyed 1
// @stdout: finally 3 3
// note: a closure call and a plain recursive call keep the values they had before the call frame work: a captured local, a closure stored in a field, an env holding an object with a destroy hook, and a recursion inside try/finally.
class Tracked {
	n: int32;
	constructor(n: int32) { this.n = n; }
}

let destroyed: int32 = 0;

function onDestroy(this t: Tracked): void { destroyed += 1; }

function makeScale(k: int32): (x: int32) => int32 {
	return (x: int32): int32 => x * k;
}

function makeReader(t: Tracked): (x: int32) => int32 {
	return (x: int32): int32 => x + t.n;
}

interface Holder {
	f: (x: int32) => int32;
}

let unwound: int32 = 0;

function descend(n: int32): int32 {
	try {
		if (n == 0) return 0;
		return 1 + descend(n - 1);
	} finally {
		unwound += 1;
	}
}

const triple = makeScale(3);
console.log("capture " + triple(7).toString() + " " + makeScale(2)(21).toString());

const holder: Holder = { f: makeScale(2) };
console.log("field " + holder.f(7).toString() + " " + holder.f(7).toString());

{
	const read = makeReader(new Tracked(5));
	console.log("hook 1 destroyed " + destroyed.toString());
	read(1);
}
console.log("hook 2 destroyed " + destroyed.toString());

console.log("finally " + descend(3).toString() + " " + (unwound - 1).toString());

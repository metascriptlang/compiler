// @stdout: 1:2;2:4;
// @skip-js: onDestroy runs where the DRC runs; JS has no destructors
// note: a destroy hook that calls a function returning a struct runs on the Raiser's call and return paths and gets the struct whole.

struct Probe { id: int64 }
struct Twice { a: int64; b: int64 }
let log = "";

function twice(p: Probe): Twice {
	return { a: p.id, b: p.id * 2 };
}

function onDestroy(this p: Probe): void {
	const t = twice(p);
	log += t.a.toString() + ":" + t.b.toString() + ";";
}

function scope(id: int64): void {
	const p: Probe = { id };
	if (p.id < 0) console.log("unreached");
}

scope(1);
scope(2);
console.log(log);

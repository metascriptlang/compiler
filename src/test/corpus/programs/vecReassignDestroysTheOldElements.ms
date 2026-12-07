// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: empty
// @stdout: destroy v1
// @stdout: destroy v2
// @stdout: more
// @stdout: fresh
// @stdout: destroy w1
// @stdout: destroy w2
// @stdout: local
// @stdout: destroy x0
// @stdout: end
// @stdout: destroy x1
// @stdout: from
// @stdout: destroy y1
// @stdout: destroy z1
// @stdout: field
// @stdout: destroy f1
// @stdout: destroy f2
// @stdout: global
// @stdout: destroy g1
// @stdout: end
// @stdout: destroy f3
// note: assigning a whole Vec of hooked structs to a local, a class field or a global, from an empty literal, a literal or another Vec, runs the destroy hook on every element the old Vec held, in index order, on C and the Raiser alike.
struct B { name: string }
function onDestroy(this ref b: B): void { console.log("destroy " + b.name); }
function mk(s: string): B { return { name: s }; }

function reassign(): void {
	let v: Vec<B> = [mk("v1"), mk("v2")];
	console.log("empty");
	v = [];
	console.log("more");
	v = [mk("w1"), mk("w2")];
	console.log("fresh");
	v = [mk("x0")];
	console.log("local");
	v = [mk("x1")];
	console.log("end");
}
class Box { items: Vec<B> = []; }
let held: Vec<B> = [mk("g1")];
function intoPlaces(): void {
	const bx = new Box();
	bx.items.push(mk("f1"));
	bx.items.push(mk("f2"));
	console.log("field");
	bx.items = [mk("f3")];
	console.log("global");
	held = [];
	console.log("end");
}
function fromLocal(): void {
	let v: Vec<B> = [mk("y1")];
	const other: Vec<B> = [mk("z1")];
	console.log("from");
	v = other;
}
reassign();
fromLocal();
intoPlaces();

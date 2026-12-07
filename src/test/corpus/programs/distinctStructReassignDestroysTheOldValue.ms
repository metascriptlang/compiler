// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: r2
// @stdout: close 1
// @stdout: r3
// @stdout: close 2
// @stdout: loop
// @stdout: close 3
// @stdout: close 4
// @stdout: same
// @stdout: close 5
// @stdout: end
// @stdout: close 5
// @stdout: named
// @stdout: close 6
// @stdout: end
// @stdout: close 7
// note: reassigning a variable of a distinct type over a struct runs the user destroy hook on the value it held, once, before the new value takes its place, on C and the Raiser alike.
struct Plain { id: int32 }
struct Named { id: int32; name: string }
type Handle = distinct Plain;
type NamedHandle = distinct Named;
type Moving = distinct Plain;
function onDestroy(this h: Handle): void { console.log("close " + (h as Plain).id.toString()); }
function onDestroy(this h: NamedHandle): void { console.log("close " + (h as Named).id.toString()); }
function onMove(this ref dest: Moving, src: Moving): void { console.log("move " + (src as Plain).id.toString()); }
function onDestroy(this h: Moving): void { console.log("gone " + (h as Plain).id.toString()); }
function mkMoving(id: int32): Moving { const p: Plain = { id: id }; return p as Moving; }
function mk(id: int32): Handle { const p: Plain = { id: id }; return p as Handle; }
function mkNamed(id: int32): NamedHandle { const p: Named = { id: id, name: "n" + id.toString() }; return p as NamedHandle; }

function plain(): void {
	let h = mk(1);
	console.log("r2");
	h = mk(2);
	console.log("r3");
	h = mk(3);
	console.log("loop");
	for (let i = 0; i < 2; i += 1) h = mk(4 + i);
	console.log("same");
	h = mk(5);
	console.log("end");
}
function named(): void {
	let h = mkNamed(6);
	console.log("named");
	h = mkNamed(7);
	console.log("end");
}
function moving(): void {
	let h = mkMoving(8);
	console.log("moving");
	h = mkMoving(9);
	console.log("end");
}
plain();
named();
moving();

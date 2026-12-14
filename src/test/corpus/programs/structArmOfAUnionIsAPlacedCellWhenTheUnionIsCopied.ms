// @stdout: p2:2 s1 p4:4 6,7 s9
// @stdout: p6:6,s7,p8:8,
// note: a struct literal written into a union that has a string arm is the arm's own cell, so copying the union reaches the arm by its address: a struct with a string, a struct of scalars, and an iterator over the struct with a string.

struct Pt { x: int32; label: string; }
struct Xy { a: int32; b: int32; }

function mk(i: int32): Pt | string { if (i % 2 == 0) { return { x: i, label: "p" + String(i) }; } return "s" + String(i); }
function mkXy(i: int32): Xy | string { if (i % 2 == 0) { return { a: i, b: i + 1 }; } return "s" + String(i); }
function show(u: Pt | string): string { return typeof u === "string" ? u : u.label + ":" + String(u.x); }
function showXy(u: Xy | string): string { return typeof u === "string" ? u : String(u.a) + "," + String(u.b); }

const y = mk(2);
let z: Pt | string = mk(1);
const first = show(y);
const second = show(z);
z = y;
const copied = show(z);
let w: Pt | string = "x";
w = mk(4);
const xy = mkXy(6);
let v: Xy | string = mkXy(1);
v = xy;
let t: Xy | string = mkXy(8);
t = mkXy(9);
console.log(first + " " + second + " " + show(w) + " " + showXy(v) + " " + showXy(t));

function* gen(n: int32): Iterator<Pt | string> {
	for (let i: int32 = 0; i < n; i++) { if (i % 2 == 0) { yield { x: i + 6, label: "p" + String(i + 6) }; } else { yield "s" + String(i + 6); } }
}
let s = "";
const it = gen(3);
let r = it.next();
while (!r.done) { s += show(r.value) + ","; r = it.next(); }
console.log(s);

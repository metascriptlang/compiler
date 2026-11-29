// @stdout: param 93 99 | receiver 99 93 | out 93 99 | field 93 p7 | element 93 | operator -99 -93
// A `ref` or `out` argument is the place itself when a later argument of the same call calls a function:
// the callee's write reaches the variable, field or element, never a temporary taken to order the operands.
struct P { x: int64; name: string; }
function bumpR(ref n: int64, k: int64): void { n = n - k; }
function bump(this ref n: int64, k: int64): void { n = n - k; }
function setO(out n: int64, k: int64): void { n = 100 - k; }
function tag(ref s: string, k: int64): void { s = s + String(k); }
function `**=`(this ref a: int64, b: int64): void { a = b - a; }
function id(x: int64): int64 { return x; }
function one(): int64 { return String(id(7)).length as int64; }
let g: int64 = 100;
let h: int64 = 100;
let o: int64 = 0;
let w: int64 = 100;
let p: P = { x: 100, name: "p" };
function run(): void {
	bumpR(g, id(7));
	h.bump(one());
	let l: int64 = 100;
	bumpR(l, one());
	let m: int64 = 100;
	m.bump(id(7));
	setO(out o, id(7));
	let q: int64 = 0;
	setO(out q, one());
	bumpR(p.x, id(7));
	tag(p.name, id(7));
	const xs: int64[] = [100, 100];
	bumpR(xs[1], id(7));
	w **= one();
	let v: int64 = 100;
	v **= id(7);
	console.log(`param ${g} ${l} | receiver ${h} ${m} | out ${o} ${q} | field ${p.x} ${p.name} | element ${xs[1]} | operator ${w} ${v}`);
}
run();

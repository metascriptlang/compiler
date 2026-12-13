// @stdout: cast 1 1 2|narrowed 1 1 2|upcast 1 1 2|element 1 1 2|and 1 true 2
class Box {
	v: float64 = 1;
}
class Pair {
	a: float64 = 0;
}
class Base {
	n: float64 = 1;
}
class Derived extends Base {
	k: float64 = 0;
}
function two(a: float64, b: float64): string {
	return `${a} ${b}`;
}
function withTest(a: float64, b: boolean): string {
	return `${a} ${b}`;
}
let flag = true;
const c = new Box();
const cast = two(c.v, flag ? (c as Box).v++ : 0);
let w: Box | Pair = new Box();
let narrowed = "";
if (w instanceof Box) {
	narrowed = two(w.v, flag ? w.v++ : 0) + ` ${w.v}`;
}
const d = new Derived();
const upcast = two(d.n, flag ? (d as Base).n++ : 0);
const xs: float64[] = [1, 2];
const element = two(xs[0], flag ? (xs as float64[])[0]++ : 0);
const e = new Derived();
const and = withTest(e.n, flag && (e as Base).n++ > 0);
console.log(`cast ${cast} ${c.v}|narrowed ${narrowed}|upcast ${upcast} ${d.n}`
	+ `|element ${element} ${xs[0]}|and ${and} ${e.n}`);

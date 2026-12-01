// @stdout: 1.5 null null
// @stdout: 2.5 null null true 3
// @stdout: 8 true 1.5 7 false
// @stdout: 0 -7 false | null -7 false
// @stdout: 4 null 2 9
// note: a class or struct field of a scalar `T | null` holds its value and whether it is present in the field itself, as C lays `Maybe<T>`; null, zero and false stay apart, a struct copy keeps both, a subclass reads the base's fields.

class Box2 {
	a: number | null = null;
	n: int32 | null = null;
	b: boolean | null = null;
}

class Sub extends Box2 {
	extra: number | null = 9;
}

struct Pt { x: number | null; k: int8; f: boolean | null }

function fieldRW(o: Box2, x: number): number {
	o.a = x;
	const v = o.a;
	return v == null ? -1 : v;
}

const o = new Box2();
console.log(fieldRW(o, 1.5), o.n, o.b);

const p: Pt = { x: 2.5, k: 3, f: null };
let q = p;
q.x = null;
q.f = true;
console.log(p.x, p.f, q.x, q.f, p.k);

o.n = 7;
o.b = false;
const v = o.n;
console.log(v != null ? v + 1 : -1, o.b == false, o.a, o.n, o.b);

const z = new Box2();
z.a = 0;
z.n = -7;
z.b = false;
const zeros = `${z.a} ${z.n} ${z.b}`;
z.a = null;
console.log(zeros, "|", z.a, z.n, z.b);

const s = new Sub();
s.a = 4;
s.n = 2;
const base: Box2 = s;
console.log(base.a, base.b, s.n, s.extra);

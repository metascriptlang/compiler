// @stdout: <1> <2> 3 <4> [5]
// @stdout: <1> 2 a! b! 6 7
// @stdout: <3> 2 6 <4> 2 <6>
// A function stored where no type is written takes the function's type, as an untyped
// variable does: a class field, static or not, and a parameter with a default, on a
// function, a method, a constructor and an arrow. A parameter with any default takes the
// default's type. Before, the field emitted invalid C (a plain function assigned to a
// closure slot) and every untyped defaulted parameter reached codegen untyped
// ("unresolved type (kind=48) reached codegen").
function plain(v: int32): string { return `<${v}>`; }

class C { f = plain; n = 3; static s = plain; }
const c = new C();
const g = c.f;
const first = `${c.f(1)} ${g(2)} ${c.n} ${C.s(4)}`;
c.f = (v: int32): string => `[${v}]`;
console.log(first, c.f(5));

function q(h = plain): string { return h(1); }
function inc(n = 1): int32 { return n + 1; }
function bang(s = "a"): string { return s + "!"; }
function sum(x: int32, y = x * 2): int32 { return x + y; }
console.log(q(), inc(), bang(), bang("b"), sum(2), sum(3, 4));

class K {
	v: string;
	constructor(h = plain) { this.v = h(3); }
	m(n = 1): string { return `${n + 1}`; }
	k(h = plain): string { return h(4); }
}
const k = new K();
const a = (n = 2): string => `${n}`;
const b = (h = plain): string => h(6);
console.log(k.v, k.m(), k.m(5), k.k(), a(), b());

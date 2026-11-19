// @stdout: x! x!
// @stdout: y y
// @stdout: y? x? x?
// @stdout: s 1
// @stdout: x! a
// @stdout: n n
// note: an object value that is no member of a union but a structural subtype of one is stored as that member, the most specific when several take it, in every fit position. Covered: the narrowed shape of `satisfies U` into Readonly<U> (argument, initializer), a longer named object type into a writable U (argument, return, assignment, array element), a member chosen so `in` still sees the longer member's field (also when the members are unrelated to each other, and the first declared when they have the same fields), and a union whose member is such a subtype.
type A = { kind: "a"; n: number };
type B = { kind: "b"; mode: "x" | "y"; on: boolean };
type C = { kind: "b"; mode: "x" | "y"; on: boolean; extra: number };
type U = A | B;
type P = { a: number };
type Q = { a: number; b: string };
type R = { a: number; b: string; c: boolean };
type V = P | Q;
type M1 = { k: "x" | "y" };
type M2 = { k: "x" | "z"; n: number };
type T1 = { k: "x" | "y"; n: number };
type T2 = { k: "x" | "z"; n: number };

function rd(u: Readonly<U>): string {
	if (u.kind == "a") return "a";
	return u.mode + (u.on ? "!" : "?");
}

function mut(u: U): string {
	if (u.kind == "a") return "a";
	u.mode = "y";
	return u.mode;
}

function mk(): U {
	const c: C = { kind: "b", mode: "y", on: false, extra: 2 };
	return c;
}

function has(v: Readonly<V>): string {
	if ("b" in v) return v.b;
	return "none";
}

function longer(w: Readonly<M1 | M2>): string {
	return "n" in w ? "n" : "none";
}

function either(w: Readonly<T1 | T2>): string {
	return "n" in w ? "n" : "none";
}

function pick(first: boolean): C | A {
	if (first) return { kind: "b", mode: "x", on: true, extra: 4 };
	return { kind: "a", n: 1 };
}

const u = { kind: "b", mode: "x", on: true } satisfies U;
const r: Readonly<U> = u;
console.log(rd(u), rd(r));
const c: C = { kind: "b", mode: "x", on: true, extra: 1 };
console.log(mut(c), c.mode);
let w: U = { kind: "a", n: 1 };
const c2: C = { kind: "b", mode: "x", on: false, extra: 3 };
w = c2;
const arr: U[] = [c2];
console.log(rd(mk()), rd(w), rd(arr[0]));
const big: R = { a: 1, b: "s", c: true };
console.log(has(big), big.a);
console.log(rd(pick(true)), rd(pick(false)));
const tied: { k: "x"; n: number } = { k: "x", n: 1 };
console.log(longer(tied), either(tied));

// @stdout: 7 11 | 7 11 | 7 11
// note: an override reached through a variable typed as a union of two classes of one hierarchy, through a base-typed local assigned from a derived one, and through a closure's captured base-typed value runs the override of the object's class. Same output on every lane.
class A {
	n(): int32 { return 1; }
}
class B extends A {
	n(): int32 { return 7; }
}
class C extends A {
	n(): int32 { return 11; }
}
const u: B | C = new C();
const u2: B | C = new B();
let base: A = new B();
const getBase = (): A => base;
const first = base.n();
base = new C();
console.log(u2.n() + " " + u.n(), "|", first + " " + getBase().n(), "|", (new B() as A).n() + " " + (new C() as A).n());

// @stdout: base 1 sub 2 | base 1 sub 2 | base 1 sub 2
// note: a receiver whose class is the base class itself falls through every override test to the base method, a subclass instance reached through the base type, a base-typed parameter and an array element runs its override, and the base method called through `this` of an inherited method dispatches too. Same output on every lane.
class Base {
	tag(): string { return "base 1"; }
	viaThis(): string { return this.tag(); }
}
class Sub extends Base {
	tag(): string { return "sub 2"; }
}
function pick(b: Base): string { return b.tag(); }
const b = new Base();
const s = new Sub();
const held: Base[] = [b, s];
console.log(b.tag() + " " + s.tag(), "|", pick(b) + " " + pick(s), "|", held[0].viaThis() + " " + held[1].viaThis());

// @stdout: A:1,2,3
// @stdout: B:1,2 <- A:1,2,3
// @stdout: C:1 <- B:1,2 <- A:1,2,3
// @stdout: C:1 <- B:1,2 <- A:1,2,3
class A { m(x: int32, y: int32, z: int32): string { return `A:${x},${y},${z}`; } }
class B extends A { m(x: int32, y: int32): string { return `B:${x},${y} <- ${super.m(x, y, 3)}`; } }
class C extends B { m(x: int32): string { return `C:${x} <- ${super.m(x, 2)}`; } }
const a: A = new A();
const b: A = new B();
const c: A = new C();
console.log(a.m(1, 2, 3));
console.log(b.m(1, 2, 3));
console.log(c.m(1, 2, 3));
const cc: B = new C();
console.log(cc.m(1, 2));

// @stdout: A 1 2 3
// @stdout: B 1 2
// @stdout: C 1
// @stdout: A 1 2 3
// @stdout: B 1 2
// @stdout: C 1
// @stdout: B 1 2
// @stdout: C 1
// @stdout: C 1
class A { m(x: int32, y: int32, z: int32): string { return `A ${x} ${y} ${z}`; } }
class B extends A { m(x: int32, y: int32): string { return `B ${x} ${y}`; } }
class C extends B { m(x: int32): string { return `C ${x}`; } }

const a1: A = new A();
const a2: A = new B();
const a3: A = new C();
console.log(a1.m(1, 2, 3));
console.log(a2.m(1, 2, 3));
console.log(a3.m(1, 2, 3));
const b1: B = new B();
const b2: B = new C();
console.log(new A().m(1, 2, 3));
console.log(b1.m(1, 2));
console.log(b2.m(1, 2));
console.log(new B().m(1, 2));
console.log(new C().m(1));
const c: C = new C();
console.log(c.m(1));

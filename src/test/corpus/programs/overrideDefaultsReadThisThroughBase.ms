// @skip-js: the callee does not evaluate a default; a call typed as the base passes none; card 2026-10-20-an-override-with-fewer-or-defaulted-params-breaks-the-dispatcher
// @stdout: 10 3 5
// @stdout: 10 3 5
// @stdout: 10 3 5
// @stdout: 10 7 20
class A { run(x: int32): string { return `A${x}`; } }
class B extends A {
	base: int32 = 10;
	step: int32 = 3;
	run(x: int32, p: int32 = this.step, q: int32 = this.base / 2): string { return `${this.base} ${p} ${q}`; }
}
class C extends B {
	run(x: int32, p: int32 = this.step * 2 + 1, q: int32 = this.base * 2): string { return `${this.base} ${p} ${q}`; }
}
const viaA: A = new B();
console.log(viaA.run(1));
const viaB: B = new B();
console.log(viaB.run(1));
const viaBToC: B = new C();
console.log(viaBToC.run(1));
const viaAToC: A = new C();
console.log(viaAToC.run(1));

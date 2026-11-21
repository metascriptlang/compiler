// @stdout: none 8
// @stdout: one 6
// @stdout: instance 5
// @exit: 0
// note: a static method of an actor is a plain function, as a class's is (old compiler on C: it became a message proxy that read its first argument as a pid, a compiler crash with no parameter and a send to that pid with one)

actor A {
	n: int32 = 5;
	static none(): int32 { return 8; }
	static twice(x: int32): int32 { return x * 2; }
	read(): int32 { return this.n; }
}

console.log(`none ${A.none()}`);
console.log(`one ${A.twice(3)}`);
const a = new A();
console.log(`instance ${await a.read()}`);

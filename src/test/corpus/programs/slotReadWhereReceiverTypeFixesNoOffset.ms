// @skip-js: object cells and their C offsets exist only on the native and Raiser backends
// note: a field read through an interface (its fields a leading prefix of each class) or through a union whose members hold it at one offset reads and writes the right bytes, on every backend and in danger.
// @stdout: iface: 3 7 4 70
// @stdout: bumped: 3 8 4 71
// @stdout: union: 7 70 7 70
// @stdout: unionWrite: 107 170 107 170
interface HasN {
	a: int8;
	n: int32;
}

class A implements HasN {
	a: int8 = 3;
	n: int32 = 7;
	x: int64 = 1000;
}

class B implements HasN {
	a: int8 = 4;
	n: int32 = 70;
}

class P {
	p: int8 = 1;
	n: int32 = 7;
	tail: int64 = 5;
}

class Q {
	p: int8 = 9;
	n: int32 = 70;
}

function readN(h: HasN): string {
	return `${h.a} ${h.n}`;
}

function bump(h: HasN): void {
	h.n = h.n + 1;
}

function unionN(u: P | Q): int32 {
	return u.n;
}

function unionAdd(u: P | Q): void {
	u.n = u.n + 100;
}

const a = new A();
const b = new B();
const p = new P();
const q = new Q();
console.log(`iface: ${readN(a)} ${readN(b)}`);
bump(a); bump(b);
console.log(`bumped: ${readN(a)} ${readN(b)}`);
console.log(`union: ${unionN(p)} ${unionN(q)} ${p.n} ${q.n}`);
unionAdd(p); unionAdd(q);
console.log(`unionWrite: ${unionN(p)} ${unionN(q)} ${p.n} ${q.n}`);

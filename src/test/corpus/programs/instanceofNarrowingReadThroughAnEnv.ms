// @stdout: arrow 5
// @stdout: nested 5 3
// @stdout: frame 5
class A { u: int32 = 1; }
class B extends A { v: int32 = 5; }
function arrow(): int32 {
	const o: A = new B();
	const g = (q: int32): int32 => (o instanceof B ? o.v : q);
	return g(3);
}
function nested(o: A, p: A): string {
	function g(x: A, q: int32): int32 { return x instanceof B ? x.v : q; }
	function h(q: int32): int32 { return o instanceof B ? o.v : q; }
	return `${h(3)} ${g(p, 3)}`;
}
async function frame(): Promise<int32> {
	const o: A = new B();
	await Promise.resolve(0);
	return o instanceof B ? o.v : 0;
}
console.log("arrow", arrow());
console.log("nested", nested(new B(), new A()));
console.log("frame", await frame());

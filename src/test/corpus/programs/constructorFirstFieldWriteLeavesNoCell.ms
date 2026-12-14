// @stdout: field 1
// @stdout: x3 3
// @stdout: 2 ab
// note: a constructor's first write of a generator, a struct with a string or an array into a class field leaves no cell behind
function* numbers(): Iterator<int32> {
	yield 1;
	yield 2;
}
class Holder {
	it: Iterator<int32>;
	constructor() {
		this.it = numbers();
	}
}
struct S { name: string; n: int32; }
function mk(n: int32): S { return { name: "x" + n.toString(), n: n }; }
class Named {
	s: S;
	constructor() {
		this.s = mk(3);
	}
}
class Listed {
	xs: string[];
	constructor() {
		this.xs = ["a" + "b", "c"];
	}
}
const holder = new Holder();
console.log("field", holder.it.next().value);
const named = new Named();
console.log(named.s.name, named.s.n);
const listed = new Listed();
console.log(listed.xs.length, listed.xs[0]);

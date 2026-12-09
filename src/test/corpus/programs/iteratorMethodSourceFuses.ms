// A generator method of a class is a for-of source (`items()` and the implicit `toItems()`), a helper-chain source
// and a consumer source like a generator function: the receiver is read once, an early exit closes the generator
// once and runs its finally, an overriding subclass is called through its own method, and super.items() reaches the base.
// @stdout: plain 45 45
// @stdout: chain 54 54
// @stdout: early 10
// @stdout: break 3 1
// @stdout: receiver 1 6
// @stdout: override 45 90
// @stdout: super 1,1,2,2,3,3
// @stdout: generic a,b
// @stdout: implicit 6 6
class Range {
	lo: number;
	hi: number;
	constructor(lo: number, hi: number) { this.lo = lo; this.hi = hi; }
	*items(): Iterator<number> { for (let i = this.lo; i < this.hi; i++) yield i; }
	*toItems(): Iterator<number> { for (let i = this.lo; i < this.hi; i++) yield i; }
}

class Twice extends Range {
	*items(): Iterator<number> { for (const x of super.items()) { yield x; yield x; } }
}

class Closing {
	n: number;
	cleaned: number = 0;
	constructor(n: number) { this.n = n; }
	*items(): Iterator<number> {
		try {
			for (let i = 0; i < this.n; i++) yield i;
		} finally {
			this.cleaned += 1;
		}
	}
}

class Box<T> {
	values: T[];
	constructor(values: T[]) { this.values = values; }
	*items(): Iterator<T> { for (let i = 0; i < this.values.length; i++) yield this.values[i]; }
}

function sumOf(r: Range): number {
	let s: number = 0;
	for (const x of r.items()) s += x;
	return s;
}

function sumNew(n: number): number {
	let s: number = 0;
	for (const x of new Range(0, n)) s += x;
	return s;
}

function chained(r: Range): number {
	let s: number = 0;
	for (const x of r.items().map((v: number): number => v * 2).filter((v: number): boolean => v % 3 != 0)) s += x;
	return s;
}

function reduced(r: Range): number {
	return r.items().map((v: number): number => v * 2).filter((v: number): boolean => v % 3 != 0).reduce((a: number, b: number): number => a + b, 0);
}

function firstBig(r: Range): number {
	for (const x of r.items()) {
		if (x >= 10) return x;
	}
	return -1;
}

function takeFirst(c: Closing): number {
	let s: number = 0;
	for (const x of c.items()) {
		s += x;
		if (x == 2) break;
	}
	return s;
}

let made = 0;
function fresh(): Range {
	made += 1;
	return new Range(1, 4);
}

function viaImplicit(r: Range): number {
	let s: number = 0;
	for (const x of r) s += x;
	return s;
}

console.log("plain", sumOf(new Range(0, 10)), sumNew(10));
console.log("chain", chained(new Range(0, 10)), reduced(new Range(0, 10)));
console.log("early", firstBig(new Range(0, 100)));
const c = new Closing(100);
console.log("break", takeFirst(c), c.cleaned);
let t: number = 0;
for (const x of fresh().items()) t += x;
console.log("receiver", made, t);
console.log("override", sumOf(new Range(0, 10)), sumOf(new Twice(0, 10)));
const supers: number[] = [];
for (const x of new Twice(1, 4).items()) supers.push(x);
console.log("super", supers.join(","));
const names: string[] = [];
for (const s of new Box<string>(["a", "b"]).items()) names.push(s);
console.log("generic", names.join(","));
console.log("implicit", viaImplicit(new Range(0, 4)), viaImplicit(new Range(1, 4)));

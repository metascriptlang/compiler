// A constructor that consumes an iterator runs its body where the `new` stood; a subclass, a constructor that lets `this` out and a plain constructor keep their call.
//
// @stdout: 16 20 6 33 sc:13:2 sc:2325:2
// @stdout: bag
// @stdout: 6 7 6 1

function* gen(n: int32): Iterator<int32> {
	for (let i: int32 = 0; i < n; i++) yield i;
}

class Bag {
	total: int32 = 0;
	count: int32 = 0;
	label: string = "bag";
	constructor(items: Iterator<int32>) {
		for (const x of items) {
			this.total += x;
			this.count += 1;
		}
	}
}

class Scaled {
	sum: int32 = 0;
	constructor(public name: string, scale: int32, items: Iterator<int32>) {
		for (const x of items) this.sum += x * scale;
		if (this.sum > 100) return;
		this.sum += 1;
	}
}

function show(b: Bag, k: int32): int32 {
	return b.total * k + b.count;
}

function f1(n: int32): int32 {
	const b = new Bag(gen(n).map((x) => x * 2));
	return b.total + b.count;
}

function f2(n: int32): int32 {
	return new Bag(gen(n).filter((x) => x % 2 == 0)).total;
}

function f3(n: int32): int32 {
	let b = new Bag(gen(1));
	b = new Bag(gen(n));
	return b.count;
}

function f4(n: int32): int32 {
	return show(new Bag(gen(n).map((x) => x + 1)), 5);
}

function f5(n: int32, scale: int32): string {
	const s = new Scaled("sc", scale, gen(n).map((x) => x + 1));
	return `${s.name}:${s.sum}:${s.name.length}`;
}

console.log(f1(4), f2(10), f3(6), f4(3), f5(3, 2), f5(30, 5));
console.log(new Bag(gen(5)).label);

class Base {
	n: int32 = 0;
	constructor(items: Iterator<int32>) {
		for (const x of items) this.n += x;
	}
}

class Derived extends Base {
	constructor(items: Iterator<int32>) {
		super(items);
		this.n += 1;
	}
}

const seen: Escapes[] = [];

class Escapes {
	n: int32 = 0;
	constructor(items: Iterator<int32>) {
		seen.push(this);
		for (const x of items) this.n += x;
	}
}

function hotBase(n: int32): int32 { return new Base(gen(n).map((x) => x)).n; }
function hotDerived(n: int32): int32 { return new Derived(gen(n).map((x) => x)).n; }

function hotEscapes(n: int32): int32 { return new Escapes(gen(n).map((x) => x)).n; }

console.log(hotBase(4), hotDerived(4), hotEscapes(4), seen.length);

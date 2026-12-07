// @stdout: field 4 null
// @stdout: method 5 null
// @stdout: nested 6 null
// note: an explicit move of a nullable class field hands the object over and leaves the field null, read directly, through a method on this, and one level deeper (inbox 2026-11-01-raiser-leaves-a-moved-field-holding-its-value)
class Leaf {
	n: number;
	constructor(n: number) { this.n = n; }
}

class Holder {
	leaf: Leaf | null = null;
	take(): Leaf | null { return move this.leaf; }
}

class Outer { inner: Holder = new Holder(); }

function show(label: string, got: Leaf | null, left: Leaf | null): void {
	console.log(`${label} ${got != null ? got.n : -1} ${left == null ? "null" : "kept"}`);
}

const h = new Holder();
h.leaf = new Leaf(4);
const got = move h.leaf;
show("field", got, h.leaf);

const m = new Holder();
m.leaf = new Leaf(5);
const taken = m.take();
show("method", taken, m.leaf);

const o = new Outer();
o.inner.leaf = new Leaf(6);
const deep = move o.inner.leaf;
show("nested", deep, o.inner.leaf);

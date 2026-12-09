// @stdout: for 1,2,3 spread 1,2 destr 5 6
// @stdout: names 0,2,4 6 1,3 9,8
// @stdout: nested 1,2,3,10,11
class Range {
	lo: int32;
	hi: int32;
	constructor(lo: int32, hi: int32) {
		this.lo = lo;
		this.hi = hi;
	}
	*[Symbol.iterator](): Generator<int32> {
		for (let i = this.lo; i < this.hi; i++) yield i;
	}
}

class Pairs {
	*[Symbol.iterator](): IterableIterator<[string, int32]> {
		yield ["a", 1];
		yield ["b", 2];
	}
}

function* evens(limit: int32): IterableIterator<int32> {
	for (let i: int32 = 0; i < limit; i += 2) yield i;
}

function drain(it: Generator<int32, void, undefined>): int32[] {
	const out: int32[] = [];
	for (const x of it) out.push(x);
	return out;
}

function wrap(it: IteratorObject<int32>): IteratorObject<int32> {
	return it.map((x: int32): int32 => x + 1);
}

const taken: int32[] = [];
for (const x of new Range(1, 4)) taken.push(x);
const [a, b] = new Range(5, 9);
console.log("for " + taken.join(",") + " spread " + [...new Range(1, 3)].join(",") + " destr " + a + " " + b);

const gen: Generator<int32> = evens(5);
const parts: string[] = [];
for (const [k, v] of new Pairs()) parts.push(k + v);
console.log("names " + drain(evens(5)).join(",") + " " + gen.toArray().length * 2 + " " + wrap(evens(3)).toArray().join(",") + " " + [9, 8].join(","));

const gens: Generator<int32>[] = [new Range(1, 4)[Symbol.iterator](), evens(1)];
const flat: int32[] = [];
for (const g of gens) for (const x of g) flat.push(x);
for (const x of new Range(10, 12)) flat.push(x);
console.log("nested " + flat.slice(0, 3).join(",") + "," + flat.slice(flat.length - 2).join(","));

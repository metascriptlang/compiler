// A throw inside a constructor that consumes an iterator reaches the caller's catch with no half-built instance kept.
//
// @stdout: 3 -1 -1 1

function* gen(n: int32): Iterator<int32> {
	for (let i: int32 = 0; i < n; i++) yield i;
}

class Risky {
	n: int32 = 0;
	tag: string = "r";
	constructor(items: Iterator<int32>) {
		for (const x of items) {
			if (x == 3) throw new Error("boom");
			this.n += x;
		}
	}
}

function g(limit: int32): int32 {
	try {
		const r = new Risky(gen(limit).map((x) => x));
		return r.n;
	} catch (e) {
		return -1;
	}
}

console.log(g(3), g(4), g(10), g(2));

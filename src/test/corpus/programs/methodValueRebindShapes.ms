// @stdout: 9 2
// @stdout: 5 6
// @stdout: 7 14 7 7
// call, apply and bind keep working when the method returns a struct, when the read sits in a generic
// function, a generator, a method of the same class and a closure.
struct Pair { a: int32; b: int32 }

class Maker {
	k: int32 = 4;
	pair(d: int32): Pair { return { a: this.k, b: d }; }
}

class Counter {
	n: number = 3;
	tick(): number { return this.n; }
	both(o: Counter): number { return this.tick.call(o) + this.tick.bind(o)(); }
}

function through<T>(x: T, c: Counter, o: Counter): number {
	return c.tick.call(o);
}

function* twice(c: Counter, o: Counter): Iterator<number> {
	yield c.tick.call(o);
	yield c.tick.bind(o)();
}

function main(): void {
	const m = new Maker();
	const n = new Maker();
	n.k = 9;
	const p = m.pair.call(n, 2);
	console.log(`${p.a} ${p.b}`);
	const q = m.pair.apply(n, [6]);
	const r = m.pair.bind(m)(5);
	console.log(`${r.a + 1} ${q.b}`);
	const a = new Counter();
	const b = new Counter();
	b.n = 7;
	let last: number = 0;
	for (const v of twice(a, b)) last = v;
	const cb = (): number => a.tick.call(b);
	console.log(`${through<string>("s", a, b)} ${a.both(b)} ${last} ${cb()}`);
}

main();

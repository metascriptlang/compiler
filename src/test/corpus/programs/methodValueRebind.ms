// @stdout: 7 10 7
// @stdout: 700 3 700 7
// @stdout: 5 6 9
// @stdout: 5
// @stdout: true false false false
// call, apply and bind run a method on the object they are given: the method comes from the receiver
// they were read on (an override included) and the object is `this`; bind makes a new function value
// each time, unequal to the method value and to another bind, as in TS.
class Counter {
	n: number = 3;
	tick(): number { return this.n; }
	add(a: number, b: number): number { return this.n + a + b; }
	static make(k: number): Counter { const c = new Counter(); c.n = k; return c; }
}

class Loud extends Counter {
	tick(): number { return this.n * 100; }
}

function main(): void {
	const a = new Counter();
	const b = new Counter();
	b.n = 7;
	const g = a.tick.bind(b);
	console.log(`${a.tick.call(b)} ${a.add.apply(b, [1, 2])} ${g()}`);
	const loud: Counter = new Loud();
	console.log(`${loud.tick.call(b)} ${a.tick.call(new Loud())} ${loud.tick.bind(b)()} ${a.tick.apply(b, [])}`);
	console.log(`${Counter.make.call(Counter, 5).n} ${Counter.make.apply(Counter, [6]).n} ${Counter.make.bind(Counter)(9).n}`);
	const f = (x: number): number => x + 1;
	console.log(f.call(null, 4));
	console.log(`${g === g} ${a.tick.bind(b) === a.tick.bind(b)} ${a.tick.bind(a) === a.tick} ${Counter.make.bind(Counter) === Counter.make.bind(Counter)}`);
}

main();

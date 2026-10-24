// @stdout: 3 3 3 7
// @stdout: true true true
// @stdout: 9
// A method read without a call is a function value that keeps its receiver, and two reads
// of one method on one object are the same function on every backend.
class Counter {
	n: number = 3;
	tick(): number { return this.n; }
	static make(): Counter { return new Counter(); }
}

function run(g: () => number): number { return g(); }

function main(): void {
	const a = new Counter();
	const b = new Counter();
	b.n = 7;
	const f = a.tick;
	console.log(`${f()} ${run(a.tick)} ${run(f)} ${run(b.tick)}`);
	console.log(`${a.tick === a.tick} ${f === a.tick} ${a.tick === b.tick}`);
	const mk = Counter.make;
	mk().n = 9;
	console.log(mk().n + 6);
}

main();

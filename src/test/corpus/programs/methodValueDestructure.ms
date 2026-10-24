// @stdout: 3 3 3 7 true true
// @stdout: 30 true false 3 30
// @stdout: 3
// Destructuring a method binds the method value `t.tick` reads, whether it is renamed, taken
// from a temporary or from a parameter pattern, and an override is chosen at the read.
class T {
	n: number = 3;
	tick(): number { return this.n; }
	add(k: number): number { return this.n + k; }
}

class U extends T {
	tick(): number { return this.n * 10; }
}

function run({ tick }: T): number { return tick(); }

function main(): void {
	const t = new T();
	const { tick } = t;
	const { tick: f, n, add } = t;
	console.log(`${tick()} ${f()} ${n} ${add(4)} ${tick === t.tick} ${f === t.tick}`);
	const u: T = new U();
	const { tick: g } = u;
	console.log(`${g()} ${g === u.tick} ${g === t.tick} ${run(t)} ${run(u)}`);
	const { tick: h } = new T();
	console.log(h());
}

main();

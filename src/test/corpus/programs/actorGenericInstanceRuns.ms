// @stdout: swapped 3
// @stdout: 4
// @stdout: hi
// @stdout: 7
// @stdout: 11
// @exit: 0
// note: a generic actor is instantiated per type argument and each instance is an ordinary actor (old compiler: internal error at the constructor)

struct Pair { a: int32; b: int32; }

actor Box<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	get(): T { return this.v; }
	swap(x: T): T { const old = this.v; this.v = x; return old; }
}

async function main(): Promise<void> {
	const a = new Box<int32>(3);
	const s = new Box<string>("hi");
	console.log(await a.get());
	console.log(`swapped ${await a.swap(4)}`);
	console.log(await a.get());
	console.log(await s.get());
	const b = new Box<int32>(7);
	console.log(await b.get());
	const p = new Box<Pair>({ a: 5, b: 6 });
	const got = await p.get();
	console.log(got.a + got.b);
}
await main();

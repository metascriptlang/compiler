// @stdout: total 108
// @stdout: pair 11
// @exit: 0
// note: a small value-layout argument (a nullable enum, a two-int64 struct) before a moved argument reaches the actor by its address (old compiler on C: the analyzer kept operand order by hoisting the address-of into a value temp, a clang error)

enum Kind { A, B }
struct Pair { a: int64; b: int64; }

actor Runner {
	total: int64 = 0;
	run(first: int64, kind: Kind | null, tail: Vec<uint8>): int64 {
		this.total += first + tail.length;
		if (kind !== null) { this.total += 100; }
		return this.total;
	}
	sum(p: Pair, tail: Vec<uint8>): int64 { return p.a + p.b + tail.length; }
}

async function main(): Promise<void> {
	const runner = new Runner();
	let tail: Vec<uint8> = [1, 2, 3];
	const total = await runner.run(5, Kind.A, move tail);
	console.log(`total ${total}`);
	let more: Vec<uint8> = [1, 2, 3, 4];
	const p: Pair = { a: 3, b: 4 };
	console.log(`pair ${await runner.sum(p, move more)}`);
}

await main();

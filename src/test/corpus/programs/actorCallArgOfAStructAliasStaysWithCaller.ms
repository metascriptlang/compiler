// @stdout: 1 vxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
// @stdout: 1 vxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
// @stdout: 1 vxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
// @stdout: sync 1 vxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
// @stdout: closure 1 vxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
// note: an actor CALL argument typed by an alias of a struct with owned fields is copied into the message
// like the struct's own spelling: the caller keeps its value. Before, the CALL stub moved the argument out
// of the caller's slot, so the caller read an empty vector: "1" then "Error: index 0 out of bounds
// (length 0)" on C, while JS printed the value. Variants: the method without an await, an alias of an
// alias, and a plain closure capturing the aliased parameter (no actor).
struct Pairs {
	values: Vec<string>;
	names: Vec<string>;
}

type PairsAlias = Pairs;
type PairsAgain = PairsAlias;

async function tick(): Promise<void> {}

actor Worker {
	run(pairs: PairsAlias): int32 {
		await tick();
		return pairs.values.length;
	}
	runSync(pairs: PairsAgain): int32 {
		return pairs.values.length;
	}
}

function capture(pairs: PairsAlias): () => int32 {
	return (): int32 => pairs.values.length;
}

async function main(): Promise<void> {
	for (let i: int32 = 0; i < 3; i += 1) {
		const p: Pairs = { values: ["v" + "x".repeat(30)], names: [] };
		const w = new Worker();
		console.log(`${await w.run(p)} ${p.values[0]}`);
	}
	const q: Pairs = { values: ["v" + "x".repeat(30)], names: [] };
	const w = new Worker();
	console.log(`sync ${await w.runSync(q)} ${q.values[0]}`);
	const r: Pairs = { values: ["v" + "x".repeat(30)], names: [] };
	const f = capture(r);
	console.log(`closure ${f()} ${r.values[0]}`);
}

await main();

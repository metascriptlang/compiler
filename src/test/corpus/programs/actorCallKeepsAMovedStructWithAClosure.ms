// @stdout: kept 7
// @stdout: ran 7
// @stdout: twice 2
// @exit: 0
// note: an actor method that pushes a `move`d struct holding a Sendable closure into its own array owns the struct's cell after an awaited CALL; before, the reply returned the lent count on the sender and registered a cycle root there, so the actor's later free aborted (M1 owner violation).

interface Spec { name: string; start: Sendable<() => int64>; }

actor Maker {
	specs: Spec[] = [];
	go(spec: Spec): int64 { this.specs.push(spec); return spec.start(); }
	runAll(): int64 { let sum: int64 = 0; for (const s of this.specs) sum += s.start(); return sum; }
	count(): int64 { return this.specs.length; }
}

function build(n: int64): Spec { return { name: "a", start: () => n }; }

async function main(): Promise<void> {
	const m = new Maker();
	console.log(`kept ${await m.go(move build(7))}`);
	console.log(`ran ${await m.runAll()}`);
	const second = build(5);
	await m.go(move second);
	console.log(`twice ${await m.count()}`);
}

await main();

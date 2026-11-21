// @stdout: closure 7
// @stdout: called 1
// @stdout: vec 1
// @stdout: pair 5
// @stdout: label hi
// @stdout: no label
// @exit: 0
// note: an actor method that awaits takes a small value-layout parameter (a closure, a one-Vec struct, a two-int64 struct, a nullable string) the way its dispatcher passes it (old compiler on C: the impl declared it by value and the dispatcher passed its address, a clang error)

type Snap = Sendable<() => Promise<int64>>;
struct One { values: Vec<string>; }
struct Pair { a: int64; b: int64; }

async function tick(): Promise<void> {}

actor Hub {
	seen: int64 = 0;
	add(snap: Snap): int64 { this.seen = await snap(); return this.seen; }
	call(f: Sendable<() => int32>): int32 { await tick(); return f(); }
	vec(one: One): int32 { await tick(); return one.values.length; }
	pair(p: Pair): int64 { await tick(); return p.a + p.b; }
	label(s: string | null): string { await tick(); return s !== null ? `label ${s}` : "no label"; }
}

async function main(): Promise<void> {
	const hub = new Hub();
	const snap: Snap = async (): Promise<int64> => 7;
	console.log(`closure ${await hub.add(snap)}`);
	const n: int32 = 1;
	console.log(`called ${await hub.call(() => n)}`);
	const one: One = { values: ["a"] };
	console.log(`vec ${await hub.vec(one)}`);
	const p: Pair = { a: 2, b: 3 };
	console.log(`pair ${await hub.pair(p)}`);
	console.log(await hub.label("hi"));
	console.log(await hub.label(null));
}

await main();

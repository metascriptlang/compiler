// @stdout: strands 300 total 60000 | pointer 7
struct Counter { n: int32; }

function climb(n: int32): int32 {
	if (n == 0) return 0;
	const below = climb(n - 1);
	return below + 1;
}

function readThrough(p: Readonly<Ptr<Counter>>, depth: int32): int32 {
	return climb(depth) + p[].n;
}

async function run(): Promise<void> {
	const tasks: Promise<int32>[] = [];
	for (let i = 0; i < 300; i += 1) tasks.push(spawn(() => climb(200)));
	let total = 0;
	for (const task of tasks) total += await task;
	let shared: Counter = { n: 7 };
	const pointer = shared as Ptr<Counter>;
	const viaStrand = await spawn(() => readThrough(pointer, 900));
	console.log(`strands ${tasks.length} total ${total} | pointer ${viaStrand - 900}`);
}
await run();

// @serial
// @stdout: main 7 8
// @stdout: tasks 64 kept 64
// note: `@threadLocal` written once over a declaration list makes every variable in it one copy
//   per thread, as `export` and `static` reach every declarator. Each task writes its id to both
//   and reads both back after a stretch of work while 63 others write theirs; a plain `last`
//   would be refused at compile time as module state a spawned task reaches. The main thread's
//   values are read before any task starts, because a task the main thread runs while it waits
//   writes the main thread's copies.

@threadLocal let first: int32, last: int32;

function mark(id: int32): void {
	first = id;
	last = id + 1;
}

function work(id: int32): int32 {
	mark(id);
	let spin: int32 = 0;
	for (let i = 0; i < 20000; i++) spin = (spin + i) % 9973;
	return first == id && last == id + 1 && spin >= 0 ? 1 : 0;
}

async function run(): Promise<void> {
	const tasks: Promise<int32>[] = [];
	for (let id = 1; id <= 64; id++) {
		const mine = id as int32;
		tasks.push(spawn(() => work(mine)));
	}
	const results = await Promise.all(tasks);
	let kept = 0;
	for (const ok of results) kept += ok;
	console.log(`tasks ${results.length} kept ${kept}`);
}

mark(7);
console.log(`main ${first} ${last}`);
await run();

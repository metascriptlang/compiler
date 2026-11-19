// @serial
// @skip-js: @threadLocal needs the C target; the JS target runs every task on one thread
// @stdout: tasks 64 kept 64
// @stdout: main 7 3
// note: a @threadLocal module let is one copy per thread, zero when the thread starts. A task
//   writes its own id and reads it back after a stretch of work while 63 other tasks write
//   theirs: one shared copy would be refused at compile time and, unrefused, would lose ids.
//   A task runs to its end on one thread, so what it reads back never depends on which
//   thread ran it; the main thread's value is read before any task starts, because a task
//   the main thread runs while it waits writes the main thread's copy.

struct Seen { last: int32; writes: int32; }

@threadLocal let current: int32;
@threadLocal let seen: Seen;

function work(id: int32): int32 {
	current = id;
	seen.last = id;
	seen.writes += 1;
	let spin: int32 = 0;
	for (let i = 0; i < 20000; i++) spin = (spin + i) % 9973;
	return current == id && seen.last == id && seen.writes > 0 && spin >= 0 ? 1 : 0;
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

current = 7;
seen.writes = 3;
console.log(`main ${current} ${seen.writes}`);
await run();

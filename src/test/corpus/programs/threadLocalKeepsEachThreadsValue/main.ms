// @serial
// @stdout: main 7 1
// @stdout: tasks 64 kept 64
// note: a @threadLocal module let is one copy per thread, zero when the thread starts. A task
//   writes its own id and reads it back after a stretch of work while 63 other tasks write
//   theirs: one shared copy would be refused at compile time and, unrefused, would lose ids.
//   A task runs to its end on one thread, so what it reads back never depends on which
//   thread ran it; the main thread's value is read before any task starts, because a task
//   the main thread runs while it waits writes the main thread's copy. `current` is exported
//   and read here across the module boundary; `seen` stays behind its module's functions.
//   The tasks return int32: Promise.all over booleans is the open inbox card
//   2026-10-19-c-promise-all-of-a-boolean-or-narrow-int-reads-false-or-segfaults.

import { current, mark, marked, writes } from "./state";

function work(id: int32): int32 {
	mark(id);
	let spin: int32 = 0;
	for (let i = 0; i < 20000; i++) spin = (spin + i) % 9973;
	return current == id && marked(id) && spin >= 0 ? 1 : 0;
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
console.log(`main ${current} ${writes()}`);
await run();

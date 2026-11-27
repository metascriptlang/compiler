// @serial
// @stdout: tally 5 5 doubled 42 42
// @stdout: native added 3, module reads 8
// @stdout: module set 20, native reads 20
// @stdout: main mark 7 7
// @stdout: tasks 64 kept 64
// note: `@exportName` on a module let names its C storage, so the C file `native.cms` imports
//   reads and writes `tally`, `doubled` and the @threadLocal `mark` by those names, and each
//   side sees the other's writes. A task writes its id through the module and reads it back
//   through C after a stretch of work while 63 others write theirs, then writes through C and
//   reads back through the module: a C name bound to anything but this thread's copy would
//   lose ids. The main thread's value is read before any task starts, because a task the main
//   thread runs while it waits writes the main thread's copy. JS and the Raiser have no C file:
//   `native.ms` does the same through the module, and every line prints alike.

import { tally, doubled, mark, setTally, setMark } from "./state";
import { tallyAdd, tallyRead, doubledRead, markSet, markRead } from "./native";

console.log(`tally ${tally} ${tallyRead()} doubled ${doubled} ${doubledRead()}`);
tallyAdd(3);
console.log(`native added 3, module reads ${tally}`);
setTally(20);
console.log(`module set 20, native reads ${tallyRead()}`);
markSet(7);
console.log(`main mark ${mark} ${markRead()}`);

function work(id: int32): int32 {
	setMark(id);
	let spin: int32 = 0;
	for (let i = 0; i < 20000; i++) spin = (spin + i) % 9973;
	const seen = markRead();
	markSet(id + 1000);
	return seen == id && mark == id + 1000 && spin >= 0 ? 1 : 0;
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

await run();

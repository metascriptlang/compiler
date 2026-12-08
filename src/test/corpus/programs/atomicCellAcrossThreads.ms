// An Atomic<T> module let, shared by four threads that only call its operations: the total is exact.
// The JS and Raiser backends print the same, because their cell is a plain value and spawn runs on one thread.
//
// @stdout: 400000|true
import { Atomic } from "std/atomic";

let total = Atomic.create<int32>(0);
let done = Atomic.create<boolean>(false);

function work(): int32 {
	for (let i = 0; i < 100000; i += 1) total.fetchAdd(1 as int32);
	done.store(true);
	return 0;
}

async function main(): Promise<void> {
	const tasks: Promise<int32>[] = [];
	for (let t = 0; t < 4; t += 1) tasks.push(spawn(() => work()));
	await Promise.all(tasks);
	console.log(`${total.load()}|${done.load()}`);
}

main();

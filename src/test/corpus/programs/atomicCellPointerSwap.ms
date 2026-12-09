// A pointer Atomic<T> module let used as a baton by four threads that only call its operations:
// a thread takes the address out with exchange, bumps the pointee, and stores the address back, so
// the plain increments are ordered by the exchange pairs and the total is exact. The JS and Raiser
// backends have no Ptr<T>.
//
// @skip-js
// @skip-raiser
// @stdout: 400000|true
import { Atomic } from "std/atomic";

@include("stdlib.h");
extern function calloc(n: uint64, size: uint64): Ptr<void>;

let baton = Atomic.create<Ptr<void> | null>(null);

function work(): int32 {
	for (let i = 0; i < 100000; i += 1) {
		let held = baton.exchange(null);
		while (held == null) held = baton.exchange(null);
		const slot = held as Ptr<int32>;
		slot[0] = slot[0] + 1;
		baton.store(held);
	}
	return 0;
}

async function main(): Promise<void> {
	const raw = calloc(1, 4);
	const cell = raw as Ptr<int32>;
	baton.store(raw);
	const tasks: Promise<int32>[] = [];
	for (let t = 0; t < 4; t += 1) tasks.push(spawn(() => work()));
	await Promise.all(tasks);
	const end = baton.load();
	console.log(`${cell[0]}|${end == raw}`);
}

main();

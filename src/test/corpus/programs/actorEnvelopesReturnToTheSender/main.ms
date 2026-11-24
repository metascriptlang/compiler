// @maxrss: 16
// @stdout: 2000000 messages taken off the sender thread: true
// @skip-js: binds the C fixture offSender.c, which counts the thread each message runs on
// @skip-raiser: binds the C fixture offSender.c, which has no Raiser host bridge
// note: main makes B, so B is placed on main's scheduler and runs in main's event loop
//   (ULTRALOCK A10). A spawn job on a pool worker sends every message and waits for each
//   round in C; main only sleeps in its loop meanwhile, and never awaits the job's future,
//   which could run the job on main. So every envelope is allocated on the worker and freed
//   on main. Before envelopes came from the region heap, the receiver kept each one in its
//   own message pool and RSS grew to 127 MB.
import { sleepAsync } from "std/core/promise";
@include("./offSender.h")
@compile("./offSender.c")
extern function probeMarkSender(): void;
extern function probeTake(): void;
extern function probeSent(): void;
extern function probeIsSent(): int32;
extern function probeWaitTaken(n: int64): int32;
extern function probeOnSender(): int64;

actor B {
	take(v: int32): void {
		probeTake();
	}
}

const ROUND: int32 = 10000;
const ROUNDS: int32 = 200;
const b = new B();
const sender = spawn((): boolean => {
	probeMarkSender();
	let ok = true;
	for (let round: int32 = 1; ok && round <= ROUNDS; round++) {
		for (let i: int32 = 0; i < ROUND; i++) b.take(i);
		ok = probeWaitTaken((round as int64) * (ROUND as int64)) == 1;
	}
	probeSent();
	return ok;
});
while (probeIsSent() == 0) await sleepAsync(1);
const ok = await sender;
console.log(`${(ROUNDS as int64) * (ROUND as int64)} messages taken off the sender thread: ${ok && probeOnSender() == 0}`);

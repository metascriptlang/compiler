// @stdout: nap done
// @stdout: deeper done
// @serial
// note: eight actors on one scheduler each await `sleepAsync(0)` in a method, called together in every
// round. An actor visit stolen by an idle worker suspends on an already finished future and its resume
// must run, not sit on the worker's own callback deque. Before, the program printed "Warning: Detected
// unsettled await: no task, timer, message or I/O is left to settle it" and exited 13, 3 runs in 3 on
// Linux. The variant puts the sleep one async call deeper.
import { sleepAsync } from "std/core/promise";

async function pause(): Promise<void> {
	await sleepAsync(0);
}

actor Sleeper {
	nap(round: int64): int64 {
		await sleepAsync(0);
		return round;
	}
	deeper(round: int64): int64 {
		await pause();
		return round;
	}
}

const sleepers: Sleeper[] = [];
for (let i = 0; i < 8; i++) { sleepers.push(new Sleeper()); }
let bad = 0;
for (let round: int64 = 0; round < 500; round++) {
	const a = sleepers[0].nap(round);
	const b = sleepers[1].nap(round);
	const c = sleepers[2].nap(round);
	const d = sleepers[3].nap(round);
	const e = sleepers[4].nap(round);
	const f = sleepers[5].nap(round);
	const g = sleepers[6].nap(round);
	const h = sleepers[7].nap(round);
	const sum = (await a) + (await b) + (await c) + (await d) + (await e) + (await f) + (await g) + (await h);
	if (sum != round * 8) { bad += 1; }
}
console.log(bad == 0 ? "nap done" : `nap bad ${bad}`);
for (let round: int64 = 0; round < 500; round++) {
	const a = sleepers[0].deeper(round);
	const b = sleepers[1].deeper(round);
	const c = sleepers[2].deeper(round);
	const d = sleepers[3].deeper(round);
	const e = sleepers[4].deeper(round);
	const f = sleepers[5].deeper(round);
	const g = sleepers[6].deeper(round);
	const h = sleepers[7].deeper(round);
	const sum = (await a) + (await b) + (await c) + (await d) + (await e) + (await f) + (await g) + (await h);
	if (sum != round * 8) { bad += 1; }
}
console.log(bad == 0 ? "deeper done" : `deeper bad ${bad}`);

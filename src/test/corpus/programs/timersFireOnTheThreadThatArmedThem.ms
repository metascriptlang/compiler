// @skip-js: a sync function awaits here, which the JS backend refuses (no blocking wait on JS, checker/syncAwait.ms); the program pins the native sync-context await
// @stdout: main timers fired 3
// @stdout: main interval stopped itself after 3 ticks
// @stdout: worker sleeps 8
// @stdout: worker interval stopped itself after 3 ticks
// @serial

// note: a timer fires on the thread that armed it. A spawn task's sleeps and its own interval live on the
//   worker's heap beside the main thread's timers; an interval cleared from inside its callback never ticks again.

import { sleepAsync } from "std/core/promise";

async function nap(ms: number): Promise<int32> {
	await sleepAsync(ms);
	return 1;
}

function workerSleeps(): int32 {
	let total: int32 = 0;
	for (let i = 0; i < 8; i = i + 1) total = total + await nap(1);
	return total;
}

function workerInterval(): int32 {
	let ticks: int32 = 0;
	let id: number = 0;
	id = setInterval((): void => {
		ticks = ticks + 1;
		if (ticks == 3) clearInterval(id);
	}, 2);
	await nap(60);
	return ticks;
}

function main(): void {
	let fired = 0;
	setTimeout((): void => { fired = fired + 1; }, 6);
	setTimeout((): void => { fired = fired + 1; }, 2);
	setTimeout((): void => { fired = fired + 1; }, 4);
	let ticks = 0;
	let id: number = 0;
	id = setInterval((): void => {
		ticks = ticks + 1;
		if (ticks == 3) clearInterval(id);
	}, 3);
	const sleeps = spawn(() => workerSleeps());
	const interval = spawn(() => workerInterval());
	console.log(`worker sleeps ${await sleeps}`);
	console.log(`worker interval stopped itself after ${await interval} ticks`);
	await nap(60);
	console.log(`main timers fired ${fired}`);
	console.log(`main interval stopped itself after ${ticks} ticks`);
}

main();

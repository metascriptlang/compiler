import { holdClock, advanceClock, releaseClock } from "std/clock";
import { clockMs } from "std/actor";

function spinFor(ms: number): int32 {
	const start = clockMs();
	while (clockMs() - start < ms) {}
	return 7;
}

holdClock(0);
let thenLanded = 0;
let seenByThen = -1;
setTimeout((): void => { spawn((): int32 => spinFor(50)).then((v: int32): void => { thenLanded = v; }); }, 100);
setTimeout((): void => { seenByThen = thenLanded; }, 200);
let awaitLanded = 0;
let seenByAwait = -1;
setTimeout((): void => {
	const fetch = async (): Promise<void> => { awaitLanded = await spawn((): int32 => spinFor(50)); };
	const pending = fetch();
}, 300);
setTimeout((): void => { seenByAwait = awaitLanded; }, 400);
advanceClock(500);
console.log(`landing: then ${seenByThen}, await ${seenByAwait}`);
releaseClock();

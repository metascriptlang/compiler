import { holdClock, advanceClock, releaseClock } from "std/clock";

const EPOCH = 1767225600000;

function heldFor(body: () => void): void {
	holdClock(EPOCH);
	try {
		body();
	} finally {
		releaseClock();
	}
}

function wallMoves(): boolean {
	const start = performance.now();
	let spins = 0;
	while (performance.now() == start && spins < 1000000) spins += 1;
	return performance.now() > start;
}

function refusal(body: () => void): string {
	try {
		body();
	} catch (e) {
		return e.message;
	}
	return "";
}

actor Stopwatch {
	moves(): boolean { return wallMoves(); }
}

heldFor((): void => {
	const t0 = performance.now();
	const seen: number[] = [];
	const id = setInterval((): void => { seen.push(performance.now() - t0); }, 1000);
	advanceClock(3500);
	clearInterval(id);
	console.log(`interval: ${seen.join(",")} then ${performance.now() - t0}`);
});

heldFor((): void => {
	const t0 = performance.now();
	const seen: number[] = [];
	const steps = async (): Promise<void> => {
		await sleepAsync(250);
		seen.push(performance.now() - t0);
		await sleepAsync(250);
		seen.push(performance.now() - t0);
	};
	const done = steps();
	advanceClock(600);
	console.log(`sleep: ${seen.join(",")}`);
});

heldFor((): void => {
	const atHold = Date.now() - EPOCH;
	let expiredAt = -1.0;
	setTimeout((): void => { expiredAt = Date.now() - EPOCH; }, 600);
	advanceClock(600);
	console.log(`date: ${atHold} ${expiredAt} ${new Date().getTime() - EPOCH}`);
});

heldFor((): void => {
	const order: string[] = [];
	setTimeout((): void => { order.push("x"); }, 100);
	const beat = setInterval((): void => { order.push("y"); }, 50);
	setTimeout((): void => { order.push("z"); }, 100);
	advanceClock(100);
	clearInterval(beat);
	console.log(`order: ${order.join(" ")}`);
});

let firedAt = -1.0;
setTimeout((): void => { firedAt = performance.now(); }, 0);
heldFor((): void => {
	const heldAt = performance.now();
	const waited = firedAt == -1.0;
	advanceClock(0);
	console.log(`armed before the hold: waited ${waited}, fired at the held time ${firedAt == heldAt}`);
});

let stop = false;
let fired = 0;
heldFor((): void => {
	const again = (): void => {
		fired += 1;
		if (!stop) setTimeout(again, 0);
	};
	setTimeout(again, 0);
	const refused = refusal((): void => { advanceClock(1); });
	const firedAtRefusal = fired;
	stop = true;
	advanceClock(0);
	console.log(`limit: ${refused} after ${firedAtRefusal}`);
});
console.log(`limit drained: ${fired}`);

holdClock(EPOCH);
advanceClock(2000);
const heldAtRelease = performance.now();
releaseClock();
console.log(`release never earlier: ${performance.now() >= heldAtRelease}`);

console.log(`refused: ${refusal((): void => { advanceClock(1); })}`);
console.log(`refused: ${refusal((): void => { releaseClock(); })}`);
heldFor((): void => {
	console.log(`refused: ${refusal((): void => { holdClock(0); })}`);
	console.log(`refused: ${refusal((): void => { advanceClock(-1); })}`);
});

holdClock(EPOCH);
const t0 = performance.now();
const homeMoves = wallMoves();
const taskMoves = await spawn((): boolean => wallMoves());
const actorMoves = await new Stopwatch().moves();
console.log(`wall: home ${homeMoves}, spawn task ${taskMoves}, actor ${actorMoves}, home still ${performance.now() == t0}`);
releaseClock();

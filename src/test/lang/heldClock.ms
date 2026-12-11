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

actor Stopwatch {
	moves(): boolean { return wallMoves(); }
}

test "heldClock: a 3500 ms advance fires a 1000 ms interval at 1000, 2000 and 3000 and stops at 3500" {
	heldFor((): void => {
		const t0 = performance.now();
		const seen: number[] = [];
		const id = setInterval((): void => { seen.push(performance.now() - t0); }, 1000);
		advanceClock(3500);
		clearInterval(id);
		assert seen.join(",") == "1000,2000,3000";
		assert performance.now() - t0 == 3500;
	});
}

test "heldClock: an awaited sleep resumes at its own due time" {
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
		assert seen.join(",") == "250,500";
	});
}

test "heldClock: Date.now() and new Date() read the epoch named at hold plus the time advanced" {
	heldFor((): void => {
		assert Date.now() == EPOCH;
		let expiredAt = -1.0;
		setTimeout((): void => { expiredAt = Date.now() - EPOCH; }, 600);
		advanceClock(600);
		assert expiredAt == 600;
		assert new Date().getTime() == EPOCH + 600;
	});
}

test "heldClock: timers due at one time fire in arm order, a re-armed interval after the timers armed before it" {
	heldFor((): void => {
		const order: string[] = [];
		setTimeout((): void => { order.push("x"); }, 100);
		const beat = setInterval((): void => { order.push("y"); }, 50);
		setTimeout((): void => { order.push("z"); }, 100);
		advanceClock(100);
		clearInterval(beat);
		assert order.join(" ") == "y x z y";
	});
}

test "heldClock: work due before the hold waits for the first advance and fires at the held time" {
	let firedAt = -1.0;
	setTimeout((): void => { firedAt = performance.now(); }, 0);
	heldFor((): void => {
		const heldAt = performance.now();
		assert firedAt == -1.0;
		advanceClock(0);
		assert firedAt == heldAt;
	});
}

test "heldClock: one advance refuses past 4096 firings of a timer that re-arms at its own due time" {
	let stop = false;
	let fired = 0;
	heldFor((): void => {
		const again = (): void => {
			fired += 1;
			if (!stop) setTimeout(again, 0);
		};
		setTimeout(again, 0);
		let refused = "";
		try {
			advanceClock(1);
		} catch (e) {
			refused = e.message;
		}
		assert refused == "advanceClock: refused: 4096 timers fired in one advance and another is due";
		assert fired == 4096;
		stop = true;
		advanceClock(0);
	});
	assert fired == 4097;
}

test "heldClock: giving the clock back never moves performance.now() earlier than the held clock stood" {
	holdClock(EPOCH);
	advanceClock(2000);
	const held = performance.now();
	releaseClock();
	assert performance.now() >= held;
}

test "heldClock: a hold refuses a second hold, and an advance or a release without a hold" {
	const refusal = (body: () => void): string => {
		try {
			body();
		} catch (e) {
			return e.message;
		}
		return "";
	};
	assert refusal((): void => { advanceClock(1); }) == "advanceClock: the clock is not held; call holdClock first";
	assert refusal((): void => { releaseClock(); }) == "releaseClock: the clock is not held; call holdClock first";
	heldFor((): void => {
		assert refusal((): void => { holdClock(0); }) == "holdClock: the clock is already held";
		assert refusal((): void => { advanceClock(-1); }).startsWith("advanceClock: the time must be a finite number");
	});
}

test "heldClock: a spawn task and an actor keep the wall clock while the home loop's clock is held" {
	holdClock(EPOCH);
	try {
		const t0 = performance.now();
		assert !wallMoves();
		assert await spawn((): boolean => wallMoves());
		assert await new Stopwatch().moves();
		assert performance.now() == t0;
	} finally {
		releaseClock();
	}
}

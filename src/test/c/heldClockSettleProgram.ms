import { holdClock, advanceClock, releaseClock, settleClock, settleClockUntil } from "std/clock";
import { clockMs } from "std/actor";

function spinFor(ms: number): int32 {
	const start = clockMs();
	while (clockMs() - start < ms) {}
	return 7;
}

actor Metronome {
	private id: number = 0;
	start(): void { this.id = setInterval((): void => {}, 20); }
	stop(): void { clearInterval(this.id); }
}

holdClock(0);
setTimeout((): void => {}, 1000);
const onlyHeld = settleClock(1000);
console.log(`settled with a held timer: ${onlyHeld.settled} [${onlyHeld.reasons.join("; ")}]`);

let landed = 0;
spawn((): int32 => spinFor(200)).then((v: int32): void => { landed = v; });
const afterTask = settleClock(5000);
console.log(`settled after a spawn task: ${afterTask.settled}, landed ${landed} [${afterTask.reasons.join("; ")}]`);

const startTask = clockMs();
const task = spawn((): int32 => spinFor(400));
const neverTask = settleClockUntil(100, (): boolean => false);
const waitedTask = clockMs() - startTask;
console.log(`never with a spawn task: ${neverTask.settled}, waited the deadline ${waitedTask >= 100 && waitedTask < 400} [${neverTask.reasons.join("; ")}]`);
const joined = await task;

const metronome = new Metronome();
metronome.start();
const startActor = clockMs();
const neverActor = settleClockUntil(100, (): boolean => false);
const waitedActor = clockMs() - startActor;
const actorSettle = settleClock(100);
console.log(`never with an actor's wall interval: ${neverActor.settled}, waited the deadline ${waitedActor >= 100} [${neverActor.reasons.join("; ")}]; plain settle ${actorSettle.settled}`);
metronome.stop();

let flag = false;
setTimeout((): void => { flag = true; }, 50);
const metBeforeAdvance = settleClockUntil(50, (): boolean => flag);
advanceClock(50);
const met = settleClockUntil(50, (): boolean => flag);
console.log(`condition: held timer cannot meet it ${!metBeforeAdvance.settled}, after the advance ${met.settled}`);
releaseClock();
console.log(`settle on the live clock: ${settleClock(3000).settled} joined ${joined}`);

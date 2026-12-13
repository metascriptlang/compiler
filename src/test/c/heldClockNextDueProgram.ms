import { holdClock, advanceClock, releaseClock, nextTimerDueMs } from "std/clock";

const beforeHold = nextTimerDueMs();
holdClock(0);
const noneHeld = nextTimerDueMs();
const cleared = setTimeout((): void => {}, 100);
setTimeout((): void => {}, 300);
clearTimeout(cleared);
const first = nextTimerDueMs() - performance.now();
advanceClock(100);
const later = nextTimerDueMs() - performance.now();
advanceClock(200);
console.log(`next due: before the hold ${beforeHold}, none held ${noneHeld}, in ${first}, after 100 in ${later}, after it fired ${nextTimerDueMs()}`);
releaseClock();

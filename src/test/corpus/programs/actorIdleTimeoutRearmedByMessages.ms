// @stdout: idle while messages kept coming: 0
// @stdout: idle after they stopped: 3
// @exit: 0
// note: the idle time counts from the last message: onIdle stays silent while messages arrive faster
// than the timeout, then fires every timeout period until its hook disables it.
import { setIdleTimeout } from "std/actor";

actor Heartbeat {
	beats: int32 = 0;
	idles: int32 = 0;
	arm(): void { setIdleTimeout(this.pid, 80); }
	beat(): void { this.beats = this.beats + 1; }
	count(): int32 { return this.idles; }
	onIdle(): void {
		this.idles = this.idles + 1;
		if (this.idles == 3) setIdleTimeout(this.pid, 0);
	}
}

const heart = new Heartbeat();
await heart.arm();
for (let i = 0; i < 8; i = i + 1) {
	await heart.beat();
	await sleepAsync(20);
}
console.log(`idle while messages kept coming: ${await heart.count()}`);
await sleepAsync(500);
console.log(`idle after they stopped: ${await heart.count()}`);

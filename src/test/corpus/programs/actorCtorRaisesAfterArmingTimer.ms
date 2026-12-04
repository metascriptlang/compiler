// @xfail(js): the JS mailbox pump marks the running actor only for a method's synchronous part, so a timer armed in a constructor is nobody's and fires after stop
// @xfail(esm): the same JS gap as @xfail(js)
// @stdout: constructor raised
// @stdout: main timer fired
// @stdout: outer stopped, its timer stayed silent
// @serial
// note: an actor whose constructor raises leaves the constructing code's current actor as it was: a
// timer main arms right after fires, and an outer actor that caught the inner constructor's
// error still owns the timer it arms next, so stopping it cancels that timer.
import { stop, ExitReason } from "std/actor";

actor Failing {
	constructor() {
		throw new Error("boom");
	}
	ping(): int32 { return 1; }
}

actor Outer {
	stopped: boolean = false;
	ticks: int32 = 0;
	id: number = 0;
	constructor() {
		try {
			new Failing();
		} catch (e) {
		}
		this.id = setInterval(() => {
			if (this.stopped) console.log("outer tick after stop");
			this.ticks = this.ticks + 1;
			if (this.ticks >= 50) clearInterval(this.id);
		}, 1);
	}
	stopSelf(): void {
		this.stopped = true;
		stop(this.pid, ExitReason.Normal);
	}
}

try {
	new Failing();
	console.log("constructed");
} catch (e) {
	console.log("constructor raised");
}
setTimeout(() => { console.log("main timer fired"); }, 10);
const outer = new Outer();
await sleepAsync(5);
outer.stopSelf();
await sleepAsync(40);
console.log("outer stopped, its timer stayed silent");

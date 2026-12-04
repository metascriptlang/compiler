// @xfail(js): the JS mailbox pump marks the running actor only for a method's synchronous part, so a timer armed in a constructor is nobody's and fires after stop
// @xfail(esm): the same JS gap as @xfail(js)
// @stdout: inner timer fired
// @stdout: stopping only the outer actor left the inner one's timer running
// @serial
// note: an actor constructs another actor in its constructor and both arm a timer. A timer belongs to
// the actor whose constructor is running, so the inner timer is the inner actor's, the outer
// timer armed after the nested construction is the outer's again, and stopping the outer
// actor cancels only its own.
import { stop, ExitReason } from "std/actor";

actor Inner {
	constructor() {
		setTimeout(() => { console.log("inner timer fired"); }, 20);
	}
	ping(): int32 { return 1; }
}

actor Outer {
	stopped: boolean = false;
	ticks: int32 = 0;
	id: number = 0;
	constructor() {
		const inner = new Inner();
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

const outer = new Outer();
await sleepAsync(5);
outer.stopSelf();
await sleepAsync(60);
console.log("stopping only the outer actor left the inner one's timer running");

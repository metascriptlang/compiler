// @xfail(js): the JS mailbox pump marks the running actor only for a method's synchronous part, so a timer armed in a constructor is nobody's and fires after stop
// @xfail(esm): the same JS gap as @xfail(js)
// @stdout: a stopped actor's timers stayed silent
// @serial
// note: a constructor arms a timeout and an interval and the actor is stopped before either fires:
// both timers belong to the actor, so stop cancels them.
import { stop, ExitReason } from "std/actor";

actor Armed {
	id: number = 0;
	constructor() {
		setTimeout(() => { console.log("timeout fired after stop"); }, 10);
		this.id = setInterval(() => {
			console.log("interval fired after stop");
			clearInterval(this.id);
		}, 5);
	}
	ping(): int32 { return 1; }
}

const armed = new Armed();
stop(armed.pid, ExitReason.Normal);
await sleepAsync(50);
console.log("a stopped actor's timers stayed silent");

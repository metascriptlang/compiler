// @stdout: an idle timer armed before stop stayed silent
// @exit: 0
// note: stop ends the idle timeout with the actor: onIdle never runs for a stopped actor.
import { stop, setIdleTimeout, ExitReason } from "std/actor";

actor Sleeper {
	arm(): void { setIdleTimeout(this.pid, 20); }
	ping(): int32 { return 1; }
	onIdle(): void { console.log("idle after stop"); }
}

const sleeper = new Sleeper();
await sleeper.arm();
stop(sleeper.pid, ExitReason.Normal);
await sleepAsync(150);
console.log("an idle timer armed before stop stayed silent");

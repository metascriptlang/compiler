// @stdout: B made on a spawn job and stopped from main: true
// @serial
// @skip-js: binds the C fixture latePush.c, which waits for the spawn job without running main's loop
// @skip-raiser: binds the C fixture latePush.c, which has no Raiser host bridge
// note: B is placed on main's scheduler, its parent's, by a job a pool worker runs, and main never runs its loop before the program's end, where it serves B's stop. The thread MsMain claims owns scheduler 0 from that claim (old runtime: main took scheduler 0 only when its loop first polled, so the exit poll handed B back to scheduler 0 forever and the program hung)
import { stop, ExitReason } from "std/actor";

@include("./actorSendPastItsAliveCheck/latePush.h")
@compile("./actorSendPastItsAliveCheck/latePush.c")
extern function probeMade(): void;
extern function probeWaitMade(): int32;

actor B {
	n: int32 = 0;
	take(v: int32): void {
		this.n = v;
	}
}

const made = spawn((): B => {
	const b = new B();
	probeMade();
	return b;
});
const ok = probeWaitMade() == 1;
const b = await made;
stop(b.pid, ExitReason.Normal);
console.log(`B made on a spawn job and stopped from main: ${ok}`);

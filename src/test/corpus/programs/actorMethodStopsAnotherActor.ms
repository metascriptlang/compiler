// @stdout: victim terminated normal=true
// @stdout: a call to the stopped victim: noproc
// @stdout: the reaper itself still answers: 1
// @exit: 0
// note: stop called inside an actor method names another actor's pid, runs its onTerminate on the
// caller's turn, and leaves the caller alive.
import { stop, ExitReason } from "std/actor";

actor Victim {
	ping(): int32 { return 1; }
	onTerminate(reason: ExitReason): void { console.log(`victim terminated normal=${reason == ExitReason.Normal}`); }
}

actor Reaper {
	reap(pid: int64): void { stop(pid, ExitReason.Normal); }
	ping(): int32 { return 1; }
}

const victim = new Victim();
const reaper = new Reaper();
await reaper.reap(victim.pid);
await sleepAsync(30);
let call = "resolved";
try { await victim.ping(); } catch (e) { call = "noproc"; }
console.log(`a call to the stopped victim: ${call}`);
console.log(`the reaper itself still answers: ${await reaper.ping()}`);

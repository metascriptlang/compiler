// @stdout: slept
// @stdout: alive 1
// @stdout: Error: unhandled rejection: boom
// @stdout: Error: unhandled rejection: boom late
// @exit: 1
// @skip-js: Node ends the process at the first unhandled rejection, before the rest of the program runs (ULTRALOCK T1)
// note: a message sent without awaiting a reply whose method throws, before or after it suspends, is an unhandled rejection reported when the program ends, exit 1, as an isolated task that fails unobserved is; the actor keeps serving and the sender's next await sees nothing of it (old compiler on C: the throw before a suspension surfaced at the sender's next await, `sleep threw boom`, and the throw after one was dropped)
import { stop, ExitReason } from "std/actor";

actor Tally {
	ping(): int32 { return 1; }
	boom(): void { throw new Error("boom"); }
	boomLate(): void { await sleepAsync(5); throw new Error("boom late"); }
}

async function main(): Promise<void> {
	const v = new Tally();
	v.boom();
	v.boomLate();
	try { await sleepAsync(30); console.log("slept"); } catch (e) { console.log(`sleep threw ${(e as Error).message}`); }
	console.log(`alive ${await v.ping()}`);
	stop(v.pid, ExitReason.Normal);
}

await main();

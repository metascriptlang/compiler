// @xfail(c): a ChildSpec kept in an actor field aborts with an M1 owner violation (no hook involved: an actor method that pushes a received struct holding a closure into its field array does it on the base compiler too)
// @xfail(danger): same abort as the c lane
// @xfail(san): same abort as the c lane
// @xfail(raiser): the Raiser's std/actor (index.rms) keeps link and trapExits inert and its hooks never run, so the exit reaches no supervisor: no restart
// @stdout: child started
// @stdout: child stopped
// @stdout: child started
// @stdout: running=1
// @exit: 0
// note: the std supervisor restarts a stopped Permanent child from its onExit, which calls the
// child spec's start function value, on the C and JS backends.
import { stop, ExitReason } from "std/actor";
import { Supervisor, ChildSpec, RestartStrategy, RestartType, ShutdownKind } from "std/actor/supervisor";

actor Child {
	constructor() { console.log("child started"); }
	ping(): int32 { return 1; }
	onTerminate(reason: ExitReason): void { console.log("child stopped"); }
}

const sup = new Supervisor(RestartStrategy.OneForOne, 5, 10);

async function run(): Promise<void> {
	const spec: ChildSpec = {
		name: "worker",
		start: (): int64 => new Child().pid,
		restart: RestartType.Permanent,
		shutdown: ShutdownKind.BrutalKill,
		shutdownMs: 100,
	};
	const first = await sup.startChild(move spec);
	stop(first, ExitReason.Normal);
	await sleepAsync(100);
	console.log(`running=${await sup.countChildren()}`);
}

await run();

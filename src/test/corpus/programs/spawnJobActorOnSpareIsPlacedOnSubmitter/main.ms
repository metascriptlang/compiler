// @stdout: job ran on a spare
// @stdout: actor served 42 on scheduler 0
// @serial
// @skip-js: JS runs every task on the one thread, so no wait blocks a worker; the program also binds a C fixture
// @skip-raiser: design limit: pins the C runtime pool spares and actor placement; the Raiser runs tasks on one OS thread, as JS does, until a parallel VM is reopened after typed-memory step 9
// note: every worker awaits a promise that the main thread resolves once that task's child has run, so the children sit queued behind the waiting workers and run on spare threads; the child creates an actor and calls it. The actor lands on the scheduler of the thread that submitted the job (the loop thread, 0), the same as when a worker runs the job (spawnJobActorOnWorkerIsPlacedOnSubmitter), and it serves the call.
import { cpuCount } from "std/os";

@include("../spawnJobActorPlacement/placement.h")
@compile("../spawnJobActorPlacement/placement.c")
extern function msTestNoteJobThread(): int32;
extern function msTestJobThread(): int32;
extern function msTestCurrentActorScheduler(): int32;

actor B {
	twice(v: int32): int32 { return v * 2; }
	where(): int32 { return msTestCurrentActorScheduler(); }
}

function makeActor(): int32 {
	msTestNoteJobThread();
	const b = new B();
	const placed = await b.where();
	return placed * 1000 + await b.twice(21);
}

let resolvers: ((v: int32) => void)[] = [];

function fan(i: int32, n: int32): int32 {
	if (i == n) {
		const first = resolvers[0];
		spawn(() => makeActor()).then((v: int32): void => first(v));
		for (let k = 1; k < resolvers.length; k++) {
			const res = resolvers[k];
			spawn(() => 5 as int32).then((v: int32): void => res(v));
		}
		resolvers = [];
		return 0;
	}
	const gate = new Promise<int32>((res) => { resolvers.push(res); });
	const h = spawn(() => await gate);
	const rest = fan(i + 1, n);
	return rest + await h;
}

const n = cpuCount() + 2;
const total = fan(0, n);
console.log(msTestJobThread() == 2 ? "job ran on a spare" : `job ran on thread kind ${msTestJobThread()}`);
const result = total - 5 * (n - 1);
console.log(`actor served ${result % 1000} on scheduler ${(result - result % 1000) / 1000}`);

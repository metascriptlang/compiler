// @stdout: job ran off a spare
// @stdout: actor served 42 on scheduler 0
// @serial
// @skip-js: JS runs every task on the one thread; the program also binds a C fixture
// @skip-raiser: design limit: pins the C runtime pool spares and actor placement; the Raiser runs tasks on one OS thread, as JS does, until a parallel VM is reopened after typed-memory step 9
// note: the same job as spawnJobActorOnSpareIsPlacedOnSubmitter with no wait holding the pool, so the job runs on a worker or on the awaiting main thread, never on a spare. Its actor lands on the same scheduler (the submitting loop thread's, 0) and serves the call.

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

const served = await spawn(() => makeActor());
console.log(msTestJobThread() != 2 ? "job ran off a spare" : "job ran on a spare");
console.log(`actor served ${served % 1000} on scheduler ${(served - served % 1000) / 1000}`);

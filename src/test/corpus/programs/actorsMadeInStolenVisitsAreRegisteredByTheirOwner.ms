// @stdout: 1024 actors made in visits answered
// @exit: 0
// @serial
// @skip-js: the JS backend runs actors on one thread
// @skip-raiser: design limit: pins the C runtime work stealing; the Raiser runs tasks on one OS thread, as JS does, until a parallel VM is reopened after typed-memory step 9
// note: two spinners on one scheduler run side by side, so a thief runs one visit while the owner keeps going, and each visit makes actors while the main thread makes its own on that scheduler. An actor made on a thread that does not own the scheduler is appended to its registry by the owner; under TSan the old append from the thief was a data race on the registry (I18).

@include("runtime/actor/actor.h");
extern function msActorStolenVisits(): int64;

actor Leaf {
	ping(): int32 { return 1; }
}

actor Spinner {
	spin(target: int64): int32 {
		const start = performance.now();
		while (msActorStolenVisits() < target && performance.now() - start < 5000) {}
		let answered: int32 = 0;
		for (let i: int32 = 0; i < 64; i += 1) {
			const leaf = new Leaf();
			answered += await leaf.ping();
		}
		return answered;
	}
}

let total: int32 = 0;
for (let round: int32 = 0; round < 8; round += 1) {
	const a = new Spinner();
	const b = new Spinner();
	const target = msActorStolenVisits() + 1;
	const both = Promise.all([a.spin(target), b.spin(target)]);
	for (let i: int32 = 0; i < 64; i += 1) await new Leaf().ping();
	const seen = await both;
	total += seen[0] + seen[1];
}
console.log(`${total} actors made in visits answered`);

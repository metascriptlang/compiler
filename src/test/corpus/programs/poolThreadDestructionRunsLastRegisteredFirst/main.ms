// @stdout: pool threads registered handlers
// @stdout: handlers ran last registered first
// @serial
// @skip-js: JS has no pool thread and the program binds a C fixture
// @skip-raiser: the Raiser runs spawn inline
// note: a pool worker runs the handlers it registered with msOnThreadDestruction as it exits, last registered first, so a worker that registered A then B and A then B runs B, A, B, A. Tasks that run on the awaiting main thread register nothing, because the main thread never exits through the pool. The exit line comes from the last handler to run, at the pool's shutdown after main printed its own.

@include("destroy.h")
@compile("destroy.c")
extern function msTestRegisterPair(): int32;
extern function msTestPairsTotal(): int32;

const tasks: Promise<int32>[] = [];
for (let i = 0; i < 32; i++) {
	tasks.push(spawn(() => {
		let spin: int32 = 0;
		for (let k = 0; k < 200000; k++) spin = (spin + k) % 9973;
		return spin >= 0 ? msTestRegisterPair() : 0;
	}));
}
await Promise.all(tasks);
console.log(msTestPairsTotal() > 0 ? "pool threads registered handlers" : "no pool thread registered");

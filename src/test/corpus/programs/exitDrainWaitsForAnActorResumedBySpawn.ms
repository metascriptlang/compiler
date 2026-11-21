// @stdout: v5 80200
// @exit: 0
// note: the exit drain ends only when nothing can settle: an actor method whose sleeping spawn settled has a queued run, so the drain waits for it, its reply and main's next call (old runtime on C: the drain saw no task, timer or callback, the exit stop stopped the actor, and main's next call failed with noproc, exit 1, in some runs)

actor A {
	n: int32 = 0;
	go(): int32 {
		const d = await spawn((): int32 => { await sleepAsync(1); return 1; });
		this.n = this.n + d;
		return this.n;
	}
}

async function main(): Promise<void> {
	const a = new A();
	let t = 0;
	for (let i = 0; i < 400; i++) t += await a.go();
	console.log(`v5 ${t}`);
}

main();

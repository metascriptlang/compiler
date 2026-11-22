// @serial
// @skip-js
// @stdout: sync ok
// @stdout: suspended ok
// @exit: 1
// note: a void actor method sent without a reply that throws, in a sync body and in a suspending one, has no reply to carry the failure, so it is an orphan error and the program exits 1 (ULTRALOCK A5). JS is skipped: its mailbox pump rethrows a sent method's throw as an uncaught exception at once, so the program dies before it prints (measured 2026-11-22, same on the installed compiler)
actor Bad {
	n: int32 = 0;
	syncBoom(): void {
		throw new Error("sync");
	}
	lateBoom(): void {
		await sleepAsync(5);
		throw new Error("late");
	}
	get(): int32 {
		return this.n;
	}
}

const b = new Bad();
b.syncBoom();
console.log(`sync ${(await b.get()) == 0 ? "ok" : "bad"}`);
b.lateBoom();
console.log(`suspended ${(await b.get()) == 0 ? "ok" : "bad"}`);

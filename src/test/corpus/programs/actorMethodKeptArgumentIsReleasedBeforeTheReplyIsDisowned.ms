// @stdout: sync 5 1
// @stdout: sync 5 1
// @stdout: sync 5 1
// @stdout: branch 5 1
// @stdout: branch 5 1
// @stdout: branch 5 1
// @stdout: end
// @exit: 0
// note: an actor method that keeps its moved class parameter and replies with a cell of that parameter's cyclic graph releases the parameter before the reply is disowned (ULTRALOCK V3, M1), on each return path of a method with no await; a count dropped after the disown roots a cell of the reply on the actor again, and the caller's free then aborts with an M1 owner violation. An awaiting method is pinned by actorMethodParameterKeptAcrossAnAwaitLeavesNoCountOnTheActor. The actor stays alive until the program ends, because stopping it first clears its roots and hides the violation
class Cell { other: Cell | null = null; n: int32 = 1; }
struct Answer { status: int32; body: Cell | null; }
actor Keeper {
	keepSync(x: Cell): Answer {
		return { status: x.n + 4, body: move x.other };
	}
	keepBranch(x: Cell, early: boolean): Answer {
		if (early) return { status: x.n + 4, body: move x.other };
		const n = x.n;
		return { status: n + 4, body: move x.other };
	}
}
function cycle(): Cell {
	const a = new Cell();
	a.other = new Cell();
	a.other.other = a;
	return a;
}
async function main(): Promise<void> {
	const k = new Keeper();
	for (let i = 0; i < 3; i += 1) {
		const r = await k.keepSync(move cycle());
		console.log(`sync ${r.status} ${r.body!.n}`);
	}
	for (let i = 0; i < 3; i += 1) {
		const r = await k.keepBranch(move cycle(), i == 1);
		console.log(`branch ${r.status} ${r.body!.n}`);
	}
	console.log("end");
}
await main();

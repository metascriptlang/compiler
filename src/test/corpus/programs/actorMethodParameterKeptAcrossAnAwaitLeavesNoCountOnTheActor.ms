// @stdout: 5 1
// @stdout: 5 1
// @stdout: 5 1
// @stdout: rebound 5 1
// @stdout: rebound 5 1
// @stdout: after 5 1
// @stdout: end
// @exit: 0
// note: an actor method takes its class parameter by `move`, keeps it across an await and replies with a cell of the parameter's cyclic graph; the frame releases the parameter before the reply is disowned, so the caller frees the graph with no M1 owner violation (ULTRALOCK V3, V6). A method that rebinds its parameter holds the new value in a counted frame slot, released the same way; a void method (a send) releases its parameter when it completes, which the call after it exercises. The actor stays alive until the program ends, because stopping it first clears its roots and hides the violation
class Cell { other: Cell | null = null; n: int32 = 1; }
struct Answer { status: int32; body: Cell | null; }
actor Keeper {
	seen: int32 = 0;
	keep(x: Cell): Answer {
		await Promise.resolve(0);
		return { status: x.n + 4, body: move x.other };
	}
	rebound(x: Cell): Answer {
		x = x.other!;
		await Promise.resolve(0);
		return { status: x.n + 4, body: move x.other };
	}
	forget(x: Cell): void {
		await Promise.resolve(0);
		this.seen += x.n + 4;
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
		const r = await k.keep(move cycle());
		console.log(`${r.status} ${r.body!.n}`);
	}
	for (let i = 0; i < 2; i += 1) {
		const r = await k.rebound(move cycle());
		console.log(`rebound ${r.status} ${r.body!.n}`);
	}
	k.forget(move cycle());
	const r = await k.keep(move cycle());
	console.log(`after ${r.status} ${r.body!.n}`);
	console.log("end");
}
await main();

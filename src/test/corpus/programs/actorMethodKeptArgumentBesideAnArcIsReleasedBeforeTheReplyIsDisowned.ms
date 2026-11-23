// @xfail(raiser): Arc cells are not built on the Raiser VM yet
// @skip-js: Arc<T> is a C-backend atomic-rc box; no js binding
// @stdout: sync 12 1
// @stdout: sync 12 1
// @stdout: awaits 12 1
// @stdout: awaits 12 1
// @stdout: end
// @exit: 0
// note: the boundary release of an Arc parameter stays a finally around the method body, which must not move the kept class parameter's release after the reply's disown, in a method with no await and in one that awaits (ULTRALOCK V3, M1). The actor stays alive until the program ends, because stopping it first clears its roots and hides the violation
class Cell { other: Cell | null = null; n: int32 = 1; }
struct Answer { status: int32; body: Cell | null; }
struct Payload { buf: string; n: int32; }
function payload(): Arc<Payload> {
	return new Arc({ buf: "pay", n: 7 });
}
actor Keeper {
	keepSync(p: Arc<Payload>, x: Cell): Answer {
		return { status: p.n + x.n + 4, body: move x.other };
	}
	keepAwaits(p: Arc<Payload>, x: Cell): Answer {
		await Promise.resolve(0);
		return { status: p.n + x.n + 4, body: move x.other };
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
	const p = payload();
	for (let i = 0; i < 2; i += 1) {
		const r = await k.keepSync(p, move cycle());
		console.log(`sync ${r.status} ${r.body!.n}`);
	}
	for (let i = 0; i < 2; i += 1) {
		const r = await k.keepAwaits(p, move cycle());
		console.log(`awaits ${r.status} ${r.body!.n}`);
	}
	console.log("end");
}
await main();

// @stdout: got try 200 1
// @stdout: got try 200 1
// @stdout: got try 200 1
// @stdout: got nested 200 1
// @stdout: got nested 200 1
// @stdout: local try 200 1
// @stdout: local try 200 1
// @stdout: local try 200 1
// @stdout: local catch 200 1
// @stdout: local catch 200 1
// @stdout: try 200 1
// @stdout: try 200 1
// @stdout: try 200 1
// @stdout: catch 200 1
// @stdout: catch 200 1
// @stdout: nested 200 1
// @stdout: nested 200 1
// @stdout: early 200 1
// @stdout: early 200 1
// @exit: 0
// note: a cyclic value returned inside a try whose finally awaits leaves the frame's counts before the reply is disowned and completed, so the actor roots no cell of it when the reply crosses (ULTRALOCK V3, V6; old compiler: `M1 owner violation at free`). The return sits in the try, in the catch, and in a nested try, each with an awaiting finally, and before any await in the try. The actor stays alive until the program ends, because stopping it first clears its roots and hides the violation. The builders await an author async function, not `Promise.resolve`: a reply `move` must prove its root the sole owner of a fresh graph (ULTRALOCK V2), and the checker charges a builder that awaits the std native `Promise.resolve` as a side effect (NIM-REF AN-2). `got` moves into `o` rather than being copied, since a copy left in `got` is a live alias of the moved body
class Node { next: Node | null = null; n: int32 = 1; }
struct Answer { status: int32; body: Node; }
struct Outer { tag: int32; inner: Answer; }
async function tick(): Promise<void> { }
async function build(): Promise<Answer> {
	const a = new Node();
	a.next = new Node();
	a.next.next = a;
	await tick();
	return { status: 200, body: a };
}
function cycle(): Node {
	const a = new Node();
	a.next = new Node();
	a.next.next = a;
	return a;
}
async function buildPlain(): Promise<Answer> {
	const a = new Node();
	a.next = new Node();
	await tick();
	return { status: 200, body: a };
}
actor Reader {
	gotInTry(): Answer {
		let got = await buildPlain();
		let n = 0;
		try {
			return { status: got.status, body: move got.body };
		} finally {
			await Promise.resolve(0);
			n += 1;
		}
	}
	gotNested(): Answer {
		let got = await buildPlain();
		let n = 0;
		try {
			try {
				await Promise.resolve(0);
				return { status: got.status, body: move got.body };
			} finally {
				await Promise.resolve(0);
				n += 1;
			}
		} finally {
			await Promise.resolve(0);
			n += 2;
		}
	}
	localInTry(): Answer {
		const a = cycle();
		try {
			await Promise.resolve(0);
			return { status: 200, body: a };
		} finally {
			await Promise.resolve(0);
		}
	}
	localInCatch(): Answer {
		const a = cycle();
		try {
			await Promise.resolve(0);
			throw new Error("x");
		} catch (e) {
			await Promise.resolve(0);
			return { status: 200, body: a };
		} finally {
			await Promise.resolve(0);
		}
	}
	inTry(): Answer {
		let got = await build();
		let o: Outer = { tag: 1, inner: move got };
		let n = 0;
		try {
			await Promise.resolve(0);
			return { status: o.inner.status, body: move o.inner.body };
		} finally {
			await Promise.resolve(0);
			n += 1;
		}
	}
	inCatch(): Answer {
		let got = await build();
		let o: Outer = { tag: 1, inner: move got };
		let n = 0;
		try {
			await Promise.resolve(0);
			throw new Error("x");
		} catch (e) {
			await Promise.resolve(0);
			return { status: o.inner.status, body: move o.inner.body };
		} finally {
			await Promise.resolve(0);
			n += 1;
		}
	}
	nested(): Answer {
		let got = await build();
		let o: Outer = { tag: 1, inner: move got };
		let n = 0;
		try {
			try {
				await Promise.resolve(0);
				return { status: o.inner.status, body: move o.inner.body };
			} finally {
				await Promise.resolve(0);
				n += 1;
			}
		} finally {
			await Promise.resolve(0);
			n += 2;
		}
	}
	early(): Answer {
		let got = await build();
		let o: Outer = { tag: 1, inner: move got };
		let n = 0;
		try {
			return { status: o.inner.status, body: move o.inner.body };
		} finally {
			await Promise.resolve(0);
			n += 1;
		}
	}
}
async function main(): Promise<void> {
	const r = new Reader();
	for (let i = 0; i < 3; i += 1) { const a = await r.gotInTry(); console.log(`got try ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 2; i += 1) { const a = await r.gotNested(); console.log(`got nested ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 3; i += 1) { const a = await r.localInTry(); console.log(`local try ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 2; i += 1) { const a = await r.localInCatch(); console.log(`local catch ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 3; i += 1) { const a = await r.inTry(); console.log(`try ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 2; i += 1) { const a = await r.inCatch(); console.log(`catch ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 2; i += 1) { const a = await r.nested(); console.log(`nested ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 2; i += 1) { const a = await r.early(); console.log(`early ${a.status} ${a.body.n}`); }
}
await main();

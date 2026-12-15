// @stdout: 200 1
// @stdout: 200 1
// @stdout: 200 1
// @stdout: literal 200 1
// @stdout: literal 200 1
// @stdout: literal 200 1
// @stdout: again 200 200 1
// @stdout: again2 200
// @stdout: again 200 200 1
// @stdout: again2 200
// @stdout: loop 3 3 3
// @exit: 0
// note: a value local or ordering temporary kept across an await lives in the frame; the frame releases it when the method completes, before the reply crosses to the caller, so no count of the cyclic body stays on the actor (ULTRALOCK V3, V6; old compiler: `200 1`, then `M1 owner violation at free`). A local read again after its would-be last read, in a later state or in a loop across an await, keeps its value. The builder awaits an author async function, not `Promise.resolve`: a reply `move` must prove its root the sole owner of a fresh graph (ULTRALOCK V2), and the checker charges a builder that awaits the std native `Promise.resolve` as a side effect (NIM-REF AN-2). `got` moves into `o` rather than being copied, since a copy left in `got` is a live alias of the moved body
class Node { next: Node | null = null; n: int32 = 1; }
struct Answer { status: int32; body: Node; }
struct Outer { tag: int32; inner: Answer; }
async function tick(): Promise<void> { }
async function build(): Promise<Answer> {
	const a = new Node();
	a.next = new Node();
	await tick();
	return { status: 200, body: a };
}
actor Reader {
	read(): Answer {
		let got = await build();
		let o: Outer = { tag: 1, inner: move got };
		await Promise.resolve(0);
		return { status: o.inner.status, body: move o.inner.body };
	}
	literal(): Answer {
		let o: Outer = { tag: 1, inner: await build() };
		await Promise.resolve(0);
		return { status: o.inner.status, body: move o.inner.body };
	}
	again(): int32 {
		const got = await build();
		const first = got.status;
		await Promise.resolve(0);
		const second = got.status;
		console.log(`again ${first} ${second} ${got.body.n}`);
		return second;
	}
	looped(): int32 {
		const got = await build();
		let sum = 0;
		for (let i = 0; i < 3; i += 1) {
			await Promise.resolve(0);
			sum += got.body.n;
		}
		return sum + got.body.n - 1 + 0 * got.status;
	}
}
async function main(): Promise<void> {
	const r = new Reader();
	for (let i = 0; i < 3; i += 1) { const a = await r.read(); console.log(`${a.status} ${a.body.n}`); }
	for (let i = 0; i < 3; i += 1) { const a = await r.literal(); console.log(`literal ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 2; i += 1) { const a = await r.again(); console.log(`again2 ${a}`); }
	console.log(`loop ${await r.looped()} ${await r.looped()} ${await r.looped()}`);
}
await main();

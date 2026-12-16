// @stdout: await 3|reassigned 5|captured 4|field 2
// @xfail(raiser): inbox 2026-12-17-raiser-a-struct-with-a-user-onmove-leaks-across-an-await-and-a-nullable-one-reads-a-nil-address.md
struct K { id: int32; }
struct H { k: K; n: int32; }
class D { k: K = { id: 0 }; }
function onMove(this ref dest: K, src: K): void { dest.id = src.id; }

async function tick(): Promise<void> {}
async function make(id: int32): Promise<H> { return { k: { id }, n: 0 }; }

async function acrossAwait(): Promise<int32> {
	let k: K = { id: 3 };
	await tick();
	return k.id;
}

async function reassigned(): Promise<int32> {
	let h: H = { k: { id: 3 }, n: 0 };
	h = await make(5);
	return h.k.id;
}

function captured(first: boolean): int32 {
	let k: K;
	if (first) { k = { id: 4 }; } else { k = { id: 5 }; }
	const read = (): int32 => k.id;
	return read();
}

async function storedInLoop(d: D): Promise<void> {
	for (let i: int32 = 1; i < 3; i++) {
		const k: K = { id: i };
		await tick();
		d.k = k;
	}
}

const d = new D();
await storedInLoop(d);
console.log(`await ${await acrossAwait()}|reassigned ${await reassigned()}|captured ${captured(true)}|field ${d.k.id}`);

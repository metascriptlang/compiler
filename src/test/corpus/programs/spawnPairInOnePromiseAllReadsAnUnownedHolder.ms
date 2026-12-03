// @stdout: unowned 2
// @stdout: owned 2
// @stdout: separate 2
// @stdout: nested 6
// @stdout: after 4
// @stdout: three 6
// note: two borrowing spawns in one Promise.all literal both read a holder, and the holder (or a holder one level up) keeps an edge to a local of the parent. The combinator joins handles and writes neither the holder nor its target, so the lend is not a change; Owned and Unowned edges, and one more level of holder, give the same result as the two spawns awaited one after the other. Run under MSCORPUS_SAN=1 and MSCORPUS_TSAN=1.

class P { name: string; constructor(name: string) { this.name = name; } }
class H { at: Unowned<P> | null = null; n: int32 = 1; }
class O { at: Owned<P> | null = null; n: int32 = 1; }
class Outer { inner: H = new H(); k: int32 = 2; }

function readH(h: Readonly<H>): int32 { return h.n; }
function readO(o: Readonly<O>): int32 { return o.n; }
function readOuter(w: Readonly<Outer>): int32 { return w.inner.n + w.k; }

async function unowned(): Promise<void> {
	const p = new P("abc");
	const h = new H();
	h.at = p;
	const both = await Promise.all([spawn((): int32 => readH(h)), spawn((): int32 => readH(h))]);
	console.log("unowned " + (both[0] + both[1]).toString());
}

async function owned(): Promise<void> {
	const o = new O();
	o.at = new P("abc");
	const both = await Promise.all([spawn((): int32 => readO(o)), spawn((): int32 => readO(o))]);
	console.log("owned " + (both[0] + both[1]).toString());
}

async function separateAwaits(): Promise<void> {
	const p = new P("abc");
	const h = new H();
	h.at = p;
	const a = spawn((): int32 => readH(h));
	const b = spawn((): int32 => readH(h));
	console.log("separate " + ((await a) + (await b)).toString());
}

async function nested(): Promise<void> {
	const p = new P("abc");
	const w = new Outer();
	w.inner.at = p;
	const both = await Promise.all([spawn((): int32 => readOuter(w)), spawn((): int32 => readOuter(w))]);
	console.log("nested " + (both[0] + both[1]).toString());
}

async function writtenAfterTheJoin(): Promise<void> {
	const p = new P("abc");
	const h = new H();
	h.at = p;
	const both = await Promise.all([spawn((): int32 => readH(h)), spawn((): int32 => readH(h))]);
	h.n = 3;
	console.log("after " + (both[0] + h.n).toString());
}

async function threeTasks(): Promise<void> {
	const p = new P("abc");
	const h = new H();
	h.at = p;
	h.n = 2;
	const all = await Promise.all([spawn((): int32 => readH(h)), spawn((): int32 => readH(h)), spawn((): int32 => readH(h))]);
	console.log("three " + (all[0] + all[1] + all[2]).toString());
}

await unowned();
await owned();
await separateAwaits();
await nested();
await writtenAfterTheJoin();
await threeTasks();

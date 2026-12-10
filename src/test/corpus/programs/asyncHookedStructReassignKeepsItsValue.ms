// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: awaitedCall: release5 now6 release6
// @stdout: afterAwait: release5 now6 release6
// @stdout: movedIn: now7 release7
// @stdout: movedOut: k8 release8
// @stdout: fieldMovedOut: k9 release9
// note: a local of an async function lives in its frame; reassigning it, moving into it or out of it (or out of its field) with a user onMoved that zeroes the moved-from value leaves the local holding its value, and each value is destroyed once (the Raiser ran the hook on the cell the local held).
struct Tok { n: int32; }
struct Pair { t: Tok; }
let seen: string = "";
function onMoved(this ref t: Tok): void { t.n = 0; }
function onDestroy(this t: Tok): void { if (t.n != 0) seen += ` release${t.n}`; }
function mint(n: int32): Tok { return { n }; }
async function mintLater(n: int32): Promise<Tok> { return { n }; }
async function tick(): Promise<void> { await Promise.resolve(); }
function report(tag: string): void { console.log(`${tag}:${seen}`); seen = ""; }

async function awaitedCall(): Promise<void> {
	let t = mint(5);
	t = await mintLater(6);
	seen += ` now${t.n}`;
}
async function afterAwait(): Promise<void> {
	let t = mint(5);
	await tick();
	t = mint(6);
	seen += ` now${t.n}`;
}
async function movedIn(): Promise<void> {
	const u = mint(7);
	let t = move(u);
	await tick();
	seen += ` now${t.n}`;
}
async function movedOut(): Promise<void> {
	let t = mint(8);
	await tick();
	const k = move(t);
	seen += ` k${k.n}`;
}
async function fieldMovedOut(): Promise<void> {
	let p: Pair = { t: mint(9) };
	await tick();
	const k = move(p.t);
	seen += ` k${k.n}`;
}

await awaitedCall(); report("awaitedCall");
await afterAwait(); report("afterAwait");
await movedIn(); report("movedIn");
await movedOut(); report("movedOut");
await fieldMovedOut(); report("fieldMovedOut");

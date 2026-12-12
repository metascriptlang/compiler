// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: assign: caught after=false made=1 dropped=1
// @stdout: loop: caught after=false made=1 dropped=1
// @stdout: flush 11
// @stdout: flush: caught after=false
// @stdout: async: caught after=false made=1 dropped=1
struct R { id: int32; }
struct K { id: int32; }
let made: int32 = 0;
let dropped: int32 = 0;
let sink: int32 = 0;
let after = false;
function onDestroy(this ref x: R): void { if (x.id != 0) dropped += 1; }
function onCopy(this ref dest: R, src: R): void {
	if (dest.id != 0) dropped += 1;
	dest.id = src.id;
	if (src.id != 0) made += 1;
}
function onCopy(this ref dest: K, src: K): void {
	if (src.id > 0) throw new Error("copy bad");
	dest.id = src.id;
}
function mkR(id: int32): R { made += 1; return { id: id }; }
function report(label: string, run: () => void): void {
	made = 0;
	dropped = 0;
	after = false;
	let outcome = "returned";
	try { run(); } catch (e) { outcome = "caught"; }
	console.log(`${label}: ${outcome} after=${after} made=${made} dropped=${dropped}`);
}

function assign(): void { const r = mkR(5); const a: K = { id: 1 }; let c: K = { id: 0 }; c = a; after = true; sink = c.id + a.id + r.id; }
function loop(): void {
	const a: K = { id: 1 };
	for (let i: int32 = 0; i < 3; i += 1) {
		const r = mkR(i + 1);
		let c: K = { id: 0 };
		c = a;
		after = true;
		sink = c.id + r.id;
	}
}
struct Buf { n: int32; }
function onDestroy(this ref b: Buf): void { if (b.n != 0) console.log(`flush ${b.n}`); }
function flushed(): int32 { const b: Buf = { n: 11 }; const a: K = { id: 1 }; let c: K = { id: 0 }; c = a; after = true; return c.id + b.n + a.id; }
async function later(): Promise<void> { await Promise.resolve(0); const r = mkR(3); const a: K = { id: 1 }; let c: K = { id: 0 }; c = a; after = true; sink = c.id + a.id + r.id; }

report("assign", assign);
made = 0;
dropped = 0;
after = false;
try { loop(); } catch (e) { console.log(`loop: caught after=${after} made=${made} dropped=${dropped}`); }
after = false;
try { console.log(`flush: ${flushed()}`); } catch (e) { console.log(`flush: caught after=${after}`); }
made = 0;
dropped = 0;
after = false;
try { await later(); } catch (e) { console.log(`async: caught after=${after} made=${made} dropped=${dropped}`); }

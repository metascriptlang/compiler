// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: assign: caught after=false made=1 dropped=1
// @stdout: return: caught after=false
// @stdout: array: caught after=false
// @stdout: field: caught after=false
// @stdout: sinkArg: caught after=false
// @stdout: push: caught after=false
// @stdout: move: caught after=false
// @stdout: loop: caught after=false made=1 dropped=1
// @stdout: flush 11
// @stdout: flush: caught after=false
// @stdout: async: caught after=false made=1 dropped=1
struct R { id: int32; }
struct K { id: int32; }
struct H { r: R; k: K; }
struct W { h: H; }
struct M { id: int32; }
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
function onDestroy(this ref m: M): void { if (m.id != 0) dropped += 1; }
function onMove(this ref dest: M, src: M): void {
	if (src.id > 100) throw new Error("move bad");
	dest.id = src.id;
}
function mkR(id: int32): R { made += 1; return { id: id }; }
function mkM(id: int32): M { made += 1; return { id: id }; }
function mkH(id: int32): H { return { r: mkR(7), k: { id: id } }; }
function ret(h: H): H { return h; }
function eat(sink v: H): int32 { return v.k.id; }
function report(label: string, run: () => void, counted: boolean): void {
	made = 0;
	dropped = 0;
	after = false;
	let outcome = "returned";
	try { run(); } catch (e) { outcome = "caught"; }
	console.log(counted ? `${label}: ${outcome} after=${after} made=${made} dropped=${dropped}` : `${label}: ${outcome} after=${after}`);
}

function assign(): void { const r = mkR(5); const a: K = { id: 1 }; let c: K = { id: 0 }; c = a; after = true; sink = c.id + a.id + r.id; }
function returned(): void { const h = mkH(1); const c = ret(h); after = true; sink = c.k.id + h.k.id; }
function array(): void { const h = mkH(1); const xs = [h, h]; after = true; sink = xs.length + h.k.id; }
function field(): void { const h = mkH(1); const w: W = { h: h }; after = true; sink = w.h.k.id + h.k.id; }
function sinkArg(): void { const h = mkH(1); sink = eat(h) + h.k.id; after = true; }
function push(): void { const h = mkH(1); const xs: H[] = []; xs.push(h); after = true; sink = xs.length + h.k.id; }
function moved(): void { const keep = mkM(5); let c = mkM(1); c = mkM(101); after = true; sink = c.id + keep.id; }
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

report("assign", assign, true);
report("return", returned, false);
report("array", array, false);
report("field", field, false);
report("sinkArg", sinkArg, false);
report("push", push, false);
report("move", moved, false);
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

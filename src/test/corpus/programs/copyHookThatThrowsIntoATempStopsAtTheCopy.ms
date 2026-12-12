// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): a copy temp or a sink source a throwing hook leaves half built leaks, as in the reference (inbox 2026-12-12-a-copy-temp-or-sink-source-leaks-when-a-copy-or-move-hook-throws-part-way)
// @stdout: return: caught after=false
// @stdout: array: caught after=false
// @stdout: field: caught after=false
// @stdout: sinkArg: caught after=false
// @stdout: push: caught after=false
// @stdout: move: caught after=false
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
function report(label: string, run: () => void): void {
	after = false;
	let outcome = "returned";
	try { run(); } catch (e) { outcome = "caught"; }
	console.log(`${label}: ${outcome} after=${after}`);
}

function returned(): void { const h = mkH(1); const c = ret(h); after = true; sink = c.k.id + h.k.id; }
function array(): void { const h = mkH(1); const xs = [h, h]; after = true; sink = xs.length + h.k.id; }
function field(): void { const h = mkH(1); const w: W = { h: h }; after = true; sink = w.h.k.id + h.k.id; }
function sinkArg(): void { const h = mkH(1); sink = eat(h) + h.k.id; after = true; }
function push(): void { const h = mkH(1); const xs: H[] = []; xs.push(h); after = true; sink = xs.length + h.k.id; }
function moved(): void { const keep = mkM(5); let c = mkM(1); c = mkM(101); after = true; sink = c.id + keep.id; }

report("return", returned);
report("array", array);
report("field", field);
report("sinkArg", sinkArg);
report("push", push);
report("move", moved);

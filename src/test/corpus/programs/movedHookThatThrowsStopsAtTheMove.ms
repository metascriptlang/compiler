// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): the Raiser counts the moved temp of a throwing onMoved as a second live item (inbox 2026-12-12-raiser-reports-the-moved-temp-live-after-a-throwing-onmoved)
// @stdout: after y=1 keep=5
// @stdout: moved: returned made=2 dropped=2 hooks=1
// @stdout: moved: caught made=2 dropped=2 hooks=1
struct R { id: int32; }
let made: int32 = 0;
let dropped: int32 = 0;
let hooks: int32 = 0;
function onDestroy(this ref x: R): void { if (x.id != 0) dropped += 1; }
function onCopy(this ref d: R, s: R): void { d.id = s.id; if (s.id != 0) made += 1; }
function onMoved(this ref r: R): void {
	hooks += 1;
	if (r.id > 100) throw new Error("moved bad");
	r.id = 0;
}
function mkR(id: int32): R { made += 1; return { id: id }; }
function work(id: int32): void {
	const keep = mkR(5);
	let x = mkR(id);
	let y = move x;
	console.log(`after y=${y.id} keep=${keep.id}`);
}
for (const id of [1, 101] as int32[]) {
	made = 0;
	dropped = 0;
	hooks = 0;
	let outcome = "returned";
	try { work(id); } catch (e) { outcome = "caught"; }
	console.log(`moved: ${outcome} made=${made} dropped=${dropped} hooks=${hooks}`);
}

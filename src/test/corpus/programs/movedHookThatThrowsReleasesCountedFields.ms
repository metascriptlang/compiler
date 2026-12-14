// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: after y=1 keep=5
// @stdout: counted: returned made=2 dropped=2
// @stdout: counted: caught made=2 dropped=2
// note: a move of a struct with a counted field whose onMoved raises leaves the counted field with one owner on the Raiser, as on C
struct R { id: int32; name: string; }
let made: int32 = 0;
let dropped: int32 = 0;
function onDestroy(this ref x: R): void { if (x.id != 0) dropped += 1; }
function onCopy(this ref d: R, s: R): void { d.id = s.id; d.name = s.name; if (s.id != 0) made += 1; }
function onMoved(this ref r: R): void {
	if (r.id > 100) throw new Error("moved bad");
	r.id = 0;
}
function mkR(id: int32): R { made += 1; return { id: id, name: "n".repeat(3) }; }
function work(id: int32): void {
	const keep = mkR(5);
	let x = mkR(id);
	let y = move x;
	console.log(`after y=${y.id} keep=${keep.id}`);
}
for (const id of [1, 101] as int32[]) {
	made = 0;
	dropped = 0;
	let outcome = "returned";
	try { work(id); } catch (e) { outcome = "caught"; }
	console.log(`counted: ${outcome} made=${made} dropped=${dropped}`);
}

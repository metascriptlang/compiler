// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: moved c=1 moves=1
// @stdout: throwing: returned moves=1
// @stdout: throwing: caught moves=1
// note: `c = move a` of a struct whose only hook is an onMove runs it once and leaves no cell behind on the Raiser, also when the hook raises
struct K { id: int32; }
let moves: int32 = 0;
function onMove(this ref dest: K, src: K): void { moves += 1; if (src.id > 100) throw new Error("move bad"); dest.id = src.id; }
function mkK(id: int32): K { return { id: id }; }
function plain(): void { let a = mkK(1); let c = mkK(0); c = move a; console.log(`moved c=${c.id} moves=${moves}`); }
function throwing(id: int32): void { let a = mkK(id); let c = mkK(0); c = move a; }
plain();
for (const id of [1, 101] as int32[]) {
	moves = 0;
	let outcome = "returned";
	try { throwing(id); } catch (e) { outcome = "caught"; }
	console.log(`throwing: ${outcome} moves=${moves}`);
}

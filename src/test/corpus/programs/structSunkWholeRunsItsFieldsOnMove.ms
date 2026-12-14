// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): the Raiser reports `a Ptr<void> that holds the address of a struct is not an object` when a holder's field onMove raises during the sink (inbox 2026-12-12-a-struct-sunk-as-a-whole-runs-no-onmove-of-its-fields)
// @stdout: whole 1 moves=1
// @stdout: two deep 2 moves=1
// @stdout: from a call 3 moves=1
// @stdout: declared 4 moves=0
// @stdout: into a field 5 moves=1
// @stdout: into an element 6 moves=1
// @stdout: nullable both held 7 moves=1
// @stdout: nullable from null -1 moves=0
// @stdout: nullable into null 8 moves=0
// @stdout: throwing: returned made=2 dropped=2
// @stdout: throwing: caught made=2 dropped=2
struct K { id: int32; }
struct H { k: K; n: int32; }
struct W { h: H; }
struct N { k: K | null; }
class Box { h: H = { k: { id: 0 }, n: 0 }; }
let moves: int32 = 0;
function onMove(this ref dest: K, src: K): void { moves += 1; dest.id = src.id; }
function mkH(id: int32): H { return { k: { id: id }, n: 0 }; }
function mkW(id: int32): W { return { h: mkH(id) }; }
function mkN(id: int32): N { return { k: id > 0 ? { id: id } : null }; }
function heldId(n: N): int32 { return n.k != null ? n.k.id : -1; }

function whole(): void { let a = mkH(1); let c = mkH(0); c = move a; console.log(`whole ${c.k.id} moves=${moves}`); }
function twoDeep(): void { let a = mkW(2); let c = mkW(0); c = move a; console.log(`two deep ${c.h.k.id} moves=${moves}`); }
function fromCall(): void { let c = mkH(0); c = mkH(3); console.log(`from a call ${c.k.id} moves=${moves}`); }
function declared(): void { let a = mkH(4); let d = move a; console.log(`declared ${d.k.id} moves=${moves}`); }
function intoField(): void { const b = new Box(); let a = mkH(5); b.h = move a; console.log(`into a field ${b.h.k.id} moves=${moves}`); }
function intoElement(): void { const xs: H[] = [mkH(0)]; let a = mkH(6); xs[0] = move a; console.log(`into an element ${xs[0].k.id} moves=${moves}`); }
function nullable(from: int32, into: int32, label: string): void {
	let a = mkN(from);
	let c = mkN(into);
	moves = 0;
	c = move a;
	console.log(`nullable ${label} ${heldId(c)} moves=${moves}`);
}

struct R { id: int32; }
struct T { id: int32; }
struct Pair { r: R; t: T; }
let made: int32 = 0;
let dropped: int32 = 0;
function onDestroy(this ref x: R): void { if (x.id != 0) dropped += 1; }
function onCopy(this ref dest: R, src: R): void { if (dest.id != 0) dropped += 1; dest.id = src.id; if (src.id != 0) made += 1; }
function onMove(this ref dest: T, src: T): void { if (src.id > 0) throw new Error("move bad"); dest.id = src.id; }
function mkR(id: int32): R { made += 1; return { id: id }; }
function mkPair(id: int32): Pair { return { r: mkR(7), t: { id: id } }; }
function throwing(id: int32): void { let a = mkPair(id); let c = mkPair(0); c = move a; console.log("after the sink"); }

for (const run of [whole, twoDeep, fromCall, declared, intoField, intoElement]) { moves = 0; run(); }
nullable(7, 1, "both held");
nullable(0, 1, "from null");
nullable(8, 0, "into null");
for (const id of [0, 1] as int32[]) {
	made = 0;
	dropped = 0;
	let outcome = "returned";
	try { throwing(id); } catch (e) { outcome = "caught"; }
	console.log(`throwing: ${outcome} made=${made} dropped=${dropped}`);
}

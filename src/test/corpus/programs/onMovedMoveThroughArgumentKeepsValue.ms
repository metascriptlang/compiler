// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: 7
// @stdout: arg move: copy=0 moved=1 dies=1
// @stdout: left: copy=0 moved=0 dies=1
// @stdout: 4 9
// @stdout: bind move: copy=0 moved=1 dies=0
// @stdout: left: copy=0 moved=0 dies=2
struct R { id: int32; n: int32; }
let copies: int32 = 0;
let moved: int32 = 0;
let dies: int32 = 0;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void { copies += 1; dest.id = src.id; dest.n = src.n; }
function onMoved(this ref r: R): void { moved += 1; r.id = 0; r.n = 0; }
function stat(label: string): void { console.log(`${label}: copy=${copies} moved=${moved} dies=${dies}`); copies = 0; moved = 0; dies = 0; }
function mk(id: int32): R { return { id: id, n: id + 5 }; }
function eat(sink r: R): int32 { return r.n; }
function viaArg(): void { let c = mk(2); console.log(eat(move c)); stat("arg move"); }
function bind(): void { let c = mk(4); const d = move c; console.log(`${d.id} ${d.n}`); stat("bind move"); }
viaArg(); stat("left");
bind(); stat("left");

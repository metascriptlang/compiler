// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: 2
// @stdout: bind move: copy=0 moved=1 dies=0
// @stdout: left: copy=0 moved=0 dies=2
struct R { id: int32; }
let copies: int32 = 0;
let moved: int32 = 0;
let dies: int32 = 0;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void { copies += 1; dest.id = src.id; }
function onMoved(this ref r: R): void { moved += 1; r.id = 0; }
function stat(label: string): void { console.log(`${label}: copy=${copies} moved=${moved} dies=${dies}`); copies = 0; moved = 0; dies = 0; }
function mk(id: int32): R { return { id: id }; }
function run(): void { let c = mk(2); const d = move c; console.log(d.id); stat("bind move"); }
run(); stat("left");

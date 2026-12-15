// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): the Raiser still binds a raising call of a literal to its own temporary, moved from and destroyed on zeros (built: moved=1 dies=1; inbox 2026-12-07-a-raising-call-temporary-held-across-a-second-raise-runs-the-hook-on-zeros)
// @stdout: built: copy=0 moved=0 dies=0
// @stdout: sink throws: copy=1 moved=0 dies=1
// @stdout: hhhhh caught
// @stdout: left: copy=0 moved=0 dies=1
struct R { id: int32; }
struct Held { r: R; label: string; }
struct Pair { r: R; n: int32; }
let copies: int32 = 0;
let moved: int32 = 0;
let dies: int32 = 0;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void { copies += 1; dest.id = src.id; }
function onMoved(this ref r: R): void { moved += 1; r.id = 0; }
function stat(label: string): void { console.log(`${label}: copy=${copies} moved=${moved} dies=${dies}`); copies = 0; moved = 0; dies = 0; }
function mk(id: int32): R { return { id: id }; }
function hold(id: int32): Held { return { r: mk(id), label: "h".repeat(id) }; }
function eat(sink r: R): int32 { return r.id; }
function eatHeld(sink h: Held): int32 { return h.r.id + h.label.length; }
function eatUnder(sink h: Held, limit: int32): int32 { if (h.r.id > limit) throw new Error("over the limit"); return h.r.id; }

function run(): void { const a = hold(5); stat("built"); let outcome = "returned"; try { console.log(eatUnder(a, 1)); } catch (err) { outcome = "caught"; } stat("sink throws"); console.log(`${a.label} ${outcome}`); }
run(); stat("left");

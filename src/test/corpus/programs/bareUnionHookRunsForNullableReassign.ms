// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): assigning over a nullable union of classes that holds a value drops the old value by count on the Raiser, so the hook never runs for it (the sink of a nullable lowers as a rebind in src/codegen/raiser/drcLower.ms emitStoreInto)
// @stdout: reassigned field 12
// @stdout: local nulled 76
// note: a union of classes with its own onDestroy runs it on the value a nullable field or local held when it is assigned over, as on C.
class Leaf { id: int32 = 0; }
class Twig { id: int32 = 0; }
type Plain = Leaf | Twig;
let closes: int32 = 0;
function onDestroy(this p: Plain): void { if (p instanceof Leaf) closes += p.id; if (p instanceof Twig) closes += p.id * 100; }
class MaybeOwner { p: Plain | null = null; }
function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }
function say(l: string): void { console.log(l + " " + closes.toString()); }
{ const o = new MaybeOwner(); o.p = leaf(4); o.p = leaf(8); }
say("reassigned field");
{ let m: Plain | null = leaf(64); m = null; }
say("local nulled");

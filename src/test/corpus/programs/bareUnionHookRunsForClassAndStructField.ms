// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: class field 1 1
// @stdout: struct field 5 2
// @stdout: reassign 53 4
// @stdout: ctor 53 5
// note: a union of classes with its own onDestroy runs it once for each value a class field or a struct field holds, and once for the value a reassigned field held, as on C.
class Leaf { id: int32 = 0; }
class Twig { id: int32 = 0; }
type Plain = Leaf | Twig;
let closes: int32 = 0;
let runs: int32 = 0;
function onDestroy(this p: Plain): void {
	if (p instanceof Leaf) { closes += p.id; runs += 1; }
	if (p instanceof Twig) { closes += p.id * 100; runs += 1; }
}
class Owner { p: Plain; constructor(p: Plain) { this.p = p; } }
struct SOwner { p: Plain; n: int32; }
function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }
function twig(id: int32): Twig { const l = new Twig(); l.id = id; return l; }
function say(label: string): void { console.log(label + " " + closes.toString() + " " + runs.toString()); }
{ const o = new Owner(leaf(1)); }
say("class field");
{ const o: SOwner = { p: leaf(4), n: 1 }; }
say("struct field");
{ const o = new Owner(leaf(16)); o.p = leaf(32); }
say("reassign");
{ const o = new Owner(leaf(0)); }
say("ctor");

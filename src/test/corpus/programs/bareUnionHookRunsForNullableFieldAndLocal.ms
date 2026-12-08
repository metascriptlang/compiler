// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: empty field 0 0
// @stdout: assigned field 2 1
// @stdout: local init 18 2
// @stdout: local null 18 2
// @stdout: local assigned 50 3
// @stdout: local loop 56 6
// note: a union of classes with its own onDestroy runs it for the value a nullable class field or a nullable local holds when it is dropped, once, and never for a null one (AN-45), on C and the Raiser; the loop declares the nullable local three times in one register.
class Leaf { id: int32 = 0; }
class Twig { id: int32 = 0; }
type Plain = Leaf | Twig;
let closes: int32 = 0;
let runs: int32 = 0;
function onDestroy(this p: Plain): void { runs += 1; if (p instanceof Leaf) closes += p.id; if (p instanceof Twig) closes += p.id * 100; }
class MaybeOwner { p: Plain | null = null; }
function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }
function say(l: string): void { console.log(l + " " + closes.toString() + " " + runs.toString()); }
{ const o = new MaybeOwner(); }
say("empty field");
{ const o = new MaybeOwner(); o.p = leaf(2); }
say("assigned field");
{ let m: Plain | null = leaf(16); }
say("local init");
{ let m: Plain | null = null; }
say("local null");
{ let m: Plain | null = null; m = leaf(32); }
say("local assigned");
for (let i: int32 = 1; i <= 3; i += 1) { let m: Plain | null = leaf(i); }
say("local loop");

// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: empty field 0
// @stdout: assigned field 2
// @stdout: local init 18
// @stdout: local null 18
// @stdout: local assigned 50
// note: a union of classes with its own onDestroy runs it on the value a nullable class field or a nullable local holds when it is dropped, and not for a null one. The sum is the oracle: C also runs the hook once on the empty value a nullable field destroys, which the Raiser does not (AN-45).
class Leaf { id: int32 = 0; }
class Twig { id: int32 = 0; }
type Plain = Leaf | Twig;
let closes: int32 = 0;
function onDestroy(this p: Plain): void { if (p instanceof Leaf) closes += p.id; if (p instanceof Twig) closes += p.id * 100; }
class MaybeOwner { p: Plain | null = null; }
function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }
function say(l: string): void { console.log(l + " " + closes.toString()); }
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

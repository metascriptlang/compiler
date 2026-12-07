// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): a nullable class field of a union with its own onDestroy and the elements of an array of it release by count on the Raiser, so the hook never runs (src/transform/lowering/destructorLifting.ms fillBody reaches the field as a Maybe struct, drcLower.ms lowers the array's destroy to a cell release)
// @stdout: nullable field 100 1
// @stdout: nullable empty 100 1
// @stdout: array 208 3
// note: a union of classes with its own onDestroy runs it for the value a nullable class field holds, never for a null field, and once for each element of an array of it, as on C.
class Leaf { id: int32 = 0; }
class Twig { id: int32 = 0; }
type Plain = Leaf | Twig;
let closes: int32 = 0;
let runs: int32 = 0;
function onDestroy(this p: Plain): void {
	if (p instanceof Leaf) { closes += p.id; runs += 1; }
	if (p instanceof Twig) { closes += p.id * 100; runs += 1; }
}
class MaybeOwner { p: Plain | null = null; }
function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }
function twig(id: int32): Twig { const l = new Twig(); l.id = id; return l; }
function say(label: string): void { console.log(label + " " + closes.toString() + " " + runs.toString()); }
{ const o = new MaybeOwner(); o.p = twig(1); }
say("nullable field");
{ const o = new MaybeOwner(); }
say("nullable empty");
{ const a: Plain[] = [leaf(8), twig(1)]; }
say("array");

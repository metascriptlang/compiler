// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): the elements of an array of a union with its own onDestroy release by count on the Raiser, so the hook never runs: the array cell has no destroy routine to carry it (src/raiser/vm.ms vmDestroyFn returns -1 for a Seq cell)
// @stdout: array 108 2
// note: a union of classes with its own onDestroy runs it once for each element of an array of it, as on C.
class Leaf { id: int32 = 0; }
class Twig { id: int32 = 0; }
type Plain = Leaf | Twig;
let closes: int32 = 0;
let runs: int32 = 0;
function onDestroy(this p: Plain): void {
	if (p instanceof Leaf) { closes += p.id; runs += 1; }
	if (p instanceof Twig) { closes += p.id * 100; runs += 1; }
}
function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }
function twig(id: int32): Twig { const l = new Twig(); l.id = id; return l; }
{ const a: Plain[] = [leaf(8), twig(1)]; }
console.log("array " + closes.toString() + " " + runs.toString());

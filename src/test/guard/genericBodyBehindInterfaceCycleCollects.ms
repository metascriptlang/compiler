// guard: a cycle through an object of a generic interface instance is collected when only a plain interface slot held it
//
// INVARIANT (NIM-REF CK-44 and AN-20: an instance and its body are one type, marked by one identity in
//   the cycle walk): a cell typed by a plain interface is a cell of the instance bodies the checker accepted behind
//   it, so the interface can form a cycle whenever one of them can. The walk from an instance body must
//   recognise the instance it returns through as itself; the slot then drops its cell through the
//   cyclic decref and the collector frees the ring.
//   Axes: a body linking to its own instance (Link), through an array of it (Tree), and through
//   another generic class (Wrap and Holder).
//
// CONTROL: none inline; the same rings held through a `Link<number>` slot balance on every compiler.
//
// RED MEANS: an instance body was keyed apart from its instance in the cycle walk, so a plain interface
//   holding it was classified acyclic and the rings leak. Run /trace-ref on identityOf and cfaAux
//   (transform/cycles.ms) and the body's typeInst (checker/types.ms instantiateGenericBody).
// GUARD-BALANCE TOTAL

interface Narrow { x: number }
interface Link<P> { x: number; next: Link<P> | null; tag: P }
interface Tree<P> { x: number; kids: Tree<P>[]; tag: P }
interface Wrap<P> { x: number; inner: Holder<P> }
class Holder<P> { back: Wrap<P> | null = null; tag: P; constructor(tag: P) { this.tag = tag; } }
class Shelf { slot: Narrow | null = null; }

function link(i: number): Narrow {
	const l: Link<number> = { x: i, next: null, tag: i };
	l.next = l;
	return l;
}

function tree(i: number): Narrow {
	const t: Tree<number> = { x: i, kids: [], tag: i };
	t.kids.push(t);
	return t;
}

function wrap(i: number): Narrow {
	const w: Wrap<number> = { x: i, inner: new Holder<number>(i) };
	w.inner.back = w;
	return w;
}

const shelf = new Shelf();
let total: number = 0;
for (let i: int32 = 0; i < 300; i += 1) {
	shelf.slot = link(1);
	total += 1;
	shelf.slot = tree(2);
	total += 1;
	shelf.slot = wrap(3);
	total += 1;
	shelf.slot = null;
}
console.log("done", total);

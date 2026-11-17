// @skip-js: the cycle collector exists only in the C runtime
// @skip-raiser: the cycle collector exists only in the C runtime; the Raiser VM has no msOrcCollect host function
// @stdout: collected=1
// note: a cycle that closes through a subclass of a generic instance is collected. `Linked extends Cell<P>` makes every `Cell<P>` slot one that can hold a `Linked`, so `Bag`, which holds a `Cell<P>`, and `Linked`, which holds a `Bag`, can form a cycle. Before, each mention of `Cell<P>` had its own body, the one written after `extends` alone was marked as extended, and `Bag` and `Linked` were emitted as acyclic: the cycle below was never traced and printed collected=0.
extern function msOrcCollect(): void;

let destroyed = 0;

class P { name: string = "p"; }
class Cell<T> { v: T; constructor(v: T) { this.v = v; } }
class Bag { c: Cell<P> | null = null; }
class Linked extends Cell<P> {
	bag: Bag | null = null;
	constructor(v: P) { super(v); }
}

function onDestroy(this self: Linked): void {
	destroyed += 1;
}

function closeCycle(): void {
	const bag = new Bag();
	const linked = new Linked(new P());
	linked.bag = bag;
	bag.c = linked;
}

closeCycle();
msOrcCollect();
console.log(`collected=${destroyed}`);

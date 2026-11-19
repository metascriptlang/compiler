// @skip-js: the cycle collector exists only in the C runtime
// @skip-raiser: the cycle collector exists only in the C runtime; the Raiser VM has no msOrcCollect host function
// @stdout: collected=1
// note: a cycle that closes through a generic subclass of a generic class is collected. `Linked<U> extends Cell<U>` makes every `Cell<P>` slot one that can hold a `Linked<P>`, so `Bag`, which holds a `Cell<P>`, and `Linked<P>`, which holds a `Bag`, can form a cycle. Before, the extension was recorded on the body of `Cell<U>` alone, a holder of `Cell<P>` was emitted as acyclic, and the cycle below was never traced: it printed collected=0.
extern function msOrcCollect(): void;

let destroyed = 0;

class P { name: string = "p"; }
class Cell<T> { v: T; constructor(v: T) { this.v = v; } }
class Bag { c: Cell<P> | null = null; }
class Linked<U> extends Cell<U> {
	bag: Bag | null = null;
	constructor(v: U) { super(v); }
}

function onDestroy(this self: Linked<P>): void {
	destroyed += 1;
}

function closeCycle(): void {
	const bag = new Bag();
	const linked = new Linked<P>(new P());
	linked.bag = bag;
	bag.c = linked;
}

closeCycle();
msOrcCollect();
console.log(`collected=${destroyed}`);

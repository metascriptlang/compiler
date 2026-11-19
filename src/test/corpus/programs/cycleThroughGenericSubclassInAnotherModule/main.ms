// @skip-js: the cycle collector exists only in the C runtime
// @skip-raiser: the cycle collector exists only in the C runtime; the Raiser VM has no msOrcCollect host function
// @stdout: collected=1
// note: a cycle that closes through a generic subclass declared in another module than its generic parent and the parent's holder is collected. `lib` declares `Cell<T>` and `Bag`, which holds a `Cell<P>`; this module declares `Linked<U> extends Cell<U>`, which holds a `Bag`. `Bag` is emitted with `lib`, so its classification has to see a subclass `lib` never names.
import { P, Cell, Bag } from "./lib";

extern function msOrcCollect(): void;

let destroyed = 0;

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

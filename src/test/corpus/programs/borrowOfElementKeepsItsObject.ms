// @stdout: element 7 7 global 7 view 7 ref 7
class Item { v: int32 = 0; constructor(v: int32) { this.v = v; } }
class O { items: Item[] = [new Item(7), new Item(8)]; }
const shelf: Item[] = [new Item(7), new Item(8)];

function replaceThenRead(o: O, b: Borrow<Item>): int32 {
	o.items[0] = new Item(500);
	return b.v;
}

function replacePlain(o: O, b: Item): int32 {
	o.items[0] = new Item(500);
	return b.v;
}

function replaceShelf(b: Borrow<Item>): int32 {
	shelf[0] = new Item(500);
	return b.v;
}

function viaElement(): int32 {
	const o = new O();
	return replaceThenRead(o, o.items[0]);
}

function viaPlain(): int32 {
	const o = new O();
	return replacePlain(o, o.items[0]);
}

function firstItem(o: O): Borrow<Item> { return o.items[0]; }

function viaView(): int32 {
	const o = new O();
	return replaceThenRead(o, firstItem(o));
}

struct Q { items: Item[]; n: int32; }

function firstOfQ(q: Q): Borrow<Item> { return q.items[0]; }

function replaceThroughRef(ref q: Q, b: Borrow<Item>): int32 {
	q.items = [new Item(500)];
	return b.v;
}

function viaRef(): int32 {
	let q: Q = { items: [new Item(7)], n: 1 };
	return replaceThroughRef(q, firstOfQ(q));
}

console.log(`element ${viaElement()} ${viaPlain()} global ${replaceShelf(shelf[0])} view ${viaView()} ref ${viaRef()}`);

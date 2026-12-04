// @stdout: element 7 7 global 7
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

console.log(`element ${viaElement()} ${viaPlain()} global ${replaceShelf(shelf[0])}`);

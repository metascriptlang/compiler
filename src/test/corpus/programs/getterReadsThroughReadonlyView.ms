// @stdout: 3 6 2 9 x,y 2 3 2 7
// note: a getter has no receiver to declare (TS2784), so it reads through Readonly<C> when its body neither writes this nor hands it to a writer: a field, another getter, a helper declared this: Readonly<C>, an inherited generic getter, a struct getter, and a field array whose read is itself read-only; a lazy getter that writes this still runs through a mutable reference.
class Box {
	n: int64 = 3;
	items: string[] = ["x", "y"];
	get size(): number { return this.n as number; }
	get doubled(): number { return this.size * 2; }
	get count(): number { return this.items.length; }
	scaled(this: Readonly<Box>, k: number): number { return this.size * k; }
	get tripled(): number { return this.scaled(3); }
	get joined(): string { return this.items.join(","); }
	get list(): string[] { return this.items; }
}
class Store<T> {
	vals: T[];
	constructor(vals: T[]) { this.vals = vals; }
	get length(): number { return this.vals.length; }
}
class Bytes extends Store<uint8> {
	constructor() { super([1, 2, 3]); }
}
struct Pair {
	items: int32[];
	get count(): number { return this.items.length; }
}
class Lazy {
	cache: number = 0;
	get value(): number { if (this.cache == 0) this.cache = 7; return this.cache; }
}
function read(b: Readonly<Box>): string {
	return `${b.size} ${b.doubled} ${b.count} ${b.tripled} ${b.joined} ${b.list.length}`;
}
function len(b: Readonly<Bytes>): number { return b.length; }
function pairCount(p: Readonly<Pair>): number { return p.count; }
const lazy = new Lazy();
const pair: Pair = { items: [4, 5] };
console.log(read(new Box()), len(new Bytes()), pairCount(pair), lazy.value);

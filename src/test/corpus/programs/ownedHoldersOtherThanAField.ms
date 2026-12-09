// note: Owned<T> in Map, Set and nested array values, struct and tuple holders, generic holders, an owned union of classes, a subclass chain and an owned closure field: each keeps its object while a local reads it and releases it once when its holder is replaced, cleared or dropped.
// @stdout: 2 2 10 has 1 1 1 14 0 1
// @stdout: 23 2 13
// @stdout: 1 2 1 0 4 2 c
// @stdout: 6 11 56 31 55
// @stdout: x2 m12 null m15 b0:0 b1:2 b2:4
class N {
	id: int32;
	kids: Owned<N>[] = [];
	next: Owned<N> | null = null;
	up: Unowned<N> | null = null;
	constructor(id: int32) { this.id = id; }
}
function mk(id: int32): N { return new N(id); }
function sum(n: N): int32 {
	let s = n.id;
	for (const k of n.kids) s += sum(k);
	if (n.next != null) s += sum(n.next);
	return s;
}

class Reg {
	byName: Map<string, Owned<N>> = new Map<string, Owned<N>>();
	live: Set<Owned<N>> = new Set<Owned<N>>();
	nested: Map<string, Owned<N>[]> = new Map<string, Owned<N>[]>();
}
function ownedMapAndSetValues(): string {
	const r = new Reg();
	const a = mk(1);
	r.byName.set("a", a);
	r.byName.set("b", mk(2));
	r.live.add(a);
	r.live.add(mk(3));
	r.nested.set("x", [mk(4), mk(5)]);
	let s = r.byName.size.toString() + " " + r.live.size.toString();
	r.byName.set("a", mk(10));
	s = s + " " + (r.byName.get("a")?.id ?? -1).toString() + " " + (r.live.has(a) ? "has" : "no");
	r.byName.delete("b");
	r.live.delete(a);
	const xs = r.nested.get("x");
	if (xs != null) xs.pop();
	s = s + " " + r.byName.size.toString() + " " + r.live.size.toString() + " " + (r.nested.get("x")?.length ?? -1).toString();
	let total = 0;
	for (const [name, n] of r.byName) total += n.id + name.length;
	for (const n of r.live) total += n.id;
	r.byName.clear();
	r.live.clear();
	r.nested.clear();
	return s + " " + total.toString() + " " + r.byName.size.toString() + " " + a.id.toString();
}
console.log(ownedMapAndSetValues());
struct Slot { item: Owned<N> | null; weight: int32; }
class Rack {
	slots: Slot[] = [];
	pair: [Owned<N>, int32] | null = null;
}
function ownedStructAndTupleHolders(): string {
	const r = new Rack();
	r.slots.push({ item: mk(1), weight: 2 });
	r.slots.push({ item: mk(3), weight: 4 });
	r.slots.push({ item: null, weight: 5 });
	r.pair = [mk(6), 7];
	let total = 0;
	for (const s of r.slots) total += (s.item != null ? s.item.id : 0) * s.weight;
	const first = r.slots[0];
	r.slots[0] = { item: mk(8), weight: 1 };
	r.slots.pop();
	r.slots[1].item = null;
	total += (first.item != null ? first.item.id : 0) + (r.slots[0].item != null ? r.slots[0].item.id : 0);
	const p = r.pair;
	r.pair = null;
	return total.toString() + " " + r.slots.length.toString() + " " + (p != null ? p[0].id + p[1] : 0).toString();
}
console.log(ownedStructAndTupleHolders());
class Box<T> { item: T; constructor(item: T) { this.item = item; } }
class Tree<T> {
	value: T;
	kids: Owned<Tree<T>>[] = [];
	constructor(value: T) { this.value = value; }
}
class Shelf {
	box: Owned<Box<Owned<N>>> | null = null;
	index: Owned<Map<string, Owned<N>>> = new Map<string, Owned<N>>();
}
function count<T>(t: Tree<T>): int32 {
	let c = 1;
	for (const k of t.kids) c += count<T>(k);
	return c;
}
function ownedGenericHolderAndOwnedContainer(): string {
	const s = new Shelf();
	s.box = new Box<Owned<N>>(mk(1));
	s.index.set("k", mk(2));
	let out = (s.box != null ? s.box.item.id : 0).toString() + " " + (s.index.get("k")?.id ?? 0).toString();
	const old = s.box;
	s.box = new Box<Owned<N>>(mk(3));
	s.index = new Map<string, Owned<N>>();
	out = out + " " + (old != null ? old.item.id : 0).toString() + " " + s.index.size.toString();
	const t = new Tree<string>("r");
	t.kids.push(new Tree<string>("a"));
	t.kids[0].kids.push(new Tree<string>("b"));
	t.kids.push(new Tree<string>("c"));
	out = out + " " + count<string>(t).toString();
	t.kids.shift();
	return out + " " + count<string>(t).toString() + " " + t.kids[0].value;
}
console.log(ownedGenericHolderAndOwnedContainer());
class Leaf { v: int32; constructor(v: int32) { this.v = v; } }
class Pair { l: Owned<Leaf | Pair>; r: Owned<Leaf | Pair>; constructor(l: Leaf | Pair, r: Leaf | Pair) { this.l = l; this.r = r; } }
function total(t: Leaf | Pair): int32 {
	if (t instanceof Leaf) return t.v;
	return total(t.l) + total(t.r);
}
class Base { id: int32; kid: Owned<Base> | null = null; constructor(id: int32) { this.id = id; } weight(): int32 { return this.id; } }
class Heavy extends Base { extra: Owned<Base> | null = null; weight(): int32 { return this.id * 10 + (this.extra != null ? this.extra.weight() : 0); } }
function chain(b: Base): int32 { return b.weight() + (b.kid != null ? chain(b.kid) : 0); }
function ownedUnionOfClassesAndSubclass(): string {
	const t = new Pair(new Leaf(1), new Pair(new Leaf(2), new Leaf(3)));
	let s = total(t).toString();
	t.r = new Leaf(10);
	s = s + " " + total(t).toString();
	const h = new Heavy(2);
	h.extra = new Base(5);
	const b = new Base(1);
	b.kid = h;
	h.kid = new Heavy(3);
	s = s + " " + chain(b).toString();
	b.kid = h.kid;
	return s + " " + chain(b).toString() + " " + chain(h).toString();
}
console.log(ownedUnionOfClassesAndSubclass());
class Button {
	label: string;
	onPress: Owned<(times: int32) => string> | null = null;
	constructor(label: string) { this.label = label; }
}
function make(prefix: string, base: int32): Owned<(times: int32) => string> {
	return (times: int32): string => prefix + (base * times).toString();
}
function ownedClosureFields(): string {
	const b = new Button("ok");
	b.onPress = (times: int32): string => "x" + times.toString();
	let s = b.onPress != null ? b.onPress(2) : "none";
	b.onPress = make("m", 3);
	s = s + " " + (b.onPress != null ? b.onPress(4) : "none");
	const kept = b.onPress;
	b.onPress = null;
	s = s + " " + (b.onPress != null ? "set" : "null") + " " + (kept != null ? kept(5) : "none");
	const all: Button[] = [];
	for (let i = 0; i < 3; i += 1) {
		const each = new Button("b" + i.toString());
		each.onPress = make(each.label + ":", i);
		all.push(each);
	}
	for (const each of all) s = s + " " + (each.onPress != null ? each.onPress(2) : "");
	return s;
}
console.log(ownedClosureFields());

// @stdout: first 1
// @stdout: each 1,2,
// @stdout: values 2 entries a=1,b=2,
// @stdout: id 7
// note: Readonly<V> with V a Ref to a match struct is the read-only view of that Ref, as Readonly of a union of objects is the union of their read-only forms in TS; before, the mapped Readonly returned the bare Ref, so a value read through a Readonly<...> receiver was refused against its own declared type.
enum K { A, B }
struct D = match (kind: K) {
	K.A => { a: int32 },
	K.B => { b: int32 },
};
type R = Ref<D>;

class Holder<V> { items: V[] = []; }

function first<V>(h: Readonly<Holder<V>>): Readonly<V> { return h.items[0]; }

function* each<V>(h: Readonly<Holder<V>>): Iterator<Readonly<V>> {
	let i: int32 = 0;
	while (i < h.items.length) { yield h.items[i]; i = i + 1; }
}

function id<V>(x: Readonly<V>): Readonly<V> { return x; }

function countValues<V>(m: Readonly<Map<string, V>>): int32 {
	let n: int32 = 0;
	for (const v of m.values()) n = n + 1;
	return n;
}

function show(r: Readonly<R>): string {
	return match (r.kind) {
		K.A => String(r.a),
		K.B => String(r.b),
	};
}

function mk(kind: K, n: int32): R {
	return kind == K.A ? { kind: K.A, a: n } : { kind: K.B, b: n };
}

const h = new Holder<R>();
h.items.push(mk(K.A, 1));
h.items.push(mk(K.B, 2));
console.log(`first ${show(first(h))}`);
let seen = "";
for (const r of each(h)) seen = seen + show(r) + ",";
console.log(`each ${seen}`);
const m = new Map<string, R>();
m.set("a", mk(K.A, 1));
m.set("b", mk(K.B, 2));
let pairs = "";
for (const [k, v] of m.entries()) pairs = pairs + k + "=" + show(v) + ",";
console.log(`values ${countValues(m)} entries ${pairs}`);
console.log(`id ${show(id(mk(K.A, 7)))}`);

// @stdout: a 3 a 3 b 7 9 x 1
// note: `readonly` on a member of an object type literal only forbids writes through that type, as in TypeScript: its reads, a write to a sibling member, a pass to a parameter typed without the modifier and a copy into the mutable shape all keep working.
type Row = { readonly title: string; count: number };
type Mutable = { title: string; count: number };
type Box<T> = { readonly v: T };
type Outer = { inner: { readonly x: int32 } };
function renamed(m: Mutable): string { m.title = "b"; return m.title; }
function frozen(r: Row): string { return r.title; }
function unbox<T>(b: Box<T>): T { return b.v; }
const r: Row = { title: "a", count: 1 };
r.count = 2;
const m: Mutable = r;
m.count = 3;
const back: Row = { title: "x", count: 9 };
const o: Outer = { inner: { x: 1 } };
console.log(`${r.title} ${r.count} ${frozen(m)} ${m.count} ${renamed({ title: "a", count: 0 })} ${unbox<int32>({ v: 7 })} ${back.count} ${back.title} ${o.inner.x}`);

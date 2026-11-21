// @stdout: [] [0] [false] [] [0]
// @stdout: [] [0]
// note: a field whose literal type or literal union holds its zero ("", 0, false) may be left out of a struct literal and of a sized-array slot; it reads that zero on every backend.
struct S { k: int32; s: "" | "x"; n: 0 | 3; b: false; one: ""; z: 0; }
const v: S = { k: 1 };
console.log("[" + v.s + "]", "[" + String(v.n) + "]", "[" + String(v.b) + "]", "[" + v.one + "]", "[" + String(v.z) + "]");
struct W { inner: S; }
const w: W = { inner: { k: 2 } };
const slots: S[] = new Array<S>(1);
console.log("[" + w.inner.s + "]", "[" + String(slots.length > 0 ? slots[0].n : 9) + "]");

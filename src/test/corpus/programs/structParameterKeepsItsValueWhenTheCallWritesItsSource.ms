// @stdout: global 1 1 | readonly 1 | string first | whole first | nested 1 | field 1 | element 1 | local 1 | passed 1
struct Small { x: int32; y: int32; }
struct Wide { x: int32; a: int64; b: int64; c: int64; }
struct Named { x: int32; name: string; a: int64; b: int64; }
struct Inner { n: int32; a: int64; b: int64; c: int64; }
struct Outer { inner: Inner; k: int32; }
class Holder { w: Wide = { x: 1, a: 0, b: 0, c: 0 }; }
let gs: Small = { x: 1, y: 1 };
let gw: Wide = { x: 1, a: 0, b: 0, c: 0 };
let gn: Named = { x: 1, name: "first", a: 0, b: 0 };
let go: Outer = { inner: { n: 1, a: 0, b: 0, c: 0 }, k: 0 };
const holder = new Holder();
const ws: Wide[] = [{ x: 1, a: 0, b: 0, c: 0 }];
function bump(): void { gs.x = 8; gw.x = 8; gn.x = 8; }
function both(s: Small, w: Wide): string { bump(); return `${s.x} ${w.x}`; }
function readonlyView(w: Readonly<Wide>): int32 { gw.x = 9; return w.x; }
function renamed(n: Named): string { gn.name = "second-" + `${2}`; return n.name; }
function replaced(n: Named): string { gn = { x: 3, name: "third-" + `${3}`, a: 0, b: 0 }; return n.name; }
function nested(o: Outer): int32 { go.inner.n = 7; return o.inner.n; }
function viaField(w: Wide): int32 { holder.w.x = 5; return w.x; }
function viaElement(w: Wide): int32 { ws[0].x = 6; return w.x; }
function fromLocal(): int32 { const w: Wide = { x: 1, a: 0, b: 0, c: 0 }; return readonlyView(w); }
function passOn(w: Wide): int32 { return viaElementOf(w); }
function viaElementOf(w: Wide): int32 { gw.x = 2; return w.x; }
const r1 = both(gs, gw);
gw.x = 1;
const r2 = readonlyView(gw);
const r3 = renamed(gn);
gn.name = "first";
const r4 = replaced(gn);
const r5 = nested(go);
const r6 = viaField(holder.w);
const r7 = viaElement(ws[0]);
const r9 = fromLocal();
gw.x = 1;
const r10 = passOn(gw);
console.log(`global ${r1} | readonly ${r2} | string ${r3} | whole ${r4} | nested ${r5} | field ${r6} | element ${r7} | local ${r9} | passed ${r10}`);

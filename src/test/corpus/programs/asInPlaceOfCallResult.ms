// @stdout: const 7
// @stdout: member true
// @stdout: return 8
// @stdout: argument 9 ab
// @stdout: tuple 3 4
// @stdout: error e5
// note: `as` between types equal up to distinct reads its operand in place, so a call result operand is held in a temp first, in the order the expression names it.
struct P { x: int32; }
type D = distinct P;
type ResA<T> = { ok: true, value: T } | { ok: false, error: string };

let trace = "";
function held(x: int32): ResA<P> { return { ok: true, value: { x: x } }; }
function heldAfter(tag: string, x: int32): ResA<P> { trace += tag; return held(x); }
function mark(tag: string): int32 { trace += tag; return 0; }
function valueOf(r: ResA<D>): int32 { return r.ok ? (r.value as P).x : -1; }
function both(_: int32, r: ResA<D>): int32 { return valueOf(r); }
function viaReturn(): ResA<D> { return held(8) as ResA<D>; }
function failed(n: int32): ResA<P> { return { ok: false, error: "e" + n.toString() }; }
function pair(): [P, P] { return [{ x: 3 }, { x: 4 }]; }

const same = held(7) as ResA<D>;
console.log("const " + valueOf(same).toString());
console.log("member " + (held(1) as ResA<D>).ok.toString());
console.log("return " + valueOf(viaReturn()).toString());
const got = both(mark("a"), heldAfter("b", 9) as ResA<D>);
console.log("argument " + got.toString() + " " + trace);
const ds = pair() as [D, D];
console.log("tuple " + (ds[0] as P).x.toString() + " " + (ds[1] as P).x.toString());
const lost = failed(5) as ResA<D>;
console.log("error " + (lost.ok ? "ok" : lost.error));

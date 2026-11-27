// @stdout: top=10 viaRef=20 viaLocal=10 viaVec=10 nested=10 scalar=5 | readonly 1 1
// A Span cut from a ref parameter, directly or through its fields, keeps the element writes of a callee that grows nothing.
struct G { x: float32; w: float32; }
struct L { glyphs: Vec<G>; rows: Vec<int32>; }
struct Inner { b: Vec<G>; }
struct Outer { a: Inner; }

function shift(glyphs: Span<G>, by: float32): void {
	for (let k = 0; k < (glyphs.length as int32); k++) { glyphs[k].x = glyphs[k].x + by; }
}
function bump(xs: Span<float32>, by: float32): void {
	for (let k = 0; k < (xs.length as int32); k++) { xs[k] = xs[k] + by; }
}
function viaRef(ref out: L): void { shift(out.glyphs, 10.0); }
function viaLocal(): float32 { let m: L = { glyphs: [{ x: 0.0, w: 1.0 }], rows: [] }; shift(m.glyphs, 10.0); return m.glyphs[0].x; }
function viaVec(ref v: Vec<G>): void { shift(v, 10.0); }
function viaNested(ref o: Outer): void { shift(o.a.b, 10.0); }
function viaScalar(ref xs: Vec<float32>): void { bump(xs, 5.0); }

let gi: int32[] = [1, 2, 3];
function churn(): int32 {
	const nums: int32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return nums.length;
}
function rebindThenRead(v: Readonly<Span<int32>>): int32 { gi = [7, 7]; churn(); return v[0]; }
function readonlyViaRef(ref a: int32[]): int32 { return rebindThenRead(a); }
function rebindRefThenRead(v: Readonly<Span<int32>>, ref t: int32[]): int32 { t = [7, 7]; churn(); return v[0]; }
function readonlyBesideRef(ref a: int32[]): int32 { return rebindRefThenRead(a, a); }

let l: L = { glyphs: [{ x: 0.0, w: 1.0 }], rows: [] };
shift(l.glyphs, 10.0);
const top = l.glyphs[0].x;
viaRef(l);
let v: Vec<G> = [{ x: 0.0, w: 1.0 }];
viaVec(v);
let o: Outer = { a: { b: [{ x: 0.0, w: 1.0 }] } };
viaNested(o);
let xs: Vec<float32> = [0.0];
viaScalar(xs);
const r1 = readonlyViaRef(gi);
gi = [1, 2, 3];
const r2 = readonlyBesideRef(gi);
console.log(`top=${top} viaRef=${l.glyphs[0].x} viaLocal=${viaLocal()} viaVec=${v[0].x} nested=${o.a.b[0].x} scalar=${xs[0]} | readonly ${r1} ${r2}`);

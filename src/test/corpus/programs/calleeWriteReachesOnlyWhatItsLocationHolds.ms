// @stdout: 4 8 | set 1 | poly 2 8
// @stdout: 4 4 4 9 9 5 | vec 8 16
// A struct parameter or a local bound to an element keeps its value across a call exactly when the call can write it:
// resizing a `Vec<float32>` or writing an `int32` field cannot reach a `Color`, while assigning a field through `ref`,
// writing a `Color` element or resizing the value array a struct holds can.
struct Color { r: float32; g: float32; b: float32; a: float32; }
struct Poly { pts: Vec<float32>; }
class Ctx { inst: Vec<float32> = []; colors: Color[] = []; col: Color = { r: 0, g: 0, b: 0, a: 1 }; n: int32 = 0; }
let ctx = new Ctx();
let gp: Poly = { pts: [1, 2] };
let sink: float32 = 0;
function growTo(ref xs: Vec<float32>, n: int32): void { if ((xs.length as int32) < n) { xs.length = n; } }
function setCol(ref p: Color): void { p = { r: 9, g: 9, b: 9, a: 9 }; }
function bump(): void { ctx.n = ctx.n + 1; }
function paint(): void { ctx.colors[0].a = 9; }
function refill(): void { ctx.colors.length = 0; ctx.colors.push({ r: 5, g: 5, b: 5, a: 5 }); }
function viaGrow(c: Color): void { growTo(ctx.inst, 8); sink = sink + c.a; }
function viaSet(c: Color): float32 { setCol(ctx.col); return c.a; }
function viaPoly(p: Poly): int32 { growTo(gp.pts, 8); return p.pts.length as int32; }
function fieldCall(s: Ctx, i: int32): float32 { const c = s.colors[i]; bump(); return c.a; }
function growCall(s: Ctx, i: int32): float32 { const c = s.colors[i]; growTo(ctx.inst, 8); return c.a; }
function paintCall(s: Ctx, i: int32): float32 { const c = s.colors[i]; paint(); return c.a; }
function refillCall(s: Ctx, i: int32): float32 { const c = s.colors[i]; refill(); return c.a; }
function vecCall(s: Ctx): int32 { const v = s.inst; growTo(ctx.inst, 16); return v.length as int32; }
const c: Color = { r: 1, g: 2, b: 3, a: 4 };
viaGrow(c);
console.log(`${sink} ${ctx.inst.length} | set ${viaSet(ctx.col)} | poly ${viaPoly(gp)} ${gp.pts.length}`);
ctx.colors.push({ r: 1, g: 2, b: 3, a: 4 });
console.log(`${fieldCall(ctx, 0)} ${growCall(ctx, 0)} ${paintCall(ctx, 0)} ${ctx.colors[0].a} ${refillCall(ctx, 0)} ${ctx.colors[0].a} | vec ${vecCall(ctx)} ${ctx.inst.length}`);

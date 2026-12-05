// @stdout: struct 254|string 254|array 254|binary 254|closure 254|rest 254|ternary 5|maybe 71|fnMaybe 9|refPlace 1
class H { id: int32; constructor(id: int32) { this.id = id; } onDestroy() { } }
class C { v: int32 = 1; }
class Q { child: C = new C(); }
struct Flat { a: int32; }
let g: int32 = 254;
let e: int64 = 5 as int64;
let ni: int32 | null = 7;
let fn: (() => int32) | null = null;
function mkF(a: int32): Flat { return { a: a }; }
function bump(): int32 { g = 1; return 0; }
function bumpNi(): int32 { ni = 9; return 1; }
function dropFn(): int32 { fn = null; return 1; }
function takeFlat(y: int32, s: Flat): int32 { return y; }
function takeStr(y: int32, s: string): int32 { return y; }
function takeArr(y: int32, s: int32[]): int32 { return y; }
function restA(d: int32, ...xs: int32[]): int32 { return xs.length > 0 ? xs[0] : d; }
function takeFirst(y: int32, z: int32): int32 { return y; }
function add(a: int32, k: int32): int32 { return a * 10 + k; }
function setKey(ref v: int32, n: int32): void { v = n; }
function swapChild(q: Q): int32 { q.child = new C(); return 9; }
function callWith(f: () => int32, k: int32): int32 { return f() + k; }
function setE(p0: int64, h: uint16, k: int16): void { e = p0; }
function writeE(): uint16 { e = 77 as int64; return 0 as uint16; }
function run(): void {
	const out: string[] = [];
	out.push("struct " + takeFlat(g, mkF(bump())).toString());
	g = 254;
	out.push("string " + takeStr(g, "s" + bump().toString()).toString());
	g = 254;
	out.push("array " + takeArr(g, [bump()]).toString());
	g = 254;
	out.push("binary " + (g + mkF(bump()).a).toString());
	g = 254;
	let l: int32 = 254;
	const w = (): int32 => { l = 1; return 0; };
	out.push("closure " + takeFlat(l, mkF(w())).toString());
	g = 254;
	out.push("rest " + takeFirst(g, restA(0, bump())).toString());
	const b = out.length > 0;
	setE(e, writeE(), (b ? 0 : 1) as int16);
	out.push("ternary " + e.toString());
	out.push("maybe " + add(ni!, bumpNi()).toString());
	const h = new H(8);
	fn = (): int32 => h.id;
	out.push("fnMaybe " + callWith(fn!, dropFn()).toString());
	const r = new Q();
	setKey(r.child.v, swapChild(r));
	out.push("refPlace " + r.child.v.toString());
	console.log(out.join("|"));
}
run();

// @stdout: shift 2 2 | splicedel 2 2 | spliceins 2 4 | pop 3 2 | length 2 1 | other 2 3 | strings b b c b | vec 2 2 2 2 | roots 2 2 2
// @stdout: store shrink 2 grow 2 pop 2 | strings b b b | vec 2 2 | globalvec 2
// @skip-js: JS reads the viewed array live, so a shrink hands back undefined there; the snapshot-or-live choice is open
function shiftI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.shift(); return s[1]; }
function spliceDelI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.splice(0, 1); return s[1]; }
function spliceInsI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.splice(0, 0, 7); xs[0] = 9; return s[1]; }
function popI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.pop(); return s[2]; }
function lengthI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.length = 1; return s[1]; }
function otherI(s: Readonly<Span<int32>>, xs: int32[], ys: int32[]): int32 { ys.push(1); xs[1] = 9; return s[1]; }
function shiftS(s: Readonly<Span<string>>, xs: string[]): string { xs.shift(); return s[1]; }
function spliceDelS(s: Readonly<Span<string>>, xs: string[]): string { xs.splice(0, 1); return s[1]; }
function popS(s: Readonly<Span<string>>, xs: string[]): string { xs.pop(); return s[2]; }
function lengthS(s: Readonly<Span<string>>, xs: string[]): string { xs.length = 1; return s[1]; }

function shrinkStoreI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.length = 2; xs[1] = 9; return s[1]; }
function growStoreI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.length = 64; xs[1] = 9; return s[1]; }
function popStoreI(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.pop(); xs[1] = 9; return s[1]; }
function shrinkStoreS(s: Readonly<Span<string>>, xs: string[]): string { xs.length = 2; xs[1] = "z"; return s[1]; }
function growStoreS(s: Readonly<Span<string>>, xs: string[]): string { xs.length = 64; xs[1] = "z"; return s[1]; }
function popStoreS(s: Readonly<Span<string>>, xs: string[]): string { xs.pop(); xs[1] = "z"; return s[1]; }
function shrinkStoreRefVec(ref v: Vec<int32>, s: Readonly<Span<int32>>): int32 { v.length = 2; v[1] = 9; return s[1]; }
function growStoreRefVec(ref v: Vec<int32>, s: Readonly<Span<int32>>): int32 { v.length = 64; v[1] = 9; return s[1]; }
let gl: Vec<int32> = [1, 2, 3];
function shrinkStoreGlobal(s: Readonly<Span<int32>>): int32 { gl.length = 2; gl[1] = 9; return s[1]; }

let gv: Vec<int32> = [1, 2, 3];
function shiftGlobal(s: Readonly<Span<int32>>): int32 { gv.shift(); return s[1]; }

let gw: Vec<int32> = [1, 2, 3];
function spliceGlobal(s: Readonly<Span<int32>>): int32 { gw.splice(0, 1); return s[1]; }

class Item { n: int32 = 0; }
function item(n: int32): Item { const it = new Item(); it.n = n; return it; }
function shiftItems(s: Readonly<Span<Item>>, xs: Item[]): int32 { xs.shift(); return s[1].n; }

class Box { items: int32[] = [1, 2, 3]; }
function shiftBox(s: Readonly<Span<int32>>, b: Box): int32 { b.items.shift(); return s[1]; }

function run(): void {
	const a: int32[] = [1, 2, 3];
	const b: int32[] = [1, 2, 3];
	const c: int32[] = [1, 2, 3];
	const d: int32[] = [1, 2, 3];
	const e: int32[] = [1, 2, 3];
	const f: int32[] = [1, 2, 3];
	const none: int32[] = [];
	const rs = shiftI(a[0..3], a);
	const rd = spliceDelI(b[0..3], b);
	const ri = spliceInsI(c[0..3], c);
	const rp = popI(d[0..3], d);
	const rl = lengthI(e[0..3], e);
	const ro = otherI(f[0..3], f, none);
	const sa: string[] = ["a", "b", "c"];
	const sb: string[] = ["a", "b", "c"];
	const sc: string[] = ["a", "b", "c"];
	const sd2: string[] = ["a", "b", "c"];
	const ss = shiftS(sa[0..3], sa);
	const sd = spliceDelS(sb[0..3], sb);
	const sp = popS(sc[0..3], sc);
	const sl = lengthS(sd2[0..3], sd2);
	const rv = shiftGlobal(gv[0..3]);
	const rw = spliceGlobal(gw[0..3]);
	const items: Item[] = [item(1), item(2), item(3)];
	const ri2 = shiftItems(items[0..3], items);
	const box = new Box();
	const rb = shiftBox(box.items[0..3], box);
	console.log("shift", rs, a.length, "|", "splicedel", rd, b.length, "|", "spliceins", ri, c.length, "|", "pop", rp, d.length, "|", "length", rl, e.length, "|", "other", ro, f.length, "|", "strings", ss, sd, sp, sl, "|", "vec", rv, gv.length, rw, gw.length, "|", "roots", rb, box.items.length, ri2);
}
function runStores(): void {
	const a: int32[] = [1, 2, 3];
	const b: int32[] = [1, 2, 3];
	const c: int32[] = [1, 2, 3];
	const sa: string[] = ["a", "b", "c"];
	const sb: string[] = ["a", "b", "c"];
	const sc: string[] = ["a", "b", "c"];
	let va: Vec<int32> = [1, 2, 3];
	let vb: Vec<int32> = [1, 2, 3];
	const r1 = shrinkStoreI(a[0..3], a);
	const r2 = growStoreI(b[0..3], b);
	const r3 = popStoreI(c[0..3], c);
	const s1 = shrinkStoreS(sa[0..3], sa);
	const s2 = growStoreS(sb[0..3], sb);
	const s3 = popStoreS(sc[0..3], sc);
	const v1 = shrinkStoreRefVec(va, va[0..3]);
	const v2 = growStoreRefVec(vb, vb[0..3]);
	const g = shrinkStoreGlobal(gl[0..3]);
	console.log("store shrink", r1, "grow", r2, "pop", r3, "|", "strings", s1, s2, s3, "|", "vec", v1, v2, "|", "globalvec", g);
}
run();
runStores();

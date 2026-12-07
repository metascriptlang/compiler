// @stdout: ref 6 12 | out 9 12 | ext 9 15 | closure 9 25 | sibling 3 5 | mix 2.5 true -2 1
// note: a ref, an out and a `this ref` receiver that name a scalar part of a class's inline struct field are the address of those bytes with the part's width, so a write reaches the field and the fields beside it stay as they were

struct Pt { x: int32; y: int32; }
struct Mix { f: float64; ok: boolean; n: int8; }
class G { pad: int8 = 1; m: Mix = { f: 1.5, ok: false, n: -3 }; }
class H { before: int32 = 3; p: Pt = { x: 1, y: 2 }; after: int32 = 5; }

function setRef(ref n: int32, v: int32): void {
	n = v;
}

function addRef(ref n: int32): void {
	n += 10;
}

function fillOut(out n: int32, v: int32): void {
	n = v;
}

function setF(ref f: float64, v: float64): void {
	f = v;
}

function flip(ref b: boolean): void {
	b = !b;
}

function incN(ref n: int8): void {
	n += 1;
}

function bumpExt(this ref n: int32, d: int32): void {
	n += d;
}

function main(): void {
	const h = new H();
	setRef(h.p.x, 6);
	addRef(h.p.y);
	const refs = `ref ${h.p.x} ${h.p.y}`;
	fillOut(out h.p.x, 9);
	const outs = `out ${h.p.x} ${h.p.y}`;
	h.p.y.bumpExt(3);
	const exts = `ext ${h.p.x} ${h.p.y}`;
	const viaClosure = (): void => { addRef(h.p.y); };
	viaClosure();
	const closures = `closure ${h.p.x} ${h.p.y}`;
	const g = new G();
	setF(g.m.f, 2.5);
	flip(g.m.ok);
	incN(g.m.n);
	console.log(refs, "|", outs, "|", exts, "|", closures, "|", `sibling ${h.before} ${h.after}`, "|", `mix ${g.m.f} ${g.m.ok} ${g.m.n} ${g.pad}`);
}
main();

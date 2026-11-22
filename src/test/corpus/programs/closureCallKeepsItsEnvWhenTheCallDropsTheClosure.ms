// @stdout: global 7 | field 7 | slot 7 | string abc2 | read after 14 | method 14 | narrowed 14 | interface alias 14 | generic writer 14
class Box { v: int32 = 7; }
function poke(b: Box, cb: () => void): int32 { cb(); return b.v; }
function pokeStr(s: string, cb: () => void): string { cb(); return s; }

let f: (() => int32) | null = null;
function makeGlobal(): void { const box = new Box(); f = () => poke(box, () => { f = null; }); }

class Holder { f: (() => int32) | null = null; }
const h = new Holder();
function makeField(): void { const box = new Box(); h.f = () => poke(box, () => { h.f = null; }); }

const fs: (() => int32)[] = [];
function makeSlot(): void { const box = new Box(); fs.push(() => poke(box, () => { fs[0] = () => 0; })); }

let fstr: (() => string) | null = null;
function makeString(): void { const s = "abc" + `${1 + 1}`; fstr = () => pokeStr(s, () => { fstr = null; }); }

function mk(box: Box, clear: () => void): () => int32 { return () => { const r = poke(box, clear); return r + box.v; }; }
function readAfter(): int32 {
	let g: (() => int32) | null = null;
	g = mk(new Box(), () => { g = null; });
	return g!();
}

class Ctl { f: (() => int32) | null = null; drop(): void { this.f = null; } }
function mkDrop(box: Box, c: Ctl): () => int32 { return () => { const r = poke(box, () => c.drop()); return r + box.v; }; }
function method(): int32 { const c = new Ctl(); c.f = mkDrop(new Box(), c); return c.f!(); }

function narrowed(): int32 {
	let g: (() => int32) | null = null;
	g = mk(new Box(), () => { g = null; });
	if (g != null) return g();
	return 0;
}

interface Calls { f: () => int32; }
class Mutable implements Calls { f: () => int32 = () => 0; }
function callThrough(i: Calls): int32 { return i.f(); }
function interfaceAlias(): int32 { const m = new Mutable(); m.f = mk(new Box(), () => { m.f = () => 1; }); return callThrough(m); }

function setF<X extends Calls>(o: X, v: () => int32): void { o.f = v; }
const sg: Calls = { f: () => 0 };
function genericWriter(): int32 { sg.f = mk(new Box(), () => { setF(sg, () => 1); }); return sg.f(); }

makeGlobal();
const r1 = f!();
makeField();
const r2 = h.f!();
makeSlot();
const r3 = fs[0]();
makeString();
const r4 = fstr!();
const r5 = readAfter();
const r6 = method();
const r7 = narrowed();
const ra = interfaceAlias();
const rg = genericWriter();
console.log(`global ${r1} | field ${r2} | slot ${r3} | string ${r4} | read after ${r5} | method ${r6} | narrowed ${r7} | interface alias ${ra} | generic writer ${rg}`);

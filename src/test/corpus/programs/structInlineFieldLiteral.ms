// @stdout: 1 2 5 6 | 7 2 3 5 | 9 5 | 1 11 | 4 6
// note: an object literal of a class writes each struct field the class lays in its cell into that field's place, and runs the initializer of one it omits: a flat and a nested struct field, a literal given to a constructor and to a function, a spread of a class value with a field replaced, and a literal returned
struct P { x: int32; y: int32; }
struct Pair { a: P; b: P; n: int32; }
class H { p: P = { x: 1, y: 2 }; q: P; }
class N { tag: int32 = 7; pr: Pair; }
class Holder {
	h: H;
	constructor(h: H) { this.h = h; }
}

function viaArg(h: H): int32 { return h.q.x + h.p.y; }
function made(k: int32): H { return { p: { x: k, y: k }, q: { x: k + 2, y: 0 } }; }

const h: H = { q: { x: 5, y: 6 } };
const n: N = { pr: { a: { x: 1, y: 2 }, b: { x: 3, y: 4 }, n: 5 } };
const held = new Holder({ q: { x: 8, y: 9 } });
const spread: H = { ...h, q: { x: 10, y: 11 } };
const m = made(4);
console.log(h.p.x, h.p.y, h.q.x, h.q.y, "|", n.tag, n.pr.a.y, n.pr.b.x, n.pr.n, "|", held.h.q.y, viaArg({ q: { x: 3, y: 0 } }), "|", spread.p.x, spread.q.y, "|", m.p.x, m.q.x);

// @stdout: 3 | 5 9 21 7 -1.5 false -2 9 | 4 4 -9 7000 | -3 true -1
// note: a scalar struct held in a class field keeps its own bytes in the cell, so a whole write, a part write, a compound part write and the fields around it (padding included) read back as written

struct Pt { x: int32; y: int32; }
struct Wide { a: int8; b: float64; c: boolean; d: int16; }
struct Odd { u: int16; v: int16; }

class H {
	tag: int32 = 5;
	p: Pt = { x: 1, y: 2 };
	w: Wide = { a: -3, b: 2.5, c: true, d: 300 };
	o: Odd = { u: 4, v: 4 };
	after: int32 = 9;
}

function main(): void {
	const h = new H();
	const first = `${h.p.x + h.p.y}`;
	h.p = { x: 10, y: 20 };
	h.p.x = 9;
	h.p.y += 1;
	h.w = { a: 7, b: -1.5, c: false, d: -2 };
	const second = `${h.tag} ${h.p.x} ${h.p.y} ${h.w.a} ${h.w.b} ${h.w.c} ${h.w.d} ${h.after}`;
	const third = `${h.o.u} ${h.o.v}`;
	h.o = { u: -9, v: 7000 };
	h.w.b = h.w.b * 2.0;
	h.w.c = true;
	h.w.d += 1;
	console.log(first, "|", second, "|", third, h.o.u, h.o.v, "|", `${h.w.b} ${h.w.c} ${h.w.d}`);
}
main();

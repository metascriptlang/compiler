// @stdout: 4 12 | 100 13 3 5 100
// note: the address of a class's scalar struct field is the cell's memory plus the field's offset: a ref passed on twice, a mutating extension and a held Ptr all write the field's own bytes and leave the fields beside it alone

struct Pt { x: int32; y: int32; }
class H { before: int32 = 3; p: Pt = { x: 1, y: 2 }; after: int32 = 5; }

function grow(ref p: Pt, by: int32): void {
	p.x += by;
}

function twice(ref p: Pt): void {
	grow(p, 1);
	grow(p, 2);
}

function shift(this ref p: Pt, by: int32): void {
	p.y += by;
}

function main(): void {
	const h = new H();
	twice(h.p);
	h.p.shift(10);
	const first = `${h.p.x} ${h.p.y}`;
	const held = h.p as Ptr<Pt>;
	h.p.x = 100;
	held[].y += 1;
	console.log(first, "|", h.p.x, h.p.y, h.before, h.after, held[].x);
}
main();

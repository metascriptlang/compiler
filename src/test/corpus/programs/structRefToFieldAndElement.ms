// @stdout: field 8 6 | element 5 3 | both 1 -1 6 | class 7
// note: a ref to a struct held in a class field or an array element is the address of that value's own cell on the Raiser; the writes reach the field and the element

struct Pt { x: int32; y: int32; }

class Holder {
	pt: Pt = { x: 1, y: 2 };
	tag: int32 = 7;
}

function grow(ref p: Pt, by: int32): void {
	p.x += by;
	p.y = p.x - 2;
}

function main(): void {
	const h = new Holder();
	grow(h.pt, 7);
	const f = `field ${h.pt.x} ${h.pt.y}`;
	const pts: Pt[] = [{ x: 0, y: 0 }, { x: 1, y: 1 }];
	grow(pts[1], 4);
	const e = `element ${pts[1].x} ${pts[1].y}`;
	grow(pts[0], 1);
	grow(h.pt, 0);
	const both = `both ${pts[0].x} ${pts[0].y} ${h.pt.y}`;
	console.log(f, "|", e, "|", both, "|", `class ${h.tag}`);
}
main();

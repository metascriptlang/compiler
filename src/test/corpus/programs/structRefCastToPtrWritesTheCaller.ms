// @stdout: ref 7 12 | out 1 5 | borrow 9 4 94 | arg 9 | returned 21 31 | field 11 22 | elem 5 8
// note: a ref, this-ref, out or Borrow cast to Ptr is the address of the caller's struct, not of a copy: writes through the pointer reach the caller, a pointer handed back from a ref parameter, a local, a class field or an array element addresses the same struct, and p[] passes on as a ref

struct Pt { x: int32; y: int32; }
class Box { p: Pt = { x: 10, y: 20 }; }

function viaPtr(ref p: Pt): void {
	const q = p as Ptr<Pt>;
	q[].x = 7;
}

function bump(this ref p: Pt): void {
	const q = p as Ptr<Pt>;
	q[].y += 10;
}

function fillThrough(out p: Pt): void {
	const start: Pt = { x: 1, y: 2 };
	p = start;
	const q = p as Ptr<Pt>;
	q[].y = 5;
}

function sumBorrow(b: Borrow<Pt>): int32 {
	const q = b as Ptr<Pt>;
	return q[].x * 10 + q[].y;
}

function incr(ref p: Pt): void {
	p.x += 1;
}

function firstOf(ref s: Pt): Ptr<Pt> {
	return s as Ptr<Pt>;
}

function same(p: Ptr<Pt>): Ptr<Pt> {
	return p;
}

function fieldOf(b: Box): Ptr<Pt> {
	return b.p as Ptr<Pt>;
}

function elemOf(xs: Pt[], i: int32): Ptr<Pt> {
	return xs[i] as Ptr<Pt>;
}

function main(): void {
	let a: Pt = { x: 1, y: 2 };
	viaPtr(a);
	a.bump();
	const viaRef = `ref ${a.x} ${a.y}`;

	let o: Pt;
	fillThrough(out o);
	const viaOut = `out ${o.x} ${o.y}`;

	let owner: Pt = { x: 3, y: 4 };
	const held: Borrow<Pt> = owner;
	const seen = held as Ptr<Pt>;
	owner.x = 9;
	const viaBorrow = `borrow ${seen[].x} ${seen[].y} ${sumBorrow(owner)}`;

	const q = a as Ptr<Pt>;
	incr(q[]);
	incr(same(q)[]);
	const viaArg = `arg ${a.x}`;

	let t: Pt = { x: 20, y: 30 };
	firstOf(t)[].y = 31;
	const tp = same(t as Ptr<Pt>);
	tp[].x += 1;
	const fromRef = `returned ${t.x} ${t.y}`;

	const box = new Box();
	fieldOf(box)[].x = 11;
	same(box.p as Ptr<Pt>)[].y = 22;
	const fromField = `field ${box.p.x} ${box.p.y}`;

	let xs: Pt[] = [{ x: 1, y: 1 }, { x: 2, y: 2 }];
	elemOf(xs, 1)[].y = 8;
	same(xs[0] as Ptr<Pt>)[].x = 5;
	const fromElem = `elem ${xs[0].x} ${xs[1].y}`;

	console.log(viaRef, "|", viaOut, "|", viaBorrow, "|", viaArg, "|", fromRef, "|", fromField, "|", fromElem);
}
main();

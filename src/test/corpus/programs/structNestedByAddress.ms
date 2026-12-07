// @stdout: 50 99 13 4 1 | 3 4 | 1 0 0 2 1 | 6 6 7 12 2
// note: a nested scalar struct passed by ref, shifted through a mutating extension, replaced as a part, read whole through its address and held by a Ptr is the memory of its owner, as C holds it, whether the owner is a frame local, an array element or a cell

struct Pt { x: int32; y: int32; }
struct Pair { a: Pt; b: Pt; n: int32; }

function grow(ref p: Pair): void {
	p.a.x += 1;
	p.b.y = p.a.x * 2;
	p.n += 1;
}

function setA(ref p: Pair, v: Pt): void {
	p.a = v;
}

function readB(ref p: Pair): Pt {
	return p.b;
}

function shift(this ref p: Pair, d: int32): void {
	p.b.x += d;
}

function inner(ref q: Pt): void {
	q.x = 50;
}

function viaMember(ref p: Pair): void {
	inner(p.a);
}

function main(): void {
	let l: Pair = { a: { x: 1, y: 2 }, b: { x: 3, y: 4 }, n: 0 };
	grow(l);
	setA(l, { x: 7, y: 8 });
	const rb = readB(l);
	l.shift(10);
	viaMember(l);
	const pp = l as Ptr<Pair>;
	pp[].a.y = 99;
	const first = `${l.a.x} ${l.a.y} ${l.b.x} ${l.b.y} ${l.n} | ${rb.x} ${rb.y}`;
	const arr: Pair[] = [{ a: { x: 0, y: 0 }, b: { x: 0, y: 0 }, n: 0 }, { a: { x: 0, y: 0 }, b: { x: 0, y: 0 }, n: 0 }];
	grow(arr[1]);
	const second = `${arr[1].a.x} ${arr[1].a.y} ${arr[1].b.x} ${arr[1].b.y} ${arr[1].n}`;
	let c: Pair = { a: { x: 5, y: 6 }, b: { x: 7, y: 8 }, n: 0 };
	const bumpN = (): void => { c.n += 1; };
	grow(c);
	bumpN();
	console.log(first, "|", second, "|", `${c.a.x} ${c.a.y} ${c.b.x} ${c.b.y} ${c.n}`);
}
main();

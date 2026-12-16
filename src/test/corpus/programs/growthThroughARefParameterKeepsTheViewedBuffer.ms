// @stdout: field 10|slice 10|alias 10|callee of callee 10|object 10|module 10
struct Rows { items: int32[]; n: int32; }
class Shelf { v: Vec<int32> = []; }
struct Case { shelf: Shelf; n: int32; }

function four(): int32[] {
	const a: int32[] = [];
	for (let i: int32 = 7; i < 11; i++) a.push(i);
	return a;
}

function grow(ref r: Rows): void {
	for (let i: int32 = 0; i < 300; i++) r.items.push(i);
	r.items[3] = 99;
}

function growThenRead(ref r: Rows, w: Readonly<Span<int32>>): int32 {
	for (let i: int32 = 0; i < 300; i++) r.items.push(i);
	r.items[3] = 99;
	return w[3];
}

function growInACallee(ref r: Rows, w: Readonly<Span<int32>>): int32 {
	grow(r);
	return w[3];
}

function growShelf(ref c: Case, w: Readonly<Span<int32>>): int32 {
	for (let i: int32 = 0; i < 300; i++) c.shelf.v.push(i);
	c.shelf.v[3] = 99;
	return w[3];
}

let shared: Rows = { items: four(), n: 1 };

function run(): string {
	let a: Rows = { items: four(), n: 1 };
	const field = growThenRead(a, a.items);
	let b: Rows = { items: four(), n: 1 };
	const slice = growThenRead(b, b.items[0..4]);
	let c: Rows = { items: four(), n: 1 };
	const other = c.items;
	const alias = growThenRead(c, other);
	let d: Rows = { items: four(), n: 1 };
	const held = d.items;
	const nested = growInACallee(d, held);
	const shelf = new Shelf();
	for (const x of four()) shelf.v.push(x);
	let e: Case = { shelf, n: 1 };
	const object = growShelf(e, shelf.v);
	const module = growThenRead(shared, shared.items);
	return `field ${field}|slice ${slice}|alias ${alias}|callee of callee ${nested}|object ${object}|module ${module}`;
}
console.log(run());

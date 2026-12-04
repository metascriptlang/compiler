// @stdout: through 16 11 | order 1 2 3
// note: a ref parameter passed on to another ref parameter, twice, is still the caller's address: the innermost write is what the caller reads, and a part written at each level keeps its order

struct Pt { x: int32; y: int32; }

function inner(ref p: Pt): void {
	p.x = p.x * 2;
	p.y += 10;
}

function middle(ref p: Pt): void {
	p.x += 1;
	inner(p);
}

function outer(ref p: Pt): void {
	p.y = 1;
	middle(p);
	p.x += p.y - 1;
}

function trail(ref p: Pt, ref log: Pt): void {
	log.x = 1;
	p.x = log.x + 1;
	log.y = p.x + 1;
}

function main(): void {
	let a: Pt = { x: 2, y: 0 };
	outer(a);
	let b: Pt = { x: 0, y: 0 };
	let l: Pt = { x: 0, y: 0 };
	trail(b, l);
	console.log(`through ${a.x} ${a.y}`, "|", `order ${l.x} ${b.x} ${l.y}`);
}
main();

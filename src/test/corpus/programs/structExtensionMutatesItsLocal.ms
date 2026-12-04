// @stdout: bump 3 5 | twice 4 7 | tag p7 | nested 24 true
// note: a mutating extension method of a scalar struct reads and writes the caller's struct through its address, so the caller sees the writes after the call; the local stays a frame block on the Raiser

struct Pt { x: int32; y: int32; }
struct Gauge { lo: uint8; on: boolean; hi: float64; }

function bump(this ref p: Pt): void {
	p.x += 1;
	p.y = p.y + 2;
}

function twice(this ref p: Pt): void {
	p.bump();
	p.bump();
}

function flip(this ref g: Gauge, step: float64): void {
	g.on = !g.on;
	g.lo += 1;
	g.hi = g.hi + step;
}

function main(): void {
	let a: Pt = { x: 2, y: 3 };
	a.bump();
	const first = `bump ${a.x} ${a.y}`;
	let b: Pt = { x: 2, y: 3 };
	b.twice();
	const second = `twice ${b.x} ${b.y}`;
	let g: Gauge = { lo: 6, on: false, hi: 0.5 };
	g.flip(1.5);
	const prefix = ["p", "q"][0];
	const tag = `tag ${prefix}${g.lo}`;
	let last = 0;
	for (let i = 0; i < 4; i += 1) {
		let c: Pt = { x: i, y: i };
		c.bump();
		last += c.x + c.y;
	}
	console.log(first, "|", second, "|", tag, "|", `nested ${last} ${g.on}`);
}
main();

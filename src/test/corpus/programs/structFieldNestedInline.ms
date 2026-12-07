// @stdout: 9 2 3 5 5 | 101 2 3 202 7 | 3 5 | 101
// note: a class's nested scalar struct field is laid in the cell as C lays it: whole writes and reads, a nested part, a copy that stays a value, a ref the callee writes through and a closure that captures the owner all reach the same bytes, and the fields beside it stay as they were

struct Pt { x: int32; y: int32; }
struct Pair { a: Pt; b: Pt; n: int32; }
class H { before: int32 = 3; pr: Pair = { a: { x: 0, y: 0 }, b: { x: 0, y: 0 }, n: 0 }; after: int32 = 5; }

function grow(ref p: Pair): void {
	p.a.x += 1;
	p.b.y = p.a.x * 2;
	p.n += 1;
}

function main(): void {
	const h = new H();
	h.pr = { a: { x: 1, y: 2 }, b: { x: 3, y: 4 }, n: 5 };
	h.pr.a.x = 9;
	h.pr.b.y += 1;
	const q = h.pr;
	h.pr.a.x = 100;
	grow(h.pr);
	const bump = (): void => { h.pr.n += 1; };
	const peek = (): int32 => h.pr.a.x;
	bump();
	console.log(`${q.a.x} ${q.a.y} ${q.b.x} ${q.b.y} ${q.n}`, "|", `${h.pr.a.x} ${h.pr.a.y} ${h.pr.b.x} ${h.pr.b.y} ${h.pr.n}`, "|", h.before, h.after, "|", peek());
}
main();

// @stdout: 7 50 | 1 2 3 4
// note: a nested scalar struct field laid in a class cell gives its scalar part and its struct part to a ref parameter at the summed offset, and copies out as a value
struct Pt { x: int32; y: int32; }
struct Pair { a: Pt; b: Pt; }
class G { pr: Pair = { a: { x: 0, y: 0 }, b: { x: 0, y: 0 } }; tail: int64 = 0; }

function bump(ref v: int32): void { v += 5; }
function setX(ref q: Pt): void { q.x = 50; }

function main(): void {
	const g = new G();
	g.pr.b.y = 2;
	bump(g.pr.b.y);
	setX(g.pr.a);
	const twin = g.pr;
	g.pr = { a: { x: 1, y: 2 }, b: { x: 3, y: 4 } };
	console.log(`${twin.b.y} ${twin.a.x}`, "|", `${g.pr.a.x} ${g.pr.a.y} ${g.pr.b.x} ${g.pr.b.y}`);
}
main();

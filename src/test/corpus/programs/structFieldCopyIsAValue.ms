// @stdout: 1 2 9 2 9 50 | 5 6 | 3 4
// note: reading a class's scalar struct field into a local copies the value, a write to the field or the local afterwards reaches only its own side, and two references to one owner see one field

struct Pt { x: int32; y: int32; }
class H { p: Pt = { x: 1, y: 2 }; }

function main(): void {
	const o = new H();
	const q = o.p;
	o.p.x = 9;
	let r: Pt = o.p;
	r.y = 50;
	const first = `${q.x} ${q.y} ${o.p.x} ${o.p.y} ${r.x} ${r.y}`;
	const a = new H();
	const b = a;
	b.p.x = 4;
	a.p = { x: 5, y: 6 };
	const second = `${b.p.x} ${b.p.y}`;
	const c = new H();
	const d = new H();
	c.p = { x: 3, y: 4 };
	d.p = c.p;
	c.p.x = 100;
	console.log(first, "|", second, "|", `${d.p.x} ${d.p.y}`);
}
main();

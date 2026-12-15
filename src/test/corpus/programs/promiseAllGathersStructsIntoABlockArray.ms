// @stdout: 3 1 7 5 | 3 t1 z t1
// @serial
// note: Promise.all of struct values, scalar and with strings, is an array that grows, is written through its elements and is spliced like any array of structs, each string counted once per holder

struct Pt { x: int64; y: int64; }
struct Tag { name: string; n: int64; }
async function pt(i: int64): Promise<Pt> { return { x: i, y: i + 1 }; }
async function tag(i: int64): Promise<Tag> { return { name: "t" + i.toString(), n: i }; }

async function main(): Promise<void> {
	const ps = await Promise.all([pt(1), pt(2)]);
	ps.push({ x: 5, y: 6 });
	ps[0].y = 7;
	const ts = await Promise.all([tag(1), tag(2), tag(3)]);
	ts.push(ts[0]);
	ts[1].name = "z";
	ts.splice(2, 1);
	console.log(`${ps.length} ${ps[0].x} ${ps[0].y} ${ps[2].x} | ${ts.length} ${ts[0].name} ${ts[1].name} ${ts[2].name}`);
}
main();

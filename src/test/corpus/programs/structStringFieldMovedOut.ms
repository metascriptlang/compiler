// @stdout: moved 6 |  0 | 4 2
// note: a struct with a string part moved out of a class's field leaves the field zero and is released once, when the owner is destroyed after the move and when it is not

struct Tag { name: string; n: int32; }
class Holder { t: Tag = { name: "start", n: 4 }; }

function main(): void {
	let o: Holder | null = new Holder();
	o.t = { name: "mov".repeat(1) + "ed", n: 6 };
	const q = move o.t;
	const after = `${o.t.name} ${o.t.n}`;
	o = null;
	const p = new Holder();
	const r = move p.t;
	p.t = { name: "xy", n: 2 };
	console.log(`${q.name} ${q.n}`, "|", after, "|", `${r.n} ${p.t.n}`);
}
main();

// @stdout: abab 3 | ababab 7 | cdcd 5
// note: a struct with a string part copied out of a class's field is its own value: the owner dropped, the field overwritten and the owner's copy replaced leave it as it was

struct Tag { name: string; n: int32; }
class Holder { t: Tag = { name: "ab".repeat(2), n: 3 }; }

function main(): void {
	let o: Holder | null = new Holder();
	const q = o.t;
	o = null;
	const h = new Holder();
	h.t = { name: "ab".repeat(3), n: 7 };
	const r = h.t;
	h.t = { name: "cd".repeat(2), n: 5 };
	console.log(`${q.name} ${q.n}`, "|", `${r.name} ${r.n}`, "|", `${h.t.name} ${h.t.n}`);
}
main();

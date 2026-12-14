// @stdout: caught | oldold 1 | newnew 2
// note: a raise while building the second property of a struct written into a class's field leaves the field as it was and releases the string the first property built

struct Tag { name: string; n: int32; }
class Holder { t: Tag = { name: "old".repeat(2), n: 1 }; }

function boom(): int32 {
	throw new Error("boom");
}

function main(): void {
	const h = new Holder();
	let first = "ok";
	try {
		h.t = { name: "lost".repeat(3), n: boom() };
	} catch (e) {
		first = "caught";
	}
	const kept = `${h.t.name} ${h.t.n}`;
	h.t = { name: "new".repeat(2), n: 2 };
	console.log(first, "|", kept, "|", `${h.t.name} ${h.t.n}`);
}
main();

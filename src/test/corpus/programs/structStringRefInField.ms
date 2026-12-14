// @stdout: abab 2 | new 7 | cdcd:3 | 5 kept
// note: a struct with a string held in a class field, passed as a ref and an out, is read and written by the callee in the owner's cell, the caller sees the writes, and an owner replaced during the call keeps the cell the callee holds alive

struct Tag { name: string; n: int64; }
class Holder { t: Tag = { name: "init", n: 0 }; pre: int32 = 1; }

function bump(ref t: Tag): void {
	t.n += 1;
	t.name = t.name + t.name;
}
function rename(out t: Tag): void { t = { name: "new", n: 7 }; }
function raising(ref t: Tag): void {
	t.name = "par" + "tial";
	t.n = 5;
	throw new Error("boom");
}

let g = new Holder();
function replaceOwner(ref t: Tag): string {
	g = new Holder();
	t.name = "cd".repeat(2);
	t.n = 3;
	return `${t.name}:${t.n}`;
}

function main(): void {
	const h = new Holder();
	h.t = { name: "ab", n: 1 };
	bump(h.t);
	const first = `${h.t.name} ${h.t.n}`;
	rename(h.t);
	const second = `${h.t.name} ${h.t.n}`;
	const third = replaceOwner(g.t);
	let kept = "ok";
	try {
		raising(h.t);
	} catch (e) {
		kept = "kept";
	}
	console.log(first, "|", second, "|", third, "|", h.t.n, kept);
}
main();

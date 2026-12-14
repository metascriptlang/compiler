// @skip-js: a JS value has no byte representation to convert to Ptr<void> and back
// @stdout: ab!! 2 | cdcd 7 | ab!!
// note: a pointer to a struct with a string, of a local and of a class field, is its address: a write through it, a whole replacement through it and a round trip through Ptr<void> reach the owner's own memory with the strings counted once

struct Tag { name: string; n: int64; }
class Holder { t: Tag = { name: "x", n: 0 }; }

function setName(p: Ptr<Tag>, v: string): int64 {
	p[].name = v;
	p[].n += 1;
	return p[].n;
}
function whole(p: Ptr<Tag>): void { p[] = { name: "cd".repeat(2), n: 7 }; }
function read(p: Ptr<Tag>): string { return p[].name; }
function viaVoid(raw: Ptr<void>): void {
	const q = raw as Ptr<Tag>;
	q[].name = q[].name + "!";
}

function main(): void {
	let t: Tag = { name: "ab", n: 1 };
	const p = t as Ptr<Tag>;
	setName(p, "ab!");
	viaVoid(p as Ptr<void>);
	const first = `${t.name} ${t.n}`;
	const h = new Holder();
	const hp = h.t as Ptr<Tag>;
	setName(hp, "ab".repeat(3));
	whole(hp);
	const second = `${read(hp)} ${h.t.n}`;
	console.log(first, "|", second, "|", t.name);
}
main();

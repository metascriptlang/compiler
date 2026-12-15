// @stdout: nn2 null nn3 none nn1nn2nn3 123 3 nn2 nn1 2
// @stdout: a1b2 ab 2
// note: an element of an array of structs with strings read by a for-of, a cursor, find, a closure argument, a yield, a call argument, a field store or a push is a copy the reader releases, so no cell of it stays alive at the end of the program

struct Tag { name: string; n: int64; }
class Holder { t: Tag = { name: "init", n: 0 }; }

function nm(i: int64): string { return "n".repeat(2) + `${i}`; }
function tag(i: int64): Tag { return { name: nm(i), n: i }; }
function use(t: Tag): int64 { return t.n; }
function* gen(a: Tag[]): Generator<Tag> { for (let i = 0; i < a.length; i += 1) yield a[i]; }
function findWith(a: Tag[], fn: (x: Tag, i: number) => boolean): string {
	for (let i = 0; i < a.length; i += 1) {
		const x = a[i];
		if (fn(x, i)) return x.name;
	}
	return "none";
}
function firstOf(a: Tag[]): Tag { return a[0]; }

function reads(): string {
	const t: Tag[] = [tag(1), tag(2), tag(3)];
	const found = t.find((e) => e.n == 2);
	const misses = t.find((e) => e.n == 9);
	let seen = "";
	for (const e of gen(t)) seen += e.name;
	let each = "";
	for (const e of t) each += `${e.n}`;
	const h = new Holder();
	h.t = t[1];
	const b: Tag[] = [];
	b.push(t[0]);
	b.push(t[2]);
	return `${found != null ? found.name : "-"} ${misses == null ? "null" : "set"} ${findWith(t, (x, i) => x.n == 3)} ${findWith(t, (x, i) => x.n == 7)} ${seen} ${each} ${use(t[2])} ${h.t.name} ${firstOf(t).name} ${b.length}`;
}

function mapReads(): string {
	const m = new Map<string, string>();
	m.set("a", "1");
	m.set("b", "2");
	let fe = "";
	m.forEach((v: string, k: string) => { fe += k + v; });
	let order = "";
	for (const k of m.keys()) order += k;
	return `${fe} ${order} ${m.get("b") ?? "none"}`;
}

console.log(reads());
console.log(mapReads());

// Parity program — an object literal no struct member of a union holds builds the union's
// `Record` member from its keys, as a declaration, an argument and through a recursive alias,
// on every backend; a literal whose keys a struct member declares still builds that member.
//
// @stdout: record
// @stdout: record
// @stdout: record
// @stdout: {a:x;b:{c:y;};}
// @stdout: record a=1 b=2 size 2
// @stdout: fields 3
// @stdout: entries b=x
// @exit: 0

type U = string | Record<string, number>;

function kind(u: U): string { return typeof u === "string" ? "s" : "record"; }

function walk(u: U): string {
	if (typeof u === "string") return "s";
	let s = "record";
	for (const [k, x] of u) s += " " + k + "=" + x;
	return s + " size " + u.size;
}

const declared: U = { a: 1 };
console.log(typeof declared === "string" ? "s" : "record");
console.log(kind({ a: 1 }));

type V = string | Record<string, V>;
const nested: V = { a: "x" };
console.log(typeof nested === "string" ? "s" : "record");

function render(v: V): string {
	if (typeof v === "string") return v;
	let s = "{";
	for (const [k, x] of v) s += k + ":" + render(x) + ";";
	return s + "}";
}

console.log(render({ a: "x", b: { c: "y" } }));

const two: U = { a: 1, b: 2 };
console.log(walk(two));

interface Fields { a: number; }
type Mixed = Fields | Record<string, string>;

function show(m: Mixed): string {
	if (m instanceof Map) {
		let s = "entries";
		for (const [k, x] of m) s += " " + k + "=" + x;
		return s;
	}
	return `fields ${m.a}`;
}

console.log(show({ a: 3 }));
console.log(show({ b: "x" }));

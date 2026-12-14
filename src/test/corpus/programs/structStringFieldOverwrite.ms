// @stdout: 5250 ababab 299 bb ab 1 2 598 299
// note: a class's struct field with string parts, written whole in a loop, keeps the last value and releases each old string, with one string part, two string parts, a field before and after it and a subclass that inherits and adds one

struct Tag { name: string; n: int32; }
struct Duo { a: string; b: string; n: int64; }

class Holder { t: Tag = { name: "init", n: 0 }; }
class Wide { pre: int32 = 1; d: Duo = { a: "a", b: "b", n: 0 }; post: int32 = 2; }
class Sub extends Holder { u: Tag = { name: "u", n: 1 }; }

function pick(i: int32): string { return "ab".repeat(i % 3 + 1); }

function main(): void {
	const h = new Holder();
	const w = new Wide();
	const s = new Sub();
	let len = 0;
	for (let i = 0; i < 300; i += 1) {
		h.t = { name: pick(i), n: i };
		w.d = { a: pick(i + 1), b: "b".repeat(i % 2 + 1), n: i };
		s.t = { name: pick(i + 2), n: i * 2 };
		s.u = { name: pick(i), n: i };
		len += h.t.name.length + w.d.a.length + w.d.b.length + s.t.name.length + s.u.name.length;
	}
	console.log(len, h.t.name, h.t.n, w.d.b, w.d.a, w.pre, w.post, s.t.n, s.u.n);
}
main();

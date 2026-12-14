// @stdout: abab 1 | abab 1 | abab 1 | abab 1 | gone
// note: a class's struct field with a string part passed to a function, a method, a closure and a function value is a snapshot the callee keeps when it replaces the field

struct Tag { name: string; n: int32; }
class Holder { t: Tag = { name: "start", n: 4 }; }

function fresh(): Holder {
	const h = new Holder();
	h.t = { name: "ab".repeat(2), n: 1 };
	return h;
}

function replaces(t: Tag, h: Holder): string {
	h.t = { name: "gone".repeat(1), n: 9 };
	return `${t.name} ${t.n}`;
}

function replacesThis(this t: Tag, h: Holder): string {
	h.t = { name: "gone".repeat(1), n: 9 };
	return `${t.name} ${t.n}`;
}

function viaValue(t: Tag, h: Holder, f: (t: Tag, h: Holder) => string): string {
	return f(t, h);
}

function main(): void {
	const a = fresh();
	const first = replaces(a.t, a);
	const b = fresh();
	const second = b.t.replacesThis(b);
	const c = fresh();
	const fn = (t: Tag, h: Holder): string => replaces(t, h);
	const third = fn(c.t, c);
	const d = fresh();
	const fourth = viaValue(d.t, d, replaces);
	console.log(first, "|", second, "|", third, "|", fourth, "|", a.t.name);
}
main();

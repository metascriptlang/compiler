// @stdout: abab 2 | cdcd 3 | 6
// note: a class with a struct field holding a string, declared in one module, is written by a function of that module and read and replaced by another, so every chunk lays the field alike

import { Tag, Holder, put, show } from "./holder";

function main(): void {
	const h = new Holder();
	put(h, "ab".repeat(2), 2);
	const first = show(h);
	h.t = { name: "cd".repeat(2), n: 3 };
	const second = `${h.t.name} ${h.t.n}`;
	const copy: Tag = h.t;
	h.t.n += 3;
	console.log(first, "|", second, "|", h.t.n + copy.n - 3);
}
main();

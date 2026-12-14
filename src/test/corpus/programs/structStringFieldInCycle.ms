// @stdout: cycle ok 2
// note: owners whose class holds a struct with a string part and a reference back to each other are collected as a cycle, releasing the strings

struct Tag { name: string; n: int32; }
class Link { t: Tag = { name: "n", n: 0 }; next: Link | null = null; }

function build(count: int32): int32 {
	const a = new Link();
	const b = new Link();
	a.t = { name: "a".repeat(count), n: 1 };
	b.t = { name: "b".repeat(count), n: 1 };
	a.next = b;
	b.next = a;
	return a.t.n + b.t.n;
}

function main(): void {
	for (let i = 1; i < 4; i += 1) build(i);
	console.log("cycle ok", build(2));
}
main();

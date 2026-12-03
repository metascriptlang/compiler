// @stdout: generic chain 200000 sum 19999900000
// note: dropping the last reference to a 200 000-link chain of a generic class frees every node without overflowing the native stack on the C runtime and the Raiser alike
class Cons<T> {
	next: Cons<T> | null = null;
	v: T;
	constructor(v: T) { this.v = v; }
}

function build(n: number): Cons<number> {
	let head = new Cons<number>(0);
	for (let i = 1; i < n; i++) {
		const link = new Cons<number>(i);
		link.next = head;
		head = link;
	}
	return head;
}

function sum(head: Cons<number>): number {
	let s: number = 0;
	let at: Cons<number> | null = head;
	while (at != null) {
		s += at.v;
		at = at.next;
	}
	return s;
}

{
	const head = build(200000);
	console.log(`generic chain 200000 sum ${sum(head)}`);
}

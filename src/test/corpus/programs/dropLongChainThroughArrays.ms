// @stdout: array chain 200000 depth 200000
// note: dropping the last reference to a 200 000-link chain whose every link holds the next one in a one-element array frees every node without overflowing the native stack on the C runtime and the Raiser alike
class Link {
	next: Link[] = [];
}

function build(n: number): Link {
	let head = new Link();
	for (let i = 1; i < n; i++) {
		const link = new Link();
		link.next.push(head);
		head = link;
	}
	return head;
}

function depth(head: Link): number {
	let d: number = 1;
	let at = head;
	while (at.next.length > 0) {
		d += 1;
		at = at.next[0];
	}
	return d;
}

{
	const head = build(200000);
	console.log(`array chain 200000 depth ${depth(head)}`);
}

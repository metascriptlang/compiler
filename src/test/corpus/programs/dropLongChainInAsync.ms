// @stdout: async chain 200000 sum 19999900000
// note: a 200 000-link chain dropped at the end of an async function, after an await, frees every node without overflowing the stack of the strand or the task it runs on
class Link {
	next: Link | null = null;
	v: number = 0;
}

async function plain(n: number): Promise<number> {
	let head = new Link();
	for (let i = 1; i < n; i++) {
		const link = new Link();
		link.v = i;
		link.next = head;
		head = link;
	}
	await Promise.resolve(0);
	let s: number = 0;
	let p: Link | null = head;
	while (p != null) {
		s += p.v;
		p = p.next;
	}
	return s;
}

const s = await plain(200000);
console.log(`async chain 200000 sum ${s}`);

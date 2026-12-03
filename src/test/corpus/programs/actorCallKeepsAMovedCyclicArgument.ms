// @stdout: pushed 7
// @stdout: assigned 8
// @stdout: peeked 9
// @stdout: kept 7 destroyed=1
// @stdout: cleared destroyed=3
// @exit: 0
// @skip-js: onDestroy runs where the DRC runs; JS has no destructors
// @xfail(raiser): prints 'kept 7 destroyed=0' and 'cleared destroyed=0' where C prints destroyed=1 and destroyed=3
// note: an actor method that keeps a `move`d argument that can form a cycle takes the sender's count and root, as a send does: before, the CALL lent it and the reply's return registered a root on the sender's thread, so the actor's free aborted with an M1 owner violation. A parameter the method only reads stays lent (`peek`), and is destroyed by the sender's last use, so `c` is already destroyed when the actor is asked for its count.

let destroyed: int32 = 0;

class Link {
	next: Link | null = null;
	v: int64 = 7;
	onDestroy() { destroyed += 1; }
}

actor Keeper {
	links: Link[] = [];
	one: Link | null = null;

	push(l: Link): int64 { this.links.push(l); return l.v; }
	assign(l: Link): int64 { this.one = l; return l.v; }
	peek(l: Link): int64 { return l.v; }
	count(): int64 { return this.links.length; }
	clear(): int64 { this.links = []; this.one = null; return 0; }
}

async function main(): Promise<void> {
	const k = new Keeper();
	const a = new Link();
	console.log(`pushed ${await k.push(move a)}`);
	const b = new Link();
	b.v = 8;
	console.log(`assigned ${await k.assign(move b)}`);
	const c = new Link();
	c.v = 9;
	console.log(`peeked ${await k.peek(move c)}`);
	console.log(`kept ${await k.count() + 6} destroyed=${destroyed}`);
	await k.clear();
	console.log(`cleared destroyed=${destroyed}`);
}

await main();

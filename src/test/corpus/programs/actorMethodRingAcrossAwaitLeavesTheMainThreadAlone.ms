// @stdout: await 512
// @stdout: spawn 512
// note: an actor method that builds a cyclic ring, holds it across an await and cuts it afterwards keeps
// the ring in the actor's cycle roots, while the main thread builds and drops rings of its own. Before,
// the main thread's churn read a freed cell: "panic: load of value 232, which is not valid for type
// 'bool' runtime/drc.h:363:47 in msRememberCycle", exit 134, 5 runs in 5 on Linux x86-64. The variant
// suspends on a spawned task instead of a resolved promise (the card's own second axis: it crashed too).
class Node {
	next: Node | null = null;
}

function makeRing(n: int32): Node {
	const head = new Node();
	let prev = head;
	for (let i = 1; i < n; i += 1) {
		const node = new Node();
		prev.next = node;
		prev = node;
	}
	prev.next = head;
	return head;
}

function churn(rounds: int32): int32 {
	let made = 0;
	for (let r = 0; r < rounds; r += 1) {
		const ring = makeRing(8);
		made += 1;
	}
	return made;
}

actor Maker {
	make(n: int32): int32 {
		const ring = makeRing(n);
		await Promise.resolve(1);
		ring.next = null;
		return n;
	}
	makeSpawned(n: int32): int32 {
		const ring = makeRing(n);
		const h = spawn(() => 1);
		await h;
		ring.next = null;
		return n;
	}
}

const k = new Maker();
let total = 0;
for (let round = 0; round < 8; round += 1) {
	total += await k.make(64);
	total += churn(64) * 0;
}
console.log(`await ${total}`);
let spawned = 0;
for (let round = 0; round < 8; round += 1) {
	spawned += await k.makeSpawned(64);
	spawned += churn(64) * 0;
}
console.log(`spawn ${spawned}`);

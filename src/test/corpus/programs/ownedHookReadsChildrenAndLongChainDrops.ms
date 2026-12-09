// @skip-js: C-only by design: the program observes when the DRC destroys an object; JS frees nothing
// note: onDestroy of an owned tree runs once per node and reads the children it still owns (5 destroys, the hooks together saw 8); a 200000-node chain through Owned<N> | null drops in the same count without overflowing the stack.
// @stdout: sum 15
// @stdout: destroyed 5 seen 8
// @stdout: hops 200000
// @stdout: destroyed 200005
class N {
	id: int32;
	kids: Owned<N>[] = [];
	next: Owned<N> | null = null;
	constructor(id: int32) { this.id = id; }
}
function mk(id: int32): N { return new N(id); }
function sum(n: N): int32 {
	let s = n.id;
	for (const k of n.kids) s += sum(k);
	if (n.next != null) s += sum(n.next);
	return s;
}
let destroyed = 0;
let seen = 0;
function onDestroy(this n: N): void { destroyed += 1; seen += n.kids.length + (n.next != null && n.id < 10 ? n.next.id : 0); }
function hookReadsOwnedChildren(): int32 {
	const r = mk(1);
	r.next = mk(5);
	r.kids.push(mk(2));
	r.kids.push(mk(3));
	r.kids[0].kids.push(mk(4));
	return sum(r);
}
function longChainDrops(): int32 {
	const head = mk(0);
	let at = head;
	for (let i = 1; i < 200000; i += 1) {
		const n = mk(i);
		at.next = n;
		at = n;
	}
	let hops = 0;
	let p: N | null = head;
	while (p != null) { p = p.next; hops += 1; }
	return hops;
}
console.log("sum " + hookReadsOwnedChildren().toString());
console.log("destroyed " + destroyed.toString() + " seen " + seen.toString());
console.log("hops " + longChainDrops().toString());
console.log("destroyed " + destroyed.toString());

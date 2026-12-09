// note: an Owned<N> slot is emptied through each release path with the same stdout on every backend: field overwrite and null, array pop, shift, splice, index store, reverse and shrink, copies sharing elements, a node under two owners, destructuring and swap, reparenting, a throw while a tree is built, and a child held across an await; the SAN ledger checks each object is destroyed once.
// @stdout: 6 11 11 1
// @stdout: 36 28 27 20 118 7 13 0
// @stdout: 2 3 6 1 2 3 4 2 4 2,4,6,8
// @stdout: 15 16 1 16 9 7
// @stdout: 20 10 1 20 3 1 -1 0
// @stdout: 8 2 1 9 2 3
// @stdout: 258 stop at 4 unset
// @stdout: 2 3 1
class N {
	id: int32;
	kids: Owned<N>[] = [];
	next: Owned<N> | null = null;
	up: Unowned<N> | null = null;
	constructor(id: int32) { this.id = id; }
}
function mk(id: int32): N { return new N(id); }
function sum(n: N): int32 {
	let s = n.id;
	for (const k of n.kids) s += sum(k);
	if (n.next != null) s += sum(n.next);
	return s;
}

function ownedFieldOverwriteAndNull(): string {
	const a = mk(1);
	a.next = mk(2);
	a.next.next = mk(3);
	let s = sum(a).toString();
	a.next = mk(10);
	s = s + " " + sum(a).toString();
	a.next = a.next;
	s = s + " " + sum(a).toString();
	a.next = null;
	return s + " " + sum(a).toString();
}
console.log(ownedFieldOverwriteAndNull());
function fill(n: N, from: int32, count: int32): void {
	for (let i = 0; i < count; i += 1) n.kids.push(mk(from + i));
}
function ownedArrayEveryRemoval(): string {
	const r = mk(0);
	fill(r, 1, 8);
	let s = sum(r).toString();
	r.kids.pop();
	s = s + " " + sum(r).toString();
	r.kids.shift();
	s = s + " " + sum(r).toString();
	r.kids.splice(1, 2);
	s = s + " " + sum(r).toString();
	r.kids[0] = mk(100);
	s = s + " " + sum(r).toString();
	r.kids.reverse();
	s = s + " " + r.kids[0].id.toString();
	r.kids.shrink(2);
	s = s + " " + sum(r).toString();
	r.kids = [];
	return s + " " + sum(r).toString();
}
console.log(ownedArrayEveryRemoval());
function ownedArrayCopiesShareElements(): string {
	const r = mk(0);
	for (let i = 1; i <= 4; i += 1) r.kids.push(mk(i));
	const evens = r.kids.filter((k: N): boolean => k.id % 2 == 0);
	const copy = r.kids.slice(1);
	const both = [...r.kids, ...evens];
	const ids = r.kids.map((k: N): int32 => k.id * 2);
	r.kids = [];
	let s = evens.length.toString() + " " + copy.length.toString() + " " + both.length.toString();
	for (const k of both) s = s + " " + k.id.toString();
	return s + " " + ids.join(",");
}
console.log(ownedArrayCopiesShareElements());
function ownedDagSharedBetweenOwners(): string {
	const shared = mk(7);
	const a = mk(1);
	const b = mk(2);
	a.next = shared;
	b.next = shared;
	a.kids.push(shared);
	b.kids.push(shared);
	let s = sum(a).toString() + " " + sum(b).toString();
	a.next = null;
	a.kids.pop();
	s = s + " " + sum(a).toString() + " " + sum(b).toString();
	b.kids = [];
	return s + " " + sum(b).toString() + " " + shared.id.toString();
}
console.log(ownedDagSharedBetweenOwners());
function ownedDestructuringSwapAndOptionalReads(): string {
	const a = mk(1);
	const b = mk(2);
	a.next = mk(10);
	b.next = mk(20);
	const t = a.next;
	a.next = b.next;
	b.next = t;
	let s = (a.next?.id ?? 0).toString() + " " + (b.next?.id ?? 0).toString();
	const { next, id } = a;
	s = s + " " + id.toString() + " " + (next != null ? next.id : 0).toString();
	a.kids.push(mk(3));
	a.kids.push(mk(4));
	const [first, ...rest] = a.kids;
	a.kids = [];
	s = s + " " + first.id.toString() + " " + rest.length.toString() + " " + (a.next?.next?.id ?? -1).toString();
	const deep = b.next?.kids.length ?? -2;
	return s + " " + deep.toString();
}
console.log(ownedDestructuringSwapAndOptionalReads());
function adopt(parent: N, child: N): void {
	parent.kids.push(child);
	child.up = parent;
}
function detach(child: N): void {
	const p = child.up;
	if (p == null) return;
	const at = p.kids.indexOf(child);
	if (at >= 0) p.kids.splice(at, 1);
	child.up = null;
}
function ownedReparentKeepsSubtree(): string {
	const a = mk(1);
	const b = mk(2);
	const c = mk(3);
	adopt(c, mk(4));
	adopt(a, c);
	let s = sum(a).toString() + " " + sum(b).toString();
	detach(c);
	adopt(b, c);
	s = s + " " + sum(a).toString() + " " + sum(b).toString() + " " + (c.up != null ? c.up.id : 0).toString();
	const grand = c.kids[0];
	return s + " " + (grand.up != null ? grand.up.id : 0).toString();
}
console.log(ownedReparentKeepsSubtree());
function build(depth: int32, failAt: int32): N {
	const n = mk(depth);
	if (depth == failAt) throw new Error("stop at " + depth.toString());
	if (depth < 5) {
		n.kids.push(build(depth + 1, failAt));
		n.next = build(depth + 1, failAt);
	}
	return n;
}
function ownedThrowWhileBuilding(): string {
	let s = "";
	try {
		s = sum(build(0, 99)).toString();
		build(0, 4);
		s = s + " unreachable";
	} catch (e) {
		s = s + " " + (e as Error).message;
	}
	const r = mk(1);
	try {
		r.next = build(3, 5);
	} catch (e) {
		s = s + " " + (r.next != null ? "set" : "unset");
	}
	return s;
}
console.log(ownedThrowWhileBuilding());
async function step(n: N): Promise<int32> {
	await Promise.resolve(0);
	return n.id;
}
async function ownedAsyncHoldsOwnedAcrossAwait(): Promise<string> {
	const r = mk(1);
	r.next = mk(2);
	r.kids.push(mk(3));
	const viaNext = step(r.next);
	const kid = r.kids[0];
	r.next = null;
	r.kids = [];
	const a = await viaNext;
	const b = await step(kid);
	return a.toString() + " " + b.toString() + " " + sum(r).toString();
}
ownedAsyncHoldsOwnedAcrossAwait().then((s: string): void => { console.log(s); });

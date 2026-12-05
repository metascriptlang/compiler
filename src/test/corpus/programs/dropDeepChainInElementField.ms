// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: vec 1000000 dropped 1000000
// @stdout: array 1000000 dropped 1000000
// @stdout: one 1000000 dropped 1000000
// note: dropping the head of a 1 000 000-link chain whose every link holds the next as the single element of a Vec<Owned<Link>> field, of an Owned<Link>[] field, or in one Owned<Link> field, runs every onDestroy without overflowing the native stack: the element release of a class destroy goes through the same drop worklist as a field release
let vecDestroyed = 0;
class VecLink {
	kids: Vec<Owned<VecLink>> = [];
	onDestroy() { vecDestroyed += 1; }
}
function buildVec(count: int32): Owned<VecLink> {
	let head: Owned<VecLink> = new VecLink();
	for (let i: int32 = 1; i < count; i += 1) {
		const node: Owned<VecLink> = new VecLink();
		node.kids.push(head);
		head = node;
	}
	return head;
}

let arrDestroyed = 0;
class ArrLink {
	kids: Owned<ArrLink>[] = [];
	onDestroy() { arrDestroyed += 1; }
}
function buildArr(count: int32): Owned<ArrLink> {
	let head: Owned<ArrLink> = new ArrLink();
	for (let i: int32 = 1; i < count; i += 1) {
		const node: Owned<ArrLink> = new ArrLink();
		node.kids.push(head);
		head = node;
	}
	return head;
}

let oneDestroyed = 0;
class OneLink {
	next: Owned<OneLink> | null = null;
	onDestroy() { oneDestroyed += 1; }
}
function buildOne(count: int32): Owned<OneLink> {
	let head: Owned<OneLink> = new OneLink();
	for (let i: int32 = 1; i < count; i += 1) {
		const node: Owned<OneLink> = new OneLink();
		node.next = head;
		head = node;
	}
	return head;
}

let vecChain: Owned<VecLink> | null = buildVec(1000000);
vecChain = null;
console.log(`vec 1000000 dropped ${vecDestroyed}`);
let arrChain: Owned<ArrLink> | null = buildArr(1000000);
arrChain = null;
console.log(`array 1000000 dropped ${arrDestroyed}`);
let oneChain: Owned<OneLink> | null = buildOne(1000000);
oneChain = null;
console.log(`one 1000000 dropped ${oneDestroyed}`);

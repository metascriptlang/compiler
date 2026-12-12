// One process per arm: `bench <arm> [smoke]` runs the arm once and prints "<arm> <checksum>"; run.sh times the process.
// Every arm has the same algorithm, sizes and allocation pattern in bench.nim, and the checksums must agree.

import { argv, exit } from "std/process";

const smoke = argv.length > 2 && argv[2] == "smoke";

class Node {
	left: Node | null;
	right: Node | null;
	constructor(left: Node | null, right: Node | null) {
		this.left = left;
		this.right = right;
	}
}

function make(depth: int32): Node {
	if (depth == 0) {
		return new Node(null, null);
	}
	return new Node(make(depth - 1), make(depth - 1));
}

function count(node: Node): int64 {
	const left = node.left;
	const right = node.right;
	if (left === null || right === null) {
		return 1;
	}
	return 1 + count(left) + count(right);
}

function binaryTrees(): int64 {
	const minDepth: int32 = 4;
	const maxDepth: int32 = smoke ? 10 : 18;
	let total: int64 = count(make(maxDepth + 1));
	const longLived = make(maxDepth);
	for (let depth = minDepth; depth <= maxDepth; depth += 2) {
		const iterations: int32 = 1 << (maxDepth - depth + minDepth);
		for (let i: int32 = 0; i < iterations; i += 1) {
			total += count(make(depth));
		}
	}
	return total + count(longLived);
}

class Link {
	value: int32;
	next: Link | null;
	prev: Link | null;
	constructor(value: int32) {
		this.value = value;
		this.next = null;
		this.prev = null;
	}
}

function buildAndWalk(round: int32, length: int32): int64 {
	const offset: int32 = round % 7;
	const head = new Link(offset);
	let tail = head;
	for (let i: int32 = 1; i < length; i += 1) {
		const link = new Link(i + offset);
		tail.next = link;
		link.prev = tail;
		tail = link;
	}
	let sum: int64 = 0;
	let forward: Link | null = head;
	while (forward !== null) {
		sum += forward.value;
		forward = forward.next;
	}
	let backward: Link | null = tail;
	while (backward !== null) {
		sum += backward.value;
		backward = backward.prev;
	}
	return sum;
}

function cyclicList(): int64 {
	let total: int64 = 0;
	const rounds: int32 = smoke ? 100 : 10000;
	for (let round: int32 = 0; round < rounds; round += 1) {
		total += buildAndWalk(round, 1000);
	}
	return total;
}

function stringChurn(): int64 {
	let matches: int64 = 0;
	let totalLength: int64 = 0;
	const rounds: int32 = smoke ? 40000 : 4000000;
	for (let i: int32 = 0; i < rounds; i += 1) {
		const a = "key" + String(i % 100000);
		const b = a + ":" + String(i % 977);
		const c = b.slice(3, 6);
		const target = String(i % 1000);
		totalLength += b.length;
		if (c == target) {
			matches += 1;
		}
	}
	return matches * 1000003 + totalLength;
}

function mapChurn(): int64 {
	const table = new Map<string, int32>();
	let state: int64 = 1;
	let sum: int64 = 0;
	const rounds: int32 = smoke ? 40000 : 4000000;
	for (let i: int32 = 0; i < rounds; i += 1) {
		state = (state * 1103515245 + 12345) & 0x7fffffff;
		const key = "k" + String((state >> 8) % 100000);
		const op = i % 3;
		if (op == 0) {
			table.set(key, i);
		} else if (op == 1) {
			const found = table.get(key);
			if (found !== null) {
				sum += found;
			}
		} else {
			table.delete(key);
		}
	}
	return sum * 1000003 + table.size;
}

struct Item {
	key: int32;
	name: string;
}

function nextRandom(state: int64): int64 {
	return (state * 1103515245 + 12345) & 0x7fffffff;
}

function structVecRound(seed: int64): int64 {
	const count: int32 = smoke ? 3000 : 300000;
	let state = seed;
	let items: Vec<Item> = [];
	for (let i: int32 = 0; i < count; i += 1) {
		state = nextRandom(state);
		const key = (state >> 8) as int32;
		items.push({ key: key, name: "n" + String(key) });
	}
	for (let i: int32 = 0; i < count / 2; i += 1) {
		const j: int32 = count - 1 - i;
		const held = items[i];
		items[i] = items[j];
		items[j] = held;
	}
	items.sort((a, b) => a.key - b.key);
	let moved: Vec<Item> = [];
	while (items.length > 0) {
		moved.push(items.pop()!);
	}
	let sum: int64 = 0;
	for (let j: int32 = 0; j < moved.length; j += 1) {
		sum += (moved[j].key as int64) * ((j % 13) + 1) + moved[j].name.length;
	}
	return sum;
}

function structVec(): int64 {
	let total: int64 = 0;
	for (let r: int32 = 0; r < 6; r += 1) {
		total += structVecRound(r + 1);
	}
	return total;
}

class Box {
	total: int64;
	constructor() {
		this.total = 0;
	}
}

function closuresRound(count: int32): int64 {
	const box = new Box();
	const calls: (() => int64)[] = [];
	for (let i: int32 = 0; i < count; i += 1) {
		let c: int64 = i;
		calls.push(() => {
			c += 1;
			box.total += c % 3;
			return c;
		});
	}
	let sum: int64 = 0;
	for (let pass = 0; pass < 3; pass += 1) {
		for (let i: int32 = 0; i < calls.length; i += 1) {
			sum += calls[i]();
		}
	}
	return sum + box.total;
}

function closures(): int64 {
	let total: int64 = 0;
	const rounds = smoke ? 2 : 100;
	for (let r = 0; r < rounds; r += 1) {
		total += closuresRound(smoke ? 5000 : 500000);
	}
	return total;
}

class TNode {
	id: int32 = 0;
	parent: TNode | null = null;
	kids: TNode[] = [];
}

function growTree(depth: int32, p: TNode): void {
	if (depth == 0) return;
	for (let i: int32 = 0; i < 4; i += 1) {
		const n = new TNode();
		n.id = depth;
		n.parent = p;
		p.kids.push(n);
		growTree(depth - 1, n);
	}
}

function growHandOver(depth: int32, p: TNode): void {
	if (depth == 0) return;
	for (let i: int32 = 0; i < 4; i += 1) {
		const n = new TNode();
		n.id = depth;
		n.parent = p;
		growHandOver(depth - 1, n);
		p.kids.push(n);
	}
}

function sumTree(n: TNode): int64 {
	let s: int64 = n.id;
	const p = n.parent;
	if (p !== null) s += p.id;
	for (let i: int32 = 0; i < n.kids.length; i += 1) s += sumTree(n.kids[i]);
	return s;
}

function treeBack(): int64 {
	let total: int64 = 0;
	const rounds: int32 = smoke ? 1 : 30;
	for (let r: int32 = 0; r < rounds; r += 1) {
		const root = new TNode();
		growTree(smoke ? 6 : 9, root);
		total += sumTree(root);
	}
	return total;
}

function treeHandOver(): int64 {
	let total: int64 = 0;
	const rounds: int32 = smoke ? 1 : 30;
	for (let r: int32 = 0; r < rounds; r += 1) {
		const root = new TNode();
		growHandOver(smoke ? 6 : 9, root);
		total += sumTree(root);
	}
	return total;
}

class ONode {
	id: int32 = 0;
	parent: Unowned<ONode> | null = null;
	kids: Owned<ONode>[] = [];
}

function growOwned(depth: int32, p: ONode): void {
	if (depth == 0) return;
	for (let i: int32 = 0; i < 4; i += 1) {
		const n = new ONode();
		n.id = depth;
		n.parent = p;
		p.kids.push(n);
		growOwned(depth - 1, n);
	}
}

function sumOwned(n: ONode): int64 {
	let s: int64 = n.id;
	const p = n.parent;
	if (p !== null) s += p.id;
	for (let i: int32 = 0; i < n.kids.length; i += 1) s += sumOwned(n.kids[i]);
	return s;
}

function treeBackOwned(): int64 {
	let total: int64 = 0;
	const rounds: int32 = smoke ? 1 : 30;
	for (let r: int32 = 0; r < rounds; r += 1) {
		const root = new ONode();
		growOwned(smoke ? 6 : 9, root);
		total += sumOwned(root);
	}
	return total;
}

function windowSum(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	if ((s & 0xfff) == 0) xs.push(1);
	return s;
}

function viewSlice(): int64 {
	let xs: int32[] = [];
	for (let i: int32 = 0; i < 1024; i += 1) xs.push(i);
	let total: int64 = 0;
	const calls: int32 = smoke ? 20000 : 20000000;
	for (let k: int32 = 0; k < calls; k += 1) {
		const at: int32 = (k * 7) % (xs.length - 64);
		total += windowSum(xs[at..at + 64], xs);
	}
	return total + xs.length;
}

function viewWhole(): int64 {
	let xs: int32[] = [];
	for (let i: int32 = 0; i < 1024; i += 1) xs.push(i);
	let total: int64 = 0;
	const calls: int32 = smoke ? 20000 : 20000000;
	for (let k: int32 = 0; k < calls; k += 1) {
		xs[k % 1024] = k & 0xff;
		total += windowSum(xs, xs);
	}
	return total + xs.length;
}

class HNode {
	id: int32 = 0;
	parent: HNode | null = null;
	left: HNode | null = null;
	right: HNode | null = null;
}

function buildHeap(depth: int32, p: HNode | null): HNode {
	const n = new HNode();
	n.id = depth;
	n.parent = p;
	if (depth > 0) {
		n.left = buildHeap(depth - 1, n);
		n.right = buildHeap(depth - 1, n);
	}
	return n;
}

function sumHeap(n: HNode): int64 {
	let s: int64 = n.id;
	const p = n.parent;
	if (p !== null) s += p.id;
	const l = n.left;
	const r = n.right;
	if (l !== null) s += sumHeap(l);
	if (r !== null) s += sumHeap(r);
	return s;
}

function bigHeap(): int64 {
	const root = buildHeap(smoke ? 12 : 22, null);
	let total: int64 = 0;
	const rounds: int32 = smoke ? 100 : 20000;
	for (let round: int32 = 0; round < rounds; round += 1) {
		total += buildAndWalk(round, 100);
	}
	return total + sumHeap(root);
}

const arm = argv.length > 1 ? argv[1] : "";
let checksum: int64 = 0;
if (arm == "binaryTrees") checksum = binaryTrees();
else if (arm == "cyclicList") checksum = cyclicList();
else if (arm == "stringChurn") checksum = stringChurn();
else if (arm == "mapChurn") checksum = mapChurn();
else if (arm == "structVec") checksum = structVec();
else if (arm == "closures") checksum = closures();
else if (arm == "treeBack") checksum = treeBack();
else if (arm == "treeBackOwned") checksum = treeBackOwned();
else if (arm == "treeHandOver") checksum = treeHandOver();
else if (arm == "viewSlice") checksum = viewSlice();
else if (arm == "viewWhole") checksum = viewWhole();
else if (arm == "bigHeap") checksum = bigHeap();
else {
	console.error(`bench: unknown arm '${arm}'`);
	exit(2);
}
console.log(`${arm} ${checksum}`);

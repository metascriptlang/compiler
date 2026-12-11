// @maxrss: 40
// @stdout: s01 50000
// @stdout: s02 50000
// @stdout: s03 50000
// @stdout: s04 50000
// @stdout: s05 50000
// @stdout: s06 100000
// @stdout: s07 100000
// @stdout: s08 150000
// @stdout: s09 50000
// @stdout: s11 50000
// @stdout: s17 100000
// @stdout: s19 100000
// @stdout: s20 50000
// @stdout: s21 50000
// @stdout: s22 50000
// @stdout: s23 50000
// @stdout: tree 1364
// @stdout: items 200040000
// note: a cycle whose last outside reference is handed at its last use to a holder in its own graph (a push, a written move, a sink parameter that pushes, a struct literal, a Vec, a reassigned let, values returned by a call, a tree with parent edges, a constructor that stores its parameter, directly or through `super`) is collected on every native target, as the same program with one later read is; a push into an array its element cannot reach stays a move. Each shape runs 50000 times under a 40 MB bound; before, C kept every cycle (196 MB for 2 000 000 of s01) and the Raiser failed at exit. NIM-REF AN-47.

class Bag {
	items: Bag[] = [];
	vec: Vec<Bag> = [];
	kid: Bag | null = null;
	tag: int32 = 1;
}
class SBag {
	items: Box[] = [];
	tag: int32 = 1;
}
struct Box { b: SBag }
class Node {
	kids: Node[] = [];
	parent: Node | null = null;
	tag: int32 = 1;
}
class Item {
	id: int32 = 0;
	next: Item | null = null;
}

class Pool {
	leaves: Leaf[] = [];
	hooks: Hook[] = [];
	tag: int32 = 1;
}
class Leaf {
	owner: Pool;
	constructor(o: Pool) { this.owner = o; }
}
class Twig extends Leaf {
	constructor(o: Pool) { super(o); }
}
class Hook {
	owner: Pool;
	constructor(o: Pool) { o.hooks.push(this); this.owner = o; }
}

function graft(x: Pool, sink y: Pool): void { x.leaves.push(new Leaf(y)); }
function graftTwig(x: Pool, sink y: Pool): void { x.leaves.push(new Twig(y)); }
function adopt(sink y: Bag): void { y.items.push(y); }
function link(x: Bag, sink y: Bag): void { x.items.push(y); }
function close(k: Bag, sink a: Bag): void { k.items.push(a); }
function put(s: SBag, sink x: Box): void { s.items.push(x); }
function mk(): Bag { const b = new Bag(); return b; }

function s01(): int32 { const b = new Bag(); const t = b.tag; b.items.push(b); return t; }
function s02(): int32 { const b = new Bag(); const t = b.tag; b.items.push(move b); return t; }
function s03(): int32 { const b = new Bag(); const t = b.tag; adopt(b); return t; }
function s04(): int32 { adopt(new Bag()); return 1; }
function s05(): int32 { const b = new Bag(); const t = b.tag; link(b, b); return t; }
function s06(): int32 { const a = new Bag(); a.kid = new Bag(); const t = a.tag + a.kid!.tag; close(a.kid!, a); return t; }
function s07(): int32 { const a = new Bag(); a.kid = new Bag(); const t = a.tag + a.kid!.tag; a.kid!.items.push(a); return t; }
function s08(): int32 {
	const a = new Bag();
	a.kid = new Bag();
	a.kid!.kid = new Bag();
	const t = a.tag + a.kid!.tag + a.kid!.kid!.tag;
	a.kid!.kid!.items.push(a);
	return t;
}
function s09(): int32 { const b = new SBag(); const t = b.tag; put(b, { b: b }); return t; }
function s11(): int32 { const b = new Bag(); const t = b.tag; b.vec.push(b); return t; }
function s17(): int32 { let b = new Bag(); let t = b.tag; b.items.push(b); b = new Bag(); t += b.tag; b.items.push(b); return t; }
function s19(): int32 { const a = mk(); a.kid = mk(); const t = a.tag + a.kid!.tag; a.kid!.items.push(a); return t; }
function s20(): int32 { const p = new Pool(); const t = p.tag; graft(p, p); return t; }
function s21(): int32 { const p = new Pool(); const t = p.tag; graftTwig(p, p); return t; }
function s22(): int32 { const p = new Pool(); const t = p.tag; p.leaves.push(new Leaf(p)); return t; }
function s23(): int32 { new Hook(new Pool()); return 1; }

function build(depth: int32, p: Node): int32 {
	if (depth == 0) return 0;
	let made = 0;
	for (let i = 0; i < 4; i++) {
		const n = new Node();
		n.parent = p;
		made += 1 + build(depth - 1, n);
		p.kids.push(n);
	}
	return made;
}

function items(round: int32): int32 {
	const all: Item[] = [];
	for (let i = 0; i < 10000; i++) {
		const it = new Item();
		it.id = i + round;
		all.push(it);
	}
	let sum = 0;
	for (const it of all) sum += it.id;
	return sum;
}

function run(name: string, f: () => int32): void {
	let total = 0;
	for (let i = 0; i < 50000; i++) total += f();
	console.log(`${name} ${total}`);
}

run("s01", s01);
run("s02", s02);
run("s03", s03);
run("s04", s04);
run("s05", s05);
run("s06", s06);
run("s07", s07);
run("s08", s08);
run("s09", s09);
run("s11", s11);
run("s17", s17);
run("s19", s19);
run("s20", s20);
run("s21", s21);
run("s22", s22);
run("s23", s23);
let made = 0;
for (let r = 0; r < 4; r++) { const root = new Node(); made += build(4, root); }
console.log(`tree ${made + 4}`);
let sum = 0;
for (let r = 0; r < 4; r++) sum += items(r);
console.log(`items ${sum}`);

// @stdout: 50 50
// @stdout: 50
// @serial
// note: a written `move` into a holder of the value's own graph keeps no copy in a routine that sends to another thread, because the move counts as fresh when the graph then crosses (E148) and a kept copy would count a cell the worker or the actor owns: before, C stopped with "M1 owner violation at free" and TSan reported a race in msOrcDecRefIsLastKeepRoot. x1 sends the tree to a spawn, x3 to an actor's method, x5 to an actor's constructor. NIM-REF AN-47.

class Node {
	kids: Node[] = [];
	tag: int32 = 0;
}
actor Sink {
	n: int32 = 0;
	take(r: Node): void { this.n += r.kids.length; r.kids.length = 0; }
	count(): int32 { return this.n; }
}
function spin(n: int32): int32 { let s = 0; for (let i = 0; i < n; i++) s = (s + i) % 1000; return s; }
function x1(): Promise<int32> {
	const root = new Node();
	const kid = new Node();
	kid.kids.push(new Node());
	root.kids.push(move kid);
	const f = spawn(() => { const n = root.kids.length; root.kids.length = 0; return n; }, { move: [root] });
	spin(200000);
	return f;
}
function x3(s: Sink): void {
	const root = new Node();
	const kid = new Node();
	kid.kids.push(new Node());
	root.kids.push(move kid);
	s.take(move root);
	spin(200000);
}
actor Keeper {
	n: int32 = 0;
	constructor(r: Node) { this.n = r.kids.length; r.kids.length = 0; }
	count(): int32 { return this.n; }
}
function x5(): Keeper {
	const root = new Node();
	const kid = new Node();
	kid.kids.push(new Node());
	root.kids.push(move kid);
	const k = new Keeper(move root);
	spin(200000);
	return k;
}
const s = new Sink();
let t = 0;
for (let i = 0; i < 50; i++) { t += await x1(); x3(s); }
console.log(`${t} ${await s.count()}`);
let u = 0;
for (let i = 0; i < 50; i++) { const k = x5(); u += await k.count(); }
console.log(`${u}`);

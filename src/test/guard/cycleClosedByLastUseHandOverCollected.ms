// nim-guard: a cycle whose last outside reference is handed at its last use into a holder of its own
// graph is collected: the hand-over keeps the local to its scope end, so its scope-end decrement
// registers the cycle as a later read would (NIM-REF AN-47, ULTRALOCK M4). The reference leaks
// every shape here (Nim 2.2.2 and devel ORC and YRC, run 2026-12-09).
//
// RED MEANS a last-use hand-over into the value's own graph moved again; run /trace-ref on the
// named type.
//
// GUARD-BALANCE Bag
// GUARD-BALANCE Node

class Bag {
	items: Bag[] = [];
	kid: Bag | null = null;
	tag: int32 = 1;
}
class Node {
	kids: Node[] = [];
	tag: int32 = 1;
}

function adopt(sink y: Bag): void { y.items.push(y); }
function link(x: Bag, sink y: Bag): void { x.items.push(y); }
function close(k: Bag, sink a: Bag): void { k.items.push(a); }

function pushSelf(): int32 { const b = new Bag(); const t = b.tag; b.items.push(b); return t; }
function pushSelfMoved(): int32 { const b = new Bag(); const t = b.tag; b.items.push(move b); return t; }
function sinkParamPushesItself(): int32 { const b = new Bag(); const t = b.tag; adopt(b); return t; }
function borrowedAndSunk(): int32 { const b = new Bag(); const t = b.tag; link(b, b); return t; }
function twoNodesThroughSinkParam(): int32 { const a = new Bag(); a.kid = new Bag(); const t = a.tag; close(a.kid!, a); return t; }
function twoNodesInline(): int32 { const a = new Bag(); a.kid = new Bag(); const t = a.tag; a.kid!.items.push(a); return t; }
function treeIntoItself(): int32 { const r = new Node(); const k = new Node(); const t = r.tag; k.kids.push(r); r.kids.push(k); return t; }

function main(): void {
	let total = 0;
	for (let i = 0; i < 1000; i += 1) {
		total += pushSelf() + pushSelfMoved() + sinkParamPushesItself() + borrowedAndSunk();
		total += twoNodesThroughSinkParam() + twoNodesInline() + treeIntoItself();
	}
	console.log(`hand-overs ${total}`);
	console.log("GUARD-OK");
}
main();

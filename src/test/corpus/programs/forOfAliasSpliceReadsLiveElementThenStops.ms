// @exit: 1
// @ledger-slack(Node) 2
// @ledger-slack(msRefArrayRefCell) 2
// @stdout: alias splice saw k0
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: a for-of over a T[] held by a const borrows its element; a splice that empties the array leaves that element live for the rest of the body, then the length check stops the program (forOfConstArrayHeldByBinding has the cases that finish).

class Node {
	kids: Node[] = [];
	tag: string = "";
}

function tree(n: int32): Node {
	const root = new Node();
	root.tag = "root";
	for (let i: int32 = 0; i < n; i++) {
		const kid = new Node();
		kid.tag = "k" + String(i);
		root.kids.push(kid);
	}
	return root;
}

const n = tree(2);
const kids = n.kids;
try {
	for (const k of kids) { kids.splice(0, 2); console.log("alias splice saw " + k.tag); }
} catch (e) {
	console.log("caught");
}
console.log("not reached");

// @exit: 1
// @stdout: direct push saw k0
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: a for-of over a field array keeps its element live across a push through the field, then the length check stops the program (forOfConstArrayHeldByBinding has the cases that finish).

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
try {
	for (const k of n.kids) { n.kids.push(new Node()); console.log("direct push saw " + k.tag); }
} catch (e) {
	console.log("caught");
}
console.log("not reached");

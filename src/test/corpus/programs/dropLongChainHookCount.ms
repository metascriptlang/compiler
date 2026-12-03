// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: hooks 200000
// note: every node of a 200 000-link chain has an onDestroy that only counts itself; dropping the head runs each hook once and prints the final count
let hooks = 0;

class Node {
	next: Node | null = null;
	onDestroy(): void { hooks += 1; }
}

function build(n: number): Node {
	let head = new Node();
	for (let i = 1; i < n; i++) {
		const node = new Node();
		node.next = head;
		head = node;
	}
	return head;
}

{
	let head: Node | null = build(200000);
	hooks = 0;
	head = null;
}
console.log(`hooks ${hooks}`);

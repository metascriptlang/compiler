class Node {
	next: Node | null = null;
	label: string;

	constructor(label: string) {
		this.label = label;
	}
}

function fail(n: Node): void {
	throw new Error(`logic ${n.label}`);
}

export function releaseWhileRaising(): void {
	let holder: Node | null = new Node("holder");
	const kept = new Node("kept");
	holder!.next = kept;
	holder = null;
	fail(kept);
}

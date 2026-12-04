// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: async hooks 200000
// note: every node of a 200 000-link chain dropped inside an async function, after an await, runs its onDestroy once and the strand or task it runs on does not overflow
let hooks = 0;

class Hooked {
	next: Hooked | null = null;
	onDestroy(): void { hooks += 1; }
}

async function hooked(n: number): Promise<number> {
	let head: Hooked | null = new Hooked();
	for (let i = 1; i < n; i++) {
		const node = new Hooked();
		node.next = head;
		head = node;
	}
	await Promise.resolve(0);
	hooks = 0;
	head = null;
	return n;
}

await hooked(200000);
console.log(`async hooks ${hooks}`);

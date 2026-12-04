// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: shallow ok 4 hooks
// @stdout: deep walk 50 ok 100 hooks
// @stdout: deep walk 5000 ok 10000 hooks
// @stdout: deep routine 50 ok 150 hooks
// @stdout: deep routine 5000 ok 15000 hooks
// note: hooks run in the order the recursive destroy runs them, each subtree whole before the next, past the depth where the Raiser stops nesting: a class with no hook of its own that holds a hooked chain, and a hooked class whose deepest field is released first, ahead of two fields that hold hooked leaves
const log: number[] = [];

class Leaf {
	id: number;
	constructor(id: number) { this.id = id; }
	onDestroy(): void { log.push(this.id); }
}

class Plain {
	a: Leaf | null = null;
	b: Leaf | null = null;
	rest: Plain | null = null;
}

class Mid {
	id: number;
	a: Leaf | null = null;
	b: Plain | null = null;
	c: Mid | null = null;
	constructor(id: number) { this.id = id; }
	onDestroy(): void { log.push(this.id); }
}

function verdict(name: string, n: number, want: number[]): void {
	let bad: number = 0;
	if (log.length != want.length) bad += 1;
	for (let i = 0; i < want.length && i < log.length; i++) if (log[i] != want[i]) bad += 1;
	console.log(`${name} ${n == 0 ? "" : n.toString() + " "}${bad == 0 ? "ok" : "BAD " + bad.toString()} ${log.length} hooks`);
	log.length = 0;
}

function shallow(): void {
	log.length = 0;
	{
		const p = new Plain();
		p.a = new Leaf(1);
		p.rest = new Plain();
		p.rest.a = new Leaf(2);
		p.rest.b = new Leaf(3);
		p.b = new Leaf(4);
	}
	const want: number[] = [3, 2, 4, 1];
	verdict("shallow", 0, want);
}

function walkCase(n: number): void {
	const want: number[] = [];
	let head: Plain | null = null;
	for (let i = 0; i < n; i++) {
		const p = new Plain();
		p.a = new Leaf(i * 2);
		p.b = new Leaf(i * 2 + 1);
		p.rest = head;
		head = p;
	}
	for (let i = 0; i < n; i++) {
		want.push(i * 2 + 1);
		want.push(i * 2);
	}
	log.length = 0;
	head = null;
	verdict("deep walk", n, want);
}

function routineCase(n: number): void {
	const want: number[] = [];
	let head: Mid | null = null;
	for (let i = 0; i < n; i++) {
		const m = new Mid(i * 10);
		m.a = new Leaf(i * 10 + 1);
		const p = new Plain();
		p.a = new Leaf(i * 10 + 2);
		m.b = p;
		m.c = head;
		head = m;
	}
	for (let i = n - 1; i >= 0; i--) want.push(i * 10);
	for (let i = 0; i < n; i++) {
		want.push(i * 10 + 2);
		want.push(i * 10 + 1);
	}
	log.length = 0;
	head = null;
	verdict("deep routine", n, want);
}

shallow();
walkCase(50);
walkCase(5000);
routineCase(50);
routineCase(5000);

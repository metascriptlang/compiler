// @stdout: 3,8,8,8
// @stdout: 5 true true
// A method value read inside a generator survives its suspends and keeps its receiver, and
// one passed through a generic parameter is still the same method value.
class T {
	n: number = 3;
	tick(): number { return this.n; }
}

function* pick(t: T): Iterator<() => number> {
	const f = t.tick;
	yield f;
	t.n = 8;
	yield f;
	yield t.tick;
	const again = t.tick;
	yield again;
}

function apply<F>(f: F): F { return f; }

function main(): void {
	const t = new T();
	const out: number[] = [];
	for (const g of pick(t)) out.push(g());
	console.log(out.join(","));
	const a = apply(t.tick);
	t.n = 5;
	console.log(`${a()} ${a === t.tick} ${apply(a) === t.tick}`);
}

main();
